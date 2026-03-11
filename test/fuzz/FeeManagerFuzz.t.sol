// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "../../src/fees/FeeManager.sol";
import "../../src/interfaces/IFeeManager.sol";

contract FeeManagerFuzzTest is Test {
    FeeManager public feeManager;
    address public admin = address(1);
    address public vault = address(2);

    function setUp() public {
        feeManager = new FeeManager(admin, vault);
    }

    function testFuzz_managementFee_bounded(
        uint256 totalAssets,
        uint256 timeDelta
    ) public view {
        totalAssets = bound(totalAssets, 0, 1e30);
        timeDelta = bound(timeDelta, 0, 365.25 days * 2);

        IFeeManager.FeeCalculation memory calc = feeManager.calculateFees(
            totalAssets, 0, timeDelta, 1e18
        );

        // Management fee should be <= 5% annualized
        // Max for 2 years at 2% = 4%
        if (totalAssets > 0 && timeDelta > 0) {
            uint256 maxFee = (totalAssets * 500 * timeDelta) / (10_000 * 365.25 days);
            assertLe(calc.managementFee, maxFee + 1, "Mgmt fee should be bounded");
        }
    }

    function testFuzz_performanceFee_neverExceedsGain(uint256 gain) public view {
        gain = bound(gain, 0, 1e30);

        IFeeManager.FeeCalculation memory calc = feeManager.calculateFees(
            1_000_000e18, gain, 30 days, 1e18
        );

        // Performance fee (20%) should never exceed the gain
        assertLe(calc.performanceFee, gain, "Perf fee should not exceed gain");
    }

    function testFuzz_totalFee_bounded(
        uint256 totalAssets,
        uint256 gain,
        uint256 timeDelta
    ) public view {
        totalAssets = bound(totalAssets, 1e18, 1e30);
        gain = bound(gain, 0, totalAssets);
        timeDelta = bound(timeDelta, 0, 365.25 days);

        IFeeManager.FeeCalculation memory calc = feeManager.calculateFees(
            totalAssets, gain, timeDelta, 1e18
        );

        // Total fee should never exceed 100% of totalAssets
        assertLe(calc.totalFee, totalAssets, "Total fee < 100% of AUM");
    }

    function testFuzz_depositFee_bounded(uint256 assets) public view {
        assets = bound(assets, 0, 1e30);

        uint256 fee = feeManager.calculateDepositFee(assets);
        // Default deposit fee = 0
        assertEq(fee, 0, "Default deposit fee should be 0");
    }

    function testFuzz_withdrawFee_bounded(uint256 assets) public view {
        assets = bound(assets, 0, 1e30);

        uint256 fee = feeManager.calculateWithdrawFee(assets);
        assertEq(fee, 0, "Default withdraw fee should be 0");
    }

    function testFuzz_setFeeConfig_maxCaps(
        uint256 mgmtFee,
        uint256 perfFee,
        uint256 depositFee,
        uint256 withdrawFee
    ) public {
        mgmtFee = bound(mgmtFee, 0, 500);
        perfFee = bound(perfFee, 0, 5000);
        depositFee = bound(depositFee, 0, 100);
        withdrawFee = bound(withdrawFee, 0, 100);

        vm.prank(admin);
        feeManager.setFeeConfig(IFeeManager.FeeConfig({
            managementFeeBps: mgmtFee,
            performanceFeeBps: perfFee,
            depositFeeBps: depositFee,
            withdrawFeeBps: withdrawFee
        }));

        IFeeManager.FeeConfig memory stored = feeManager.getFeeConfig();
        assertEq(stored.managementFeeBps, mgmtFee);
        assertEq(stored.performanceFeeBps, perfFee);
    }

    function testFuzz_zeroGain_zeroPerformanceFee(
        uint256 totalAssets,
        uint256 timeDelta
    ) public view {
        totalAssets = bound(totalAssets, 0, 1e30);
        timeDelta = bound(timeDelta, 0, 365.25 days);

        IFeeManager.FeeCalculation memory calc = feeManager.calculateFees(
            totalAssets, 0, timeDelta, 1e18
        );

        assertEq(calc.performanceFee, 0, "Zero gain = zero perf fee");
    }
}
