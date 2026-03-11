// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "@openzeppelin/contracts/access/AccessControl.sol";

/// @title VaultAccessControl
/// @notice Role-based access control for vault operations
/// @dev Extends OpenZeppelin AccessControl with a role hierarchy:
///      ADMIN > GUARDIAN > STRATEGIST > KEEPER
///      Admin can grant/revoke all roles. Guardian can pause. Strategist can harvest.
///      Keeper can process queues and trigger compounds.
contract VaultAccessControl is AccessControl {
    // ─── Role Definitions ──────────────────────────────────────────────

    /// @notice Admin role — can configure vault, manage roles, deploy strategies
    bytes32 public constant ADMIN_ROLE = keccak256("ADMIN_ROLE");

    /// @notice Strategist role — can harvest, rebalance, manage strategy parameters
    bytes32 public constant STRATEGIST_ROLE = keccak256("STRATEGIST_ROLE");

    /// @notice Guardian role — can pause vault, trigger emergency actions
    bytes32 public constant GUARDIAN_ROLE = keccak256("GUARDIAN_ROLE");

    /// @notice Keeper role — can process queues, compound, trigger routine operations
    bytes32 public constant KEEPER_ROLE = keccak256("KEEPER_ROLE");

    // ─── Events ────────────────────────────────────────────────────────

    /// @notice Emitted when the vault is paused
    event VaultPaused(address indexed guardian);

    /// @notice Emitted when the vault is unpaused
    event VaultUnpaused(address indexed admin);

    /// @notice Emitted when a role is granted with reason
    event RoleGrantedWithReason(bytes32 indexed role, address indexed account, string reason);

    // ─── Errors ────────────────────────────────────────────────────────

    error OnlyAdmin();
    error OnlyStrategist();
    error OnlyGuardian();
    error OnlyKeeper();
    error OnlyAdminOrGuardian();
    error OnlyStrategistOrKeeper();
    error InvalidRoleAssignment();
    error CannotRenounceLastAdmin();

    // ─── State ─────────────────────────────────────────────────────────

    /// @notice Tracks number of admins (to prevent removing the last admin)
    uint256 private _adminCount;

    /// @notice Whether the vault is paused
    bool private _paused;

    // ─── Constructor ───────────────────────────────────────────────────

    constructor(address admin) {
        if (admin == address(0)) revert InvalidRoleAssignment();

        // Set up role hierarchy: ADMIN is the admin of all roles
        _setRoleAdmin(ADMIN_ROLE, ADMIN_ROLE);
        _setRoleAdmin(STRATEGIST_ROLE, ADMIN_ROLE);
        _setRoleAdmin(GUARDIAN_ROLE, ADMIN_ROLE);
        _setRoleAdmin(KEEPER_ROLE, ADMIN_ROLE);

        // Grant all roles to the initial admin
        _grantRole(ADMIN_ROLE, admin);
        _grantRole(DEFAULT_ADMIN_ROLE, admin);
        _adminCount = 1;
    }

    // ─── Modifiers ─────────────────────────────────────────────────────

    /// @notice Restricts to admin role
    modifier onlyAdmin() {
        if (!hasRole(ADMIN_ROLE, msg.sender)) revert OnlyAdmin();
        _;
    }

    /// @notice Restricts to strategist role
    modifier onlyStrategist() {
        if (!hasRole(STRATEGIST_ROLE, msg.sender) && !hasRole(ADMIN_ROLE, msg.sender)) {
            revert OnlyStrategist();
        }
        _;
    }

    /// @notice Restricts to guardian role
    modifier onlyGuardian() {
        if (!hasRole(GUARDIAN_ROLE, msg.sender) && !hasRole(ADMIN_ROLE, msg.sender)) {
            revert OnlyGuardian();
        }
        _;
    }

    /// @notice Restricts to keeper role
    modifier onlyKeeper() {
        if (
            !hasRole(KEEPER_ROLE, msg.sender) &&
            !hasRole(STRATEGIST_ROLE, msg.sender) &&
            !hasRole(ADMIN_ROLE, msg.sender)
        ) {
            revert OnlyKeeper();
        }
        _;
    }

    /// @notice Restricts to admin or guardian
    modifier onlyAdminOrGuardian() {
        if (!hasRole(ADMIN_ROLE, msg.sender) && !hasRole(GUARDIAN_ROLE, msg.sender)) {
            revert OnlyAdminOrGuardian();
        }
        _;
    }

    /// @notice Restricts to strategist or keeper
    modifier onlyStrategistOrKeeper() {
        if (
            !hasRole(STRATEGIST_ROLE, msg.sender) &&
            !hasRole(KEEPER_ROLE, msg.sender) &&
            !hasRole(ADMIN_ROLE, msg.sender)
        ) {
            revert OnlyStrategistOrKeeper();
        }
        _;
    }

    /// @notice Ensures vault is not paused
    modifier whenNotPaused() {
        require(!_paused, "Vault is paused");
        _;
    }

    /// @notice Ensures vault is paused
    modifier whenPaused() {
        require(_paused, "Vault is not paused");
        _;
    }

    // ─── Pause Functions ───────────────────────────────────────────────

    /// @notice Pauses the vault — callable by guardian or admin
    function pause() external onlyAdminOrGuardian {
        _paused = true;
        emit VaultPaused(msg.sender);
    }

    /// @notice Unpauses the vault — callable only by admin
    function unpause() external onlyAdmin {
        _paused = false;
        emit VaultUnpaused(msg.sender);
    }

    /// @notice Returns whether the vault is paused
    function paused() public view returns (bool) {
        return _paused;
    }

    // ─── Role Management ───────────────────────────────────────────────

    /// @notice Grants a role with a reason string for audit trail
    /// @param role The role to grant
    /// @param account The account to grant the role to
    /// @param reason The reason for granting the role
    function grantRoleWithReason(
        bytes32 role,
        address account,
        string calldata reason
    ) external onlyAdmin {
        if (account == address(0)) revert InvalidRoleAssignment();
        _grantRole(role, account);

        if (role == ADMIN_ROLE) {
            _adminCount++;
        }

        emit RoleGrantedWithReason(role, account, reason);
    }

    /// @notice Override to track admin count on role revocation
    function revokeRole(bytes32 role, address account)
        public
        override
        onlyRole(getRoleAdmin(role))
    {
        if (role == ADMIN_ROLE) {
            if (_adminCount <= 1) revert CannotRenounceLastAdmin();
            _adminCount--;
        }
        _revokeRole(role, account);
    }

    /// @notice Override to prevent renouncing the last admin
    function renounceRole(bytes32 role, address callerConfirmation)
        public
        override
    {
        if (role == ADMIN_ROLE) {
            if (_adminCount <= 1) revert CannotRenounceLastAdmin();
            _adminCount--;
        }
        super.renounceRole(role, callerConfirmation);
    }

    // ─── View Functions ────────────────────────────────────────────────

    /// @notice Returns the number of admins
    function adminCount() external view returns (uint256) {
        return _adminCount;
    }

    /// @notice Checks if an account has any privileged role
    function hasAnyRole(address account) external view returns (bool) {
        return hasRole(ADMIN_ROLE, account) ||
               hasRole(STRATEGIST_ROLE, account) ||
               hasRole(GUARDIAN_ROLE, account) ||
               hasRole(KEEPER_ROLE, account);
    }

    /// @notice Returns all roles held by an account
    function getRoles(address account) external view returns (
        bool isAdmin,
        bool isStrategist,
        bool isGuardian,
        bool isKeeper
    ) {
        isAdmin = hasRole(ADMIN_ROLE, account);
        isStrategist = hasRole(STRATEGIST_ROLE, account);
        isGuardian = hasRole(GUARDIAN_ROLE, account);
        isKeeper = hasRole(KEEPER_ROLE, account);
    }
}
