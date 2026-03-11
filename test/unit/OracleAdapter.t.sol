// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "../../src/periphery/OracleAdapter.sol";
import "../../src/interfaces/IOracle.sol";
import "../mocks/MockOracle.sol";

contract OracleAdapterTest is Test {
    OracleAdapter public adapter;
    MockOracle public mockFeed;

    address public admin = address(1);
    address public tokenA = address(10);
    address public tokenB = address(11);

    function setUp() public {
        adapter = new OracleAdapter(admin);
        mockFeed = new MockOracle();

        vm.prank(admin);
        adapter.setPriceFeed(tokenA, address(mockFeed));
    }

    function test_getPrice_returnsPriceData() public view {
        IOracle.PriceData memory data = adapter.getPrice(tokenA);
        assertGt(data.price, 0, "Should return price");
        assertTrue(data.isValid, "Should be valid");
    }

    function test_getPrice_noPriceFeed_reverts() public {
        vm.expectRevert(abi.encodeWithSelector(IOracle.NoPriceFeed.selector, tokenB));
        adapter.getPrice(tokenB);
    }

    function test_setPriceFeed() public {
        MockOracle newFeed = new MockOracle();

        vm.prank(admin);
        adapter.setPriceFeed(tokenB, address(newFeed));

        assertEq(adapter.getPriceFeed(tokenB), address(newFeed));
    }

    function test_setMaxStaleness() public {
        vm.prank(admin);
        adapter.setMaxStaleness(7200);

        assertEq(adapter.maxStaleness(), 7200);
    }

    function test_maxStaleness_default() public view {
        assertEq(adapter.maxStaleness(), 3600);
    }

    function test_setFallbackOracle() public {
        MockOracle fallback_ = new MockOracle();

        vm.prank(admin);
        adapter.setFallbackOracle(address(fallback_));
        // No direct getter, but setting shouldn't revert
    }

    function test_getRelativePrice() public {
        MockOracle feedB = new MockOracle();
        vm.prank(admin);
        adapter.setPriceFeed(tokenB, address(feedB));

        uint256 relPrice = adapter.getRelativePrice(tokenA, tokenB);
        assertGt(relPrice, 0, "Should return relative price");
    }

    function test_setFeedActive() public {
        vm.prank(admin);
        adapter.setFeedActive(tokenA, false);

        vm.expectRevert(abi.encodeWithSelector(IOracle.NoPriceFeed.selector, tokenA));
        adapter.getPrice(tokenA);
    }
}
