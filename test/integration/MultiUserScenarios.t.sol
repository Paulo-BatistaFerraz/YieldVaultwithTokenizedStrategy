// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "../../src/core/VaultCore.sol";
import "../mocks/MockERC20.sol";
import "../mocks/MockStrategy.sol";

contract MultiUserScenariosTest is Test {
    VaultCore public vault;
    MockERC20 public asset;

    address public admin = address(1);
    address[] public users;
    uint256 public constant NUM_USERS = 10;
    uint256 public constant USER_BALANCE = 10_000e18;

    function setUp() public {
        asset = new MockERC20("USDC", "USDC", 18);
        vault = new VaultCore(IERC20(address(asset)), "yvUSDC", "yvUSDC", admin);

        vm.prank(admin);
        vault.setHarvestCooldown(0);

        for (uint i = 0; i < NUM_USERS; i++) {
            address user = address(uint160(100 + i));
            users.push(user);
            asset.mint(user, USER_BALANCE);
            vm.prank(user);
            asset.approve(address(vault), type(uint256).max);
        }
    }

    function test_tenUsers_depositAndWithdraw() public {
        // All deposit
        for (uint i = 0; i < NUM_USERS; i++) {
            vm.prank(users[i]);
            vault.deposit(1000e18, users[i]);
        }

        assertEq(vault.totalAssets(), 10_000e18);

        // All withdraw
        for (uint i = 0; i < NUM_USERS; i++) {
            uint256 max = vault.maxWithdraw(users[i]);
            vm.prank(users[i]);
            vault.withdraw(max, users[i], users[i]);
        }

        assertLe(vault.totalSupply(), 1e3, "Supply should be ~0");
    }

    function test_interleavedDepositsWithdrawals() public {
        // Users deposit in sequence
        vm.prank(users[0]);
        vault.deposit(5000e18, users[0]);

        vm.prank(users[1]);
        vault.deposit(3000e18, users[1]);

        // User 0 withdraws half
        uint256 halfUser0 = vault.maxWithdraw(users[0]) / 2;
        vm.prank(users[0]);
        vault.withdraw(halfUser0, users[0], users[0]);

        // More deposits
        vm.prank(users[2]);
        vault.deposit(2000e18, users[2]);

        // Simulate yield
        asset.mint(address(vault), 200e18);

        // Everyone withdraws remaining
        for (uint i = 0; i < 3; i++) {
            uint256 max = vault.maxWithdraw(users[i]);
            if (max > 0) {
                vm.prank(users[i]);
                vault.withdraw(max, users[i], users[i]);
            }
        }
    }

    function test_sharePriceConsistency() public {
        // Deposit with different amounts
        uint256[] memory deposits = new uint256[](5);
        deposits[0] = 1000e18;
        deposits[1] = 500e18;
        deposits[2] = 2000e18;
        deposits[3] = 100e18;
        deposits[4] = 5000e18;

        for (uint i = 0; i < 5; i++) {
            vm.prank(users[i]);
            vault.deposit(deposits[i], users[i]);
        }

        // Verify: sum of (shares * PPS) approximately equals totalAssets
        uint256 totalValueFromShares;
        uint256 pps = vault.pricePerShare();

        for (uint i = 0; i < 5; i++) {
            uint256 userValue = (vault.balanceOf(users[i]) * pps) / 1e18;
            totalValueFromShares += userValue;
        }

        // Allow small tolerance for rounding
        assertApproxEqRel(
            totalValueFromShares,
            vault.totalAssets(),
            0.001e18,
            "Sum of share values should match totalAssets"
        );
    }

    function test_lateJoiner_fairPricing() public {
        // Early depositors
        vm.prank(users[0]);
        vault.deposit(5000e18, users[0]);

        // Simulate yield (10%)
        asset.mint(address(vault), 500e18);

        uint256 ppsBefore = vault.pricePerShare();

        // Late joiner
        vm.prank(users[1]);
        vault.deposit(5000e18, users[1]);

        uint256 ppsAfter = vault.pricePerShare();

        // PPS should not change significantly after new deposit
        assertApproxEqRel(ppsAfter, ppsBefore, 0.01e18, "PPS should be stable after new deposit");

        // Late joiner should get fewer shares (because PPS > 1)
        assertLt(vault.balanceOf(users[1]), vault.balanceOf(users[0]),
            "Late joiner should get fewer shares for same deposit");
    }

    function test_simultaneousWithdrawals() public {
        for (uint i = 0; i < 5; i++) {
            vm.prank(users[i]);
            vault.deposit(2000e18, users[i]);
        }

        // All withdraw at once
        for (uint i = 0; i < 5; i++) {
            uint256 max = vault.maxWithdraw(users[i]);
            vm.prank(users[i]);
            vault.withdraw(max, users[i], users[i]);
        }

        assertLe(vault.totalAssets(), 1, "Vault should be empty");
    }
}
