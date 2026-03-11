// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "../../src/strategies/StrategyRouter.sol";
import "../mocks/MockERC20.sol";
import "../mocks/MockStrategy.sol";

contract StrategyRouterTest is Test {
    StrategyRouter public router;
    MockERC20 public asset;
    MockStrategy public stratA;
    MockStrategy public stratB;

    address public vault = address(1);
    address public admin = address(2);

    function setUp() public {
        asset = new MockERC20("USDC", "USDC", 18);
        router = new StrategyRouter(vault, address(asset), admin);
        stratA = new MockStrategy(vault, address(asset), "StratA");
        stratB = new MockStrategy(vault, address(asset), "StratB");
    }

    function test_addStrategy() public {
        vm.prank(admin);
        router.addStrategy(address(stratA), 5000);

        address[] memory strategies = router.getStrategies();
        assertEq(strategies.length, 1);
        assertEq(strategies[0], address(stratA));
    }

    function test_addStrategy_revertsDuplicate() public {
        vm.prank(admin);
        router.addStrategy(address(stratA), 5000);

        vm.expectRevert(abi.encodeWithSelector(
            IStrategyRouter.StrategyAlreadyExists.selector, address(stratA)
        ));
        vm.prank(admin);
        router.addStrategy(address(stratA), 5000);
    }

    function test_addStrategy_reverts_tooMany() public {
        vm.startPrank(admin);
        for (uint i = 0; i < 10; i++) {
            MockStrategy s = new MockStrategy(vault, address(asset), "S");
            router.addStrategy(address(s), 1000);
        }

        MockStrategy extra = new MockStrategy(vault, address(asset), "Extra");
        vm.expectRevert(abi.encodeWithSelector(
            IStrategyRouter.TooManyStrategies.selector, 11, 10
        ));
        router.addStrategy(address(extra), 0);
        vm.stopPrank();
    }

    function test_removeStrategy() public {
        vm.startPrank(admin);
        router.addStrategy(address(stratA), 5000);
        router.removeStrategy(address(stratA));
        vm.stopPrank();

        address[] memory strategies = router.getStrategies();
        assertEq(strategies.length, 0);
    }

    function test_setWeights() public {
        vm.startPrank(admin);
        router.addStrategy(address(stratA), 5000);
        router.addStrategy(address(stratB), 5000);

        address[] memory strats = new address[](2);
        strats[0] = address(stratA);
        strats[1] = address(stratB);
        uint256[] memory weights = new uint256[](2);
        weights[0] = 7000;
        weights[1] = 3000;

        router.setWeights(strats, weights);
        vm.stopPrank();

        IStrategyRouter.StrategyAllocation memory allocA = router.getStrategyAllocation(address(stratA));
        assertEq(allocA.targetWeight, 7000);

        IStrategyRouter.StrategyAllocation memory allocB = router.getStrategyAllocation(address(stratB));
        assertEq(allocB.targetWeight, 3000);
    }

    function test_setWeights_mustSumTo10000() public {
        vm.startPrank(admin);
        router.addStrategy(address(stratA), 5000);
        router.addStrategy(address(stratB), 5000);

        address[] memory strats = new address[](2);
        strats[0] = address(stratA);
        strats[1] = address(stratB);
        uint256[] memory weights = new uint256[](2);
        weights[0] = 6000;
        weights[1] = 3000;

        vm.expectRevert(abi.encodeWithSelector(IStrategyRouter.InvalidWeights.selector, 9000));
        router.setWeights(strats, weights);
        vm.stopPrank();
    }

    function test_activeStrategyCount() public {
        vm.startPrank(admin);
        router.addStrategy(address(stratA), 5000);
        router.addStrategy(address(stratB), 5000);
        vm.stopPrank();

        assertEq(router.activeStrategyCount(), 2);
    }

    function test_totalDeployed_startsAtZero() public view {
        assertEq(router.totalDeployed(), 0);
    }

    function test_maxStrategies() public view {
        assertEq(router.maxStrategies(), 10);
    }
}
