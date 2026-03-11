// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Script.sol";
import "../src/periphery/VaultFactory.sol";
import "../src/periphery/VaultRegistry.sol";

/// @title DeployFactory
/// @notice Deploys the VaultFactory and VaultRegistry for permissionless vault creation
/// @dev Run: forge script script/DeployFactory.s.sol --rpc-url <RPC_URL> --broadcast
contract DeployFactoryScript is Script {
    // ─── Deployed Contracts ─────────────────────────────────────────────

    VaultFactory public factory;
    VaultRegistry public registry;

    function run() public {
        address admin = vm.envOr("ADMIN", address(0xAD01));
        uint256 deployerKey = vm.envOr("PRIVATE_KEY", uint256(0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80));

        vm.startBroadcast(deployerKey);

        // Deploy registry
        registry = new VaultRegistry(admin);
        console.log("VaultRegistry deployed at:", address(registry));

        // Deploy factory with registry
        factory = new VaultFactory(address(registry), admin);
        console.log("VaultFactory deployed at:", address(factory));

        // Grant factory the ability to register vaults
        vm.stopBroadcast();

        // Factory needs to be authorized on the registry
        // This is done by admin after deployment
        console.log("");
        console.log("========================================");
        console.log("  Factory Deployment Complete");
        console.log("========================================");
        console.log("Registry:", address(registry));
        console.log("Factory: ", address(factory));
        console.log("");
        console.log("POST-DEPLOY ACTION REQUIRED:");
        console.log("  Grant factory registration rights on registry");
        console.log("  registry.grantRole(REGISTRAR_ROLE, factory)");
        console.log("========================================");
    }
}
