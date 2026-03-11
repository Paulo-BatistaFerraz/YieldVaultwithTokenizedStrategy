// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import "./MockERC20.sol";

/// @title MockLendingPool
/// @notice Fake lending pool that simulates deposit -> earn interest flow
contract MockLendingPool {
    using SafeERC20 for IERC20;

    IERC20 public underlying;
    MockERC20 public aToken;
    uint256 public exchangeRate; // 1e18 = 1:1
    uint256 public totalDeposited;
    uint256 public interestRateBps; // Annual interest rate in BPS

    constructor(address underlying_, address aToken_) {
        underlying = IERC20(underlying_);
        aToken = MockERC20(aToken_);
        exchangeRate = 1e18;
        interestRateBps = 500; // 5% APY default
    }

    function supply(address asset, uint256 amount, address onBehalfOf) external {
        require(asset == address(underlying), "Wrong asset");
        underlying.safeTransferFrom(msg.sender, address(this), amount);
        uint256 aTokens = (amount * 1e18) / exchangeRate;
        aToken.mint(onBehalfOf, aTokens);
        totalDeposited += amount;
    }

    function deposit(uint256 amount) external {
        underlying.safeTransferFrom(msg.sender, address(this), amount);
        uint256 aTokens = (amount * 1e18) / exchangeRate;
        aToken.mint(msg.sender, aTokens);
        totalDeposited += amount;
    }

    function withdraw(address asset, uint256 amount, address to) external returns (uint256) {
        require(asset == address(underlying), "Wrong asset");
        uint256 available = underlying.balanceOf(address(this));
        uint256 toSend = amount > available ? available : amount;
        if (amount == type(uint256).max) toSend = available;

        uint256 aTokensToBurn = (toSend * 1e18) / exchangeRate;
        uint256 aTokenBal = aToken.balanceOf(msg.sender);
        if (aTokensToBurn > aTokenBal) aTokensToBurn = aTokenBal;

        aToken.burn(msg.sender, aTokensToBurn);
        underlying.safeTransfer(to, toSend);
        totalDeposited -= toSend > totalDeposited ? totalDeposited : toSend;
        return toSend;
    }

    function redeem(uint256 aTokenAmount) external returns (uint256) {
        uint256 underlyingAmount = (aTokenAmount * exchangeRate) / 1e18;
        uint256 available = underlying.balanceOf(address(this));
        if (underlyingAmount > available) underlyingAmount = available;

        aToken.burn(msg.sender, aTokenAmount);
        underlying.safeTransfer(msg.sender, underlyingAmount);
        return underlyingAmount;
    }

    function getExchangeRate() external view returns (uint256) {
        return exchangeRate;
    }

    function getAvailableLiquidity() external view returns (uint256) {
        return underlying.balanceOf(address(this));
    }

    // Test helpers
    function setExchangeRate(uint256 newRate) external {
        exchangeRate = newRate;
    }

    function simulateInterest(uint256 bps) external {
        exchangeRate = exchangeRate + (exchangeRate * bps / 10_000);
    }

    function setInterestRate(uint256 bps) external {
        interestRateBps = bps;
    }
}
