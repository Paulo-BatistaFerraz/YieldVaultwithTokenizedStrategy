// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "../../src/governance/VaultGovernor.sol";
import "../mocks/MockERC20.sol";

contract VaultGovernorTest is Test {
    VaultGovernor public governor;
    MockERC20 public vaultToken;

    address public admin = address(1);
    address public alice = address(2);
    address public bob = address(3);

    // Target for proposals
    Counter public counter;

    function setUp() public {
        vaultToken = new MockERC20("vShares", "vShares", 18);
        counter = new Counter();
        governor = new VaultGovernor(address(vaultToken), address(0), admin);

        // Give alice and bob voting power
        vaultToken.mint(alice, 10_000e18);
        vaultToken.mint(bob, 5_000e18);
        vaultToken.mint(admin, 1_000e18);
    }

    function test_propose() public {
        address[] memory targets = new address[](1);
        targets[0] = address(counter);
        uint256[] memory values = new uint256[](1);
        bytes[] memory calldatas = new bytes[](1);
        calldatas[0] = abi.encodeWithSignature("increment()");

        vm.prank(alice);
        uint256 proposalId = governor.propose(targets, values, calldatas, "Increment counter");

        assertEq(proposalId, 1);
        assertEq(uint(governor.state(proposalId)), uint(VaultGovernor.ProposalState.Pending));
    }

    function test_propose_belowThreshold_reverts() public {
        address noTokens = address(99);

        address[] memory targets = new address[](1);
        targets[0] = address(counter);
        uint256[] memory values = new uint256[](1);
        bytes[] memory calldatas = new bytes[](1);
        calldatas[0] = abi.encodeWithSignature("increment()");

        vm.expectRevert();
        vm.prank(noTokens);
        governor.propose(targets, values, calldatas, "Should fail");
    }

    function test_castVote() public {
        address[] memory targets = new address[](1);
        targets[0] = address(counter);
        uint256[] memory values = new uint256[](1);
        bytes[] memory calldatas = new bytes[](1);
        calldatas[0] = abi.encodeWithSignature("increment()");

        vm.prank(alice);
        uint256 proposalId = governor.propose(targets, values, calldatas, "Test");

        // Advance past voting delay
        vm.roll(block.number + governor.votingDelay() + 1);

        vm.prank(alice);
        governor.castVote(proposalId, VaultGovernor.VoteType.For);

        VaultGovernor.Receipt memory receipt = governor.getReceipt(proposalId, alice);
        assertTrue(receipt.hasVoted);
        assertEq(receipt.votes, 10_000e18);
    }

    function test_castVote_alreadyVoted_reverts() public {
        address[] memory targets = new address[](1);
        targets[0] = address(counter);
        uint256[] memory values = new uint256[](1);
        bytes[] memory calldatas = new bytes[](1);
        calldatas[0] = abi.encodeWithSignature("increment()");

        vm.prank(alice);
        uint256 proposalId = governor.propose(targets, values, calldatas, "Test");

        vm.roll(block.number + governor.votingDelay() + 1);

        vm.prank(alice);
        governor.castVote(proposalId, VaultGovernor.VoteType.For);

        vm.expectRevert(abi.encodeWithSelector(
            VaultGovernor.AlreadyVoted.selector, proposalId, alice
        ));
        vm.prank(alice);
        governor.castVote(proposalId, VaultGovernor.VoteType.Against);
    }

    function test_cancel() public {
        address[] memory targets = new address[](1);
        targets[0] = address(counter);
        uint256[] memory values = new uint256[](1);
        bytes[] memory calldatas = new bytes[](1);
        calldatas[0] = abi.encodeWithSignature("increment()");

        vm.prank(alice);
        uint256 proposalId = governor.propose(targets, values, calldatas, "Test");

        vm.prank(alice);
        governor.cancel(proposalId);

        assertEq(uint(governor.state(proposalId)), uint(VaultGovernor.ProposalState.Cancelled));
    }

    function test_quorum() public view {
        // 4% of total supply (16000e18) = 640e18
        uint256 q = governor.quorum();
        assertEq(q, 640e18);
    }

    function test_proposalThreshold() public view {
        // 1% of total supply = 160e18
        uint256 t = governor.proposalThreshold();
        assertEq(t, 160e18);
    }

    function test_getVotes() public view {
        assertEq(governor.getVotes(alice), 10_000e18);
    }
}

contract Counter {
    uint256 public count;
    function increment() external { count++; }
}
