// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import "./BaseStrategy.sol";
import "../periphery/SwapRouter.sol";

/// @title StakingStrategy
/// @notice Liquid staking strategy — stakes ETH/tokens to receive derivative tokens (stETH, rETH)
/// @dev Stakes the want token into a liquid staking protocol, holds the staked derivative,
///      and harvests rewards from derivative price appreciation. Handles unbonding periods.
contract StakingStrategy is BaseStrategy {
    using SafeERC20 for IERC20;

    // ─── Structs ───────────────────────────────────────────────────────

    struct UnbondingRequest {
        uint256 amount;
        uint256 requestedAt;
        uint256 claimableAt;
        bool claimed;
    }

    // ─── State ─────────────────────────────────────────────────────────

    /// @notice The staking protocol contract
    address public stakingProtocol;

    /// @notice The staked derivative token (stETH, rETH, etc.)
    address public stakedToken;

    /// @notice The swap router for trading derivative tokens
    address public swapRouter;

    /// @notice Total amount of want tokens staked
    uint256 public totalStaked;

    /// @notice Current derivative token balance (held by strategy)
    uint256 public derivativeBalance;

    /// @notice Last known exchange rate of derivative to want
    uint256 public lastDerivativeRate;

    /// @notice Whether the protocol has an unbonding period
    bool public hasUnbondingPeriod;

    /// @notice Unbonding period duration in seconds
    uint256 public unbondingDuration;

    /// @notice Next unbonding request ID
    uint256 public nextUnbondingId;

    /// @notice Total amount currently unbonding
    uint256 public totalUnbonding;

    /// @notice Unbonding requests
    mapping(uint256 => UnbondingRequest) public unbondingRequests;

    /// @notice Slippage tolerance for swaps (in BPS)
    uint256 public slippageTolerance;

    /// @notice Whether to use instant swap instead of unbonding
    bool public preferInstantSwap;

    // ─── Events ────────────────────────────────────────────────────────

    event Staked(uint256 wantAmount, uint256 derivativeReceived);
    event Unstaked(uint256 derivativeAmount, uint256 wantReceived);
    event UnbondingInitiated(uint256 indexed requestId, uint256 amount, uint256 claimableAt);
    event UnbondingClaimed(uint256 indexed requestId, uint256 wantReceived);
    event StakingRewardsHarvested(uint256 rewardValue);
    event DerivativeRateUpdated(uint256 oldRate, uint256 newRate);
    event StakingProtocolUpdated(address indexed oldProtocol, address indexed newProtocol);

    // ─── Errors ────────────────────────────────────────────────────────

    error StakingFailed();
    error UnstakingFailed();
    error UnbondingNotClaimable(uint256 requestId, uint256 claimableAt);
    error InvalidUnbondingRequest(uint256 requestId);

    // ─── Constructor ───────────────────────────────────────────────────

    constructor(
        address vault_,
        address want_,
        address stakingProtocol_,
        address stakedToken_,
        address swapRouter_,
        bool hasUnbonding_,
        uint256 unbondingDuration_
    ) BaseStrategy(vault_, want_, "LiquidStakingStrategy") {
        stakingProtocol = stakingProtocol_;
        stakedToken = stakedToken_;
        swapRouter = swapRouter_;
        hasUnbondingPeriod = hasUnbonding_;
        unbondingDuration = unbondingDuration_;

        slippageTolerance = 200; // 2%
        preferInstantSwap = !hasUnbonding_;
        lastDerivativeRate = 1e18;

        // Approve staking protocol
        if (want_ != address(0) && stakingProtocol_ != address(0)) {
            IERC20(want_).approve(stakingProtocol_, type(uint256).max);
        }
        if (stakedToken_ != address(0) && swapRouter_ != address(0)) {
            IERC20(stakedToken_).approve(swapRouter_, type(uint256).max);
        }
        if (stakedToken_ != address(0) && stakingProtocol_ != address(0)) {
            IERC20(stakedToken_).approve(stakingProtocol_, type(uint256).max);
        }
    }

    // ─── Strategy Implementation ───────────────────────────────────────

    /// @inheritdoc BaseStrategy
    function _deposit(uint256 amount) internal override {
        uint256 derivativeBefore = IERC20(stakedToken).balanceOf(address(this));

        // Stake want tokens
        _stakeToProtocol(amount);

        uint256 derivativeAfter = IERC20(stakedToken).balanceOf(address(this));
        uint256 derivativeReceived = derivativeAfter - derivativeBefore;

        totalStaked += amount;
        derivativeBalance += derivativeReceived;

        emit Staked(amount, derivativeReceived);
    }

    /// @inheritdoc BaseStrategy
    function _withdraw(uint256 amount) internal override {
        if (amount > totalStaked) {
            amount = totalStaked;
        }

        // Calculate derivative tokens needed
        uint256 derivativeNeeded = _wantToDerivative(amount);
        if (derivativeNeeded > derivativeBalance) {
            derivativeNeeded = derivativeBalance;
        }

        uint256 wantReceived;

        if (preferInstantSwap && swapRouter != address(0)) {
            // Instant swap on DEX
            wantReceived = _swapDerivativeToWant(derivativeNeeded);
        } else if (hasUnbondingPeriod) {
            // Initiate unbonding
            uint256 reqId = _initiateUnbonding(derivativeNeeded);
            emit UnbondingInitiated(reqId, derivativeNeeded, block.timestamp + unbondingDuration);
            // Cannot immediately return funds — they'll be claimable later
            wantReceived = 0;
        } else {
            // Direct unstake
            wantReceived = _unstakeFromProtocol(derivativeNeeded);
        }

        if (wantReceived > 0) {
            derivativeBalance -= derivativeNeeded;
            totalStaked = wantReceived > totalStaked ? 0 : totalStaked - wantReceived;
        }

        emit Unstaked(derivativeNeeded, wantReceived);
    }

    /// @inheritdoc BaseStrategy
    function _harvest()
        internal
        override
        returns (uint256 profit, uint256 loss, uint256 debtPayment)
    {
        // 1. Update derivative exchange rate
        uint256 currentRate = _getDerivativeRate();
        uint256 oldRate = lastDerivativeRate;

        if (currentRate > oldRate) {
            emit DerivativeRateUpdated(oldRate, currentRate);
        }
        lastDerivativeRate = currentRate;

        // 2. Claim any matured unbonding requests
        uint256 claimedWant = _claimMaturedUnbondings();

        // 3. Calculate current total value
        uint256 currentValue = _totalAssets();

        // 4. Compute profit/loss
        if (currentValue > totalStaked) {
            profit = currentValue - totalStaked;
            totalStaked = currentValue;
            emit StakingRewardsHarvested(profit);
        } else if (currentValue < totalStaked) {
            loss = totalStaked - currentValue;
            totalStaked = currentValue;
        }

        // 5. Idle want balance as debt payment
        uint256 wantIdle = IERC20(want).balanceOf(address(this));
        debtPayment = wantIdle;

        return (profit, loss, debtPayment);
    }

    /// @inheritdoc BaseStrategy
    function _totalAssets() internal view override returns (uint256) {
        uint256 wantBalance = IERC20(want).balanceOf(address(this));
        uint256 derivativeValue = _derivativeToWant(derivativeBalance);
        uint256 unbondingValue = totalUnbonding;

        return wantBalance + derivativeValue + unbondingValue;
    }

    /// @inheritdoc BaseStrategy
    function _emergencyWithdraw() internal override returns (uint256 recovered) {
        // Try instant swap of all derivative tokens
        uint256 currentDerivative = IERC20(stakedToken).balanceOf(address(this));
        if (currentDerivative > 0 && swapRouter != address(0)) {
            _swapDerivativeToWant(currentDerivative);
        } else if (currentDerivative > 0) {
            _unstakeFromProtocol(currentDerivative);
        }

        recovered = IERC20(want).balanceOf(address(this));
        derivativeBalance = 0;
        totalStaked = 0;
    }

    // ─── Internal Helpers ──────────────────────────────────────────────

    /// @notice Stakes want tokens into the staking protocol
    function _stakeToProtocol(uint256 amount) internal {
        (bool success,) = stakingProtocol.call(
            abi.encodeWithSignature("stake(uint256)", amount)
        );
        if (!success) {
            // Try alternative signature
            (success,) = stakingProtocol.call(
                abi.encodeWithSignature("submit(uint256)", amount)
            );
        }
        if (!success) revert StakingFailed();
    }

    /// @notice Unstakes derivative tokens from the staking protocol
    function _unstakeFromProtocol(uint256 derivativeAmount) internal returns (uint256 wantReceived) {
        uint256 wantBefore = IERC20(want).balanceOf(address(this));

        (bool success,) = stakingProtocol.call(
            abi.encodeWithSignature("unstake(uint256)", derivativeAmount)
        );

        if (!success) {
            (success,) = stakingProtocol.call(
                abi.encodeWithSignature("withdraw(uint256)", derivativeAmount)
            );
        }

        uint256 wantAfter = IERC20(want).balanceOf(address(this));
        wantReceived = wantAfter - wantBefore;
    }

    /// @notice Initiates an unbonding request
    function _initiateUnbonding(uint256 derivativeAmount) internal returns (uint256 requestId) {
        requestId = nextUnbondingId++;

        uint256 wantEquivalent = _derivativeToWant(derivativeAmount);

        unbondingRequests[requestId] = UnbondingRequest({
            amount: wantEquivalent,
            requestedAt: block.timestamp,
            claimableAt: block.timestamp + unbondingDuration,
            claimed: false
        });

        totalUnbonding += wantEquivalent;
        derivativeBalance -= derivativeAmount;

        // Submit to protocol
        (bool success,) = stakingProtocol.call(
            abi.encodeWithSignature("requestWithdrawal(uint256)", derivativeAmount)
        );
        // Don't revert — record the unbonding regardless
        success;
    }

    /// @notice Claims all matured unbonding requests
    function _claimMaturedUnbondings() internal returns (uint256 totalClaimed) {
        for (uint256 i = 0; i < nextUnbondingId; i++) {
            UnbondingRequest storage req = unbondingRequests[i];
            if (req.claimed || req.amount == 0) continue;
            if (block.timestamp < req.claimableAt) continue;

            // Claim from protocol
            uint256 wantBefore = IERC20(want).balanceOf(address(this));
            (bool success,) = stakingProtocol.call(
                abi.encodeWithSignature("claimWithdrawal(uint256)", i)
            );

            if (success) {
                uint256 wantAfter = IERC20(want).balanceOf(address(this));
                uint256 claimed = wantAfter - wantBefore;
                totalClaimed += claimed;
                totalUnbonding -= req.amount;
                req.claimed = true;

                emit UnbondingClaimed(i, claimed);
            }
        }
    }

    /// @notice Swaps derivative token to want token on DEX
    function _swapDerivativeToWant(uint256 derivativeAmount) internal returns (uint256 wantReceived) {
        if (derivativeAmount == 0 || swapRouter == address(0)) return 0;

        uint256 expectedWant = _derivativeToWant(derivativeAmount);
        uint256 minOut = (expectedWant * (10_000 - slippageTolerance)) / 10_000;

        try SwapRouter(swapRouter).swap(stakedToken, want, derivativeAmount, minOut) returns (uint256 out) {
            wantReceived = out;
        } catch {
            wantReceived = 0;
        }
    }

    /// @notice Converts want amount to derivative amount using exchange rate
    function _wantToDerivative(uint256 wantAmount) internal view returns (uint256) {
        if (lastDerivativeRate == 0) return wantAmount;
        return (wantAmount * 1e18) / lastDerivativeRate;
    }

    /// @notice Converts derivative amount to want amount using exchange rate
    function _derivativeToWant(uint256 derivativeAmount) internal view returns (uint256) {
        return (derivativeAmount * lastDerivativeRate) / 1e18;
    }

    /// @notice Gets the current exchange rate from the staking protocol
    function _getDerivativeRate() internal view returns (uint256) {
        (bool success, bytes memory data) = stakingProtocol.staticcall(
            abi.encodeWithSignature("getExchangeRate()")
        );

        if (success && data.length >= 32) {
            uint256 rate = abi.decode(data, (uint256));
            return rate > 0 ? rate : lastDerivativeRate;
        }

        // Try alternative
        (success, data) = stakedToken.staticcall(
            abi.encodeWithSignature("tokensPerStEth()")
        );

        if (success && data.length >= 32) {
            return abi.decode(data, (uint256));
        }

        return lastDerivativeRate;
    }

    // ─── Admin Functions ───────────────────────────────────────────────

    /// @notice Sets slippage tolerance
    function setSlippageTolerance(uint256 bps) external onlyStrategistOrVault {
        slippageTolerance = bps;
    }

    /// @notice Sets whether to prefer instant swap over unbonding
    function setPreferInstantSwap(bool prefer) external onlyStrategistOrVault {
        preferInstantSwap = prefer;
    }

    /// @notice Updates the staking protocol address
    function setStakingProtocol(address newProtocol) external onlyStrategistOrVault {
        address old = stakingProtocol;
        stakingProtocol = newProtocol;
        IERC20(want).approve(newProtocol, type(uint256).max);
        emit StakingProtocolUpdated(old, newProtocol);
    }

    /// @notice Manually claim a specific unbonding request
    function claimUnbonding(uint256 requestId) external onlyAuthorized {
        UnbondingRequest storage req = unbondingRequests[requestId];
        if (req.amount == 0) revert InvalidUnbondingRequest(requestId);
        if (req.claimed) revert InvalidUnbondingRequest(requestId);
        if (block.timestamp < req.claimableAt) {
            revert UnbondingNotClaimable(requestId, req.claimableAt);
        }

        uint256 wantBefore = IERC20(want).balanceOf(address(this));
        (bool success,) = stakingProtocol.call(
            abi.encodeWithSignature("claimWithdrawal(uint256)", requestId)
        );

        if (success) {
            uint256 wantAfter = IERC20(want).balanceOf(address(this));
            totalUnbonding -= req.amount;
            req.claimed = true;
            emit UnbondingClaimed(requestId, wantAfter - wantBefore);
        }
    }

    /// @notice Returns the number of pending unbonding requests
    function pendingUnbondingCount() external view returns (uint256 count) {
        for (uint256 i = 0; i < nextUnbondingId; i++) {
            if (!unbondingRequests[i].claimed && unbondingRequests[i].amount > 0) {
                count++;
            }
        }
    }
}
