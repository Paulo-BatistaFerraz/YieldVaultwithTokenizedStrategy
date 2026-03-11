// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title GuardianMultisig
/// @notice Lightweight M-of-N multisig for guardian emergency actions
/// @dev Custom implementation — no external dependencies. Supports up to 10 guardians
///      with a configurable confirmation threshold (minimum 2).
contract GuardianMultisig {
    // ─── Constants ─────────────────────────────────────────────────────

    uint256 public constant MAX_GUARDIANS = 10;
    uint256 public constant MIN_THRESHOLD = 2;

    // ─── Structs ───────────────────────────────────────────────────────

    struct Action {
        address target;
        uint256 value;
        bytes data;
        uint256 confirmations;
        bool executed;
        uint256 submittedAt;
        address submittedBy;
    }

    // ─── State ─────────────────────────────────────────────────────────

    /// @notice List of guardian addresses
    address[] public guardians;

    /// @notice Whether an address is a guardian
    mapping(address => bool) public isGuardian;

    /// @notice Required number of confirmations
    uint256 public threshold;

    /// @notice Next action ID
    uint256 public nextActionId;

    /// @notice Actions storage
    mapping(uint256 => Action) public actions;

    /// @notice Confirmations: actionId => guardian => confirmed
    mapping(uint256 => mapping(address => bool)) public confirmations;

    /// @notice Action expiry duration (default 7 days)
    uint256 public actionExpiry;

    // ─── Events ────────────────────────────────────────────────────────

    event ActionSubmitted(
        uint256 indexed actionId,
        address indexed submitter,
        address target,
        bytes data
    );

    event ActionConfirmed(uint256 indexed actionId, address indexed guardian);
    event ConfirmationRevoked(uint256 indexed actionId, address indexed guardian);
    event ActionExecuted(uint256 indexed actionId, address indexed target, bytes returnData);
    event GuardianAdded(address indexed guardian);
    event GuardianRemoved(address indexed guardian);
    event ThresholdChanged(uint256 oldThreshold, uint256 newThreshold);

    // ─── Errors ────────────────────────────────────────────────────────

    error NotGuardian();
    error GuardianAlreadyExists(address guardian);
    error GuardianDoesNotExist(address guardian);
    error TooManyGuardians(uint256 count, uint256 max);
    error ThresholdTooLow(uint256 threshold, uint256 min);
    error ThresholdExceedsGuardians(uint256 threshold, uint256 guardianCount);
    error ActionDoesNotExist(uint256 actionId);
    error ActionAlreadyExecuted(uint256 actionId);
    error ActionExpired(uint256 actionId);
    error AlreadyConfirmed(uint256 actionId, address guardian);
    error NotConfirmed(uint256 actionId, address guardian);
    error InsufficientConfirmations(uint256 actionId, uint256 current, uint256 required);
    error ExecutionFailed(uint256 actionId, bytes returnData);
    error InvalidAddress();
    error InvalidThreshold();

    // ─── Constructor ───────────────────────────────────────────────────

    constructor(address[] memory guardians_, uint256 threshold_) {
        require(guardians_.length >= MIN_THRESHOLD, "Need at least 2 guardians");
        require(guardians_.length <= MAX_GUARDIANS, "Too many guardians");
        require(threshold_ >= MIN_THRESHOLD, "Threshold too low");
        require(threshold_ <= guardians_.length, "Threshold > guardians");

        for (uint256 i = 0; i < guardians_.length; i++) {
            address g = guardians_[i];
            require(g != address(0), "Zero guardian");
            require(!isGuardian[g], "Duplicate guardian");

            isGuardian[g] = true;
            guardians.push(g);
        }

        threshold = threshold_;
        actionExpiry = 7 days;
    }

    // ─── Modifiers ─────────────────────────────────────────────────────

    modifier onlyGuardian() {
        if (!isGuardian[msg.sender]) revert NotGuardian();
        _;
    }

    modifier actionExists(uint256 actionId) {
        if (actions[actionId].target == address(0)) revert ActionDoesNotExist(actionId);
        _;
    }

    modifier notExecuted(uint256 actionId) {
        if (actions[actionId].executed) revert ActionAlreadyExecuted(actionId);
        _;
    }

    modifier notExpired(uint256 actionId) {
        if (block.timestamp > actions[actionId].submittedAt + actionExpiry) {
            revert ActionExpired(actionId);
        }
        _;
    }

    // ─── Core Functions ────────────────────────────────────────────────

    /// @notice Submits a new action for guardian approval
    /// @param target The contract to call
    /// @param data The encoded function call
    /// @return actionId The ID of the submitted action
    function submitAction(
        address target,
        uint256 value,
        bytes calldata data
    ) external onlyGuardian returns (uint256 actionId) {
        if (target == address(0)) revert InvalidAddress();

        actionId = nextActionId++;

        actions[actionId] = Action({
            target: target,
            value: value,
            data: data,
            confirmations: 1, // Submitter auto-confirms
            executed: false,
            submittedAt: block.timestamp,
            submittedBy: msg.sender
        });

        confirmations[actionId][msg.sender] = true;

        emit ActionSubmitted(actionId, msg.sender, target, data);
        emit ActionConfirmed(actionId, msg.sender);

        // Auto-execute if threshold already met (e.g., threshold = 1)
        if (actions[actionId].confirmations >= threshold) {
            _executeAction(actionId);
        }
    }

    /// @notice Confirms an action
    /// @param actionId The action to confirm
    function confirmAction(uint256 actionId)
        external
        onlyGuardian
        actionExists(actionId)
        notExecuted(actionId)
        notExpired(actionId)
    {
        if (confirmations[actionId][msg.sender]) {
            revert AlreadyConfirmed(actionId, msg.sender);
        }

        confirmations[actionId][msg.sender] = true;
        actions[actionId].confirmations++;

        emit ActionConfirmed(actionId, msg.sender);

        // Auto-execute when threshold reached
        if (actions[actionId].confirmations >= threshold) {
            _executeAction(actionId);
        }
    }

    /// @notice Revokes a previously given confirmation
    /// @param actionId The action to revoke confirmation from
    function revokeConfirmation(uint256 actionId)
        external
        onlyGuardian
        actionExists(actionId)
        notExecuted(actionId)
    {
        if (!confirmations[actionId][msg.sender]) {
            revert NotConfirmed(actionId, msg.sender);
        }

        confirmations[actionId][msg.sender] = false;
        actions[actionId].confirmations--;

        emit ConfirmationRevoked(actionId, msg.sender);
    }

    /// @notice Forces execution of a fully confirmed action (in case auto-execute didn't trigger)
    function executeAction(uint256 actionId)
        external
        onlyGuardian
        actionExists(actionId)
        notExecuted(actionId)
        notExpired(actionId)
    {
        if (actions[actionId].confirmations < threshold) {
            revert InsufficientConfirmations(
                actionId,
                actions[actionId].confirmations,
                threshold
            );
        }

        _executeAction(actionId);
    }

    // ─── Guardian Management ───────────────────────────────────────────

    /// @notice Adds a new guardian — requires multisig approval (call via submitAction)
    function addGuardian(address guardian) external {
        // Can only be called via multisig (msg.sender == address(this))
        require(msg.sender == address(this), "Only via multisig");
        if (guardian == address(0)) revert InvalidAddress();
        if (isGuardian[guardian]) revert GuardianAlreadyExists(guardian);
        if (guardians.length >= MAX_GUARDIANS) {
            revert TooManyGuardians(guardians.length + 1, MAX_GUARDIANS);
        }

        isGuardian[guardian] = true;
        guardians.push(guardian);

        emit GuardianAdded(guardian);
    }

    /// @notice Removes a guardian — requires multisig approval
    function removeGuardian(address guardian) external {
        require(msg.sender == address(this), "Only via multisig");
        if (!isGuardian[guardian]) revert GuardianDoesNotExist(guardian);

        // Ensure we don't go below threshold
        if (guardians.length - 1 < threshold) {
            revert ThresholdExceedsGuardians(threshold, guardians.length - 1);
        }

        isGuardian[guardian] = false;

        // Remove from array
        for (uint256 i = 0; i < guardians.length; i++) {
            if (guardians[i] == guardian) {
                guardians[i] = guardians[guardians.length - 1];
                guardians.pop();
                break;
            }
        }

        emit GuardianRemoved(guardian);
    }

    /// @notice Changes the threshold — requires multisig approval
    function changeThreshold(uint256 newThreshold) external {
        require(msg.sender == address(this), "Only via multisig");
        if (newThreshold < MIN_THRESHOLD) revert ThresholdTooLow(newThreshold, MIN_THRESHOLD);
        if (newThreshold > guardians.length) {
            revert ThresholdExceedsGuardians(newThreshold, guardians.length);
        }

        uint256 old = threshold;
        threshold = newThreshold;

        emit ThresholdChanged(old, newThreshold);
    }

    /// @notice Sets the action expiry duration — requires multisig
    function setActionExpiry(uint256 newExpiry) external {
        require(msg.sender == address(this), "Only via multisig");
        actionExpiry = newExpiry;
    }

    // ─── View Functions ────────────────────────────────────────────────

    /// @notice Returns all guardian addresses
    function getGuardians() external view returns (address[] memory) {
        return guardians;
    }

    /// @notice Returns the number of guardians
    function guardianCount() external view returns (uint256) {
        return guardians.length;
    }

    /// @notice Returns action details
    function getAction(uint256 actionId) external view returns (Action memory) {
        return actions[actionId];
    }

    /// @notice Returns whether a guardian has confirmed an action
    function hasConfirmed(uint256 actionId, address guardian) external view returns (bool) {
        return confirmations[actionId][guardian];
    }

    /// @notice Returns the confirmation count for an action
    function getConfirmationCount(uint256 actionId) external view returns (uint256) {
        return actions[actionId].confirmations;
    }

    /// @notice Returns whether an action is ready to execute
    function isActionReady(uint256 actionId) external view returns (bool) {
        Action storage action = actions[actionId];
        return !action.executed &&
               action.target != address(0) &&
               action.confirmations >= threshold &&
               block.timestamp <= action.submittedAt + actionExpiry;
    }

    // ─── Internal Functions ────────────────────────────────────────────

    function _executeAction(uint256 actionId) internal {
        Action storage action = actions[actionId];
        action.executed = true;

        (bool success, bytes memory returnData) = action.target.call{value: action.value}(action.data);
        if (!success) revert ExecutionFailed(actionId, returnData);

        emit ActionExecuted(actionId, action.target, returnData);
    }

    /// @notice Allows receiving ETH
    receive() external payable {}
}
