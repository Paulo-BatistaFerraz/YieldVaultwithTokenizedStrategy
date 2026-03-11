// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "../../src/security/DepositGuard.sol";

contract DepositGuardTest is Test {
    DepositGuard public guard;
    address public admin = address(1);
    address public vault = address(2);
    address public alice = address(3);
    address public bob = address(4);
    address public banned = address(5);

    function setUp() public {
        guard = new DepositGuard(admin, vault);
    }

    function test_checkDeposit_passesDefault() public view {
        bool allowed = guard.checkDeposit(alice, alice, 1000e18, 0);
        assertTrue(allowed);
    }

    function test_checkDeposit_respectsVaultCap() public {
        vm.prank(admin);
        guard.setMaxTotalAssets(5000e18);

        vm.expectRevert(abi.encodeWithSelector(
            DepositGuard.ExceedsVaultCap.selector, 6000e18, 5000e18
        ));
        guard.checkDeposit(alice, alice, 6000e18, 0);
    }

    function test_checkDeposit_respectsPerUserCap() public {
        vm.prank(admin);
        guard.setMaxDepositPerUser(1000e18);

        bool allowed = guard.checkDeposit(alice, alice, 500e18, 0);
        assertTrue(allowed);

        vm.expectRevert(abi.encodeWithSelector(
            DepositGuard.ExceedsUserCap.selector, 1500e18, 1000e18
        ));
        // Simulate that alice already deposited 1000
        vm.prank(vault);
        guard.recordDeposit(alice, 1000e18);
        guard.checkDeposit(alice, alice, 500e18, 0);
    }

    function test_blacklist_blocks() public {
        vm.prank(admin);
        guard.setBlacklist(banned, true);

        vm.expectRevert(abi.encodeWithSelector(
            DepositGuard.AddressBlacklisted.selector, banned
        ));
        guard.checkDeposit(banned, banned, 100e18, 0);
    }

    function test_whitelist_blocksNonWhitelisted() public {
        vm.startPrank(admin);
        guard.setWhitelistMode(true);
        guard.setWhitelist(alice, true);
        vm.stopPrank();

        bool allowed = guard.checkDeposit(alice, alice, 100e18, 0);
        assertTrue(allowed);

        vm.expectRevert(abi.encodeWithSelector(
            DepositGuard.AddressNotWhitelisted.selector, bob
        ));
        guard.checkDeposit(bob, bob, 100e18, 0);
    }

    function test_getMaxDeposit_returnsRemaining() public {
        vm.prank(admin);
        guard.setMaxTotalAssets(10000e18);

        uint256 max = guard.getMaxDeposit(alice, 3000e18);
        assertEq(max, 7000e18);
    }

    function test_getMaxDeposit_blacklisted() public {
        vm.prank(admin);
        guard.setBlacklist(banned, true);

        uint256 max = guard.getMaxDeposit(banned, 0);
        assertEq(max, 0);
    }

    function test_guardDeactivated_allowsAll() public {
        vm.prank(admin);
        guard.setActive(false);

        bool allowed = guard.checkDeposit(banned, banned, type(uint256).max, 0);
        assertTrue(allowed);
    }

    function test_batchWhitelist() public {
        address[] memory accounts = new address[](3);
        accounts[0] = alice;
        accounts[1] = bob;
        accounts[2] = address(6);

        vm.prank(admin);
        guard.setWhitelistBatch(accounts, true);

        assertTrue(guard.whitelisted(alice));
        assertTrue(guard.whitelisted(bob));
        assertTrue(guard.whitelisted(address(6)));
    }

    function test_recordDeposit_onlyVault() public {
        vm.expectRevert(DepositGuard.OnlyVault.selector);
        vm.prank(alice);
        guard.recordDeposit(alice, 1000e18);
    }

    function test_recordWithdrawal() public {
        vm.prank(vault);
        guard.recordDeposit(alice, 1000e18);

        vm.prank(vault);
        guard.recordWithdrawal(alice, 500e18);

        assertEq(guard.userDeposits(alice), 500e18);
    }
}
