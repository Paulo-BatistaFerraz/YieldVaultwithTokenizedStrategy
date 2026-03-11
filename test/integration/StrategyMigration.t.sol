// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "../../src/core/VaultCore.sol";
import "../../src/strategies/StrategyMigrator.sol";
import "../mocks/MockERC20.sol";
import "../mocks/MockStrategy.sol";

contract StrategyMigrationTest is Test {
    VaultCore public vault;
    MockERC20 public asset;
    MockStrategy public oldStrategy;
    MockStrategy public newStrategy;
    StrategyMigrator public migrator;

    address public admin = address(1);
    address public alice = address(2);

    function setUp() public {
        asset = new MockERC20("USDC", "USDC", 18);
        vault = new VaultCore(IERC20(address(asset)), "yvUSDC", "yvUSDC", admin);
        oldStrategy = new MockStrategy(address(vault), address(asset), "OldStrat");
        newStrategy = new MockStrategy(address(vault), address(asset), "NewStrat");
        migrator = new StrategyMigrator(address(vault), admin);

        asset.mint(alice, 10_000e18);
        vm.prank(alice);
        asset.approve(address(vault), type(uint256).max);

        vm.startPrank(admin);
        vault.setHarvestCooldown(0);
        vault.addStrategy(address(oldStrategy));
        vm.stopPrank();
    }

    function test_prepareMigration() public {
        // Deploy some assets to old strategy
        asset.mint(address(oldStrategy), 5000e18);

        vm.prank(admin);
        uint256 migrationId = migrator.prepareMigration(
            address(oldStrategy), address(newStrategy), 100 // 1% max loss
        );

        StrategyMigrator.MigrationPlan memory plan = migrator.getMigration(migrationId);
        assertEq(plan.oldStrategy, address(oldStrategy));
        assertEq(plan.newStrategy, address(newStrategy));
        assertFalse(plan.executed);
    }

    function test_migrationDelay() public {
        asset.mint(address(oldStrategy), 5000e18);

        vm.prank(admin);
        uint256 migrationId = migrator.prepareMigration(
            address(oldStrategy), address(newStrategy), 100
        );

        // Should not be ready immediately
        assertFalse(migrator.isMigrationReady(migrationId));

        // Advance past delay
        vm.warp(block.timestamp + 3601);

        assertTrue(migrator.isMigrationReady(migrationId));
    }

    function test_cancelMigration() public {
        vm.prank(admin);
        uint256 migrationId = migrator.prepareMigration(
            address(oldStrategy), address(newStrategy), 100
        );

        vm.prank(admin);
        migrator.cancelMigration(migrationId);

        StrategyMigrator.MigrationPlan memory plan = migrator.getMigration(migrationId);
        assertTrue(plan.cancelled);
    }
}
