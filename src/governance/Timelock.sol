// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title Timelock
/// @notice Time-delayed execution of governance actions
/// @dev All vault configuration changes route through the timelock. Actions are scheduled
///      with a minimum delay and can only be executed after the delay expires.
contract Timelock {
    // ─── Constants ─────────────────────────────────────────────────────

    /// @notice Minimum configurable delay: 12 hours
    uint256 public constant MIN_DELAY = 12 hours;

    /// @notice Maximum configurable delay: 30 days
    uint256 public constant MAX_DELAY = 30 days;

    /// @notice Grace period after which a queued action expires: 14 days
    uint256 public constant GRACE_PERIOD = 14 days;

    // ─── State ─────────────────────────────────────────────────────────

    /// @notice Admin who can schedule/execute actions
    address public admin;

    /// @notice Pending admin (for two-step admin transfer)
    address public pendingAdmin;

    /// @notice Guardian who can cancel actions
    address public guardian;

    /// @notice Current delay for action execution
    uint256 public delay;

    /// @notice Queued action timestamps: actionId => timestamp
    mapping(bytes32 => uint256) public queuedActions;

    /// @notice Whether an action has been executed
    mapping(bytes32 => bool) public executedActions;

    // ─── Events ────────────────────────────────────────────────────────

    event ActionScheduled(
        bytes32 indexed actionId,
        address indexed target,
        uint256 value,
        bytes data,
        uint256 eta
    );

    event ActionExecuted(
        bytes32 indexed actionId,
        address indexed target,
        uint256 value,
        bytes data
    );

    event ActionCancelled(bytes32 indexed actionId);
    event DelayUpdated(uint256 oldDelay, uint256 newDelay);
    event AdminTransferInitiated(address indexed currentAdmin, address indexed pendingAdmin);
    event AdminTransferCompleted(address indexed oldAdmin, address indexed newAdmin);
    event GuardianUpdated(address indexed oldGuardian, address indexed newGuardian);

    // ─── Errors ────────────────────────────────────────────────────────

    error OnlyAdmin();
    error OnlyGuardian();
    error OnlyPendingAdmin();
    error OnlyAdminOrGuardian();
    error InvalidDelay(uint256 delay, uint256 min, uint256 max);
    error ActionNotQueued(bytes32 actionId);
    error ActionAlreadyQueued(bytes32 actionId);
    error ActionAlreadyExecuted(bytes32 actionId);
    error TimelockNotReached(bytes32 actionId, uint256 eta, uint256 currentTime);
    error ActionExpired(bytes32 actionId, uint256 expiresAt);
    error ExecutionFailed(bytes32 actionId, bytes returnData);
    error InvalidAddress();

    // ─── Constructor ───────────────────────────────────────────────────

    constructor(address admin_, address guardian_, uint256 delay_) {
        if (admin_ == address(0)) revert InvalidAddress();
        if (delay_ < MIN_DELAY || delay_ > MAX_DELAY) {
            revert InvalidDelay(delay_, MIN_DELAY, MAX_DELAY);
        }

        admin = admin_;
        guardian = guardian_;
        delay = delay_;
    }

    // ─── Modifiers ─────────────────────────────────────────────────────

    modifier onlyAdmin() {
        if (msg.sender != admin) revert OnlyAdmin();
        _;
    }

    modifier onlyAdminOrGuardian() {
        if (msg.sender != admin && msg.sender != guardian) revert OnlyAdminOrGuardian();
        _;
    }

    // ─── Core Functions ────────────────────────────────────────────────

    /// @notice Schedules an action for future execution
    /// @param target The contract to call
    /// @param value The ETH value to send
    /// @param data The calldata to execute
    /// @param salt A unique salt for creating the action ID
    /// @return actionId The unique identifier for this action
    function schedule(
        address target,
        uint256 value,
        bytes calldata data,
        bytes32 salt
    ) external onlyAdmin returns (bytes32 actionId) {
        actionId = _computeActionId(target, value, data, salt);

        if (queuedActions[actionId] != 0) revert ActionAlreadyQueued(actionId);
        if (executedActions[actionId]) revert ActionAlreadyExecuted(actionId);

        uint256 eta = block.timestamp + delay;
        queuedActions[actionId] = eta;

        emit ActionScheduled(actionId, target, value, data, eta);
    }

    /// @notice Schedules multiple actions as a batch
    /// @param targets The contracts to call
    /// @param values The ETH values to send
    /// @param datas The calldatas to execute
    /// @param salt A unique salt
    /// @return actionId The batch action ID
    function scheduleBatch(
        address[] calldata targets,
        uint256[] calldata values,
        bytes[] calldata datas,
        bytes32 salt
    ) external onlyAdmin returns (bytes32 actionId) {
        require(
            targets.length == values.length && values.length == datas.length,
            "Length mismatch"
        );

        actionId = _computeBatchActionId(targets, values, datas, salt);

        if (queuedActions[actionId] != 0) revert ActionAlreadyQueued(actionId);
        if (executedActions[actionId]) revert ActionAlreadyExecuted(actionId);

        uint256 eta = block.timestamp + delay;
        queuedActions[actionId] = eta;

        for (uint256 i = 0; i < targets.length; i++) {
            emit ActionScheduled(actionId, targets[i], values[i], datas[i], eta);
        }
    }

    /// @notice Executes a scheduled action after the delay has passed
    /// @param target The contract to call
    /// @param value The ETH value to send
    /// @param data The calldata to execute
    /// @param salt The salt used when scheduling
    function execute(
        address target,
        uint256 value,
        bytes calldata data,
        bytes32 salt
    ) external payable onlyAdmin {
        bytes32 actionId = _computeActionId(target, value, data, salt);
        _validateExecution(actionId);

        executedActions[actionId] = true;
        queuedActions[actionId] = 0;

        (bool success, bytes memory returnData) = target.call{value: value}(data);
        if (!success) revert ExecutionFailed(actionId, returnData);

        emit ActionExecuted(actionId, target, value, data);
    }

    /// @notice Executes a batch of scheduled actions
    function executeBatch(
        address[] calldata targets,
        uint256[] calldata values,
        bytes[] calldata datas,
        bytes32 salt
    ) external payable onlyAdmin {
        bytes32 actionId = _computeBatchActionId(targets, values, datas, salt);
        _validateExecution(actionId);

        executedActions[actionId] = true;
        queuedActions[actionId] = 0;

        for (uint256 i = 0; i < targets.length; i++) {
            (bool success, bytes memory returnData) = targets[i].call{value: values[i]}(datas[i]);
            if (!success) revert ExecutionFailed(actionId, returnData);

            emit ActionExecuted(actionId, targets[i], values[i], datas[i]);
        }
    }

    /// @notice Cancels a scheduled action
    /// @param actionId The action to cancel
    function cancel(bytes32 actionId) external onlyAdminOrGuardian {
        if (queuedActions[actionId] == 0) revert ActionNotQueued(actionId);

        queuedActions[actionId] = 0;
        emit ActionCancelled(actionId);
    }

    // ─── Admin Functions ───────────────────────────────────────────────

    /// @notice Updates the delay period
    function setDelay(uint256 newDelay) external onlyAdmin {
        if (newDelay < MIN_DELAY || newDelay > MAX_DELAY) {
            revert InvalidDelay(newDelay, MIN_DELAY, MAX_DELAY);
        }
        uint256 oldDelay = delay;
        delay = newDelay;
        emit DelayUpdated(oldDelay, newDelay);
    }

    /// @notice Initiates admin transfer (two-step)
    function transferAdmin(address newAdmin) external onlyAdmin {
        if (newAdmin == address(0)) revert InvalidAddress();
        pendingAdmin = newAdmin;
        emit AdminTransferInitiated(admin, newAdmin);
    }

    /// @notice Completes admin transfer
    function acceptAdmin() external {
        if (msg.sender != pendingAdmin) revert OnlyPendingAdmin();
        address oldAdmin = admin;
        admin = pendingAdmin;
        pendingAdmin = address(0);
        emit AdminTransferCompleted(oldAdmin, admin);
    }

    /// @notice Updates the guardian address
    function setGuardian(address newGuardian) external onlyAdmin {
        address old = guardian;
        guardian = newGuardian;
        emit GuardianUpdated(old, newGuardian);
    }

    // ─── View Functions ────────────────────────────────────────────────

    /// @notice Returns the ETA for a queued action
    function getTimestamp(bytes32 actionId) external view returns (uint256) {
        return queuedActions[actionId];
    }

    /// @notice Returns whether an action is queued
    function isQueued(bytes32 actionId) external view returns (bool) {
        return queuedActions[actionId] > 0;
    }

    /// @notice Returns whether an action is ready to execute
    function isReady(bytes32 actionId) external view returns (bool) {
        uint256 eta = queuedActions[actionId];
        return eta > 0 && block.timestamp >= eta && block.timestamp <= eta + GRACE_PERIOD;
    }

    /// @notice Computes the action ID for a given action
    function computeActionId(
        address target,
        uint256 value,
        bytes calldata data,
        bytes32 salt
    ) external pure returns (bytes32) {
        return _computeActionId(target, value, data, salt);
    }

    // ─── Internal Functions ────────────────────────────────────────────

    function _validateExecution(bytes32 actionId) internal view {
        uint256 eta = queuedActions[actionId];
        if (eta == 0) revert ActionNotQueued(actionId);
        if (block.timestamp < eta) revert TimelockNotReached(actionId, eta, block.timestamp);
        if (block.timestamp > eta + GRACE_PERIOD) revert ActionExpired(actionId, eta + GRACE_PERIOD);
    }

    function _computeActionId(
        address target,
        uint256 value,
        bytes calldata data,
        bytes32 salt
    ) internal pure returns (bytes32) {
        return keccak256(abi.encode(target, value, data, salt));
    }

    function _computeBatchActionId(
        address[] calldata targets,
        uint256[] calldata values,
        bytes[] calldata datas,
        bytes32 salt
    ) internal pure returns (bytes32) {
        return keccak256(abi.encode(targets, values, datas, salt));
    }

    /// @notice Allows receiving ETH for execution
    receive() external payable {}
}
