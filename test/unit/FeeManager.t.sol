// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "../../src/fees/FeeManager.sol";
import "../../src/interfaces/IFeeManager.sol";

contract FeeManagerTest is Test {
    FeeManager public feeManager;
    address public admin = address(1);
    address public vault = address(2);

    function setUp() public {
        feeManager = new FeeManager(admin, vault);
    }

    function test_defaultFeeConfig() public view {
        IFeeManager.FeeConfig memory config = feeManager.getFeeConfig();
        assertEq(config.managementFeeBps, 200, "Default mgmt fee should be 2%");
        assertEq(config.performanceFeeBps, 2000, "Default perf fee should be 20%");
        assertEq(config.depositFeeBps, 0);
        assertEq(config.withdrawFeeBps, 0);
    }

    function test_setFeeConfig() public {
        vm.prank(admin);
        feeManager.setFeeConfig(IFeeManager.FeeConfig({
            managementFeeBps: 300,
            performanceFeeBps: 2500,
            depositFeeBps: 50,
            withdrawFeeBps: 50
        }));

        IFeeManager.FeeConfig memory config = feeManager.getFeeConfig();
        assertEq(config.managementFeeBps, 300);
        assertEq(config.performanceFeeBps, 2500);
    }

    function test_setFeeConfig_revertsExceedingMaxManagement() public {
        vm.expectRevert(abi.encodeWithSelector(
            IFeeManager.ManagementFeeTooHigh.selector, 600, 500
        ));
        vm.prank(admin);
        feeManager.setFeeConfig(IFeeManager.FeeConfig({
            managementFeeBps: 600, // > 500 max
            performanceFeeBps: 2000,
            depositFeeBps: 0,
            withdrawFeeBps: 0
        }));
    }

    function test_setFeeConfig_revertsExceedingMaxPerformance() public {
        vm.expectRevert(abi.encodeWithSelector(
            IFeeManager.PerformanceFeeTooHigh.selector, 6000, 5000
        ));
        vm.prank(admin);
        feeManager.setFeeConfig(IFeeManager.FeeConfig({
            managementFeeBps: 200,
            performanceFeeBps: 6000, // > 5000 max
            depositFeeBps: 0,
            withdrawFeeBps: 0
        }));
    }

    function test_calculateFees_managementFee() public view {
        uint256 totalAssets = 1_000_000e18;
        uint256 timeDelta = 365.25 days; // 1 year
        uint256 gain = 0;

        IFeeManager.FeeCalculation memory calc = feeManager.calculateFees(
            totalAssets, gain, timeDelta, 1e18
        );

        // 2% of 1M = 20K
        assertApproxEqRel(calc.managementFee, 20_000e18, 0.01e18, "Mgmt fee ~2% annual");
    }

    function test_calculateFees_managementFee_proRata() public view {
        uint256 totalAssets = 1_000_000e18;
        uint256 timeDelta = 365.25 days / 4; // 3 months
        uint256 gain = 0;

        IFeeManager.FeeCalculation memory calc = feeManager.calculateFees(
            totalAssets, gain, timeDelta, 1e18
        );

        // 2% * 1/4 year = 0.5% = 5000e18
        assertApproxEqRel(calc.managementFee, 5_000e18, 0.01e18, "Should be pro-rata");
    }

    function test_calculateFees_performanceFee() public view {
        uint256 totalAssets = 1_000_000e18;
        uint256 gain = 100_000e18; // 10% gain
        uint256 timeDelta = 30 days;

        IFeeManager.FeeCalculation memory calc = feeManager.calculateFees(
            totalAssets, gain, timeDelta, 1e18
        );

        // 20% of 100K gain = 20K
        assertEq(calc.performanceFee, 20_000e18, "Perf fee should be 20% of gain");
    }

    function test_calculateFees_zeroGain_noPerformanceFee() public view {
        IFeeManager.FeeCalculation memory calc = feeManager.calculateFees(
            1_000_000e18, 0, 30 days, 1e18
        );

        assertEq(calc.performanceFee, 0, "No perf fee with zero gain");
    }

    function test_calculateFees_zeroTime_noManagementFee() public view {
        IFeeManager.FeeCalculation memory calc = feeManager.calculateFees(
            1_000_000e18, 100_000e18, 0, 1e18
        );

        assertEq(calc.managementFee, 0, "No mgmt fee with zero time");
    }

    function test_calculateDepositFee() public {
        vm.prank(admin);
        feeManager.setFeeConfig(IFeeManager.FeeConfig({
            managementFeeBps: 200,
            performanceFeeBps: 2000,
            depositFeeBps: 50, // 0.5%
            withdrawFeeBps: 0
        }));

        uint256 fee = feeManager.calculateDepositFee(10_000e18);
        assertEq(fee, 50e18, "Deposit fee should be 0.5%");
    }

    function test_calculateWithdrawFee() public {
        vm.prank(admin);
        feeManager.setFeeConfig(IFeeManager.FeeConfig({
            managementFeeBps: 200,
            performanceFeeBps: 2000,
            depositFeeBps: 0,
            withdrawFeeBps: 100 // 1%
        }));

        uint256 fee = feeManager.calculateWithdrawFee(10_000e18);
        assertEq(fee, 100e18, "Withdraw fee should be 1%");
    }

    function test_collectFees_updatesState() public {
        vm.prank(vault);
        (IFeeManager.FeeCalculation memory calc, uint256 newHwm) = feeManager.collectFees(
            1_000_000e18, 50_000e18, 30 days, 1e18
        );

        assertGt(calc.totalFee, 0, "Should have total fees");
        assertGt(newHwm, 1e18, "HWM should increase");
        assertGt(feeManager.totalPerformanceFeesCollected(), 0);
    }

    function test_collectFees_onlyVault() public {
        vm.expectRevert();
        vm.prank(address(99));
        feeManager.collectFees(1_000_000e18, 50_000e18, 30 days, 1e18);
    }

    function test_highWaterMark_preventsDoubleCharging() public {
        // First harvest: gain of 100K
        vm.prank(vault);
        (IFeeManager.FeeCalculation memory calc1, uint256 hwm1) = feeManager.collectFees(
            1_000_000e18, 100_000e18, 30 days, 1e18
        );

        // Second harvest: no new gain (PPS at HWM)
        vm.prank(vault);
        (IFeeManager.FeeCalculation memory calc2,) = feeManager.collectFees(
            1_000_000e18, 0, 30 days, hwm1
        );

        assertEq(calc2.performanceFee, 0, "No perf fee when at HWM");
    }

    function test_feeStats() public {
        vm.prank(vault);
        feeManager.collectFees(1_000_000e18, 50_000e18, 90 days, 1e18);

        (uint256 totalMgmt, uint256 totalPerf,,,,) = feeManager.getFeeStats();
        assertGt(totalMgmt, 0, "Should track management fees");
        assertGt(totalPerf, 0, "Should track performance fees");
    }
}
