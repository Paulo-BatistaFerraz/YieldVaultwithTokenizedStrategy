// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "../mocks/MockERC20.sol";
import "../mocks/MockStrategy.sol";

contract StakingStrategyTest is Test {
    MockStrategy public strategy;
    MockERC20 public asset;
    address public vault = address(1);

    function setUp() public {
        asset = new MockERC20("WETH", "WETH", 18);
        strategy = new MockStrategy(vault, address(asset), "StakingStrat");
    }

    function test_deposit_stakes() public {
        asset.mint(vault, 100e18);
        vm.startPrank(vault);
        asset.approve(address(strategy), 100e18);
        strategy.deposit(100e18);
        vm.stopPrank();

        assertEq(strategy.totalDeposited(), 100e18);
    }

    function test_withdraw_unstakes() public {
        asset.mint(vault, 100e18);
        vm.startPrank(vault);
        asset.approve(address(strategy), 100e18);
        strategy.deposit(100e18);
        uint256 returned = strategy.withdraw(50e18);
        vm.stopPrank();

        assertEq(returned, 50e18);
    }

    function test_harvest_stakingRewards() public {
        asset.mint(vault, 100e18);
        vm.startPrank(vault);
        asset.approve(address(strategy), 100e18);
        strategy.deposit(100e18);
        vm.stopPrank();

        // Simulate staking rewards
        asset.mint(address(strategy), 5e18);
        strategy.setGain(5e18);

        vm.prank(vault);
        IStrategy.HarvestReport memory report = strategy.harvest();
        assertEq(report.gain, 5e18);
    }

    function test_emergencyWithdraw_recoversAll() public {
        asset.mint(vault, 100e18);
        vm.startPrank(vault);
        asset.approve(address(strategy), 100e18);
        strategy.deposit(100e18);
        uint256 recovered = strategy.emergencyWithdraw();
        vm.stopPrank();

        assertEq(recovered, 100e18);
    }
}
