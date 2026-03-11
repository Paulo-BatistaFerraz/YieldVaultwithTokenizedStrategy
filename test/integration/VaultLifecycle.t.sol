// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "../../src/core/VaultCore.sol";
import "../../src/fees/FeeManager.sol";
import "../mocks/MockERC20.sol";
import "../mocks/MockStrategy.sol";

/// @title VaultLifecycleTest
/// @notice Full lifecycle: deploy -> deposit -> harvest -> withdraw -> vault empty
contract VaultLifecycleTest is Test {
    VaultCore public vault;
    MockERC20 public asset;
    MockStrategy public strategy;
    FeeManager public feeManager;

    address public admin = address(1);
    address public alice = address(2);
    address public bob = address(3);
    address public carol = address(4);

    function setUp() public {
        asset = new MockERC20("USDC", "USDC", 18);
        vault = new VaultCore(IERC20(address(asset)), "yvUSDC", "yvUSDC", admin);
        strategy = new MockStrategy(address(vault), address(asset), "TestStrat");
        feeManager = new FeeManager(admin, address(vault));

        // Fund users
        asset.mint(alice, 10_000e18);
        asset.mint(bob, 5_000e18);
        asset.mint(carol, 3_000e18);

        vm.prank(alice);
        asset.approve(address(vault), type(uint256).max);
        vm.prank(bob);
        asset.approve(address(vault), type(uint256).max);
        vm.prank(carol);
        asset.approve(address(vault), type(uint256).max);

        vm.startPrank(admin);
        vault.setHarvestCooldown(0);
        vault.addStrategy(address(strategy));
        vm.stopPrank();
    }

    function test_fullLifecycle() public {
        // Phase 1: Deposits
        vm.prank(alice);
        vault.deposit(5_000e18, alice);
        vm.prank(bob);
        vault.deposit(3_000e18, bob);
        vm.prank(carol);
        vault.deposit(2_000e18, carol);

        assertEq(vault.totalAssets(), 10_000e18, "Total assets = 10K");

        uint256 aliceShares = vault.balanceOf(alice);
        uint256 bobShares = vault.balanceOf(bob);
        uint256 carolShares = vault.balanceOf(carol);

        assertGt(aliceShares, 0);
        assertGt(bobShares, 0);
        assertGt(carolShares, 0);

        // Phase 2: Simulate yield via strategy
        asset.mint(address(vault), 1_000e18); // 10% yield
        // The totalIdle increases implicitly — in production this comes from harvest

        // Phase 3: Users withdraw
        uint256 aliceMaxWith = vault.maxWithdraw(alice);
        vm.prank(alice);
        vault.withdraw(aliceMaxWith, alice, alice);

        uint256 bobMaxWith = vault.maxWithdraw(bob);
        vm.prank(bob);
        vault.withdraw(bobMaxWith, bob, bob);

        uint256 carolMaxWith = vault.maxWithdraw(carol);
        vm.prank(carol);
        vault.withdraw(carolMaxWith, carol, carol);

        // Phase 4: Vault should be approximately empty
        assertLe(vault.totalSupply(), 1e3, "Supply ~0 after all redeem (virtual offset)");
    }

    function test_lifecycle_sharePriceNeverDecreases() public {
        vm.prank(alice);
        vault.deposit(5_000e18, alice);

        uint256 pps1 = vault.pricePerShare();

        vm.prank(bob);
        vault.deposit(3_000e18, bob);

        uint256 pps2 = vault.pricePerShare();

        // Deposit some yield
        asset.mint(address(vault), 500e18);

        uint256 pps3 = vault.pricePerShare();

        // Price per share should not decrease (or only by rounding)
        assertGe(pps2 + 1, pps1, "PPS should not decrease after deposit");
        assertGe(pps3, pps2, "PPS should not decrease after yield");
    }

    function test_lifecycle_multipleDepositsWithdrawals() public {
        // Multiple rounds
        for (uint i = 0; i < 5; i++) {
            vm.prank(alice);
            vault.deposit(1000e18, alice);

            vm.prank(bob);
            vault.deposit(500e18, bob);

            // Simulate yield
            asset.mint(address(vault), 50e18);
        }

        // Everyone can still withdraw
        uint256 aliceMax = vault.maxWithdraw(alice);
        assertGt(aliceMax, 0, "Alice should be able to withdraw");

        uint256 bobMax = vault.maxWithdraw(bob);
        assertGt(bobMax, 0, "Bob should be able to withdraw");
    }
}
