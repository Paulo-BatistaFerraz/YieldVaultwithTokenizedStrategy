// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import "./MockERC20.sol";

/// @title MockDEX
/// @notice Fake DEX for swap testing — configurable exchange rates
contract MockDEX {
    using SafeERC20 for IERC20;

    /// @notice Exchange rates: tokenA => tokenB => rate (1e18 = 1:1)
    mapping(address => mapping(address => uint256)) public exchangeRates;

    /// @notice Whether to revert on swap
    bool public shouldRevertOnSwap;

    /// @notice Slippage to apply (in BPS)
    uint256 public slippageBps;

    constructor() {
        slippageBps = 0; // No slippage by default
    }

    function setExchangeRate(address tokenA, address tokenB, uint256 rate) external {
        exchangeRates[tokenA][tokenB] = rate;
        // Set reverse rate too
        if (rate > 0) {
            exchangeRates[tokenB][tokenA] = (1e18 * 1e18) / rate;
        }
    }

    function setShouldRevert(bool shouldRevert) external {
        shouldRevertOnSwap = shouldRevert;
    }

    function setSlippage(uint256 bps) external {
        slippageBps = bps;
    }

    function swap(
        address tokenIn,
        address tokenOut,
        uint256 amountIn,
        uint256 minAmountOut,
        address recipient
    ) external returns (uint256 amountOut) {
        require(!shouldRevertOnSwap, "MockDEX: swap reverted");

        IERC20(tokenIn).safeTransferFrom(msg.sender, address(this), amountIn);

        uint256 rate = exchangeRates[tokenIn][tokenOut];
        if (rate == 0) rate = 1e18; // 1:1 default

        amountOut = (amountIn * rate) / 1e18;

        // Apply slippage
        if (slippageBps > 0) {
            amountOut = amountOut - (amountOut * slippageBps / 10_000);
        }

        require(amountOut >= minAmountOut, "MockDEX: slippage");

        // Mint output tokens (since this is a mock)
        MockERC20(tokenOut).mint(recipient == address(0) ? msg.sender : recipient, amountOut);
    }

    function swapExactTokensForTokens(
        uint256 amountIn,
        uint256 amountOutMin,
        address[] calldata path,
        address to,
        uint256 /* deadline */
    ) external returns (uint256[] memory amounts) {
        require(!shouldRevertOnSwap, "MockDEX: swap reverted");
        require(path.length >= 2, "Invalid path");

        address tokenIn = path[0];
        address tokenOut = path[path.length - 1];

        IERC20(tokenIn).safeTransferFrom(msg.sender, address(this), amountIn);

        uint256 amountOut = amountIn;
        for (uint256 i = 0; i < path.length - 1; i++) {
            uint256 rate = exchangeRates[path[i]][path[i + 1]];
            if (rate == 0) rate = 1e18;
            amountOut = (amountOut * rate) / 1e18;
        }

        if (slippageBps > 0) {
            amountOut = amountOut - (amountOut * slippageBps / 10_000);
        }

        require(amountOut >= amountOutMin, "MockDEX: slippage");

        MockERC20(tokenOut).mint(to, amountOut);

        amounts = new uint256[](path.length);
        amounts[0] = amountIn;
        amounts[path.length - 1] = amountOut;
    }

    function getAmountOut(uint256 amountIn, address tokenIn, address tokenOut)
        external view returns (uint256)
    {
        uint256 rate = exchangeRates[tokenIn][tokenOut];
        if (rate == 0) rate = 1e18;
        return (amountIn * rate) / 1e18;
    }

    function addLiquidity(
        address tokenA,
        address tokenB,
        uint256 amountA,
        uint256 amountB,
        address to
    ) external returns (uint256 lpAmount) {
        IERC20(tokenA).safeTransferFrom(msg.sender, address(this), amountA);
        IERC20(tokenB).safeTransferFrom(msg.sender, address(this), amountB);
        lpAmount = amountA + amountB;
        // Would mint LP tokens in real DEX
    }

    function removeLiquidity(
        address tokenA,
        address tokenB,
        uint256 lpAmount,
        address to
    ) external returns (uint256 amountA, uint256 amountB) {
        amountA = lpAmount / 2;
        amountB = lpAmount / 2;
        MockERC20(tokenA).mint(to, amountA);
        MockERC20(tokenB).mint(to, amountB);
    }

    function getLpValue(uint256 lpAmount) external pure returns (uint256) {
        return lpAmount;
    }
}
