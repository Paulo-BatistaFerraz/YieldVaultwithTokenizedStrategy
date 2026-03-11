// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Script.sol";
import "../src/core/VaultCore.sol";
import "../src/strategies/CompoundingStrategy.sol";
import "../src/strategies/LendingStrategy.sol";
import "../src/strategies/StakingStrategy.sol";
import "../src/strategies/StrategyRouter.sol";
import "../src/fees/FeeManager.sol";
import "../src/fees/FeeDistributor.sol";
import "../src/fees/FeeRegistry.sol";
import "../src/security/DepositGuard.sol";
import "../src/security/WithdrawQueue.sol";
import "../src/governance/EmergencyModule.sol";
import "../src/governance/Timelock.sol";
import "../src/governance/VaultGovernor.sol";
import "../src/governance/GuardianMultisig.sol";
import "../src/periphery/OracleAdapter.sol";
import "../src/periphery/VaultRegistry.sol";

/// @title Deploy
/// @notice Full deployment script for the ERC-4626 Yield Vault system
/// @dev Deploys all core contracts, wires them together, and transfers ownership
///      Run: forge script script/Deploy.s.sol --rpc-url <RPC_URL> --broadcast
contract DeployScript is Script {
    // ─── Deployment Addresses ───────────────────────────────────────────

    // These are loaded from environment variables
    address public deployer;
    address public admin;
    address public guardian;
    address public treasury;
    address public keeper;
    address public strategist;
    address public underlying; // The ERC-20 asset (e.g., USDC)

    // ─── Deployed Contracts ─────────────────────────────────────────────

    VaultCore public vault;
    StrategyRouter public strategyRouter;
    FeeManager public feeManager;
    FeeDistributor public feeDistributor;
    FeeRegistry public feeRegistry;
    DepositGuard public depositGuard;
    WithdrawQueue public withdrawQueue;
    EmergencyModule public emergencyModule;
    Timelock public timelock;
    VaultGovernor public governor;
    GuardianMultisig public guardianMultisig;
    OracleAdapter public oracleAdapter;
    VaultRegistry public vaultRegistry;

    function setUp() public {
        // Load addresses from environment — fallback to defaults for local testing
        deployer = vm.envOr("DEPLOYER", address(this));
        admin = vm.envOr("ADMIN", address(0xAD01));
        guardian = vm.envOr("GUARDIAN", address(0x9A2D));
        treasury = vm.envOr("TREASURY", address(0x72EA));
        keeper = vm.envOr("KEEPER", address(0x4EEF));
        strategist = vm.envOr("STRATEGIST", address(0x572A));
        underlying = vm.envOr("UNDERLYING_ASSET", address(0));
    }

    function run() public {
        uint256 deployerKey = vm.envOr("PRIVATE_KEY", uint256(0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80));

        vm.startBroadcast(deployerKey);

        _deployCore();
        _deployStrategies();
        _deployFees();
        _deploySecurity();
        _deployGovernance();
        _deployPeriphery();
        _wireContracts();
        _grantRoles();
        _logDeployment();

        vm.stopBroadcast();
    }

    // ─── Deployment Steps ───────────────────────────────────────────────

    function _deployCore() internal {
        require(underlying != address(0), "UNDERLYING_ASSET not set");

        vault = new VaultCore(
            IERC20(underlying),
            "Galaxy Yield Vault",
            "gvUSDC",
            admin
        );

        console.log("VaultCore deployed at:", address(vault));
    }

    function _deployStrategies() internal {
        strategyRouter = new StrategyRouter(address(vault), admin);
        console.log("StrategyRouter deployed at:", address(strategyRouter));
    }

    function _deployFees() internal {
        feeManager = new FeeManager(admin, address(vault));
        feeDistributor = new FeeDistributor(address(vault), treasury, admin);
        feeRegistry = new FeeRegistry(admin);

        console.log("FeeManager deployed at:", address(feeManager));
        console.log("FeeDistributor deployed at:", address(feeDistributor));
        console.log("FeeRegistry deployed at:", address(feeRegistry));
    }

    function _deploySecurity() internal {
        depositGuard = new DepositGuard(address(vault), admin);
        withdrawQueue = new WithdrawQueue(address(vault), underlying, admin);

        console.log("DepositGuard deployed at:", address(depositGuard));
        console.log("WithdrawQueue deployed at:", address(withdrawQueue));
    }

    function _deployGovernance() internal {
        timelock = new Timelock(admin, 48 hours);

        address[] memory guardians = new address[](2);
        guardians[0] = guardian;
        guardians[1] = admin;
        guardianMultisig = new GuardianMultisig(guardians, 2);

        emergencyModule = new EmergencyModule(
            address(vault),
            underlying,
            admin,
            address(guardianMultisig)
        );

        governor = new VaultGovernor(
            address(vault),
            address(timelock),
            admin
        );

        console.log("Timelock deployed at:", address(timelock));
        console.log("GuardianMultisig deployed at:", address(guardianMultisig));
        console.log("EmergencyModule deployed at:", address(emergencyModule));
        console.log("VaultGovernor deployed at:", address(governor));
    }

    function _deployPeriphery() internal {
        oracleAdapter = new OracleAdapter(admin);
        vaultRegistry = new VaultRegistry(admin);

        console.log("OracleAdapter deployed at:", address(oracleAdapter));
        console.log("VaultRegistry deployed at:", address(vaultRegistry));
    }

    function _wireContracts() internal {
        // Wire vault to its dependencies
        vm.startPrank(admin);

        vault.setStrategyRouter(address(strategyRouter));
        vault.setFeeManager(address(feeManager));
        vault.setDepositGuard(address(depositGuard));
        vault.setEmergencyModule(address(emergencyModule));

        // Configure defaults
        vault.setIdleBuffer(1000);        // 10% idle buffer
        vault.setHarvestCooldown(3600);   // 1 hour harvest cooldown

        // Set deposit caps
        depositGuard.setMaxTotalAssets(type(uint128).max);
        depositGuard.setMaxDepositPerUser(1_000_000e18);

        // Register vault in registry
        vm.stopPrank();

        vm.prank(admin);
        vaultRegistry.register(address(vault));

        console.log("--- Contracts wired successfully ---");
    }

    function _grantRoles() internal {
        vm.startPrank(admin);

        // Grant roles on the vault
        vault.grantRole(vault.STRATEGIST_ROLE(), strategist);
        vault.grantRole(vault.GUARDIAN_ROLE(), guardian);
        vault.grantRole(vault.KEEPER_ROLE(), keeper);

        // Grant strategist role to the strategy router
        vault.grantRole(vault.STRATEGIST_ROLE(), address(strategyRouter));

        vm.stopPrank();

        console.log("--- Roles granted ---");
        console.log("Strategist:", strategist);
        console.log("Guardian:", guardian);
        console.log("Keeper:", keeper);
    }

    function _logDeployment() internal view {
        console.log("");
        console.log("========================================");
        console.log("  Galaxy Yield Vault - Deployment Complete");
        console.log("========================================");
        console.log("Vault:           ", address(vault));
        console.log("Asset:           ", underlying);
        console.log("Admin:           ", admin);
        console.log("StrategyRouter:  ", address(strategyRouter));
        console.log("FeeManager:      ", address(feeManager));
        console.log("FeeDistributor:  ", address(feeDistributor));
        console.log("DepositGuard:    ", address(depositGuard));
        console.log("EmergencyModule: ", address(emergencyModule));
        console.log("Timelock:        ", address(timelock));
        console.log("Governor:        ", address(governor));
        console.log("GuardianMultisig:", address(guardianMultisig));
        console.log("OracleAdapter:   ", address(oracleAdapter));
        console.log("VaultRegistry:   ", address(vaultRegistry));
        console.log("========================================");
    }
}
