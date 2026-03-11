// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "../../src/libraries/ShareMathLib.sol";

contract ShareMathTest is Test {
    using ShareMathLib for uint256;

    // ─── convertToShares Tests ─────────────────────────────────────────

    function test_convertToShares_zeroAssets() public pure {
        uint256 shares = ShareMathLib.convertToShares(0, 1000e18, 1000e18, ShareMathLib.Rounding.Down);
        assertEq(shares, 0, "Zero assets should give zero shares");
    }

    function test_convertToShares_firstDeposit() public pure {
        // totalAssets=0, totalSupply=0 (first deposit)
        uint256 shares = ShareMathLib.convertToShares(
            1000e18, 0, 0, ShareMathLib.Rounding.Down
        );
        // With virtual offset: 1000e18 * (0 + 1) / (0 + 1) = 1000e18
        assertEq(shares, 1000e18, "First deposit should be ~1:1");
    }

    function test_convertToShares_proportional() public pure {
        // Vault has 1000 assets and 1000 shares, deposit 500
        uint256 shares = ShareMathLib.convertToShares(
            500e18, 1000e18, 1000e18, ShareMathLib.Rounding.Down
        );
        // Expected: 500 * (1000 + 1) / (1000 + 1) = 500 (approximately)
        assertApproxEqRel(shares, 500e18, 0.001e18, "Should be proportional");
    }

    function test_convertToShares_afterPriceIncrease() public pure {
        // Vault has 2000 assets but 1000 shares (PPS = 2)
        uint256 shares = ShareMathLib.convertToShares(
            1000e18, 2000e18, 1000e18, ShareMathLib.Rounding.Down
        );
        // Expected: ~500 shares (since each share is worth 2 assets)
        assertApproxEqRel(shares, 500e18, 0.01e18, "Should reflect price increase");
    }

    function test_convertToShares_roundDown() public pure {
        // Test rounding down favors the vault
        uint256 sharesDown = ShareMathLib.convertToShares(
            3, 10, 7, ShareMathLib.Rounding.Down
        );
        uint256 sharesUp = ShareMathLib.convertToShares(
            3, 10, 7, ShareMathLib.Rounding.Up
        );
        assertLe(sharesDown, sharesUp, "Down rounding should give <= up rounding");
    }

    // ─── convertToAssets Tests ─────────────────────────────────────────

    function test_convertToAssets_zeroShares() public pure {
        uint256 assets = ShareMathLib.convertToAssets(0, 1000e18, 1000e18, ShareMathLib.Rounding.Down);
        assertEq(assets, 0, "Zero shares should give zero assets");
    }

    function test_convertToAssets_proportional() public pure {
        uint256 assets = ShareMathLib.convertToAssets(
            500e18, 1000e18, 1000e18, ShareMathLib.Rounding.Down
        );
        assertApproxEqRel(assets, 500e18, 0.001e18, "Should be proportional");
    }

    function test_convertToAssets_afterPriceIncrease() public pure {
        // PPS = 2
        uint256 assets = ShareMathLib.convertToAssets(
            500e18, 2000e18, 1000e18, ShareMathLib.Rounding.Down
        );
        assertApproxEqRel(assets, 1000e18, 0.01e18, "Should reflect price increase");
    }

    function test_convertToAssets_roundUp() public pure {
        uint256 assetsDown = ShareMathLib.convertToAssets(
            3, 10, 7, ShareMathLib.Rounding.Down
        );
        uint256 assetsUp = ShareMathLib.convertToAssets(
            3, 10, 7, ShareMathLib.Rounding.Up
        );
        assertLe(assetsDown, assetsUp, "Down rounding should give <= up rounding");
    }

    // ─── Round Trip Tests ──────────────────────────────────────────────

    function test_roundTrip_sharesToAssetsToShares() public pure {
        uint256 originalShares = 1000e18;
        uint256 totalAssets = 5000e18;
        uint256 totalSupply = 3000e18;

        uint256 assets = ShareMathLib.convertToAssets(
            originalShares, totalAssets, totalSupply, ShareMathLib.Rounding.Down
        );
        uint256 sharesBack = ShareMathLib.convertToShares(
            assets, totalAssets, totalSupply, ShareMathLib.Rounding.Down
        );

        // Should lose at most 1 wei due to rounding
        assertApproxEqAbs(sharesBack, originalShares, 1, "Round trip should lose <= 1 wei");
    }

    function test_roundTrip_assetsToSharesToAssets() public pure {
        uint256 originalAssets = 1000e18;
        uint256 totalAssets = 5000e18;
        uint256 totalSupply = 3000e18;

        uint256 shares = ShareMathLib.convertToShares(
            originalAssets, totalAssets, totalSupply, ShareMathLib.Rounding.Down
        );
        uint256 assetsBack = ShareMathLib.convertToAssets(
            shares, totalAssets, totalSupply, ShareMathLib.Rounding.Down
        );

        assertApproxEqAbs(assetsBack, originalAssets, 1, "Round trip should lose <= 1 wei");
    }

    // ─── Inflation Attack Mitigation Tests ─────────────────────────────

    function test_inflationAttack_virtualOffsetProtects() public pure {
        // Attacker deposits 1 wei, then donates 1e18 to vault
        // Without offset: victim gets 0 shares for reasonable deposit
        // With offset: virtual shares prevent this

        // Step 1: Attacker deposits 1 wei
        uint256 attackerShares = ShareMathLib.convertToShares(
            1, 0, 0, ShareMathLib.Rounding.Down
        );
        // With virtual offset: 1 * (0 + 1) / (0 + 1) = 1

        // Step 2: After donation of 1e18, totalAssets = 1e18 + 1
        // Victim deposits 1e18
        uint256 victimShares = ShareMathLib.convertToShares(
            1e18,
            1e18 + 1,  // totalAssets after donation
            attackerShares, // totalSupply
            ShareMathLib.Rounding.Down
        );

        // Victim should get non-zero shares
        assertGt(victimShares, 0, "Victim should get shares despite donation attack");
    }

    // ─── PricePerShare Tests ───────────────────────────────────────────

    function test_calculatePricePerShare_empty() public pure {
        uint256 pps = ShareMathLib.calculatePricePerShare(0, 0);
        assertEq(pps, 1e18, "Empty vault PPS should be 1e18");
    }

    function test_calculatePricePerShare_oneToOne() public pure {
        uint256 pps = ShareMathLib.calculatePricePerShare(1000e18, 1000e18);
        assertEq(pps, 1e18, "1:1 vault PPS should be 1e18");
    }

    function test_calculatePricePerShare_afterGain() public pure {
        uint256 pps = ShareMathLib.calculatePricePerShare(2000e18, 1000e18);
        assertEq(pps, 2e18, "PPS should be 2 after 100% gain");
    }

    // ─── Edge Cases ────────────────────────────────────────────────────

    function test_convertToShares_verySmallAmount() public pure {
        uint256 shares = ShareMathLib.convertToShares(
            1, 1000e18, 1000e18, ShareMathLib.Rounding.Down
        );
        // Should not revert, may be 0 due to rounding
        assertLe(shares, 1, "Very small deposit should give 0 or 1 share");
    }

    function test_convertToShares_veryLargeAmount() public pure {
        uint256 shares = ShareMathLib.convertToShares(
            type(uint128).max, 1000e18, 1000e18, ShareMathLib.Rounding.Down
        );
        assertGt(shares, 0, "Large deposit should give shares");
    }

    function test_ceilDiv_zeroNumerator() public pure {
        uint256 result = ShareMathLib.convertToShares(
            0, 100, 100, ShareMathLib.Rounding.Up
        );
        assertEq(result, 0, "Zero numerator should give zero");
    }
}
