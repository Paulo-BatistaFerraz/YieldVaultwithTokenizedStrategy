// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Script.sol";
import "../src/core/VaultCore.sol";
import "../src/strategies/StrategyRouter.sol";
import "../src/fees/FeeManager.sol";
import "../src/security/DepositGuard.sol";
import "../src/interfaces/IFeeManager.sol";
import "../src/interfaces/IStrategy.sol";

/// @title ConfigureVault
/// @notice Post-deployment configuration script for the vault
/// @dev Sets fee rates, deposit caps, whitelist, strategy weights, and activates strategies
///      Run: forge script script/ConfigureVault.s.sol --rpc-url <RPC_URL> --broadcast
contract ConfigureVaultScript is Script {
    function run() public {
        // ─── Load Addresses ─────────────────────────────────────────────

        address vaultAddr = vm.envAddress("VAULT_ADDRESS");
        address strategyRouterAddr = vm.envAddress("STRATEGY_ROUTER");
        address feeManagerAddr = vm.envAddress("FEE_MANAGER");
        address depositGuardAddr = vm.envAddress("DEPOSIT_GUARD");

        uint256 adminKey = vm.envUint("ADMIN_PRIVATE_KEY");
        address admin = vm.addr(adminKey);

        VaultCore vault = VaultCore(vaultAddr);
        StrategyRouter router = StrategyRouter(strategyRouterAddr);
        FeeManager feeManager = FeeManager(feeManagerAddr);
        DepositGuard guard = DepositGuard(depositGuardAddr);

        vm.startBroadcast(adminKey);

        // ─── Step 1: Configure Fee Rates ────────────────────────────────

        console.log("Step 1: Setting fee configuration...");

        IFeeManager.FeeConfig memory feeConfig = IFeeManager.FeeConfig({
            managementFeeBps: 200,     // 2% annualized management fee
            performanceFeeBps: 2000,   // 20% performance fee
            depositFeeBps: 0,          // No deposit fee
            withdrawFeeBps: 0          // No withdrawal fee
        });
        feeManager.setFeeConfig(feeConfig);

        console.log("  Management fee: 200 bps (2%)");
        console.log("  Performance fee: 2000 bps (20%)");
        console.log("  Deposit fee: 0 bps");
        console.log("  Withdraw fee: 0 bps");

        // ─── Step 2: Configure Deposit Caps ─────────────────────────────

        console.log("Step 2: Setting deposit caps...");

        // Set vault-wide cap
        uint256 vaultCap = vm.envOr("VAULT_CAP", uint256(100_000_000e18)); // 100M default
        guard.setMaxTotalAssets(vaultCap);
        console.log("  Vault cap:", vaultCap);

        // Set per-user cap
        uint256 userCap = vm.envOr("USER_CAP", uint256(1_000_000e18)); // 1M default
        guard.setMaxDepositPerUser(userCap);
        console.log("  Per-user cap:", userCap);

        // ─── Step 3: Whitelist Addresses (Optional) ─────────────────────

        // If WHITELIST_MODE is set, enable whitelist and add addresses
        bool whitelistMode = vm.envOr("WHITELIST_MODE", false);
        if (whitelistMode) {
            console.log("Step 3: Enabling whitelist mode...");
            guard.setWhitelistMode(true);

            // Add whitelisted addresses from env (comma-separated would need parsing)
            // For now, add admin as whitelisted
            address[] memory whitelisted = new address[](1);
            whitelisted[0] = admin;
            guard.batchWhitelist(whitelisted, true);
            console.log("  Whitelisted:", admin);
        } else {
            console.log("Step 3: Whitelist mode disabled (open deposits)");
        }

        // ─── Step 4: Configure Vault Parameters ────────────────────────

        console.log("Step 4: Setting vault parameters...");

        uint256 idleBufferBps = vm.envOr("IDLE_BUFFER_BPS", uint256(1000)); // 10%
        vault.setIdleBuffer(idleBufferBps);
        console.log("  Idle buffer:", idleBufferBps, "bps");

        uint256 harvestCooldown = vm.envOr("HARVEST_COOLDOWN", uint256(3600)); // 1 hour
        vault.setHarvestCooldown(harvestCooldown);
        console.log("  Harvest cooldown:", harvestCooldown, "seconds");

        uint256 maxTotalAssets = vm.envOr("MAX_TOTAL_ASSETS", uint256(100_000_000e18));
        vault.setMaxTotalAssets(maxTotalAssets);
        console.log("  Max total assets:", maxTotalAssets);

        // ─── Step 5: Add Strategies (If Provided) ──────────────────────

        console.log("Step 5: Checking for strategy addresses...");

        address strategy1 = vm.envOr("STRATEGY_1", address(0));
        address strategy2 = vm.envOr("STRATEGY_2", address(0));
        address strategy3 = vm.envOr("STRATEGY_3", address(0));

        uint256 stratCount = 0;

        if (strategy1 != address(0)) {
            vault.addStrategy(strategy1);
            router.addStrategy(strategy1, 5000); // 50% weight
            console.log("  Strategy 1 added:", strategy1, "weight: 5000");
            stratCount++;
        }

        if (strategy2 != address(0)) {
            vault.addStrategy(strategy2);
            router.addStrategy(strategy2, 3000); // 30% weight
            console.log("  Strategy 2 added:", strategy2, "weight: 3000");
            stratCount++;
        }

        if (strategy3 != address(0)) {
            vault.addStrategy(strategy3);
            router.addStrategy(strategy3, 2000); // 20% weight
            console.log("  Strategy 3 added:", strategy3, "weight: 2000");
            stratCount++;
        }

        console.log("  Total strategies added:", stratCount);

        vm.stopBroadcast();

        // ─── Summary ───────────────────────────────────────────────────

        console.log("");
        console.log("========================================");
        console.log("  Vault Configuration Complete");
        console.log("========================================");
        console.log("Vault:          ", vaultAddr);
        console.log("Fee Config:      2%/20%/0%/0%");
        console.log("Vault Cap:      ", vaultCap);
        console.log("User Cap:       ", userCap);
        console.log("Idle Buffer:    ", idleBufferBps, "bps");
        console.log("Strategies:     ", stratCount);
        console.log("Whitelist:      ", whitelistMode ? "ENABLED" : "DISABLED");
        console.log("========================================");
    }
}
