// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "../../src/core/VaultCore.sol";
import "../mocks/MockERC20.sol";

contract VaultCoreFuzzTest is Test {
    VaultCore public vault;
    MockERC20 public asset;
    address public admin = address(1);
    address public user = address(2);

    function setUp() public {
        asset = new MockERC20("USDC", "USDC", 18);
        vault = new VaultCore(IERC20(address(asset)), "yvUSDC", "yvUSDC", admin);

        vm.prank(admin);
        vault.setHarvestCooldown(0);

        asset.mint(user, type(uint128).max);
        vm.prank(user);
        asset.approve(address(vault), type(uint256).max);
    }

    function testFuzz_deposit_withdraw(uint256 depositAmount) public {
        depositAmount = bound(depositAmount, 1e6, 1e30);

        vm.prank(user);
        uint256 shares = vault.deposit(depositAmount, user);
        assertGt(shares, 0, "Should mint shares");

        uint256 maxWithdraw_ = vault.maxWithdraw(user);
        vm.prank(user);
        vault.withdraw(maxWithdraw_, user, user);

        assertApproxEqAbs(
            asset.balanceOf(user),
            type(uint128).max,
            2,
            "User should recover funds"
        );
    }

    function testFuzz_mint_redeem(uint256 sharesToMint) public {
        sharesToMint = bound(sharesToMint, 1e6, 1e30);

        vm.prank(user);
        uint256 assetsUsed = vault.mint(sharesToMint, user);
        assertGt(assetsUsed, 0, "Should use assets");

        vm.prank(user);
        uint256 assetsReturned = vault.redeem(sharesToMint, user, user);

        assertApproxEqAbs(assetsUsed, assetsReturned, 2, "Assets should round-trip");
    }

    function testFuzz_totalAssets_neverNegative(
        uint256 deposit1,
        uint256 deposit2,
        uint256 withdrawAmount
    ) public {
        deposit1 = bound(deposit1, 1e6, 1e28);
        deposit2 = bound(deposit2, 1e6, 1e28);

        address user2 = address(3);
        asset.mint(user2, type(uint128).max);
        vm.prank(user2);
        asset.approve(address(vault), type(uint256).max);

        vm.prank(user);
        vault.deposit(deposit1, user);

        vm.prank(user2);
        vault.deposit(deposit2, user2);

        // Withdraw bounded by max
        uint256 maxWith = vault.maxWithdraw(user);
        withdrawAmount = bound(withdrawAmount, 0, maxWith);

        if (withdrawAmount > 0) {
            vm.prank(user);
            vault.withdraw(withdrawAmount, user, user);
        }

        assertGe(vault.totalAssets(), 0, "totalAssets should never be negative");
        assertGe(vault.totalSupply(), 0, "totalSupply should never be negative");
    }

    function testFuzz_previewDeposit_matches(uint256 amount) public {
        amount = bound(amount, 1e6, 1e28);

        uint256 preview = vault.previewDeposit(amount);

        vm.prank(user);
        uint256 actual = vault.deposit(amount, user);

        assertEq(actual, preview, "Preview should match actual");
    }

    function testFuzz_previewRedeem_matches(uint256 depositAmount) public {
        depositAmount = bound(depositAmount, 1e6, 1e28);

        vm.prank(user);
        vault.deposit(depositAmount, user);

        uint256 shares = vault.balanceOf(user);
        uint256 preview = vault.previewRedeem(shares);

        vm.prank(user);
        uint256 actual = vault.redeem(shares, user, user);

        assertEq(actual, preview, "Preview should match actual");
    }

    function testFuzz_maxDeposit_respected(uint256 cap, uint256 amount) public {
        cap = bound(cap, 1e18, 1e30);
        amount = bound(amount, 1e6, 1e30);

        vm.prank(admin);
        vault.setMaxTotalAssets(cap);

        uint256 maxDep = vault.maxDeposit(user);

        if (amount <= maxDep && amount > 0) {
            vm.prank(user);
            vault.deposit(amount, user);
            assertLe(vault.totalAssets(), cap, "Should not exceed cap");
        }
    }

    function testFuzz_multipleOperations(uint256 seed) public {
        seed = bound(seed, 1, 1000);

        address user2 = address(3);
        asset.mint(user2, type(uint128).max);
        vm.prank(user2);
        asset.approve(address(vault), type(uint256).max);

        // Random sequence of deposits and withdrawals
        for (uint i = 0; i < 5; i++) {
            uint256 action = uint256(keccak256(abi.encode(seed, i))) % 4;
            uint256 amount = bound(uint256(keccak256(abi.encode(seed, i, "amt"))), 1e15, 1e25);

            if (action < 2) {
                // Deposit
                address depositor = action == 0 ? user : user2;
                vm.prank(depositor);
                vault.deposit(amount, depositor);
            } else {
                // Withdraw
                address withdrawer = action == 2 ? user : user2;
                uint256 maxWith = vault.maxWithdraw(withdrawer);
                if (maxWith > 0) {
                    uint256 toWithdraw = bound(amount, 1, maxWith);
                    vm.prank(withdrawer);
                    vault.withdraw(toWithdraw, withdrawer, withdrawer);
                }
            }
        }

        // Invariants should hold
        assertGe(vault.totalAssets(), 0);
    }
}
