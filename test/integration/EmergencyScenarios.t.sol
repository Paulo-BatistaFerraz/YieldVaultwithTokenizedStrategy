// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "../../src/core/VaultCore.sol";
import "../../src/governance/EmergencyModule.sol";
import "../mocks/MockERC20.sol";
import "../mocks/MockStrategy.sol";

contract EmergencyScenariosTest is Test {
    VaultCore public vault;
    MockERC20 public asset;
    MockStrategy public strategy;
    EmergencyModule public emergency;

    address public admin = address(1);
    address public guardian = address(2);
    address public alice = address(3);
    address public bob = address(4);

    function setUp() public {
        asset = new MockERC20("USDC", "USDC", 18);
        vault = new VaultCore(IERC20(address(asset)), "yvUSDC", "yvUSDC", admin);
        strategy = new MockStrategy(address(vault), address(asset), "TestStrat");
        emergency = new EmergencyModule(address(vault), address(asset), admin, guardian);

        asset.mint(alice, 10_000e18);
        asset.mint(bob, 5_000e18);

        vm.prank(alice);
        asset.approve(address(vault), type(uint256).max);
        vm.prank(bob);
        asset.approve(address(vault), type(uint256).max);

        vm.startPrank(admin);
        vault.setHarvestCooldown(0);
        vault.addStrategy(address(strategy));
        vault.setEmergencyModule(address(emergency));
        vm.stopPrank();
    }

    function test_emergencyShutdown_blocksDeposits() public {
        vm.prank(alice);
        vault.deposit(5000e18, alice);

        vm.prank(admin);
        vault.shutdown();

        vm.expectRevert(VaultCore.VaultIsShutdown.selector);
        vm.prank(bob);
        vault.deposit(1000e18, bob);
    }

    function test_emergencyShutdown_allowsWithdrawals() public {
        vm.prank(alice);
        vault.deposit(5000e18, alice);

        vm.prank(admin);
        vault.shutdown();

        uint256 max = vault.maxWithdraw(alice);
        vm.prank(alice);
        vault.withdraw(max, alice, alice);

        assertApproxEqAbs(asset.balanceOf(alice), 10_000e18, 2, "Alice should recover funds");
    }

    function test_emergencyShutdown_allUsersRecover() public {
        vm.prank(alice);
        vault.deposit(5000e18, alice);
        vm.prank(bob);
        vault.deposit(3000e18, bob);

        vm.prank(admin);
        vault.shutdown();

        uint256 aliceMax = vault.maxWithdraw(alice);
        vm.prank(alice);
        vault.withdraw(aliceMax, alice, alice);

        uint256 bobMax = vault.maxWithdraw(bob);
        vm.prank(bob);
        vault.withdraw(bobMax, bob, bob);

        assertApproxEqAbs(asset.balanceOf(alice), 10_000e18, 2);
        assertApproxEqAbs(asset.balanceOf(bob), 5_000e18, 2);
    }
}
