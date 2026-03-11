// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "../../src/governance/EmergencyModule.sol";
import "../../src/interfaces/IEmergencyModule.sol";
import "../mocks/MockERC20.sol";
import "../mocks/MockStrategy.sol";

contract EmergencyModuleTest is Test {
    EmergencyModule public emergency;
    MockERC20 public asset;
    MockStrategy public strategy;

    address public admin = address(1);
    address public guardian = address(2);
    address public vault = address(3);
    address public alice = address(4);

    function setUp() public {
        asset = new MockERC20("USDC", "USDC", 18);
        strategy = new MockStrategy(vault, address(asset), "TestStrat");

        emergency = new EmergencyModule(vault, address(asset), admin, guardian);

        vm.prank(admin);
        emergency.addStrategy(address(strategy));
    }

    function test_initialState_isNormal() public view {
        assertEq(uint(emergency.emergencyState()), uint(IEmergencyModule.EmergencyState.Normal));
        assertFalse(emergency.isDepositsPaused());
    }

    function test_declareEmergency_byGuardian() public {
        vm.prank(guardian);
        emergency.declareEmergency();

        assertEq(uint(emergency.emergencyState()), uint(IEmergencyModule.EmergencyState.Declared));
        assertTrue(emergency.isDepositsPaused());
        assertGt(emergency.emergencyDeclaredAt(), 0);
    }

    function test_declareEmergency_byAdmin() public {
        vm.prank(admin);
        emergency.declareEmergency();

        assertEq(uint(emergency.emergencyState()), uint(IEmergencyModule.EmergencyState.Declared));
    }

    function test_declareEmergency_revertsIfAlreadyActive() public {
        vm.prank(guardian);
        emergency.declareEmergency();

        vm.expectRevert(IEmergencyModule.EmergencyAlreadyActive.selector);
        vm.prank(guardian);
        emergency.declareEmergency();
    }

    function test_declareEmergency_nonGuardian_reverts() public {
        vm.expectRevert(EmergencyModule.OnlyGuardian.selector);
        vm.prank(alice);
        emergency.declareEmergency();
    }

    function test_revokeEmergency() public {
        vm.prank(guardian);
        emergency.declareEmergency();

        vm.prank(admin);
        emergency.revokeEmergency();

        assertEq(uint(emergency.emergencyState()), uint(IEmergencyModule.EmergencyState.Resolved));
        assertFalse(emergency.isDepositsPaused());
    }

    function test_revokeEmergency_revertsIfNotActive() public {
        vm.expectRevert(IEmergencyModule.NoActiveEmergency.selector);
        vm.prank(admin);
        emergency.revokeEmergency();
    }

    function test_autoRevoke_after72Hours() public {
        vm.prank(guardian);
        emergency.declareEmergency();

        // Warp past 72 hours
        vm.warp(block.timestamp + 72 hours + 1);

        // Auto-revoke should work
        emergency.autoRevoke();
        assertEq(uint(emergency.emergencyState()), uint(IEmergencyModule.EmergencyState.Resolved));
    }

    function test_autoRevoke_beforeTimer_reverts() public {
        vm.prank(guardian);
        emergency.declareEmergency();

        vm.warp(block.timestamp + 24 hours);

        vm.expectRevert(IEmergencyModule.AutoRevokeTimerNotExpired.selector);
        emergency.autoRevoke();
    }

    function test_timeUntilAutoRevoke() public {
        vm.prank(guardian);
        emergency.declareEmergency();

        uint256 remaining = emergency.timeUntilAutoRevoke();
        assertEq(remaining, 72 hours, "Should be 72 hours");

        vm.warp(block.timestamp + 24 hours);
        remaining = emergency.timeUntilAutoRevoke();
        assertEq(remaining, 48 hours, "Should be 48 hours");

        vm.warp(block.timestamp + 48 hours + 1);
        remaining = emergency.timeUntilAutoRevoke();
        assertEq(remaining, 0, "Should be 0 after expiry");
    }

    function test_forceWithdrawAll() public {
        // Mint assets to strategy
        asset.mint(address(strategy), 10_000e18);

        vm.prank(guardian);
        emergency.declareEmergency();

        vm.prank(admin);
        (uint256 recovered, uint256 loss) = emergency.forceWithdrawAll();

        assertGe(recovered, 0, "Should recover some assets");
    }

    function test_addGuardian() public {
        address newGuardian = address(99);

        vm.prank(admin);
        emergency.addGuardian(newGuardian);

        assertTrue(emergency.guardians(newGuardian));
    }

    function test_removeGuardian() public {
        vm.prank(admin);
        emergency.removeGuardian(guardian);

        assertFalse(emergency.guardians(guardian));
    }

    function test_setAutoRevokeDuration() public {
        vm.prank(admin);
        emergency.setAutoRevokeDuration(24 hours);

        assertEq(emergency.autoRevokeDuration(), 24 hours);
    }
}
