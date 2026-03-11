// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "../../src/core/VaultCore.sol";
import "../mocks/MockERC20.sol";
import "../mocks/MockStrategy.sol";

contract VaultAccountingTest is Test {
    VaultCore public vault;
    MockERC20 public asset;
    MockStrategy public strategy;

    address public admin = address(1);
    address public alice = address(2);

    function setUp() public {
        asset = new MockERC20("USDC", "USDC", 18);
        vault = new VaultCore(IERC20(address(asset)), "yvUSDC", "yvUSDC", admin);
        strategy = new MockStrategy(address(vault), address(asset), "TestStrat");

        asset.mint(alice, 100_000e18);
        vm.prank(alice);
        asset.approve(address(vault), type(uint256).max);

        vm.startPrank(admin);
        vault.setHarvestCooldown(0);
        vault.addStrategy(address(strategy));
        vm.stopPrank();
    }

    function test_totalIdle_updatesOnDeposit() public {
        vm.prank(alice);
        vault.deposit(1000e18, alice);
        assertEq(vault.totalIdle(), 1000e18);
    }

    function test_totalDebt_startsAtZero() public view {
        assertEq(vault.totalDebt(), 0);
    }

    function test_totalAssets_sumOfIdleAndDebt() public {
        vm.prank(alice);
        vault.deposit(1000e18, alice);
        assertEq(vault.totalAssets(), vault.totalIdle() + vault.totalDebt());
    }

    function test_highWaterMark_initialized() public view {
        assertEq(vault.highWaterMark(), 1e18, "HWM should start at 1e18");
    }

    function test_lastHarvestTime_initialized() public view {
        assertGt(vault.lastHarvestTime(), 0, "Last harvest time should be set");
    }

    function test_strategyDebt_tracksDeployment() public {
        vm.prank(alice);
        vault.deposit(1000e18, alice);

        // Deploy to strategy
        asset.mint(address(strategy), 500e18);
        vm.prank(admin);
        vault.deployToStrategy(address(strategy), 500e18);

        VaultStorage.StrategyDebtInfo memory info = vault.getStrategyDebt(address(strategy));
        assertEq(info.totalDebt, 500e18, "Strategy debt should be 500");
    }

    function test_multipleDeposits_correctAccounting() public {
        vm.startPrank(alice);
        vault.deposit(100e18, alice);
        vault.deposit(200e18, alice);
        vault.deposit(300e18, alice);
        vm.stopPrank();

        assertEq(vault.totalAssets(), 600e18, "Total should be sum");
    }
}
