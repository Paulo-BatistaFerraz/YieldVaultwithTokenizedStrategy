// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "./InvariantBase.t.sol";

/// @title VaultInvariantTest
/// @notice Invariant tests that must hold across ALL random operation sequences
/// @dev Uses VaultHandler and StrategyHandler as actors. The fuzzer calls handler
///      functions in random order; after each call sequence, these invariants are checked.
contract VaultInvariantTest is InvariantBase {

    // ═══════════════════════════════════════════════════════════════════
    //  INVARIANT 1: totalAssets == totalIdle + totalDebt
    // ═══════════════════════════════════════════════════════════════════

    /// @notice The vault's totalAssets() must always equal totalIdle + totalDebt
    /// @dev This is the fundamental accounting identity of the vault
    function invariant_totalAssets_equals_idle_plus_debt() public view {
        uint256 totalAssets_ = vault.totalAssets();
        uint256 totalIdle_ = vault.totalIdle();
        uint256 totalDebt_ = vault.totalDebt();

        assertEq(
            totalAssets_,
            totalIdle_ + totalDebt_,
            "INVARIANT VIOLATED: totalAssets != totalIdle + totalDebt"
        );
    }

    // ═══════════════════════════════════════════════════════════════════
    //  INVARIANT 2: sum(balanceOf[actors]) <= totalSupply
    // ═══════════════════════════════════════════════════════════════════

    /// @notice The sum of all known actor share balances must not exceed totalSupply
    /// @dev totalSupply may be > sum of actor balances due to fee shares minted to feeManager
    function invariant_shareBalances_leq_totalSupply() public view {
        uint256 actorShareSum = _sumOfActorShareBalances();
        uint256 supply = vault.totalSupply();

        assertLe(
            actorShareSum,
            supply,
            "INVARIANT VIOLATED: sum(actor balances) > totalSupply"
        );
    }

    // ═══════════════════════════════════════════════════════════════════
    //  INVARIANT 3: vault asset balance >= totalIdle
    // ═══════════════════════════════════════════════════════════════════

    /// @notice The vault's actual ERC-20 token balance must be >= totalIdle
    /// @dev The vault may hold more than totalIdle if fees or donations have been received
    function invariant_vaultBalance_geq_totalIdle() public view {
        uint256 actualBalance = asset.balanceOf(address(vault));
        uint256 totalIdle_ = vault.totalIdle();

        assertGe(
            actualBalance,
            totalIdle_,
            "INVARIANT VIOLATED: vault token balance < totalIdle"
        );
    }

    // ═══════════════════════════════════════════════════════════════════
    //  INVARIANT 4: totalSupply > 0 implies totalAssets > 0
    // ═══════════════════════════════════════════════════════════════════

    /// @notice If there are shares outstanding, there must be assets backing them
    /// @dev Due to virtual offset, the initial share:asset ratio is 1:1 plus dust
    function invariant_supply_implies_assets() public view {
        uint256 supply = vault.totalSupply();
        uint256 totalAssets_ = vault.totalAssets();

        if (supply > 0) {
            assertGt(
                totalAssets_,
                0,
                "INVARIANT VIOLATED: totalSupply > 0 but totalAssets == 0"
            );
        }
    }

    // ═══════════════════════════════════════════════════════════════════
    //  INVARIANT 5: totalAssets never underflows (always >= 0)
    // ═══════════════════════════════════════════════════════════════════

    /// @notice totalAssets must always be non-negative (implicit in uint256, but
    ///         this checks that no operation causes underflow revert that breaks state)
    function invariant_totalAssets_nonnegative() public view {
        // This will revert if totalAssets() underflows, which is itself a violation.
        // The mere fact we can call it without revert is the assertion.
        uint256 totalAssets_ = vault.totalAssets();
        assertGe(totalAssets_, 0, "INVARIANT VIOLATED: totalAssets is negative (impossible)");
    }

    // ═══════════════════════════════════════════════════════════════════
    //  INVARIANT 6: maxWithdraw <= convertToAssets(balanceOf)
    // ═══════════════════════════════════════════════════════════════════

    /// @notice Each actor's maxWithdraw must not exceed their share balance in asset terms
    function invariant_maxWithdraw_bounded_by_balance() public view {
        address[4] memory actors = [alice, bob, charlie, dave];

        for (uint256 i = 0; i < actors.length; i++) {
            uint256 maxWith = vault.maxWithdraw(actors[i]);
            uint256 shareValue = vault.convertToAssets(vault.balanceOf(actors[i]));

            assertLe(
                maxWith,
                shareValue + 1, // +1 for rounding tolerance
                "INVARIANT VIOLATED: maxWithdraw > convertToAssets(balance)"
            );
        }
    }

    // ═══════════════════════════════════════════════════════════════════
    //  INVARIANT 7: maxRedeem <= balanceOf
    // ═══════════════════════════════════════════════════════════════════

    /// @notice Each actor's maxRedeem must not exceed their share balance
    function invariant_maxRedeem_bounded_by_balance() public view {
        address[4] memory actors = [alice, bob, charlie, dave];

        for (uint256 i = 0; i < actors.length; i++) {
            uint256 maxRed = vault.maxRedeem(actors[i]);
            uint256 balance = vault.balanceOf(actors[i]);

            assertLe(
                maxRed,
                balance,
                "INVARIANT VIOLATED: maxRedeem > balanceOf"
            );
        }
    }

    // ═══════════════════════════════════════════════════════════════════
    //  INVARIANT 8: previewDeposit(assets) <= convertToShares(assets)
    // ═══════════════════════════════════════════════════════════════════

    /// @notice previewDeposit must be <= convertToShares (per ERC-4626 spec)
    /// @dev ERC-4626 requires previewDeposit to not overestimate shares
    function invariant_previewDeposit_not_overstated() public view {
        uint256 testAmount = 1_000e18;

        uint256 preview = vault.previewDeposit(testAmount);
        uint256 convert = vault.convertToShares(testAmount);

        assertLe(
            preview,
            convert + 1, // +1 for potential rounding
            "INVARIANT VIOLATED: previewDeposit overstates shares"
        );
    }

    // ═══════════════════════════════════════════════════════════════════
    //  INVARIANT 9: previewRedeem(shares) <= convertToAssets(shares)
    // ═══════════════════════════════════════════════════════════════════

    /// @notice previewRedeem must be <= convertToAssets (per ERC-4626 spec)
    function invariant_previewRedeem_not_overstated() public view {
        uint256 testShares = 1_000e18;

        uint256 preview = vault.previewRedeem(testShares);
        uint256 convert = vault.convertToAssets(testShares);

        assertLe(
            preview,
            convert + 1,
            "INVARIANT VIOLATED: previewRedeem overstates assets"
        );
    }

    // ═══════════════════════════════════════════════════════════════════
    //  INVARIANT 10: shutdown blocks deposits
    // ═══════════════════════════════════════════════════════════════════

    /// @notice When the vault is shutdown, maxDeposit must return 0
    function invariant_shutdown_blocks_maxDeposit() public view {
        if (vault.isShutdown()) {
            assertEq(
                vault.maxDeposit(alice),
                0,
                "INVARIANT VIOLATED: maxDeposit > 0 during shutdown"
            );
        }
    }

    // ═══════════════════════════════════════════════════════════════════
    //  INVARIANT 11: no tokens stuck after full withdrawal
    // ═══════════════════════════════════════════════════════════════════

    /// @notice If totalSupply == 0, then totalAssets should be ~0
    /// @dev Small dust from rounding is acceptable (up to 10 wei per past depositor)
    function invariant_noStuckTokens_when_empty() public view {
        uint256 supply = vault.totalSupply();

        if (supply == 0 && _anyOperationsExecuted()) {
            uint256 totalAssets_ = vault.totalAssets();
            // Allow up to 100 wei of dust (rounding accumulation from multiple actors)
            assertLe(
                totalAssets_,
                100,
                "INVARIANT VIOLATED: tokens stuck in empty vault"
            );
        }
    }

    // ═══════════════════════════════════════════════════════════════════
    //  INVARIANT 12: ghost accounting consistency
    // ═══════════════════════════════════════════════════════════════════

    /// @notice Ghost-tracked deposits minus ghost-tracked withdrawals should approximate
    ///         the actual totalAssets (with tolerance for yield/loss/fees)
    function invariant_ghost_accounting_directional() public view {
        if (!_anyOperationsExecuted()) return;

        uint256 deposited = vaultHandler.ghost_totalDeposited();
        uint256 withdrawn = vaultHandler.ghost_totalWithdrawn();
        uint256 yieldGen = strategyHandler.ghost_totalYieldSimulated();
        uint256 lossGen = strategyHandler.ghost_totalLossSimulated();

        // Net should be approximately: deposited - withdrawn + yield - loss
        // But fees, rounding, and timing make exact equality impossible.
        // We just check that totalAssets is in a sane range.
        if (deposited > withdrawn) {
            uint256 netDeposited = deposited - withdrawn;
            uint256 totalAssets_ = vault.totalAssets();

            // totalAssets should be <= netDeposited + yield + some buffer
            // (it can be less due to losses and fees)
            uint256 upperBound = netDeposited + yieldGen + 1000;
            assertLe(
                totalAssets_,
                upperBound,
                "INVARIANT VIOLATED: totalAssets exceeds max possible (ghost check)"
            );
        }
    }

    // ═══════════════════════════════════════════════════════════════════
    //  SUMMARY CALLBACK (optional, for debugging)
    // ═══════════════════════════════════════════════════════════════════

    /// @notice Called after the invariant campaign for debugging output
    function invariant_callSummary() public view {
        // This invariant always passes — it just logs stats for debugging
        // Uncomment the console.log lines when running with -vvv
        // console.log("--- Invariant Campaign Summary ---");
        // console.log("Deposits:", vaultHandler.ghost_depositCount());
        // console.log("Withdrawals:", vaultHandler.ghost_withdrawCount());
        // console.log("Mints:", vaultHandler.ghost_mintCount());
        // console.log("Redeems:", vaultHandler.ghost_redeemCount());
        // console.log("Harvests:", strategyHandler.ghost_harvestCount());
        // console.log("Reverts (vault):", vaultHandler.ghost_revertCount());
        // console.log("Reverts (strategy):", strategyHandler.ghost_revertCount());
        // console.log("Total Supply:", vault.totalSupply());
        // console.log("Total Assets:", vault.totalAssets());
        assertTrue(true);
    }
}
