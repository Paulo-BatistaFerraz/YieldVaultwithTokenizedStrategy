// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "../../src/governance/Timelock.sol";

contract TimelockTest is Test {
    Timelock public timelock;
    address public admin = address(1);
    address public guardian = address(2);
    uint256 public constant DELAY = 2 days;

    // Target contract for testing execution
    Counter public counter;

    function setUp() public {
        timelock = new Timelock(admin, guardian, DELAY);
        counter = new Counter();
    }

    function test_constructor_setsParams() public view {
        assertEq(timelock.admin(), admin);
        assertEq(timelock.guardian(), guardian);
        assertEq(timelock.delay(), DELAY);
    }

    function test_schedule_createsAction() public {
        bytes memory data = abi.encodeWithSignature("increment()");
        bytes32 salt = keccak256("test1");

        vm.prank(admin);
        bytes32 actionId = timelock.schedule(address(counter), 0, data, salt);

        assertTrue(timelock.isQueued(actionId));
        assertEq(timelock.getTimestamp(actionId), block.timestamp + DELAY);
    }

    function test_execute_afterDelay() public {
        bytes memory data = abi.encodeWithSignature("increment()");
        bytes32 salt = keccak256("test2");

        vm.prank(admin);
        bytes32 actionId = timelock.schedule(address(counter), 0, data, salt);

        // Fast forward past delay
        vm.warp(block.timestamp + DELAY + 1);

        vm.prank(admin);
        timelock.execute(address(counter), 0, data, salt);

        assertEq(counter.count(), 1, "Counter should be incremented");
        assertFalse(timelock.isQueued(actionId));
    }

    function test_execute_revertsBeforeDelay() public {
        bytes memory data = abi.encodeWithSignature("increment()");
        bytes32 salt = keccak256("test3");

        vm.prank(admin);
        bytes32 actionId = timelock.schedule(address(counter), 0, data, salt);

        vm.expectRevert(abi.encodeWithSelector(
            Timelock.TimelockNotReached.selector,
            actionId,
            block.timestamp + DELAY,
            block.timestamp
        ));
        vm.prank(admin);
        timelock.execute(address(counter), 0, data, salt);
    }

    function test_cancel_byGuardian() public {
        bytes memory data = abi.encodeWithSignature("increment()");
        bytes32 salt = keccak256("test4");

        vm.prank(admin);
        bytes32 actionId = timelock.schedule(address(counter), 0, data, salt);

        vm.prank(guardian);
        timelock.cancel(actionId);

        assertFalse(timelock.isQueued(actionId));
    }

    function test_cancel_byAdmin() public {
        bytes memory data = abi.encodeWithSignature("increment()");
        bytes32 salt = keccak256("test5");

        vm.prank(admin);
        bytes32 actionId = timelock.schedule(address(counter), 0, data, salt);

        vm.prank(admin);
        timelock.cancel(actionId);

        assertFalse(timelock.isQueued(actionId));
    }

    function test_execute_afterCancel_reverts() public {
        bytes memory data = abi.encodeWithSignature("increment()");
        bytes32 salt = keccak256("test6");

        vm.prank(admin);
        bytes32 actionId = timelock.schedule(address(counter), 0, data, salt);

        vm.prank(admin);
        timelock.cancel(actionId);

        vm.warp(block.timestamp + DELAY + 1);

        vm.expectRevert(abi.encodeWithSelector(Timelock.ActionNotQueued.selector, actionId));
        vm.prank(admin);
        timelock.execute(address(counter), 0, data, salt);
    }

    function test_execute_expired_reverts() public {
        bytes memory data = abi.encodeWithSignature("increment()");
        bytes32 salt = keccak256("test7");

        vm.prank(admin);
        timelock.schedule(address(counter), 0, data, salt);

        // Fast forward past grace period
        vm.warp(block.timestamp + DELAY + 14 days + 1);

        vm.expectRevert();
        vm.prank(admin);
        timelock.execute(address(counter), 0, data, salt);
    }

    function test_setDelay_withinBounds() public {
        vm.prank(admin);
        timelock.setDelay(5 days);
        assertEq(timelock.delay(), 5 days);
    }

    function test_setDelay_belowMin_reverts() public {
        vm.expectRevert(abi.encodeWithSelector(
            Timelock.InvalidDelay.selector, 1 hours, 12 hours, 30 days
        ));
        vm.prank(admin);
        timelock.setDelay(1 hours);
    }

    function test_isReady() public {
        bytes memory data = abi.encodeWithSignature("increment()");
        bytes32 salt = keccak256("test8");

        vm.prank(admin);
        bytes32 actionId = timelock.schedule(address(counter), 0, data, salt);

        assertFalse(timelock.isReady(actionId), "Not ready before delay");

        vm.warp(block.timestamp + DELAY + 1);
        assertTrue(timelock.isReady(actionId), "Ready after delay");
    }

    function test_adminTransfer_twoStep() public {
        address newAdmin = address(99);

        vm.prank(admin);
        timelock.transferAdmin(newAdmin);

        assertEq(timelock.admin(), admin, "Admin unchanged before accept");

        vm.prank(newAdmin);
        timelock.acceptAdmin();

        assertEq(timelock.admin(), newAdmin, "Admin changed after accept");
    }
}

/// @notice Simple counter for testing timelock execution
contract Counter {
    uint256 public count;
    function increment() external { count++; }
    function setCount(uint256 c) external { count = c; }
}
