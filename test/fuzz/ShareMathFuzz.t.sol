// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "../../src/libraries/ShareMathLib.sol";

contract ShareMathFuzzTest is Test {
    function testFuzz_roundTrip_losesAtMost1Wei(
        uint256 assets,
        uint256 totalAssets,
        uint256 totalSupply
    ) public pure {
        // Bound inputs to reasonable ranges
        assets = bound(assets, 1, 1e30);
        totalAssets = bound(totalAssets, 1, 1e30);
        totalSupply = bound(totalSupply, 1, 1e30);

        uint256 shares = ShareMathLib.convertToShares(
            assets, totalAssets, totalSupply, ShareMathLib.Rounding.Down
        );

        if (shares == 0) return; // Skip trivial case

        uint256 assetsBack = ShareMathLib.convertToAssets(
            shares, totalAssets, totalSupply, ShareMathLib.Rounding.Down
        );

        // Should lose at most 1 wei
        assertApproxEqAbs(assetsBack, assets, 1, "Round trip should lose <= 1 wei");
    }

    function testFuzz_roundingFavorsVault(
        uint256 assets,
        uint256 totalAssets,
        uint256 totalSupply
    ) public pure {
        assets = bound(assets, 1, 1e30);
        totalAssets = bound(totalAssets, 1, 1e30);
        totalSupply = bound(totalSupply, 1, 1e30);

        uint256 sharesDown = ShareMathLib.convertToShares(
            assets, totalAssets, totalSupply, ShareMathLib.Rounding.Down
        );
        uint256 sharesUp = ShareMathLib.convertToShares(
            assets, totalAssets, totalSupply, ShareMathLib.Rounding.Up
        );

        assertLe(sharesDown, sharesUp, "Down <= Up for shares");

        uint256 assetsDown = ShareMathLib.convertToAssets(
            assets, totalAssets, totalSupply, ShareMathLib.Rounding.Down
        );
        uint256 assetsUp = ShareMathLib.convertToAssets(
            assets, totalAssets, totalSupply, ShareMathLib.Rounding.Up
        );

        assertLe(assetsDown, assetsUp, "Down <= Up for assets");
    }

    function testFuzz_convertToShares_monotonic(
        uint256 assets1,
        uint256 assets2,
        uint256 totalAssets,
        uint256 totalSupply
    ) public pure {
        assets1 = bound(assets1, 0, 1e30);
        assets2 = bound(assets2, assets1, 1e30);
        totalAssets = bound(totalAssets, 1, 1e30);
        totalSupply = bound(totalSupply, 1, 1e30);

        uint256 shares1 = ShareMathLib.convertToShares(
            assets1, totalAssets, totalSupply, ShareMathLib.Rounding.Down
        );
        uint256 shares2 = ShareMathLib.convertToShares(
            assets2, totalAssets, totalSupply, ShareMathLib.Rounding.Down
        );

        assertLe(shares1, shares2, "More assets should give more shares");
    }

    function testFuzz_pricePerShare_positive(
        uint256 totalAssets,
        uint256 totalSupply
    ) public pure {
        totalAssets = bound(totalAssets, 0, 1e30);
        totalSupply = bound(totalSupply, 0, 1e30);

        uint256 pps = ShareMathLib.calculatePricePerShare(totalAssets, totalSupply);
        assertGt(pps, 0, "PPS should always be positive");
    }

    function testFuzz_inflationAttack_resistant(
        uint256 attackerDeposit,
        uint256 donationAmount,
        uint256 victimDeposit
    ) public pure {
        attackerDeposit = bound(attackerDeposit, 1, 1e12);
        donationAmount = bound(donationAmount, 1e18, 1e30);
        victimDeposit = bound(victimDeposit, 1e15, 1e30);

        // Attacker deposits
        uint256 attackerShares = ShareMathLib.convertToShares(
            attackerDeposit, 0, 0, ShareMathLib.Rounding.Down
        );

        if (attackerShares == 0) return;

        // After donation: totalAssets increases, totalSupply stays
        uint256 totalAssetsAfterDonation = attackerDeposit + donationAmount;

        // Victim deposits
        uint256 victimShares = ShareMathLib.convertToShares(
            victimDeposit,
            totalAssetsAfterDonation,
            attackerShares,
            ShareMathLib.Rounding.Down
        );

        // Victim should get non-zero shares with virtual offset protection
        assertGt(victimShares, 0, "Virtual offset should protect victim");
    }
}
