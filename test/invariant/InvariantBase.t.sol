// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "../../src/core/VaultCore.sol";
import "../../src/fees/FeeManager.sol";
import "../mocks/MockERC20.sol";
import "../mocks/MockStrategy.sol";
import "./handlers/VaultHandler.sol";
import "./handlers/StrategyHandler.sol";

/// @title InvariantBase
/// @notice Base setup contract for invariant test campaigns
/// @dev Deploys the vault, strategy, fee manager, handlers, and configures targetContract/targetSelector
abstract contract InvariantBase is Test {
    // ─── Core Contracts ─────────────────────────────────────────────────

    VaultCore public vault;
    MockERC20 public asset;
    FeeManager public feeManager;
    MockStrategy public strategy;

    // ─── Handlers ───────────────────────────────────────────────────────

    VaultHandler public vaultHandler;
    StrategyHandler public strategyHandler;

    // ─── Addresses ──────────────────────────────────────────────────────

    address public admin = address(0xAD01);
    address public alice = address(0xA11CE);
    address public bob = address(0xB0B);
    address public charlie = address(0xC4A2);
    address public dave = address(0xDA7E);

    // ─── Setup ──────────────────────────────────────────────────────────

    function setUp() public virtual {
        // Deploy core contracts
        asset = new MockERC20("USDC", "USDC", 18);
        vault = new VaultCore(IERC20(address(asset)), "yvUSDC", "yvUSDC", admin);
        feeManager = new FeeManager(admin, address(vault));
        strategy = new MockStrategy(address(vault), address(asset), "InvariantStrat");

        // Configure vault
        vm.startPrank(admin);
        vault.setHarvestCooldown(0);
        vault.setFeeManager(address(feeManager));
        vault.addStrategy(address(strategy));
        vault.setMaxTotalAssets(type(uint128).max);
        vm.stopPrank();

        // Create actor list
        address[] memory actors = new address[](4);
        actors[0] = alice;
        actors[1] = bob;
        actors[2] = charlie;
        actors[3] = dave;

        // Deploy handlers
        vaultHandler = new VaultHandler(vault, asset, actors);
        strategyHandler = new StrategyHandler(vault, asset, strategy, admin);

        // Give admin the STRATEGIST_ROLE so it can deploy/withdraw/harvest
        // VaultAccessControl uses onlyStrategist and onlyStrategistOrKeeper
        // Admin already has all privileges via role hierarchy

        // ─── Target Configuration ───────────────────────────────────────

        // Register vault handler targets
        bytes4[] memory vaultSelectors = new bytes4[](5);
        vaultSelectors[0] = VaultHandler.deposit.selector;
        vaultSelectors[1] = VaultHandler.withdraw.selector;
        vaultSelectors[2] = VaultHandler.mint.selector;
        vaultSelectors[3] = VaultHandler.redeem.selector;
        vaultSelectors[4] = VaultHandler.transfer.selector;

        targetSelector(
            FuzzSelector({
                addr: address(vaultHandler),
                selectors: vaultSelectors
            })
        );

        // Register strategy handler targets
        bytes4[] memory strategySelectors = new bytes4[](6);
        strategySelectors[0] = StrategyHandler.simulateYieldAndHarvest.selector;
        strategySelectors[1] = StrategyHandler.simulateLossAndHarvest.selector;
        strategySelectors[2] = StrategyHandler.deployToStrategy.selector;
        strategySelectors[3] = StrategyHandler.withdrawFromStrategy.selector;
        strategySelectors[4] = StrategyHandler.harvestOnly.selector;
        strategySelectors[5] = StrategyHandler.warpTime.selector;

        targetSelector(
            FuzzSelector({
                addr: address(strategyHandler),
                selectors: strategySelectors
            })
        );

        // Set target contracts (only handlers)
        targetContract(address(vaultHandler));
        targetContract(address(strategyHandler));
    }

    // ─── Helper Functions ───────────────────────────────────────────────

    /// @notice Returns the sum of all actor balances (shares)
    function _sumOfActorShareBalances() internal view returns (uint256 total) {
        total += vault.balanceOf(alice);
        total += vault.balanceOf(bob);
        total += vault.balanceOf(charlie);
        total += vault.balanceOf(dave);
    }

    /// @notice Returns the sum of all actor asset balances
    function _sumOfActorAssetBalances() internal view returns (uint256 total) {
        total += asset.balanceOf(alice);
        total += asset.balanceOf(bob);
        total += asset.balanceOf(charlie);
        total += asset.balanceOf(dave);
    }

    /// @notice Checks if any meaningful operations have occurred
    function _anyOperationsExecuted() internal view returns (bool) {
        return vaultHandler.ghost_depositCount() > 0 ||
               vaultHandler.ghost_withdrawCount() > 0 ||
               vaultHandler.ghost_mintCount() > 0 ||
               vaultHandler.ghost_redeemCount() > 0;
    }

    /// @notice Returns the total number of vault operations
    function _totalVaultOps() internal view returns (uint256) {
        return vaultHandler.ghost_depositCount() +
               vaultHandler.ghost_withdrawCount() +
               vaultHandler.ghost_mintCount() +
               vaultHandler.ghost_redeemCount();
    }
}
