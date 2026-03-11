// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "@openzeppelin/contracts/utils/math/Math.sol";

/// @title ShareMath
/// @notice Share-to-asset conversion math with rounding control and inflation attack prevention
/// @dev Uses OpenZeppelin's mulDiv for precision and implements virtual share offset
///      per EIP-4626 inflation attack mitigation
abstract contract ShareMath {
    using Math for uint256;

    // ─── Constants ─────────────────────────────────────────────────────

    /// @notice The decimal offset for virtual shares/assets to prevent inflation attacks
    /// @dev A decimals offset of 3 means 1000 virtual shares and 1000 virtual assets
    uint8 internal constant DECIMALS_OFFSET = 3;

    /// @notice Pre-computed 10^DECIMALS_OFFSET
    uint256 internal constant OFFSET_FACTOR = 10 ** DECIMALS_OFFSET;

    // ─── Events ────────────────────────────────────────────────────────

    /// @notice Emitted when a share conversion is performed (for debugging/audit)
    event ShareConversion(
        uint256 indexed inputAmount,
        uint256 indexed outputAmount,
        bool isToShares,
        Math.Rounding rounding
    );

    // ─── Errors ────────────────────────────────────────────────────────

    error ShareMathZeroAssets();
    error ShareMathZeroShares();

    // ─── Virtual Functions ─────────────────────────────────────────────

    /// @notice Returns the total assets under management (must be implemented by vault)
    function totalAssets() public view virtual returns (uint256);

    /// @notice Returns the total supply of vault shares (must be implemented by vault)
    function totalSupply() public view virtual returns (uint256);

    /// @notice Returns the decimals of the underlying asset
    function _assetDecimals() internal view virtual returns (uint8);

    // ─── Core Conversion Functions ─────────────────────────────────────

    /// @notice Converts assets to shares with specified rounding
    /// @param assets The amount of underlying assets to convert
    /// @param rounding The rounding direction (Down favors vault, Up favors user)
    /// @return shares The equivalent number of vault shares
    function _convertToShares(uint256 assets, Math.Rounding rounding)
        internal
        view
        returns (uint256 shares)
    {
        return assets.mulDiv(
            totalSupply() + OFFSET_FACTOR,  // virtual shares
            totalAssets() + 1,               // virtual assets (+1 to avoid div by zero)
            rounding
        );
    }

    /// @notice Converts shares to assets with specified rounding
    /// @param shares The amount of vault shares to convert
    /// @param rounding The rounding direction (Down favors vault, Up favors user)
    /// @return assets The equivalent amount of underlying assets
    function _convertToAssets(uint256 shares, Math.Rounding rounding)
        internal
        view
        returns (uint256 assets)
    {
        return shares.mulDiv(
            totalAssets() + 1,               // virtual assets
            totalSupply() + OFFSET_FACTOR,   // virtual shares
            rounding
        );
    }

    // ─── Preview Functions ─────────────────────────────────────────────

    /// @notice Previews the number of shares for a given deposit (rounds down — vault favor)
    /// @param assets The deposit amount
    /// @return shares The shares that would be minted
    function _previewDeposit(uint256 assets) internal view returns (uint256 shares) {
        return _convertToShares(assets, Math.Rounding.Floor);
    }

    /// @notice Previews the assets needed for a given mint (rounds up — vault favor)
    /// @param shares The shares to mint
    /// @return assets The assets required
    function _previewMint(uint256 shares) internal view returns (uint256 assets) {
        return _convertToAssets(shares, Math.Rounding.Ceil);
    }

    /// @notice Previews the shares needed for a given withdraw (rounds up — vault favor)
    /// @param assets The assets to withdraw
    /// @return shares The shares that would be burned
    function _previewWithdraw(uint256 assets) internal view returns (uint256 shares) {
        return _convertToShares(assets, Math.Rounding.Ceil);
    }

    /// @notice Previews the assets returned for a given redeem (rounds down — vault favor)
    /// @param shares The shares to redeem
    /// @return assets The assets that would be returned
    function _previewRedeem(uint256 shares) internal view returns (uint256 assets) {
        return _convertToAssets(shares, Math.Rounding.Floor);
    }

    // ─── Price Per Share ───────────────────────────────────────────────

    /// @notice Calculates the current price per share with 18-decimal precision
    /// @return price The price per share in WAD format
    function _pricePerShare() internal view returns (uint256 price) {
        uint256 supply = totalSupply();
        if (supply == 0) return 1e18;
        return (totalAssets() * 1e18) / supply;
    }

    // ─── Validation Helpers ────────────────────────────────────────────

    /// @notice Validates that the asset amount is non-zero
    function _requireNonZeroAssets(uint256 assets) internal pure {
        if (assets == 0) revert ShareMathZeroAssets();
    }

    /// @notice Validates that the share amount is non-zero
    function _requireNonZeroShares(uint256 shares) internal pure {
        if (shares == 0) revert ShareMathZeroShares();
    }

    /// @notice Checks if the conversion result is within acceptable slippage
    /// @param expected The expected output amount
    /// @param actual The actual output amount
    /// @param maxSlippageBps Maximum acceptable slippage in basis points
    /// @return withinSlippage True if actual is within tolerance
    function _checkSlippage(
        uint256 expected,
        uint256 actual,
        uint256 maxSlippageBps
    ) internal pure returns (bool withinSlippage) {
        if (expected == 0) return true;
        uint256 minAcceptable = expected - (expected * maxSlippageBps / 10_000);
        return actual >= minAcceptable;
    }
}
