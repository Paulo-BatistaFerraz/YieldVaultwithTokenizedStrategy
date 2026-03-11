// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title FixedPointMath
/// @notice Gas-optimized fixed-point arithmetic for WAD (1e18) and RAY (1e27) math
/// @dev Uses Solidity 0.8+ checked math with assembly optimizations for hot paths
library FixedPointMath {
    // ─── Constants ─────────────────────────────────────────────────────

    uint256 internal constant WAD = 1e18;
    uint256 internal constant RAY = 1e27;
    uint256 internal constant HALF_WAD = 5e17;
    uint256 internal constant HALF_RAY = 5e26;
    uint256 internal constant WAD_RAY_RATIO = 1e9;

    // ─── Errors ────────────────────────────────────────────────────────

    error MulWadOverflow(uint256 a, uint256 b);
    error DivWadOverflow(uint256 a);
    error DivByZero();

    // ─── WAD Math ──────────────────────────────────────────────────────

    /// @notice Multiplies two WAD numbers, rounding down
    /// @param a First operand (WAD-scaled)
    /// @param b Second operand (WAD-scaled)
    /// @return result The product (WAD-scaled), rounded down
    function mulWadDown(uint256 a, uint256 b) internal pure returns (uint256 result) {
        assembly {
            // Check for overflow: a * b must not overflow uint256
            if mul(b, gt(a, div(not(0), b))) {
                // Store error selector for MulWadOverflow(uint256,uint256)
                mstore(0x00, 0x4d2d75b1)
                mstore(0x04, a)
                mstore(0x24, b)
                revert(0x00, 0x44)
            }
            result := div(mul(a, b), WAD)
        }
    }

    /// @notice Multiplies two WAD numbers, rounding up
    /// @param a First operand (WAD-scaled)
    /// @param b Second operand (WAD-scaled)
    /// @return result The product (WAD-scaled), rounded up
    function mulWadUp(uint256 a, uint256 b) internal pure returns (uint256 result) {
        assembly {
            if mul(b, gt(a, div(not(0), b))) {
                mstore(0x00, 0x4d2d75b1)
                mstore(0x04, a)
                mstore(0x24, b)
                revert(0x00, 0x44)
            }
            result := add(div(mul(a, b), WAD), gt(mod(mul(a, b), WAD), 0))
        }
    }

    /// @notice Alias for mulWadDown — default rounding is down
    function mulWad(uint256 a, uint256 b) internal pure returns (uint256) {
        return mulWadDown(a, b);
    }

    /// @notice Divides two WAD numbers, rounding down
    /// @param a Numerator (WAD-scaled)
    /// @param b Denominator (WAD-scaled)
    /// @return result The quotient (WAD-scaled), rounded down
    function divWadDown(uint256 a, uint256 b) internal pure returns (uint256 result) {
        assembly {
            if iszero(b) {
                mstore(0x00, 0x23d9cca7) // DivByZero()
                revert(0x00, 0x04)
            }
            if iszero(iszero(mul(a, gt(a, div(not(0), WAD))))) {
                mstore(0x00, 0xae47f702) // DivWadOverflow(uint256)
                mstore(0x04, a)
                revert(0x00, 0x24)
            }
            result := div(mul(a, WAD), b)
        }
    }

    /// @notice Divides two WAD numbers, rounding up
    /// @param a Numerator (WAD-scaled)
    /// @param b Denominator (WAD-scaled)
    /// @return result The quotient (WAD-scaled), rounded up
    function divWadUp(uint256 a, uint256 b) internal pure returns (uint256 result) {
        assembly {
            if iszero(b) {
                mstore(0x00, 0x23d9cca7)
                revert(0x00, 0x04)
            }
            if iszero(iszero(mul(a, gt(a, div(not(0), WAD))))) {
                mstore(0x00, 0xae47f702)
                mstore(0x04, a)
                revert(0x00, 0x24)
            }
            result := add(div(mul(a, WAD), b), gt(mod(mul(a, WAD), b), 0))
        }
    }

    /// @notice Alias for divWadDown — default rounding is down
    function divWad(uint256 a, uint256 b) internal pure returns (uint256) {
        return divWadDown(a, b);
    }

    // ─── RAY Math ──────────────────────────────────────────────────────

    /// @notice Multiplies two RAY numbers, rounding down
    function mulRayDown(uint256 a, uint256 b) internal pure returns (uint256 result) {
        assembly {
            if mul(b, gt(a, div(not(0), b))) {
                mstore(0x00, 0x4d2d75b1)
                mstore(0x04, a)
                mstore(0x24, b)
                revert(0x00, 0x44)
            }
            result := div(mul(a, b), RAY)
        }
    }

    /// @notice Multiplies two RAY numbers, rounding up
    function mulRayUp(uint256 a, uint256 b) internal pure returns (uint256 result) {
        assembly {
            if mul(b, gt(a, div(not(0), b))) {
                mstore(0x00, 0x4d2d75b1)
                mstore(0x04, a)
                mstore(0x24, b)
                revert(0x00, 0x44)
            }
            result := add(div(mul(a, b), RAY), gt(mod(mul(a, b), RAY), 0))
        }
    }

    /// @notice Alias for mulRayDown
    function mulRay(uint256 a, uint256 b) internal pure returns (uint256) {
        return mulRayDown(a, b);
    }

    /// @notice Divides two RAY numbers, rounding down
    function divRayDown(uint256 a, uint256 b) internal pure returns (uint256 result) {
        assembly {
            if iszero(b) {
                mstore(0x00, 0x23d9cca7)
                revert(0x00, 0x04)
            }
            if iszero(iszero(mul(a, gt(a, div(not(0), RAY))))) {
                mstore(0x00, 0xae47f702)
                mstore(0x04, a)
                revert(0x00, 0x24)
            }
            result := div(mul(a, RAY), b)
        }
    }

    /// @notice Divides two RAY numbers, rounding up
    function divRayUp(uint256 a, uint256 b) internal pure returns (uint256 result) {
        assembly {
            if iszero(b) {
                mstore(0x00, 0x23d9cca7)
                revert(0x00, 0x04)
            }
            if iszero(iszero(mul(a, gt(a, div(not(0), RAY))))) {
                mstore(0x00, 0xae47f702)
                mstore(0x04, a)
                revert(0x00, 0x24)
            }
            result := add(div(mul(a, RAY), b), gt(mod(mul(a, RAY), b), 0))
        }
    }

    /// @notice Alias for divRayDown
    function divRay(uint256 a, uint256 b) internal pure returns (uint256) {
        return divRayDown(a, b);
    }

    // ─── Conversion ────────────────────────────────────────────────────

    /// @notice Converts a WAD-scaled number to RAY-scaled
    function wadToRay(uint256 a) internal pure returns (uint256) {
        return a * WAD_RAY_RATIO;
    }

    /// @notice Converts a RAY-scaled number to WAD-scaled (rounds down)
    function rayToWad(uint256 a) internal pure returns (uint256) {
        return a / WAD_RAY_RATIO;
    }

    // ─── Utility ───────────────────────────────────────────────────────

    /// @notice Returns the minimum of two values
    function min(uint256 a, uint256 b) internal pure returns (uint256) {
        return a < b ? a : b;
    }

    /// @notice Returns the maximum of two values
    function max(uint256 a, uint256 b) internal pure returns (uint256) {
        return a > b ? a : b;
    }

    /// @notice Returns the absolute difference between two values
    function absDiff(uint256 a, uint256 b) internal pure returns (uint256) {
        return a > b ? a - b : b - a;
    }

    /// @notice Clamps a value between a minimum and maximum
    function clamp(uint256 value, uint256 minVal, uint256 maxVal) internal pure returns (uint256) {
        return min(max(value, minVal), maxVal);
    }
}
