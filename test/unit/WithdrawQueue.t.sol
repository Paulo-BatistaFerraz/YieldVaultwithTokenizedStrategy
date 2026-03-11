// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "../../src/security/WithdrawQueue.sol";
import "../mocks/MockERC20.sol";

contract WithdrawQueueTest is Test {
    WithdrawQueue public queue;
    MockERC20 public shareToken;
    address public vault = address(1);
    address public alice = address(2);
    address public bob = address(3);

    function setUp() public {
        shareToken = new MockERC20("vShares", "vShares", 18);
        queue = new WithdrawQueue(vault, address(shareToken), 100);
    }

    function test_requestWithdraw() public {
        vm.prank(vault);
        uint256 id = queue.requestWithdraw(alice, alice, 100e18, 100e18);

        assertEq(id, 0);
        assertEq(queue.pendingCount(), 1);
        assertEq(queue.totalQueuedShares(), 100e18);
    }

    function test_requestWithdraw_multipleRequests() public {
        vm.startPrank(vault);
        queue.requestWithdraw(alice, alice, 100e18, 100e18);
        queue.requestWithdraw(bob, bob, 200e18, 200e18);
        vm.stopPrank();

        assertEq(queue.pendingCount(), 2);
        assertEq(queue.totalQueuedShares(), 300e18);
    }

    function test_requestWithdraw_revertsZeroShares() public {
        vm.expectRevert(WithdrawQueue.ZeroShares.selector);
        vm.prank(vault);
        queue.requestWithdraw(alice, alice, 0, 0);
    }

    function test_cancelRequest() public {
        vm.prank(vault);
        uint256 id = queue.requestWithdraw(alice, alice, 100e18, 100e18);

        vm.prank(alice);
        queue.cancelRequest(id);

        assertEq(queue.pendingCount(), 0);
        assertEq(queue.totalQueuedShares(), 0);
    }

    function test_cancelRequest_notOwner_reverts() public {
        vm.prank(vault);
        uint256 id = queue.requestWithdraw(alice, alice, 100e18, 100e18);

        vm.expectRevert(abi.encodeWithSelector(
            WithdrawQueue.NotRequestOwner.selector, id, bob
        ));
        vm.prank(bob);
        queue.cancelRequest(id);
    }

    function test_processWithdrawalsSimple() public {
        vm.startPrank(vault);
        queue.requestWithdraw(alice, alice, 100e18, 100e18);
        queue.requestWithdraw(bob, bob, 200e18, 200e18);

        (uint256 count, uint256 used) = queue.processWithdrawalsSimple(10, 300e18);
        vm.stopPrank();

        assertEq(count, 2);
        assertEq(used, 300e18);
        assertEq(queue.pendingCount(), 0);
    }

    function test_processWithdrawals_insufficientFunds() public {
        vm.startPrank(vault);
        queue.requestWithdraw(alice, alice, 100e18, 100e18);
        queue.requestWithdraw(bob, bob, 200e18, 200e18);

        // Only 100 available — only first request processed
        (uint256 count, uint256 used) = queue.processWithdrawalsSimple(10, 100e18);
        vm.stopPrank();

        assertEq(count, 1);
        assertEq(used, 100e18);
        assertEq(queue.pendingCount(), 1);
    }

    function test_hasPendingRequests() public {
        assertFalse(queue.hasPendingRequests());

        vm.prank(vault);
        queue.requestWithdraw(alice, alice, 100e18, 100e18);

        assertTrue(queue.hasPendingRequests());
    }

    function test_getUserRequests() public {
        vm.startPrank(vault);
        queue.requestWithdraw(alice, alice, 100e18, 100e18);
        queue.requestWithdraw(alice, alice, 200e18, 200e18);
        vm.stopPrank();

        uint256[] memory ids = queue.getUserRequests(alice);
        assertEq(ids.length, 2);
    }

    function test_queueFull_reverts() public {
        queue = new WithdrawQueue(vault, address(shareToken), 2);

        vm.startPrank(vault);
        queue.requestWithdraw(alice, alice, 1e18, 1e18);
        queue.requestWithdraw(alice, alice, 1e18, 1e18);

        vm.expectRevert(WithdrawQueue.QueueFull.selector);
        queue.requestWithdraw(alice, alice, 1e18, 1e18);
        vm.stopPrank();
    }
}
