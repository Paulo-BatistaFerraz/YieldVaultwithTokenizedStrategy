// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Script.sol";
import "../src/core/VaultCore.sol";
import "../src/strategies/StrategyRouter.sol";
import "../src/strategies/StrategyMigrator.sol";
import "../src/interfaces/IStrategy.sol";

/// @title UpgradeStrategy
/// @notice Executes a safe strategy migration: add new strategy, migrate assets, remove old strategy
/// @dev This script performs a multi-step migration with safety checks at each stage.
///      Run: forge script script/UpgradeStrategy.s.sol --rpc-url <RPC_URL> --broadcast
contract UpgradeStrategyScript is Script {
    function run() public {
        // ─── Load Configuration ─────────────────────────────────────────

        address vaultAddr = vm.envAddress("VAULT_ADDRESS");
        address routerAddr = vm.envAddress("STRATEGY_ROUTER");
        address migratorAddr = vm.envAddress("STRATEGY_MIGRATOR");
        address oldStrategyAddr = vm.envAddress("OLD_STRATEGY");
        address newStrategyAddr = vm.envAddress("NEW_STRATEGY");
        uint256 maxMigrationLossBps = vm.envOr("MAX_MIGRATION_LOSS_BPS", uint256(100)); // 1% max loss

        uint256 adminKey = vm.envUint("ADMIN_PRIVATE_KEY");

        VaultCore vault = VaultCore(vaultAddr);
        StrategyRouter router = StrategyRouter(routerAddr);
        StrategyMigrator migrator = StrategyMigrator(migratorAddr);

        console.log("========================================");
        console.log("  Strategy Migration");
        console.log("========================================");
        console.log("Vault:        ", vaultAddr);
        console.log("Old Strategy: ", oldStrategyAddr);
        console.log("New Strategy: ", newStrategyAddr);
        console.log("Max Loss:     ", maxMigrationLossBps, "bps");
        console.log("");

        vm.startBroadcast(adminKey);

        // ─── Step 1: Pre-Migration Checks ──────────────────────────────

        console.log("Step 1: Running pre-migration checks...");

        // Verify old strategy is registered
        VaultStorage.StrategyDebtInfo memory oldDebtInfo = vault.getStrategyDebt(oldStrategyAddr);
        uint256 oldStrategyDebt = oldDebtInfo.totalDebt;
        console.log("  Old strategy debt:", oldStrategyDebt);

        // Verify new strategy is valid
        require(newStrategyAddr != address(0), "New strategy address is zero");
        require(newStrategyAddr != oldStrategyAddr, "New strategy == old strategy");

        string memory newName = IStrategy(newStrategyAddr).strategyName();
        console.log("  New strategy name:", newName);
        console.log("  Pre-checks PASSED");

        // ─── Step 2: Snapshot Pre-Migration State ──────────────────────

        console.log("Step 2: Taking pre-migration snapshot...");

        uint256 preTotalAssets = vault.totalAssets();
        uint256 preTotalDebt = vault.totalDebt();
        uint256 preTotalIdle = vault.totalIdle();
        uint256 preTotalSupply = vault.totalSupply();

        console.log("  Total Assets:", preTotalAssets);
        console.log("  Total Debt:  ", preTotalDebt);
        console.log("  Total Idle:  ", preTotalIdle);
        console.log("  Total Supply:", preTotalSupply);

        // ─── Step 3: Register New Strategy ─────────────────────────────

        console.log("Step 3: Registering new strategy in vault...");

        vault.addStrategy(newStrategyAddr);
        console.log("  New strategy registered");

        // ─── Step 4: Withdraw All From Old Strategy ────────────────────

        console.log("Step 4: Withdrawing capital from old strategy...");

        if (oldStrategyDebt > 0) {
            vault.withdrawFromStrategy(oldStrategyAddr, oldStrategyDebt);

            uint256 recoveredIdle = vault.totalIdle();
            uint256 recovered = recoveredIdle - preTotalIdle;
            console.log("  Recovered:", recovered);

            // Check loss tolerance
            if (recovered < oldStrategyDebt) {
                uint256 loss = oldStrategyDebt - recovered;
                uint256 lossBps = (loss * 10_000) / oldStrategyDebt;
                console.log("  Migration loss:", lossBps, "bps");
                require(lossBps <= maxMigrationLossBps, "Migration loss exceeds tolerance");
            }
        } else {
            console.log("  No debt to withdraw");
        }

        // ─── Step 5: Deploy Capital to New Strategy ────────────────────

        console.log("Step 5: Deploying capital to new strategy...");

        uint256 deployableIdle = vault.totalIdle();
        // Deploy the same amount that was in the old strategy (or available idle)
        uint256 toDeploy = oldStrategyDebt > deployableIdle ? deployableIdle : oldStrategyDebt;

        if (toDeploy > 0) {
            vault.deployToStrategy(newStrategyAddr, toDeploy);
            console.log("  Deployed:", toDeploy);
        } else {
            console.log("  Nothing to deploy");
        }

        // ─── Step 6: Update Router Weights ─────────────────────────────

        console.log("Step 6: Updating strategy router weights...");

        // Remove old strategy from router
        router.removeStrategy(oldStrategyAddr);
        console.log("  Old strategy removed from router");

        // Add new strategy with the old one's weight (default 5000 = 50%)
        uint256 newWeight = vm.envOr("NEW_STRATEGY_WEIGHT", uint256(5000));
        router.addStrategy(newStrategyAddr, newWeight);
        console.log("  New strategy added to router with weight:", newWeight);

        // ─── Step 7: Remove Old Strategy from Vault ────────────────────

        console.log("Step 7: Removing old strategy from vault...");

        vault.removeStrategy(oldStrategyAddr);
        console.log("  Old strategy removed from vault");

        // ─── Step 8: Post-Migration Verification ───────────────────────

        console.log("Step 8: Post-migration verification...");

        uint256 postTotalAssets = vault.totalAssets();
        uint256 postTotalDebt = vault.totalDebt();
        uint256 postTotalIdle = vault.totalIdle();
        uint256 postTotalSupply = vault.totalSupply();

        console.log("  Total Assets:", postTotalAssets);
        console.log("  Total Debt:  ", postTotalDebt);
        console.log("  Total Idle:  ", postTotalIdle);
        console.log("  Total Supply:", postTotalSupply);

        // Verify total supply unchanged (no shares burned/minted during migration)
        require(postTotalSupply == preTotalSupply, "Total supply changed during migration!");

        // Verify totalAssets within acceptable loss range
        if (postTotalAssets < preTotalAssets) {
            uint256 totalLoss = preTotalAssets - postTotalAssets;
            uint256 lossBps = (totalLoss * 10_000) / preTotalAssets;
            require(lossBps <= maxMigrationLossBps, "Total asset loss exceeds tolerance");
            console.log("  Asset loss:", totalLoss, "(", lossBps, "bps)");
        } else {
            console.log("  No asset loss detected");
        }

        vm.stopBroadcast();

        // ─── Summary ───────────────────────────────────────────────────

        console.log("");
        console.log("========================================");
        console.log("  Strategy Migration COMPLETE");
        console.log("========================================");
        console.log("Old Strategy: ", oldStrategyAddr, "(REMOVED)");
        console.log("New Strategy: ", newStrategyAddr, "(ACTIVE)");
        console.log("Deployed:     ", toDeploy);
        console.log("Supply:       ", postTotalSupply, "(unchanged)");
        console.log("Assets Before:", preTotalAssets);
        console.log("Assets After: ", postTotalAssets);
        console.log("========================================");
    }
}
