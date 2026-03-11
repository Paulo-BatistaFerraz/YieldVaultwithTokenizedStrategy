// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "@openzeppelin/contracts/utils/math/Math.sol";

/// @title ShareMathLib
/// @notice Library for converting between vault shares and underlying assets
/// @dev Handles edge cases: zero supply, zero assets, rounding direction
library ShareMathLib {
    using Math for uint256;

    // ─── Enums ─────────────────────────────────────────────────────────

    enum Rounding {
        Down,
        Up
    }

    // ─── Errors ────────────────────────────────────────────────────────

    error ZeroDenominator();

    // ─── Constants ─────────────────────────────────────────────────────

    /// @notice Virtual offset to prevent inflation attacks (10^0 = 1 share)
    /// @dev This adds 1 virtual share and 1 virtual asset to the conversion
    uint256 internal constant VIRTUAL_SHARES = 1;
    uint256 internal constant VIRTUAL_ASSETS = 1;

    // ─── Core Functions ────────────────────────────────────────────────

    /// @notice Converts an asset amount to shares
    /// @param assets The amount of underlying assets
    /// @param totalAssets The total assets held by the vault
    /// @param totalSupply The total supply of vault shares
    /// @param rounding Whether to round down or up
    /// @return shares The equivalent amount of shares
    function convertToShares(
        uint256 assets,
        uint256 totalAssets,
        uint256 totalSupply,
        Rounding rounding
    ) internal pure returns (uint256 shares) {
        // With virtual offset for inflation attack prevention
        uint256 numerator = assets * (totalSupply + VIRTUAL_SHARES);
        uint256 denominator = totalAssets + VIRTUAL_ASSETS;

        if (rounding == Rounding.Down) {
            shares = numerator / denominator;
        } else {
            shares = _ceilDiv(numerator, denominator);
        }
    }

    /// @notice Converts a share amount to assets
    /// @param shares The amount of vault shares
    /// @param totalAssets The total assets held by the vault
    /// @param totalSupply The total supply of vault shares
    /// @param rounding Whether to round down or up
    /// @return assets The equivalent amount of underlying assets
    function convertToAssets(
        uint256 shares,
        uint256 totalAssets,
        uint256 totalSupply,
        Rounding rounding
    ) internal pure returns (uint256 assets) {
        // With virtual offset for inflation attack prevention
        uint256 numerator = shares * (totalAssets + VIRTUAL_ASSETS);
        uint256 denominator = totalSupply + VIRTUAL_SHARES;

        if (rounding == Rounding.Down) {
            assets = numerator / denominator;
        } else {
            assets = _ceilDiv(numerator, denominator);
        }
    }

    /// @notice Converts assets to shares without virtual offset (for display/preview)
    /// @dev Only use when totalSupply > 0 is guaranteed
    function convertToSharesRaw(
        uint256 assets,
        uint256 totalAssets,
        uint256 totalSupply,
        Rounding rounding
    ) internal pure returns (uint256) {
        if (totalSupply == 0) return assets; // 1:1 for first deposit
        if (totalAssets == 0) return 0;

        if (rounding == Rounding.Down) {
            return assets.mulDiv(totalSupply, totalAssets);
        } else {
            return assets.mulDiv(totalSupply, totalAssets, Math.Rounding.Ceil);
        }
    }

    /// @notice Converts shares to assets without virtual offset (for display/preview)
    function convertToAssetsRaw(
        uint256 shares,
        uint256 totalAssets,
        uint256 totalSupply,
        Rounding rounding
    ) internal pure returns (uint256) {
        if (totalSupply == 0) return shares; // 1:1 for empty vault

        if (rounding == Rounding.Down) {
            return shares.mulDiv(totalAssets, totalSupply);
        } else {
            return shares.mulDiv(totalAssets, totalSupply, Math.Rounding.Ceil);
        }
    }

    /// @notice Calculates the price per share in WAD (1e18) precision
    /// @param totalAssets The total assets held by the vault
    /// @param totalSupply The total supply of vault shares
    /// @return pricePerShare The price per share with 18 decimals
    function calculatePricePerShare(
        uint256 totalAssets,
        uint256 totalSupply
    ) internal pure returns (uint256 pricePerShare) {
        if (totalSupply == 0) return 1e18; // Default 1:1 when no shares
        return (totalAssets * 1e18) / totalSupply;
    }

    // ─── Internal Helpers ──────────────────────────────────────────────

    /// @notice Ceiling division — rounds up instead of truncating
    function _ceilDiv(uint256 a, uint256 b) private pure returns (uint256) {
        if (b == 0) revert ZeroDenominator();
        return a == 0 ? 0 : ((a - 1) / b) + 1;
    }
}
