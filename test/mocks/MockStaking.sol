// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import "./MockERC20.sol";

/// @title MockStaking
/// @notice Fake staking protocol for testing liquid staking strategy
contract MockStaking {
    using SafeERC20 for IERC20;

    IERC20 public stakingToken;     // Token being staked (e.g., WETH)
    MockERC20 public derivativeToken; // Staked derivative (e.g., stETH)

    uint256 public exchangeRate;    // Derivative:Underlying rate (1e18 = 1:1)
    uint256 public totalStaked;
    uint256 public unbondingPeriod;

    struct UnbondingReq {
        address user;
        uint256 amount;
        uint256 claimableAt;
        bool claimed;
    }

    mapping(uint256 => UnbondingReq) public unbondings;
    uint256 public nextUnbondingId;

    constructor(address stakingToken_, address derivativeToken_) {
        stakingToken = IERC20(stakingToken_);
        derivativeToken = MockERC20(derivativeToken_);
        exchangeRate = 1e18;
        unbondingPeriod = 7 days;
    }

    function stake(uint256 amount) external {
        stakingToken.safeTransferFrom(msg.sender, address(this), amount);
        uint256 derivativeAmount = (amount * 1e18) / exchangeRate;
        derivativeToken.mint(msg.sender, derivativeAmount);
        totalStaked += amount;
    }

    function submit(uint256 amount) external {
        stakingToken.safeTransferFrom(msg.sender, address(this), amount);
        uint256 derivativeAmount = (amount * 1e18) / exchangeRate;
        derivativeToken.mint(msg.sender, derivativeAmount);
        totalStaked += amount;
    }

    function unstake(uint256 derivativeAmount) external {
        derivativeToken.burn(msg.sender, derivativeAmount);
        uint256 underlyingAmount = (derivativeAmount * exchangeRate) / 1e18;
        stakingToken.safeTransfer(msg.sender, underlyingAmount);
        totalStaked -= underlyingAmount > totalStaked ? totalStaked : underlyingAmount;
    }

    function withdraw(uint256 derivativeAmount) external {
        derivativeToken.burn(msg.sender, derivativeAmount);
        uint256 underlyingAmount = (derivativeAmount * exchangeRate) / 1e18;
        stakingToken.safeTransfer(msg.sender, underlyingAmount);
        totalStaked -= underlyingAmount > totalStaked ? totalStaked : underlyingAmount;
    }

    function requestWithdrawal(uint256 derivativeAmount) external returns (uint256 id) {
        derivativeToken.burn(msg.sender, derivativeAmount);
        uint256 underlyingAmount = (derivativeAmount * exchangeRate) / 1e18;
        id = nextUnbondingId++;
        unbondings[id] = UnbondingReq({
            user: msg.sender,
            amount: underlyingAmount,
            claimableAt: block.timestamp + unbondingPeriod,
            claimed: false
        });
    }

    function claimWithdrawal(uint256 id) external {
        UnbondingReq storage req = unbondings[id];
        require(!req.claimed, "Already claimed");
        require(block.timestamp >= req.claimableAt, "Not claimable");
        req.claimed = true;
        stakingToken.safeTransfer(req.user, req.amount);
    }

    function getExchangeRate() external view returns (uint256) {
        return exchangeRate;
    }

    // Test helpers
    function setExchangeRate(uint256 rate) external {
        exchangeRate = rate;
    }

    function simulateRewards(uint256 rewardBps) external {
        exchangeRate = exchangeRate + (exchangeRate * rewardBps / 10_000);
    }

    function setUnbondingPeriod(uint256 period) external {
        unbondingPeriod = period;
    }
}
