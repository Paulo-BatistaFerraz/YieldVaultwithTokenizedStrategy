// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "@openzeppelin/contracts/token/ERC20/IERC20.sol";

/// @title VaultGovernor
/// @notice Proposal-based governance system for vault configuration changes
/// @dev Uses vault share tokens for vote-weighted governance. Proposals go through:
///      Pending -> Active -> Succeeded/Defeated -> Queued -> Executed
contract VaultGovernor {
    // ─── Enums ─────────────────────────────────────────────────────────

    enum ProposalState {
        Pending,     // Waiting for voting delay
        Active,      // Voting is open
        Cancelled,   // Cancelled by proposer
        Defeated,    // Did not reach quorum or majority voted against
        Succeeded,   // Quorum met and majority voted for
        Queued,      // Queued in timelock
        Executed,    // Successfully executed
        Expired      // Queued but not executed within grace period
    }

    enum VoteType {
        Against,
        For,
        Abstain
    }

    // ─── Structs ───────────────────────────────────────────────────────

    struct Proposal {
        uint256 id;
        address proposer;
        address[] targets;
        uint256[] values;
        bytes[] calldatas;
        string description;
        uint256 startBlock;
        uint256 endBlock;
        uint256 forVotes;
        uint256 againstVotes;
        uint256 abstainVotes;
        bool cancelled;
        bool executed;
        uint256 eta;          // Execution time (after timelock)
    }

    struct Receipt {
        bool hasVoted;
        VoteType voteType;
        uint256 votes;
    }

    // ─── Constants ─────────────────────────────────────────────────────

    /// @notice Minimum voting delay: ~1 day (in blocks, assuming 12s blocks)
    uint256 public constant MIN_VOTING_DELAY = 7200;

    /// @notice Default voting period: ~3 days
    uint256 public constant DEFAULT_VOTING_PERIOD = 21600;

    /// @notice Quorum: 4% of total supply
    uint256 public constant QUORUM_BPS = 400;

    /// @notice Proposal threshold: 1% of total supply to propose
    uint256 public constant PROPOSAL_THRESHOLD_BPS = 100;

    /// @notice Execution grace period after queuing (7 days in blocks)
    uint256 public constant GRACE_PERIOD = 50400;

    // ─── State ─────────────────────────────────────────────────────────

    /// @notice The vault share token used for voting
    IERC20 public vaultToken;

    /// @notice The timelock contract for delayed execution
    address public timelock;

    /// @notice Admin who can configure governance parameters
    address public admin;

    /// @notice Voting delay in blocks
    uint256 public votingDelay;

    /// @notice Voting period in blocks
    uint256 public votingPeriod;

    /// @notice Next proposal ID
    uint256 public proposalCount;

    /// @notice All proposals
    mapping(uint256 => Proposal) public proposals;

    /// @notice Vote receipts: proposalId => voter => Receipt
    mapping(uint256 => mapping(address => Receipt)) public receipts;

    /// @notice Latest proposal ID per proposer
    mapping(address => uint256) public latestProposalIds;

    // ─── Events ────────────────────────────────────────────────────────

    event ProposalCreated(
        uint256 indexed id,
        address indexed proposer,
        address[] targets,
        uint256[] values,
        bytes[] calldatas,
        string description,
        uint256 startBlock,
        uint256 endBlock
    );

    event VoteCast(
        address indexed voter,
        uint256 indexed proposalId,
        VoteType voteType,
        uint256 votes,
        string reason
    );

    event ProposalCancelled(uint256 indexed id);
    event ProposalQueued(uint256 indexed id, uint256 eta);
    event ProposalExecuted(uint256 indexed id);

    // ─── Errors ────────────────────────────────────────────────────────

    error BelowProposalThreshold(uint256 votes, uint256 threshold);
    error InvalidProposal();
    error ProposalNotActive(uint256 proposalId, ProposalState state);
    error AlreadyVoted(uint256 proposalId, address voter);
    error ProposalNotSucceeded(uint256 proposalId);
    error ProposalNotQueued(uint256 proposalId);
    error TimelockNotReached(uint256 proposalId, uint256 eta);
    error ProposalExpired(uint256 proposalId);
    error NotProposerOrAdmin(address caller);
    error OnlyAdmin();
    error ExecutionFailed(uint256 index, bytes returnData);

    // ─── Constructor ───────────────────────────────────────────────────

    constructor(address vaultToken_, address timelock_, address admin_) {
        vaultToken = IERC20(vaultToken_);
        timelock = timelock_;
        admin = admin_;
        votingDelay = MIN_VOTING_DELAY;
        votingPeriod = DEFAULT_VOTING_PERIOD;
    }

    // ─── Core Functions ────────────────────────────────────────────────

    /// @notice Creates a new proposal
    /// @param targets The addresses of contracts to call
    /// @param values The ETH values to send with each call
    /// @param calldatas The encoded function calls
    /// @param description A human-readable description
    /// @return proposalId The ID of the new proposal
    function propose(
        address[] memory targets,
        uint256[] memory values,
        bytes[] memory calldatas,
        string memory description
    ) external returns (uint256 proposalId) {
        uint256 proposerVotes = vaultToken.balanceOf(msg.sender);
        uint256 threshold = _proposalThreshold();

        if (proposerVotes < threshold) {
            revert BelowProposalThreshold(proposerVotes, threshold);
        }

        if (
            targets.length == 0 ||
            targets.length != values.length ||
            targets.length != calldatas.length
        ) {
            revert InvalidProposal();
        }

        proposalId = ++proposalCount;
        uint256 startBlock = block.number + votingDelay;
        uint256 endBlock = startBlock + votingPeriod;

        Proposal storage proposal = proposals[proposalId];
        proposal.id = proposalId;
        proposal.proposer = msg.sender;
        proposal.targets = targets;
        proposal.values = values;
        proposal.calldatas = calldatas;
        proposal.description = description;
        proposal.startBlock = startBlock;
        proposal.endBlock = endBlock;

        latestProposalIds[msg.sender] = proposalId;

        emit ProposalCreated(
            proposalId,
            msg.sender,
            targets,
            values,
            calldatas,
            description,
            startBlock,
            endBlock
        );
    }

    /// @notice Casts a vote on a proposal
    /// @param proposalId The proposal to vote on
    /// @param voteType The vote type (For, Against, Abstain)
    function castVote(uint256 proposalId, VoteType voteType) external {
        _castVote(msg.sender, proposalId, voteType, "");
    }

    /// @notice Casts a vote with a reason string
    function castVoteWithReason(
        uint256 proposalId,
        VoteType voteType,
        string calldata reason
    ) external {
        _castVote(msg.sender, proposalId, voteType, reason);
    }

    /// @notice Queues a succeeded proposal in the timelock
    /// @param proposalId The proposal to queue
    function queue(uint256 proposalId) external {
        ProposalState currentState = state(proposalId);
        if (currentState != ProposalState.Succeeded) {
            revert ProposalNotSucceeded(proposalId);
        }

        Proposal storage proposal = proposals[proposalId];
        proposal.eta = block.timestamp + 2 days; // Timelock delay

        emit ProposalQueued(proposalId, proposal.eta);
    }

    /// @notice Executes a queued proposal after timelock delay
    /// @param proposalId The proposal to execute
    function execute(uint256 proposalId) external payable {
        ProposalState currentState = state(proposalId);
        if (currentState != ProposalState.Queued) {
            revert ProposalNotQueued(proposalId);
        }

        Proposal storage proposal = proposals[proposalId];

        if (block.timestamp < proposal.eta) {
            revert TimelockNotReached(proposalId, proposal.eta);
        }

        if (block.timestamp > proposal.eta + GRACE_PERIOD * 12) {
            // Convert blocks to seconds (12s per block)
            revert ProposalExpired(proposalId);
        }

        proposal.executed = true;

        // Execute all calls
        for (uint256 i = 0; i < proposal.targets.length; i++) {
            (bool success, bytes memory returnData) = proposal.targets[i].call{
                value: proposal.values[i]
            }(proposal.calldatas[i]);

            if (!success) {
                revert ExecutionFailed(i, returnData);
            }
        }

        emit ProposalExecuted(proposalId);
    }

    /// @notice Cancels a proposal — only proposer or admin can cancel
    function cancel(uint256 proposalId) external {
        Proposal storage proposal = proposals[proposalId];

        if (msg.sender != proposal.proposer && msg.sender != admin) {
            revert NotProposerOrAdmin(msg.sender);
        }

        ProposalState currentState = state(proposalId);
        require(
            currentState != ProposalState.Executed &&
            currentState != ProposalState.Cancelled,
            "Cannot cancel"
        );

        proposal.cancelled = true;

        emit ProposalCancelled(proposalId);
    }

    // ─── View Functions ────────────────────────────────────────────────

    /// @notice Returns the current state of a proposal
    function state(uint256 proposalId) public view returns (ProposalState) {
        Proposal storage proposal = proposals[proposalId];

        if (proposal.cancelled) return ProposalState.Cancelled;
        if (proposal.executed) return ProposalState.Executed;

        if (block.number < proposal.startBlock) return ProposalState.Pending;
        if (block.number <= proposal.endBlock) return ProposalState.Active;

        // Voting ended — check results
        uint256 quorum = _quorum();

        if (proposal.forVotes + proposal.abstainVotes < quorum) {
            return ProposalState.Defeated;
        }

        if (proposal.forVotes <= proposal.againstVotes) {
            return ProposalState.Defeated;
        }

        // Succeeded
        if (proposal.eta == 0) return ProposalState.Succeeded;

        // Queued
        if (block.timestamp < proposal.eta + GRACE_PERIOD * 12) {
            return ProposalState.Queued;
        }

        return ProposalState.Expired;
    }

    /// @notice Returns the vote receipt for a voter on a proposal
    function getReceipt(uint256 proposalId, address voter) external view returns (Receipt memory) {
        return receipts[proposalId][voter];
    }

    /// @notice Returns proposal details
    function getProposal(uint256 proposalId) external view returns (Proposal memory) {
        return proposals[proposalId];
    }

    /// @notice Returns the current quorum requirement
    function quorum() external view returns (uint256) {
        return _quorum();
    }

    /// @notice Returns the proposal threshold
    function proposalThreshold() external view returns (uint256) {
        return _proposalThreshold();
    }

    /// @notice Returns the number of votes for a voter at the current block
    function getVotes(address voter) external view returns (uint256) {
        return vaultToken.balanceOf(voter);
    }

    // ─── Admin Functions ───────────────────────────────────────────────

    /// @notice Sets the voting delay
    function setVotingDelay(uint256 newDelay) external {
        if (msg.sender != admin) revert OnlyAdmin();
        votingDelay = newDelay;
    }

    /// @notice Sets the voting period
    function setVotingPeriod(uint256 newPeriod) external {
        if (msg.sender != admin) revert OnlyAdmin();
        votingPeriod = newPeriod;
    }

    /// @notice Sets a new admin
    function setAdmin(address newAdmin) external {
        if (msg.sender != admin) revert OnlyAdmin();
        admin = newAdmin;
    }

    // ─── Internal Functions ────────────────────────────────────────────

    function _castVote(
        address voter,
        uint256 proposalId,
        VoteType voteType,
        string memory reason
    ) internal {
        ProposalState currentState = state(proposalId);
        if (currentState != ProposalState.Active) {
            revert ProposalNotActive(proposalId, currentState);
        }

        Receipt storage receipt = receipts[proposalId][voter];
        if (receipt.hasVoted) revert AlreadyVoted(proposalId, voter);

        uint256 votes = vaultToken.balanceOf(voter);

        receipt.hasVoted = true;
        receipt.voteType = voteType;
        receipt.votes = votes;

        Proposal storage proposal = proposals[proposalId];

        if (voteType == VoteType.For) {
            proposal.forVotes += votes;
        } else if (voteType == VoteType.Against) {
            proposal.againstVotes += votes;
        } else {
            proposal.abstainVotes += votes;
        }

        emit VoteCast(voter, proposalId, voteType, votes, reason);
    }

    function _quorum() internal view returns (uint256) {
        uint256 totalSupply = vaultToken.totalSupply();
        return (totalSupply * QUORUM_BPS) / 10_000;
    }

    function _proposalThreshold() internal view returns (uint256) {
        uint256 totalSupply = vaultToken.totalSupply();
        return (totalSupply * PROPOSAL_THRESHOLD_BPS) / 10_000;
    }
}
