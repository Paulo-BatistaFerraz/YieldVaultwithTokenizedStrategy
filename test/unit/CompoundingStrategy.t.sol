// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "../mocks/MockERC20.sol";
import "../mocks/MockStrategy.sol";

contract CompoundingStrategyTest is Test {
    MockStrategy public strategy;
    MockERC20 public asset;
    address public vault = address(1);

    function setUp() public {
        asset = new MockERC20("USDC", "USDC", 18);
        strategy = new MockStrategy(vault, address(asset), "CompoundStrat");
    }

    function test_deposit_receivesAssets() public {
        asset.mint(vault, 1000e18);
        vm.startPrank(vault);
        asset.approve(address(strategy), 1000e18);
        strategy.deposit(1000e18);
        vm.stopPrank();

        assertEq(strategy.totalDeposited(), 1000e18);
        assertEq(asset.balanceOf(address(strategy)), 1000e18);
    }

    function test_withdraw_returnsAssets() public {
        asset.mint(vault, 1000e18);
        vm.startPrank(vault);
        asset.approve(address(strategy), 1000e18);
        strategy.deposit(1000e18);
        uint256 returned = strategy.withdraw(500e18);
        vm.stopPrank();

        assertEq(returned, 500e18);
        assertEq(asset.balanceOf(vault), 500e18);
    }

    function test_harvest_reportsGain() public {
        strategy.setGain(100e18);

        vm.prank(vault);
        IStrategy.HarvestReport memory report = strategy.harvest();

        assertEq(report.gain, 100e18);
        assertEq(report.loss, 0);
        assertEq(strategy.harvestCount(), 1);
    }

    function test_harvest_reportsLoss() public {
        strategy.setLoss(50e18);

        vm.prank(vault);
        IStrategy.HarvestReport memory report = strategy.harvest();

        assertEq(report.gain, 0);
        assertEq(report.loss, 50e18);
    }

    function test_emergencyWithdraw() public {
        asset.mint(vault, 1000e18);
        vm.startPrank(vault);
        asset.approve(address(strategy), 1000e18);
        strategy.deposit(1000e18);
        uint256 recovered = strategy.emergencyWithdraw();
        vm.stopPrank();

        assertEq(recovered, 1000e18);
        assertEq(asset.balanceOf(vault), 1000e18);
    }

    function test_totalAssets() public {
        asset.mint(vault, 1000e18);
        vm.startPrank(vault);
        asset.approve(address(strategy), 1000e18);
        strategy.deposit(1000e18);
        vm.stopPrank();

        assertEq(strategy.totalAssets(), 1000e18);
    }

    function test_isActive() public view {
        assertTrue(strategy.isActive());
    }

    function test_setActive() public {
        strategy.setActive(false);
        assertFalse(strategy.isActive());
    }
}
