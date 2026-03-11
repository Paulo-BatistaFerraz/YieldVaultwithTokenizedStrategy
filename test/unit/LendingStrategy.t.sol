// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "../mocks/MockERC20.sol";
import "../mocks/MockStrategy.sol";

contract LendingStrategyTest is Test {
    MockStrategy public strategy;
    MockERC20 public asset;
    address public vault = address(1);

    function setUp() public {
        asset = new MockERC20("USDC", "USDC", 18);
        strategy = new MockStrategy(vault, address(asset), "LendingStrat");
    }

    function test_deposit_suppliesAssets() public {
        asset.mint(vault, 5000e18);
        vm.startPrank(vault);
        asset.approve(address(strategy), 5000e18);
        strategy.deposit(5000e18);
        vm.stopPrank();

        assertEq(strategy.totalDeposited(), 5000e18);
    }

    function test_withdraw_redeems() public {
        asset.mint(vault, 5000e18);
        vm.startPrank(vault);
        asset.approve(address(strategy), 5000e18);
        strategy.deposit(5000e18);
        uint256 returned = strategy.withdraw(2000e18);
        vm.stopPrank();

        assertEq(returned, 2000e18);
    }

    function test_harvest_withInterest() public {
        asset.mint(vault, 1000e18);
        vm.startPrank(vault);
        asset.approve(address(strategy), 1000e18);
        strategy.deposit(1000e18);
        vm.stopPrank();

        // Simulate interest accrual
        asset.mint(address(strategy), 50e18); // 5% interest
        strategy.setGain(50e18);

        vm.prank(vault);
        IStrategy.HarvestReport memory report = strategy.harvest();
        assertEq(report.gain, 50e18);
    }

    function test_withdraw_partialAvailability() public {
        asset.mint(vault, 1000e18);
        vm.startPrank(vault);
        asset.approve(address(strategy), 1000e18);
        strategy.deposit(1000e18);
        // Try to withdraw more than available
        uint256 returned = strategy.withdraw(2000e18);
        vm.stopPrank();

        assertEq(returned, 1000e18, "Should return available amount");
    }

    function test_strategyName() public view {
        assertEq(strategy.strategyName(), "LendingStrat");
    }

    function test_healthCheck() public view {
        (bool enabled, uint256 maxLoss) = strategy.healthCheck();
        assertTrue(enabled);
        assertEq(maxLoss, 1000);
    }

    function test_setHealthCheck() public {
        vm.prank(vault);
        strategy.setHealthCheck(false, 500);
        (bool enabled, uint256 maxLoss) = strategy.healthCheck();
        assertFalse(enabled);
        assertEq(maxLoss, 500);
    }

    function test_migrate() public {
        MockStrategy newStrategy = new MockStrategy(vault, address(asset), "NewStrat");

        asset.mint(vault, 1000e18);
        vm.startPrank(vault);
        asset.approve(address(strategy), 1000e18);
        strategy.deposit(1000e18);
        strategy.migrate(address(newStrategy));
        vm.stopPrank();

        assertEq(asset.balanceOf(address(newStrategy)), 1000e18);
        assertFalse(strategy.isActive());
    }
}
