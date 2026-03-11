// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "../../src/fees/FeeDistributor.sol";
import "../mocks/MockERC20.sol";

contract FeeDistributorTest is Test {
    FeeDistributor public distributor;
    MockERC20 public shareToken;

    address public admin = address(1);
    address public treasury = address(2);
    address public strategist = address(3);
    address public referrer = address(4);

    function setUp() public {
        shareToken = new MockERC20("Vault Shares", "vShares", 18);
        distributor = new FeeDistributor(
            admin, address(shareToken), treasury, strategist, referrer
        );
    }

    function test_defaultSplit() public view {
        FeeDistributor.FeeSplit memory split = distributor.getFeeSplit();
        assertEq(split.treasuryBps, 7000);
        assertEq(split.strategistBps, 2000);
        assertEq(split.referrerBps, 1000);
    }

    function test_distribute_splitsCorrectly() public {
        uint256 totalFee = 10_000e18;
        shareToken.mint(address(this), totalFee);
        shareToken.approve(address(distributor), totalFee);

        distributor.distribute(totalFee);

        assertEq(distributor.getUnclaimedFees(treasury), 7000e18, "Treasury: 70%");
        assertEq(distributor.getUnclaimedFees(strategist), 2000e18, "Strategist: 20%");
        assertEq(distributor.getUnclaimedFees(referrer), 1000e18, "Referrer: 10%");
    }

    function test_claimFees() public {
        uint256 totalFee = 10_000e18;
        shareToken.mint(address(this), totalFee);
        shareToken.approve(address(distributor), totalFee);
        distributor.distribute(totalFee);

        vm.prank(treasury);
        distributor.claimFees();

        assertEq(shareToken.balanceOf(treasury), 7000e18, "Treasury claimed");
        assertEq(distributor.getUnclaimedFees(treasury), 0, "No unclaimed");
    }

    function test_claimFees_revertsWhenNone() public {
        vm.expectRevert(FeeDistributor.NoFeesToClaim.selector);
        vm.prank(treasury);
        distributor.claimFees();
    }

    function test_setSplit_mustSumTo10000() public {
        vm.expectRevert(abi.encodeWithSelector(FeeDistributor.InvalidSplit.selector, 9000));
        vm.prank(admin);
        distributor.setSplit(5000, 3000, 1000);
    }

    function test_setSplit_valid() public {
        vm.prank(admin);
        distributor.setSplit(6000, 3000, 1000);

        FeeDistributor.FeeSplit memory split = distributor.getFeeSplit();
        assertEq(split.treasuryBps, 6000);
        assertEq(split.strategistBps, 3000);
        assertEq(split.referrerBps, 1000);
    }

    function test_distribute_noReferrer_goesToTreasury() public {
        vm.prank(admin);
        distributor.setRecipients(treasury, strategist, address(0));

        uint256 totalFee = 10_000e18;
        shareToken.mint(address(this), totalFee);
        shareToken.approve(address(distributor), totalFee);
        distributor.distribute(totalFee);

        // Treasury should get 70% + 10% (referrer's share)
        assertEq(distributor.getUnclaimedFees(treasury), 8000e18);
    }

    function test_totalDistributed_tracks() public {
        uint256 totalFee = 5_000e18;
        shareToken.mint(address(this), totalFee);
        shareToken.approve(address(distributor), totalFee);
        distributor.distribute(totalFee);

        assertEq(distributor.totalDistributed(), totalFee);
    }
}
