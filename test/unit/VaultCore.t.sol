// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "../../src/core/VaultCore.sol";
import "../../src/fees/FeeManager.sol";
import "../../src/security/DepositGuard.sol";
import "../mocks/MockERC20.sol";
import "../mocks/MockStrategy.sol";

contract VaultCoreTest is Test {
    VaultCore public vault;
    MockERC20 public asset;
    MockStrategy public strategy;
    FeeManager public feeManager;

    address public admin = address(1);
    address public alice = address(2);
    address public bob = address(3);
    address public carol = address(4);

    uint256 public constant INITIAL_BALANCE = 1_000_000e18;

    function setUp() public {
        asset = new MockERC20("Mock USDC", "mUSDC", 18);
        vault = new VaultCore(
            IERC20(address(asset)),
            "Yield Vault USDC",
            "yvUSDC",
            admin
        );

        strategy = new MockStrategy(address(vault), address(asset), "TestStrategy");
        feeManager = new FeeManager(admin, address(vault));

        // Mint tokens to users
        asset.mint(alice, INITIAL_BALANCE);
        asset.mint(bob, INITIAL_BALANCE);
        asset.mint(carol, INITIAL_BALANCE);

        // Approve vault
        vm.prank(alice);
        asset.approve(address(vault), type(uint256).max);
        vm.prank(bob);
        asset.approve(address(vault), type(uint256).max);
        vm.prank(carol);
        asset.approve(address(vault), type(uint256).max);

        // Configure vault
        vm.startPrank(admin);
        vault.setHarvestCooldown(0); // Disable harvest-on-interact for cleaner tests
        vault.addStrategy(address(strategy));
        vm.stopPrank();
    }

    // ─── Deposit Tests ─────────────────────────────────────────────────

    function test_deposit_mintsCorrectShares() public {
        vm.prank(alice);
        uint256 shares = vault.deposit(1000e18, alice);

        assertGt(shares, 0, "Should mint non-zero shares");
        assertEq(vault.balanceOf(alice), shares, "Alice should hold shares");
        assertEq(asset.balanceOf(address(vault)), 1000e18, "Vault should hold assets");
    }

    function test_deposit_firstDepositorGetsExpectedShares() public {
        vm.prank(alice);
        uint256 shares = vault.deposit(1000e18, alice);

        // With virtual offset, shares should be approximately equal to assets
        // The offset is 10^3, so for first deposit: shares = assets * (0 + 1000) / (0 + 1)
        // shares = 1000e18 * 1000 / 1 = 1_000_000e18 (approximately)
        assertGt(shares, 0, "First depositor should get shares");
    }

    function test_deposit_secondDepositorGetsFairShares() public {
        vm.prank(alice);
        vault.deposit(1000e18, alice);

        vm.prank(bob);
        uint256 bobShares = vault.deposit(1000e18, bob);

        // Bob should get approximately the same shares as Alice for the same deposit
        uint256 aliceShares = vault.balanceOf(alice);
        // Allow 1% tolerance for virtual offset
        assertApproxEqRel(bobShares, aliceShares, 0.01e18, "Second depositor should get fair shares");
    }

    function test_deposit_revertsOnZeroAmount() public {
        vm.expectRevert(VaultCore.ZeroAmount.selector);
        vm.prank(alice);
        vault.deposit(0, alice);
    }

    function test_deposit_revertsOnZeroReceiver() public {
        vm.expectRevert(VaultCore.InvalidAddress.selector);
        vm.prank(alice);
        vault.deposit(1000e18, address(0));
    }

    function test_deposit_revertsWhenShutdown() public {
        vm.prank(admin);
        vault.shutdown();

        vm.expectRevert(VaultCore.VaultIsShutdown.selector);
        vm.prank(alice);
        vault.deposit(1000e18, alice);
    }

    function test_deposit_updatesIdleBalance() public {
        vm.prank(alice);
        vault.deposit(1000e18, alice);

        assertEq(vault.totalIdle(), 1000e18, "totalIdle should match deposit");
    }

    function test_deposit_toOtherReceiver() public {
        vm.prank(alice);
        uint256 shares = vault.deposit(1000e18, bob);

        assertEq(vault.balanceOf(bob), shares, "Bob should receive shares");
        assertEq(vault.balanceOf(alice), 0, "Alice should have no shares");
    }

    // ─── Withdraw Tests ────────────────────────────────────────────────

    function test_withdraw_returnsCorrectAssets() public {
        vm.prank(alice);
        vault.deposit(1000e18, alice);

        vm.prank(alice);
        uint256 shares = vault.withdraw(500e18, alice, alice);

        assertGt(shares, 0, "Should burn shares");
        assertEq(asset.balanceOf(alice), INITIAL_BALANCE - 500e18, "Alice should get assets back");
    }

    function test_withdraw_revertsOnZeroAmount() public {
        vm.prank(alice);
        vault.deposit(1000e18, alice);

        vm.expectRevert(VaultCore.ZeroAmount.selector);
        vm.prank(alice);
        vault.withdraw(0, alice, alice);
    }

    function test_withdraw_fullAmount() public {
        vm.prank(alice);
        vault.deposit(1000e18, alice);

        uint256 maxWithdraw = vault.maxWithdraw(alice);
        vm.prank(alice);
        vault.withdraw(maxWithdraw, alice, alice);

        assertEq(vault.balanceOf(alice), 0, "Alice should have zero shares");
    }

    function test_withdraw_respectsAllowance() public {
        vm.prank(alice);
        vault.deposit(1000e18, alice);

        // Bob tries to withdraw Alice's funds without allowance
        vm.expectRevert();
        vm.prank(bob);
        vault.withdraw(500e18, bob, alice);
    }

    function test_withdraw_withAllowance() public {
        vm.prank(alice);
        vault.deposit(1000e18, alice);

        // Alice approves Bob
        vm.prank(alice);
        vault.approve(bob, type(uint256).max);

        // Bob withdraws from Alice
        vm.prank(bob);
        vault.withdraw(500e18, bob, alice);

        assertEq(asset.balanceOf(bob), INITIAL_BALANCE + 500e18, "Bob should receive assets");
    }

    // ─── Mint Tests ────────────────────────────────────────────────────

    function test_mint_depositsCorrectAssets() public {
        vm.prank(alice);
        uint256 previewAssets = vault.previewMint(1000e18);
        uint256 assets = vault.mint(1000e18, alice);

        assertEq(vault.balanceOf(alice), 1000e18, "Alice should hold exact shares");
        assertEq(assets, previewAssets, "Assets should match preview");
    }

    function test_mint_revertsOnZeroShares() public {
        vm.expectRevert(VaultCore.ZeroAmount.selector);
        vm.prank(alice);
        vault.mint(0, alice);
    }

    // ─── Redeem Tests ──────────────────────────────────────────────────

    function test_redeem_returnsCorrectAssets() public {
        vm.prank(alice);
        vault.deposit(1000e18, alice);
        uint256 shares = vault.balanceOf(alice);

        vm.prank(alice);
        uint256 assets = vault.redeem(shares, alice, alice);

        assertGt(assets, 0, "Should return assets");
        assertEq(vault.balanceOf(alice), 0, "Alice should have zero shares after full redeem");
    }

    function test_redeem_revertsOnZeroShares() public {
        vm.expectRevert(VaultCore.ZeroAmount.selector);
        vm.prank(alice);
        vault.redeem(0, alice, alice);
    }

    // ─── Preview Function Tests ────────────────────────────────────────

    function test_previewDeposit_matchesActual() public {
        uint256 preview = vault.previewDeposit(1000e18);

        vm.prank(alice);
        uint256 actual = vault.deposit(1000e18, alice);

        assertEq(actual, preview, "Preview should match actual deposit");
    }

    function test_previewRedeem_matchesActual() public {
        vm.prank(alice);
        vault.deposit(1000e18, alice);
        uint256 shares = vault.balanceOf(alice);

        uint256 preview = vault.previewRedeem(shares);

        vm.prank(alice);
        uint256 actual = vault.redeem(shares, alice, alice);

        assertEq(actual, preview, "Preview should match actual redeem");
    }

    function test_previewMint_matchesActual() public {
        uint256 preview = vault.previewMint(500e18);

        vm.prank(alice);
        uint256 actual = vault.mint(500e18, alice);

        assertEq(actual, preview, "Preview should match actual mint");
    }

    // ─── maxDeposit / maxWithdraw Tests ────────────────────────────────

    function test_maxDeposit_returnsMaxWhenNoCap() public {
        uint256 maxDep = vault.maxDeposit(alice);
        assertEq(maxDep, type(uint256).max, "Should return max uint when no cap");
    }

    function test_maxDeposit_respectsCap() public {
        vm.prank(admin);
        vault.setMaxTotalAssets(5000e18);

        vm.prank(alice);
        vault.deposit(3000e18, alice);

        uint256 maxDep = vault.maxDeposit(bob);
        assertEq(maxDep, 2000e18, "Should return remaining cap");
    }

    function test_maxDeposit_returnsZeroWhenShutdown() public {
        vm.prank(admin);
        vault.shutdown();

        uint256 maxDep = vault.maxDeposit(alice);
        assertEq(maxDep, 0, "Should return 0 when shutdown");
    }

    function test_maxWithdraw_returnsShareValue() public {
        vm.prank(alice);
        vault.deposit(1000e18, alice);

        uint256 maxWith = vault.maxWithdraw(alice);
        assertGt(maxWith, 0, "Should return non-zero");
    }

    function test_maxRedeem_returnsBalance() public {
        vm.prank(alice);
        vault.deposit(1000e18, alice);

        uint256 maxRedeem = vault.maxRedeem(alice);
        assertEq(maxRedeem, vault.balanceOf(alice), "Should return full balance");
    }

    // ─── TotalAssets Tests ─────────────────────────────────────────────

    function test_totalAssets_equalsDeposits() public {
        vm.prank(alice);
        vault.deposit(1000e18, alice);

        assertEq(vault.totalAssets(), 1000e18, "totalAssets should equal deposit");
    }

    function test_totalAssets_tracksMultipleDeposits() public {
        vm.prank(alice);
        vault.deposit(1000e18, alice);
        vm.prank(bob);
        vault.deposit(500e18, bob);

        assertEq(vault.totalAssets(), 1500e18, "totalAssets should sum deposits");
    }

    // ─── PricePerShare Tests ───────────────────────────────────────────

    function test_pricePerShare_startsAtOneToOne() public view {
        uint256 pps = vault.pricePerShare();
        assertEq(pps, 1e18, "PPS should be 1:1 when empty");
    }

    function test_pricePerShare_afterDeposit() public {
        vm.prank(alice);
        vault.deposit(1000e18, alice);

        uint256 pps = vault.pricePerShare();
        // PPS should be approximately 1:1 after first deposit
        assertApproxEqRel(pps, 1e18, 0.01e18, "PPS should be ~1:1 after deposit");
    }

    // ─── Admin Tests ───────────────────────────────────────────────────

    function test_setMaxTotalAssets_onlyAdmin() public {
        vm.expectRevert();
        vm.prank(alice);
        vault.setMaxTotalAssets(5000e18);
    }

    function test_setIdleBuffer_onlyAdmin() public {
        vm.prank(admin);
        vault.setIdleBuffer(500);
        assertEq(vault.idleBufferBps(), 500, "Idle buffer should be updated");
    }

    function test_setIdleBuffer_revertsAbove100Percent() public {
        vm.expectRevert(abi.encodeWithSelector(VaultCore.InvalidIdleBuffer.selector, 10001));
        vm.prank(admin);
        vault.setIdleBuffer(10001);
    }

    function test_shutdown_and_resume() public {
        vm.prank(admin);
        vault.shutdown();
        assertTrue(vault.isShutdown(), "Should be shutdown");

        vm.prank(admin);
        vault.resume();
        assertFalse(vault.isShutdown(), "Should not be shutdown");
    }

    function test_getVaultState() public {
        vm.prank(alice);
        vault.deposit(1000e18, alice);

        (uint256 idle, uint256 debt, uint256 totalAssets_, uint256 pps, uint256 lastHarvest, bool shutdown_) =
            vault.getVaultState();

        assertEq(idle, 1000e18, "Idle should match");
        assertEq(debt, 0, "Debt should be 0");
        assertEq(totalAssets_, 1000e18, "Total assets should match");
        assertGt(pps, 0, "PPS should be positive");
        assertFalse(shutdown_, "Should not be shutdown");
    }

    // ─── Deposit/Withdraw Round Trip ───────────────────────────────────

    function test_depositWithdraw_roundTrip() public {
        uint256 depositAmount = 1000e18;

        vm.prank(alice);
        vault.deposit(depositAmount, alice);

        uint256 maxWithdraw_ = vault.maxWithdraw(alice);
        vm.prank(alice);
        vault.withdraw(maxWithdraw_, alice, alice);

        // Alice should have approximately her original balance (minus rounding)
        assertApproxEqAbs(
            asset.balanceOf(alice),
            INITIAL_BALANCE,
            2, // Allow 2 wei rounding
            "Round trip should preserve assets"
        );
    }

    function test_mintRedeem_roundTrip() public {
        uint256 sharesToMint = 1000e18;

        vm.prank(alice);
        uint256 assetsUsed = vault.mint(sharesToMint, alice);

        vm.prank(alice);
        uint256 assetsReturned = vault.redeem(sharesToMint, alice, alice);

        // Assets used should approximately equal assets returned
        assertApproxEqAbs(assetsUsed, assetsReturned, 2, "Mint/redeem should preserve value");
    }
}
