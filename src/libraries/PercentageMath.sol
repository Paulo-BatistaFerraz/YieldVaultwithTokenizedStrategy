// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title PercentageMath
/// @notice Basis-point arithmetic utilities (10000 BPS = 100%)
/// @dev All percentages are expressed in basis points for precision
library PercentageMath {
    // ─── Constants ─────────────────────────────────────────────────────

    /// @notice Maximum BPS value representing 100%
    uint256 internal constant MAX_BPS = 10_000;

    /// @notice Half BPS for rounding (half-up)
    uint256 internal constant HALF_BPS = 5_000;

    // ─── Errors ────────────────────────────────────────────────────────

    error BpsOverflow(uint256 bps);
    error PercentDivByZero();

    // ─── Functions ─────────────────────────────────────────────────────

    /// @notice Multiplies a value by a percentage expressed in BPS (half-up rounding)
    /// @param value The base value
    /// @param bps The percentage in basis points (10000 = 100%)
    /// @return result The product, rounded half-up
    function percentMul(uint256 value, uint256 bps) internal pure returns (uint256 result) {
        // 0 * x = 0, x * 0 = 0
        if (value == 0 || bps == 0) return 0;

        // Check for overflow: value * bps + HALF_BPS must not overflow
        // value * bps / MAX_BPS rounds half-up via (value * bps + HALF_BPS) / MAX_BPS
        result = (value * bps + HALF_BPS) / MAX_BPS;
    }

    /// @notice Multiplies a value by a percentage, rounding down
    /// @param value The base value
    /// @param bps The percentage in basis points
    /// @return result The product, rounded down
    function percentMulDown(uint256 value, uint256 bps) internal pure returns (uint256 result) {
        if (value == 0 || bps == 0) return 0;
        result = (value * bps) / MAX_BPS;
    }

    /// @notice Multiplies a value by a percentage, rounding up
    /// @param value The base value
    /// @param bps The percentage in basis points
    /// @return result The product, rounded up
    function percentMulUp(uint256 value, uint256 bps) internal pure returns (uint256 result) {
        if (value == 0 || bps == 0) return 0;
        result = ((value * bps) + MAX_BPS - 1) / MAX_BPS;
    }

    /// @notice Divides a value by a percentage expressed in BPS (half-up rounding)
    /// @param value The base value
    /// @param bps The percentage in basis points (must be > 0)
    /// @return result The quotient, rounded half-up
    function percentDiv(uint256 value, uint256 bps) internal pure returns (uint256 result) {
        if (bps == 0) revert PercentDivByZero();
        if (value == 0) return 0;

        result = (value * MAX_BPS + bps / 2) / bps;
    }

    /// @notice Checks if a BPS value is within valid range [0, 10000]
    /// @param bps The value to check
    /// @return valid True if bps <= MAX_BPS
    function isValidBps(uint256 bps) internal pure returns (bool valid) {
        return bps <= MAX_BPS;
    }

    /// @notice Subtracts a percentage from a value (e.g., applying a fee)
    /// @param value The base value
    /// @param feeBps The fee percentage in BPS to subtract
    /// @return result The value after fee deduction
    function subtractPercent(uint256 value, uint256 feeBps) internal pure returns (uint256 result) {
        if (feeBps > MAX_BPS) revert BpsOverflow(feeBps);
        if (feeBps == 0) return value;
        result = percentMulDown(value, MAX_BPS - feeBps);
    }

    /// @notice Calculates the complement of a BPS value (10000 - bps)
    /// @param bps The BPS value
    /// @return complement The complement BPS value
    function complement(uint256 bps) internal pure returns (uint256) {
        if (bps > MAX_BPS) revert BpsOverflow(bps);
        return MAX_BPS - bps;
    }
}
