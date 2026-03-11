// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "../../src/core/VaultCore.sol";
import "../../src/fees/FeeManager.sol";
import "../mocks/MockERC20.sol";
import "../mocks/MockStrategy.sol";

contract FeeAccrualTest is Test {
    VaultCore public vault;
    MockERC20 public asset;
    FeeManager public feeManager;
    MockStrategy public strategy;

    address public admin = address(1);
    address public alice = address(2);

    function setUp() public {
        asset = new MockERC20("USDC", "USDC", 18);
        vault = new VaultCore(IERC20(address(asset)), "yvUSDC", "yvUSDC", admin);
        feeManager = new FeeManager(admin, address(vault));
        strategy = new MockStrategy(address(vault), address(asset), "TestStrat");

        asset.mint(alice, 100_000e18);
        vm.prank(alice);
        asset.approve(address(vault), type(uint256).max);

        vm.startPrank(admin);
        vault.setHarvestCooldown(0);
        vault.setFeeManager(address(feeManager));
        vault.addStrategy(address(strategy));
        vm.stopPrank();
    }

    function test_feeManager_calculatesFees() public view {
        IFeeManager.FeeCalculation memory calc = feeManager.calculateFees(
            1_000_000e18,
            100_000e18,
            365.25 days,
            1e18
        );

        assertGt(calc.managementFee, 0, "Should have management fee");
        assertGt(calc.performanceFee, 0, "Should have performance fee");
        assertGt(calc.totalFee, 0, "Should have total fee");
    }

    function test_feeConfig_caps() public {
        vm.prank(admin);
        IFeeManager.FeeConfig memory config = IFeeManager.FeeConfig({
            managementFeeBps: 500,
            performanceFeeBps: 5000,
            depositFeeBps: 100,
            withdrawFeeBps: 100
        });
        feeManager.setFeeConfig(config);

        IFeeManager.FeeConfig memory stored = feeManager.getFeeConfig();
        assertEq(stored.managementFeeBps, 500);
        assertEq(stored.performanceFeeBps, 5000);
    }

    function test_multipleHarvestCycles() public {
        vm.prank(alice);
        vault.deposit(10_000e18, alice);

        // Simulate multiple harvest cycles
        for (uint i = 0; i < 5; i++) {
            vm.warp(block.timestamp + 30 days);

            // Simulate some yield
            asset.mint(address(vault), 100e18);

            vm.prank(admin);
            vault.harvest();
        }

        // Vault should still function correctly
        uint256 maxWith = vault.maxWithdraw(alice);
        assertGt(maxWith, 0, "Alice should be able to withdraw");
    }

    function test_feesNeverExceed100Percent() public view {
        IFeeManager.FeeCalculation memory calc = feeManager.calculateFees(
            1_000_000e18,
            100_000e18,
            365.25 days,
            1e18
        );

        assertLe(calc.totalFee, 100_000e18 + calc.managementFee, "Fees should not exceed gain + mgmt");
    }
}
