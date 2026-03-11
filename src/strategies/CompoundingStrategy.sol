// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import "./BaseStrategy.sol";
import "../periphery/SwapRouter.sol";

/// @title CompoundingStrategy
/// @notice Auto-compounding LP strategy that deposits into a DEX pair and reinvests rewards
/// @dev Deposits want tokens into a liquidity pool, claims LP rewards, swaps to want token,
///      and adds more liquidity. Tracks LP token balance and pending rewards.
contract CompoundingStrategy is BaseStrategy {
    using SafeERC20 for IERC20;

    // ─── State ─────────────────────────────────────────────────────────

    /// @notice The LP token received from the liquidity pool
    address public lpToken;

    /// @notice The reward token earned by LPs
    address public rewardToken;

    /// @notice The second token in the LP pair
    address public pairToken;

    /// @notice The DEX/liquidity pool contract
    address public liquidityPool;

    /// @notice The swap router for converting rewards
    address public swapRouter;

    /// @notice The staking/farming contract for LP tokens
    address public farmContract;

    /// @notice Current LP token balance staked
    uint256 public stakedLpBalance;

    /// @notice Pending rewards not yet harvested
    uint256 public pendingRewards;

    /// @notice Last time rewards were compounded
    uint256 public lastCompoundTime;

    /// @notice Minimum reward amount before compounding (gas optimization)
    uint256 public compoundThreshold;

    /// @notice Maximum slippage tolerance in BPS when swapping
    uint256 public slippageTolerance;

    /// @notice Total want tokens deployed (for gain/loss tracking)
    uint256 public totalDeployed;

    /// @notice Total LP tokens received ever
    uint256 public totalLpReceived;

    /// @notice Whether auto-compound on harvest is enabled
    bool public autoCompound;

    // ─── Events ────────────────────────────────────────────────────────

    event LiquidityAdded(uint256 wantAmount, uint256 pairAmount, uint256 lpReceived);
    event LiquidityRemoved(uint256 lpAmount, uint256 wantReceived, uint256 pairReceived);
    event RewardsCompounded(uint256 rewardAmount, uint256 wantReceived, uint256 lpMinted);
    event RewardsClaimed(uint256 amount);
    event CompoundThresholdUpdated(uint256 oldThreshold, uint256 newThreshold);
    event SlippageToleranceUpdated(uint256 oldTolerance, uint256 newTolerance);
    event SwapRouterUpdated(address indexed oldRouter, address indexed newRouter);

    // ─── Errors ────────────────────────────────────────────────────────

    error InvalidSlippage(uint256 bps);
    error InsufficientLpBalance(uint256 requested, uint256 available);
    error SwapFailed();
    error LiquidityAddFailed();
    error LiquidityRemoveFailed();

    // ─── Constructor ───────────────────────────────────────────────────

    constructor(
        address vault_,
        address want_,
        address lpToken_,
        address rewardToken_,
        address pairToken_,
        address liquidityPool_,
        address swapRouter_,
        address farmContract_
    ) BaseStrategy(vault_, want_, "CompoundingLPStrategy") {
        lpToken = lpToken_;
        rewardToken = rewardToken_;
        pairToken = pairToken_;
        liquidityPool = liquidityPool_;
        swapRouter = swapRouter_;
        farmContract = farmContract_;

        compoundThreshold = 1e16; // 0.01 tokens default
        slippageTolerance = 300;  // 3% default
        autoCompound = true;
        lastCompoundTime = block.timestamp;

        // Approve tokens for pool and router
        if (want_ != address(0)) {
            IERC20(want_).approve(liquidityPool_, type(uint256).max);
            IERC20(want_).approve(swapRouter_, type(uint256).max);
        }
        if (pairToken_ != address(0)) {
            IERC20(pairToken_).approve(liquidityPool_, type(uint256).max);
            IERC20(pairToken_).approve(swapRouter_, type(uint256).max);
        }
        if (rewardToken_ != address(0)) {
            IERC20(rewardToken_).approve(swapRouter_, type(uint256).max);
        }
        if (lpToken_ != address(0) && farmContract_ != address(0)) {
            IERC20(lpToken_).approve(farmContract_, type(uint256).max);
        }
    }

    // ─── Strategy Implementation ───────────────────────────────────────

    /// @inheritdoc BaseStrategy
    function _deposit(uint256 amount) internal override {
        // Split want tokens: half stays as want, half swapped to pair token
        uint256 halfAmount = amount / 2;
        uint256 otherHalf = amount - halfAmount;

        // Swap half to pair token via swap router
        uint256 pairAmount = _swapWantToPair(halfAmount);

        // Add liquidity to the pool
        uint256 lpReceived = _addLiquidity(otherHalf, pairAmount);

        // Stake LP tokens in farm
        if (farmContract != address(0) && lpReceived > 0) {
            _stakeLpTokens(lpReceived);
        }

        stakedLpBalance += lpReceived;
        totalDeployed += amount;
        totalLpReceived += lpReceived;

        emit LiquidityAdded(otherHalf, pairAmount, lpReceived);
    }

    /// @inheritdoc BaseStrategy
    function _withdraw(uint256 amount) internal override {
        // Calculate how many LP tokens we need to burn
        uint256 lpToRemove = _calculateLpForWant(amount);

        if (lpToRemove > stakedLpBalance) {
            lpToRemove = stakedLpBalance;
        }

        if (lpToRemove == 0) return;

        // Unstake LP tokens from farm
        if (farmContract != address(0)) {
            _unstakeLpTokens(lpToRemove);
        }

        // Remove liquidity
        (uint256 wantReceived, uint256 pairReceived) = _removeLiquidity(lpToRemove);

        // Swap pair tokens back to want
        uint256 wantFromPair = 0;
        if (pairReceived > 0) {
            wantFromPair = _swapPairToWant(pairReceived);
        }

        stakedLpBalance -= lpToRemove;

        uint256 totalWantRecovered = wantReceived + wantFromPair;
        if (totalWantRecovered > totalDeployed) {
            totalDeployed = 0;
        } else {
            totalDeployed -= totalWantRecovered > totalDeployed ? totalDeployed : totalWantRecovered;
        }

        emit LiquidityRemoved(lpToRemove, wantReceived, pairReceived);
    }

    /// @inheritdoc BaseStrategy
    function _harvest() internal override returns (uint256 profit, uint256 loss, uint256 debtPayment) {
        // Claim pending rewards from farm
        uint256 rewardsHarvested = _claimRewards();
        pendingRewards += rewardsHarvested;

        if (rewardsHarvested > 0) {
            emit RewardsClaimed(rewardsHarvested);
        }

        // Auto-compound if enabled and above threshold
        uint256 compoundedWant = 0;
        if (autoCompound && pendingRewards >= compoundThreshold) {
            compoundedWant = _compoundRewards();
            pendingRewards = 0;
            lastCompoundTime = block.timestamp;
        }

        // Calculate total current value
        uint256 currentTotal = _totalAssets();
        uint256 wantBalance = IERC20(want).balanceOf(address(this));

        // Calculate profit/loss vs what was deployed
        if (currentTotal > totalDeployed) {
            profit = currentTotal - totalDeployed;
            totalDeployed = currentTotal;
        } else if (currentTotal < totalDeployed) {
            loss = totalDeployed - currentTotal;
            totalDeployed = currentTotal;
        }

        // Any excess want token balance is debt payment back to vault
        if (wantBalance > 0 && !autoCompound) {
            debtPayment = wantBalance;
        }

        return (profit, loss, debtPayment);
    }

    /// @inheritdoc BaseStrategy
    function _totalAssets() internal view override returns (uint256) {
        uint256 wantBalance = IERC20(want).balanceOf(address(this));
        uint256 lpValue = _estimateLpValue(stakedLpBalance);
        uint256 rewardValue = _estimateRewardValue(pendingRewards);

        return wantBalance + lpValue + rewardValue;
    }

    /// @inheritdoc BaseStrategy
    function _emergencyWithdraw() internal override returns (uint256 recovered) {
        // Unstake all LP tokens
        if (farmContract != address(0) && stakedLpBalance > 0) {
            _unstakeLpTokens(stakedLpBalance);
        }

        // Remove all liquidity
        uint256 lpBalance = IERC20(lpToken).balanceOf(address(this));
        if (lpBalance > 0) {
            (uint256 wantReceived, uint256 pairReceived) = _removeLiquidity(lpBalance);

            // Swap pair tokens to want
            if (pairReceived > 0) {
                _swapPairToWant(pairReceived);
            }
        }

        // Swap any reward tokens to want
        uint256 rewardBalance = 0;
        if (rewardToken != address(0)) {
            rewardBalance = IERC20(rewardToken).balanceOf(address(this));
        }
        if (rewardBalance > 0) {
            _swapRewardToWant(rewardBalance);
        }

        recovered = IERC20(want).balanceOf(address(this));
        stakedLpBalance = 0;
        pendingRewards = 0;
        totalDeployed = 0;
    }

    // ─── Internal Helpers ──────────────────────────────────────────────

    /// @notice Compounds accumulated rewards into more LP
    function _compoundRewards() internal returns (uint256 wantGained) {
        uint256 rewardBalance = IERC20(rewardToken).balanceOf(address(this));
        if (rewardBalance == 0) return 0;

        // Swap rewards to want token
        wantGained = _swapRewardToWant(rewardBalance);

        if (wantGained > 0 && autoCompound) {
            // Re-deposit want into LP
            uint256 halfWant = wantGained / 2;
            uint256 otherHalf = wantGained - halfWant;
            uint256 pairAmount = _swapWantToPair(halfWant);

            uint256 lpMinted = _addLiquidity(otherHalf, pairAmount);

            if (farmContract != address(0) && lpMinted > 0) {
                _stakeLpTokens(lpMinted);
            }

            stakedLpBalance += lpMinted;
            totalLpReceived += lpMinted;

            emit RewardsCompounded(rewardBalance, wantGained, lpMinted);
        }
    }

    /// @notice Swaps want token to pair token
    function _swapWantToPair(uint256 amount) internal returns (uint256 received) {
        if (amount == 0) return 0;
        if (swapRouter == address(0)) return 0;

        uint256 minOut = (amount * (10_000 - slippageTolerance)) / 10_000;

        try SwapRouter(swapRouter).swap(want, pairToken, amount, minOut) returns (uint256 out) {
            received = out;
        } catch {
            // Fallback: transfer directly (for mock/testing)
            received = 0;
        }
    }

    /// @notice Swaps pair token back to want token
    function _swapPairToWant(uint256 amount) internal returns (uint256 received) {
        if (amount == 0) return 0;
        if (swapRouter == address(0)) return 0;

        uint256 minOut = (amount * (10_000 - slippageTolerance)) / 10_000;

        try SwapRouter(swapRouter).swap(pairToken, want, amount, minOut) returns (uint256 out) {
            received = out;
        } catch {
            received = 0;
        }
    }

    /// @notice Swaps reward token to want token
    function _swapRewardToWant(uint256 amount) internal returns (uint256 received) {
        if (amount == 0) return 0;
        if (swapRouter == address(0)) return 0;

        uint256 minOut = (amount * (10_000 - slippageTolerance)) / 10_000;

        try SwapRouter(swapRouter).swap(rewardToken, want, amount, minOut) returns (uint256 out) {
            received = out;
        } catch {
            received = 0;
        }
    }

    /// @notice Adds liquidity to the LP pool
    function _addLiquidity(uint256 wantAmount, uint256 pairAmount) internal returns (uint256 lpReceived) {
        if (liquidityPool == address(0)) return 0;

        // Call addLiquidity on the pool
        (bool success, bytes memory data) = liquidityPool.call(
            abi.encodeWithSignature(
                "addLiquidity(address,address,uint256,uint256,address)",
                want, pairToken, wantAmount, pairAmount, address(this)
            )
        );

        if (success && data.length >= 32) {
            lpReceived = abi.decode(data, (uint256));
        }
    }

    /// @notice Removes liquidity from the LP pool
    function _removeLiquidity(uint256 lpAmount)
        internal
        returns (uint256 wantReceived, uint256 pairReceived)
    {
        if (liquidityPool == address(0)) return (0, 0);

        (bool success, bytes memory data) = liquidityPool.call(
            abi.encodeWithSignature(
                "removeLiquidity(address,address,uint256,address)",
                want, pairToken, lpAmount, address(this)
            )
        );

        if (success && data.length >= 64) {
            (wantReceived, pairReceived) = abi.decode(data, (uint256, uint256));
        }
    }

    /// @notice Stakes LP tokens in the farm contract
    function _stakeLpTokens(uint256 amount) internal {
        if (farmContract == address(0)) return;
        (bool success,) = farmContract.call(
            abi.encodeWithSignature("stake(uint256)", amount)
        );
        // Silently fail if farm not available
        success;
    }

    /// @notice Unstakes LP tokens from the farm contract
    function _unstakeLpTokens(uint256 amount) internal {
        if (farmContract == address(0)) return;
        (bool success,) = farmContract.call(
            abi.encodeWithSignature("unstake(uint256)", amount)
        );
        success;
    }

    /// @notice Claims pending rewards from the farm
    function _claimRewards() internal returns (uint256 rewardAmount) {
        if (farmContract == address(0) || rewardToken == address(0)) return 0;

        uint256 balBefore = IERC20(rewardToken).balanceOf(address(this));

        (bool success,) = farmContract.call(
            abi.encodeWithSignature("claimRewards()")
        );

        if (success) {
            rewardAmount = IERC20(rewardToken).balanceOf(address(this)) - balBefore;
        }
    }

    /// @notice Estimates the want-token value of LP tokens
    function _estimateLpValue(uint256 lpAmount) internal view returns (uint256) {
        if (lpAmount == 0 || liquidityPool == address(0)) return 0;

        // Try to get LP value from pool
        (bool success, bytes memory data) = liquidityPool.staticcall(
            abi.encodeWithSignature("getLpValue(uint256)", lpAmount)
        );

        if (success && data.length >= 32) {
            return abi.decode(data, (uint256));
        }

        // Fallback: assume 1:1 if pool doesn't support getLpValue
        return lpAmount;
    }

    /// @notice Estimates the want-token value of reward tokens
    function _estimateRewardValue(uint256 rewardAmount) internal view returns (uint256) {
        if (rewardAmount == 0 || rewardToken == address(0)) return 0;
        if (swapRouter == address(0)) return 0;

        // Try to get quote from swap router
        (bool success, bytes memory data) = swapRouter.staticcall(
            abi.encodeWithSignature("getAmountOut(address,address,uint256)", rewardToken, want, rewardAmount)
        );

        if (success && data.length >= 32) {
            return abi.decode(data, (uint256));
        }

        return 0;
    }

    /// @notice Calculates LP tokens needed for a given want amount
    function _calculateLpForWant(uint256 wantAmount) internal view returns (uint256) {
        if (stakedLpBalance == 0) return 0;

        uint256 totalLpValue = _estimateLpValue(stakedLpBalance);
        if (totalLpValue == 0) return stakedLpBalance;

        uint256 ratio = (wantAmount * 1e18) / totalLpValue;
        return (stakedLpBalance * ratio) / 1e18;
    }

    // ─── Admin Functions ───────────────────────────────────────────────

    /// @notice Sets the compound threshold
    function setCompoundThreshold(uint256 threshold) external onlyStrategistOrVault {
        uint256 old = compoundThreshold;
        compoundThreshold = threshold;
        emit CompoundThresholdUpdated(old, threshold);
    }

    /// @notice Sets the slippage tolerance
    function setSlippageTolerance(uint256 toleranceBps) external onlyStrategistOrVault {
        if (toleranceBps > 3000) revert InvalidSlippage(toleranceBps); // Max 30%
        uint256 old = slippageTolerance;
        slippageTolerance = toleranceBps;
        emit SlippageToleranceUpdated(old, toleranceBps);
    }

    /// @notice Updates the swap router
    function setSwapRouter(address newRouter) external onlyStrategistOrVault {
        address old = swapRouter;
        swapRouter = newRouter;

        // Update approvals
        if (want != address(0)) IERC20(want).approve(newRouter, type(uint256).max);
        if (pairToken != address(0)) IERC20(pairToken).approve(newRouter, type(uint256).max);
        if (rewardToken != address(0)) IERC20(rewardToken).approve(newRouter, type(uint256).max);

        emit SwapRouterUpdated(old, newRouter);
    }

    /// @notice Toggles auto-compound
    function setAutoCompound(bool enabled) external onlyStrategistOrVault {
        autoCompound = enabled;
    }
}
