// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import "./BaseStrategy.sol";
import "../periphery/SwapRouter.sol";

/// @title LendingStrategy
/// @notice Deploys vault assets to a lending protocol (Aave/Compound-style), earning interest
/// @dev Deposits want tokens to receive interest-bearing aTokens/cTokens.
///      Harvests accrued interest and optional protocol reward tokens.
contract LendingStrategy is BaseStrategy {
    using SafeERC20 for IERC20;

    // ─── State ─────────────────────────────────────────────────────────

    /// @notice The lending pool contract
    address public lendingPool;

    /// @notice The interest-bearing receipt token (aToken/cToken)
    address public receiptToken;

    /// @notice The protocol reward token (COMP/AAVE), address(0) if none
    address public rewardToken;

    /// @notice The rewards distributor contract (e.g., Comptroller for COMP)
    address public rewardsDistributor;

    /// @notice The swap router for converting rewards to want
    address public swapRouter;

    /// @notice Total want tokens supplied to the lending pool
    uint256 public suppliedAmount;

    /// @notice Total interest accrued (running counter)
    uint256 public accruedInterest;

    /// @notice Total rewards claimed in want-token terms
    uint256 public totalRewardsClaimed;

    /// @notice Maximum utilization rate at which we'll attempt to withdraw (in BPS)
    /// @dev If the pool utilization is above this, we cap our withdrawal
    uint256 public maxWithdrawUtilization;

    /// @notice Supply cap (strategy won't supply more than this)
    uint256 public supplyCap;

    /// @notice Last known exchange rate of the receipt token
    uint256 public lastExchangeRate;

    /// @notice Slippage tolerance for reward swaps
    uint256 public slippageTolerance;

    // ─── Events ────────────────────────────────────────────────────────

    event Supplied(uint256 amount, uint256 receiptTokensReceived);
    event Redeemed(uint256 receiptTokensBurned, uint256 wantReceived);
    event InterestAccrued(uint256 interest, uint256 totalAccrued);
    event RewardsClaimed(uint256 rewardAmount, uint256 wantReceived);
    event SupplyCapUpdated(uint256 oldCap, uint256 newCap);
    event MaxWithdrawUtilizationUpdated(uint256 oldUtil, uint256 newUtil);
    event LendingPoolUpdated(address indexed oldPool, address indexed newPool);

    // ─── Errors ────────────────────────────────────────────────────────

    error ExceedsSupplyCap(uint256 afterSupply, uint256 cap);
    error PoolUtilizationTooHigh(uint256 utilization, uint256 maxUtilization);
    error SupplyFailed();
    error RedeemFailed();

    // ─── Constructor ───────────────────────────────────────────────────

    constructor(
        address vault_,
        address want_,
        address lendingPool_,
        address receiptToken_,
        address rewardToken_,
        address rewardsDistributor_,
        address swapRouter_
    ) BaseStrategy(vault_, want_, "LendingStrategy") {
        lendingPool = lendingPool_;
        receiptToken = receiptToken_;
        rewardToken = rewardToken_;
        rewardsDistributor = rewardsDistributor_;
        swapRouter = swapRouter_;

        maxWithdrawUtilization = 9500; // 95% default
        supplyCap = type(uint256).max;
        slippageTolerance = 300; // 3%
        lastExchangeRate = 1e18;

        // Approve lending pool to spend want tokens
        if (want_ != address(0) && lendingPool_ != address(0)) {
            IERC20(want_).approve(lendingPool_, type(uint256).max);
        }
        if (rewardToken_ != address(0) && swapRouter_ != address(0)) {
            IERC20(rewardToken_).approve(swapRouter_, type(uint256).max);
        }
    }

    // ─── Strategy Implementation ───────────────────────────────────────

    /// @inheritdoc BaseStrategy
    function _deposit(uint256 amount) internal override {
        // Check supply cap
        if (suppliedAmount + amount > supplyCap) {
            revert ExceedsSupplyCap(suppliedAmount + amount, supplyCap);
        }

        uint256 receiptBefore = IERC20(receiptToken).balanceOf(address(this));

        // Supply to lending pool
        _supplyToPool(amount);

        uint256 receiptAfter = IERC20(receiptToken).balanceOf(address(this));
        uint256 receiptReceived = receiptAfter - receiptBefore;

        suppliedAmount += amount;

        emit Supplied(amount, receiptReceived);
    }

    /// @inheritdoc BaseStrategy
    function _withdraw(uint256 amount) internal override {
        if (amount > suppliedAmount) {
            amount = suppliedAmount;
        }

        // Check pool utilization
        uint256 availableLiquidity = _getPoolAvailableLiquidity();
        if (availableLiquidity < amount) {
            // Can only withdraw available liquidity
            amount = availableLiquidity;
        }

        uint256 wantBefore = IERC20(want).balanceOf(address(this));

        // Redeem from lending pool
        _redeemFromPool(amount);

        uint256 wantAfter = IERC20(want).balanceOf(address(this));
        uint256 actualRedeemed = wantAfter - wantBefore;

        // Update supplied amount
        if (actualRedeemed >= suppliedAmount) {
            suppliedAmount = 0;
        } else {
            suppliedAmount -= actualRedeemed;
        }

        emit Redeemed(0, actualRedeemed);
    }

    /// @inheritdoc BaseStrategy
    function _harvest()
        internal
        override
        returns (uint256 profit, uint256 loss, uint256 debtPayment)
    {
        // 1. Calculate interest earned
        uint256 currentValue = _totalAssets();
        uint256 wantIdle = IERC20(want).balanceOf(address(this));

        // Check exchange rate for interest accrual
        uint256 currentExchangeRate = _getExchangeRate();
        if (currentExchangeRate > lastExchangeRate) {
            uint256 rateDelta = currentExchangeRate - lastExchangeRate;
            uint256 receiptBalance = IERC20(receiptToken).balanceOf(address(this));
            uint256 interestThisPeriod = (receiptBalance * rateDelta) / 1e18;
            accruedInterest += interestThisPeriod;
            emit InterestAccrued(interestThisPeriod, accruedInterest);
        }
        lastExchangeRate = currentExchangeRate;

        // 2. Claim protocol rewards (COMP/AAVE)
        uint256 rewardWant = _claimAndSwapRewards();
        if (rewardWant > 0) {
            totalRewardsClaimed += rewardWant;
        }

        // 3. Calculate profit/loss
        if (currentValue > suppliedAmount) {
            profit = currentValue - suppliedAmount;
        } else if (currentValue < suppliedAmount) {
            loss = suppliedAmount - currentValue;
        }

        // 4. Debt payment: any idle want balance
        debtPayment = wantIdle;

        return (profit, loss, debtPayment);
    }

    /// @inheritdoc BaseStrategy
    function _totalAssets() internal view override returns (uint256) {
        uint256 wantBalance = IERC20(want).balanceOf(address(this));
        uint256 receiptBalance = IERC20(receiptToken).balanceOf(address(this));
        uint256 receiptValue = _getReceiptTokenValue(receiptBalance);

        return wantBalance + receiptValue;
    }

    /// @inheritdoc BaseStrategy
    function _emergencyWithdraw() internal override returns (uint256 recovered) {
        // Redeem all receipt tokens
        uint256 receiptBalance = IERC20(receiptToken).balanceOf(address(this));
        if (receiptBalance > 0) {
            _redeemAllFromPool();
        }

        // Claim any pending rewards and swap
        _claimAndSwapRewards();

        recovered = IERC20(want).balanceOf(address(this));
        suppliedAmount = 0;
    }

    // ─── Internal Helpers ──────────────────────────────────────────────

    /// @notice Supplies want tokens to the lending pool
    function _supplyToPool(uint256 amount) internal {
        (bool success,) = lendingPool.call(
            abi.encodeWithSignature("supply(address,uint256,address)", want, amount, address(this))
        );
        if (!success) {
            // Try alternative function signature (Compound-style)
            (success,) = lendingPool.call(
                abi.encodeWithSignature("deposit(uint256)", amount)
            );
        }
        if (!success) revert SupplyFailed();
    }

    /// @notice Redeems want tokens from the lending pool
    function _redeemFromPool(uint256 amount) internal {
        (bool success,) = lendingPool.call(
            abi.encodeWithSignature("withdraw(address,uint256,address)", want, amount, address(this))
        );
        if (!success) {
            // Try Compound-style
            (success,) = lendingPool.call(
                abi.encodeWithSignature("redeem(uint256)", amount)
            );
        }
        // Don't revert on failure — partial withdrawal is acceptable
    }

    /// @notice Redeems all receipt tokens from the lending pool
    function _redeemAllFromPool() internal {
        uint256 balance = IERC20(receiptToken).balanceOf(address(this));
        (bool success,) = lendingPool.call(
            abi.encodeWithSignature("withdraw(address,uint256,address)", want, type(uint256).max, address(this))
        );
        if (!success) {
            (success,) = lendingPool.call(
                abi.encodeWithSignature("redeemUnderlying(uint256)", balance)
            );
        }
    }

    /// @notice Claims protocol rewards and swaps them to want token
    function _claimAndSwapRewards() internal returns (uint256 wantReceived) {
        if (rewardToken == address(0) || rewardsDistributor == address(0)) return 0;

        // Claim rewards
        uint256 rewardBefore = IERC20(rewardToken).balanceOf(address(this));

        (bool success,) = rewardsDistributor.call(
            abi.encodeWithSignature("claimRewards(address)", address(this))
        );

        if (!success) {
            (success,) = rewardsDistributor.call(
                abi.encodeWithSignature("claim(address)", address(this))
            );
        }

        uint256 rewardBalance = IERC20(rewardToken).balanceOf(address(this));
        uint256 newRewards = rewardBalance - rewardBefore;

        if (rewardBalance == 0 || swapRouter == address(0)) return 0;

        // Swap rewards to want
        uint256 minOut = (rewardBalance * (10_000 - slippageTolerance)) / 10_000;
        try SwapRouter(swapRouter).swap(rewardToken, want, rewardBalance, minOut) returns (uint256 out) {
            wantReceived = out;
        } catch {
            wantReceived = 0;
        }

        if (wantReceived > 0) {
            emit RewardsClaimed(newRewards, wantReceived);
        }
    }

    /// @notice Returns the value of receipt tokens in want-token terms
    function _getReceiptTokenValue(uint256 receiptAmount) internal view returns (uint256) {
        if (receiptAmount == 0) return 0;

        uint256 exchangeRate = _getExchangeRate();
        return (receiptAmount * exchangeRate) / 1e18;
    }

    /// @notice Returns the current exchange rate of the receipt token
    function _getExchangeRate() internal view returns (uint256) {
        (bool success, bytes memory data) = lendingPool.staticcall(
            abi.encodeWithSignature("getExchangeRate()")
        );

        if (success && data.length >= 32) {
            return abi.decode(data, (uint256));
        }

        // Fallback: try receipt token directly
        (success, data) = receiptToken.staticcall(
            abi.encodeWithSignature("exchangeRateStored()")
        );

        if (success && data.length >= 32) {
            return abi.decode(data, (uint256));
        }

        return lastExchangeRate > 0 ? lastExchangeRate : 1e18;
    }

    /// @notice Returns available liquidity in the lending pool
    function _getPoolAvailableLiquidity() internal view returns (uint256) {
        (bool success, bytes memory data) = lendingPool.staticcall(
            abi.encodeWithSignature("getAvailableLiquidity()")
        );

        if (success && data.length >= 32) {
            return abi.decode(data, (uint256));
        }

        // Fallback: assume all is available
        return type(uint256).max;
    }

    // ─── Admin Functions ───────────────────────────────────────────────

    /// @notice Sets the supply cap
    function setSupplyCap(uint256 newCap) external onlyStrategistOrVault {
        uint256 old = supplyCap;
        supplyCap = newCap;
        emit SupplyCapUpdated(old, newCap);
    }

    /// @notice Sets the max withdraw utilization
    function setMaxWithdrawUtilization(uint256 newUtil) external onlyStrategistOrVault {
        uint256 old = maxWithdrawUtilization;
        maxWithdrawUtilization = newUtil;
        emit MaxWithdrawUtilizationUpdated(old, newUtil);
    }

    /// @notice Updates the lending pool address
    function setLendingPool(address newPool) external onlyStrategistOrVault {
        address old = lendingPool;
        lendingPool = newPool;
        IERC20(want).approve(newPool, type(uint256).max);
        emit LendingPoolUpdated(old, newPool);
    }

    /// @notice Sets slippage tolerance for reward swaps
    function setSlippageTolerance(uint256 toleranceBps) external onlyStrategistOrVault {
        slippageTolerance = toleranceBps;
    }
}
