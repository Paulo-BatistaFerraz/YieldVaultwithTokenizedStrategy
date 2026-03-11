// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title SafeCastLib
/// @notice Safe downcasting and type conversion utilities
/// @dev Reverts with descriptive custom errors on overflow
library SafeCastLib {
    // ─── Errors ────────────────────────────────────────────────────────

    error SafeCastOverflowUint128(uint256 value);
    error SafeCastOverflowUint96(uint256 value);
    error SafeCastOverflowUint64(uint256 value);
    error SafeCastOverflowUint32(uint256 value);
    error SafeCastOverflowUint16(uint256 value);
    error SafeCastOverflowUint8(uint256 value);
    error SafeCastOverflowInt256(uint256 value);
    error SafeCastNegativeToUint(int256 value);

    // ─── Unsigned Downcasts ────────────────────────────────────────────

    /// @notice Safely casts uint256 to uint128
    /// @param value The value to cast
    /// @return The downcasted uint128
    function toUint128(uint256 value) internal pure returns (uint128) {
        if (value > type(uint128).max) {
            revert SafeCastOverflowUint128(value);
        }
        return uint128(value);
    }

    /// @notice Safely casts uint256 to uint96
    function toUint96(uint256 value) internal pure returns (uint96) {
        if (value > type(uint96).max) {
            revert SafeCastOverflowUint96(value);
        }
        return uint96(value);
    }

    /// @notice Safely casts uint256 to uint64
    function toUint64(uint256 value) internal pure returns (uint64) {
        if (value > type(uint64).max) {
            revert SafeCastOverflowUint64(value);
        }
        return uint64(value);
    }

    /// @notice Safely casts uint256 to uint32
    function toUint32(uint256 value) internal pure returns (uint32) {
        if (value > type(uint32).max) {
            revert SafeCastOverflowUint32(value);
        }
        return uint32(value);
    }

    /// @notice Safely casts uint256 to uint16
    function toUint16(uint256 value) internal pure returns (uint16) {
        if (value > type(uint16).max) {
            revert SafeCastOverflowUint16(value);
        }
        return uint16(value);
    }

    /// @notice Safely casts uint256 to uint8
    function toUint8(uint256 value) internal pure returns (uint8) {
        if (value > type(uint8).max) {
            revert SafeCastOverflowUint8(value);
        }
        return uint8(value);
    }

    // ─── Signed Conversion ─────────────────────────────────────────────

    /// @notice Safely converts uint256 to int256
    function toInt256(uint256 value) internal pure returns (int256) {
        if (value > uint256(type(int256).max)) {
            revert SafeCastOverflowInt256(value);
        }
        return int256(value);
    }

    /// @notice Safely converts int256 to uint256 (reverts on negative)
    function toUint256(int256 value) internal pure returns (uint256) {
        if (value < 0) {
            revert SafeCastNegativeToUint(value);
        }
        return uint256(value);
    }
}
