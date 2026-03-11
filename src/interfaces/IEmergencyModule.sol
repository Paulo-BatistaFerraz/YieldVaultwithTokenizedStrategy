// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title IEmergencyModule
/// @notice Interface for emergency shutdown and recovery actions
/// @dev Enables guardians to freeze the vault and force-withdraw in crisis scenarios
interface IEmergencyModule {
    // ─── Enums ─────────────────────────────────────────────────────────

    enum EmergencyState {
        Normal,         // Normal operation
        Declared,       // Emergency declared, deposits paused
        Unwinding,      // Strategies being unwound
        Resolved        // Emergency resolved, normal operation restored
    }

    // ─── Events ────────────────────────────────────────────────────────

    /// @notice Emitted when an emergency is declared
    event EmergencyDeclared(address indexed guardian, uint256 timestamp);

    /// @notice Emitted when emergency is revoked and normal operations resume
    event EmergencyRevoked(address indexed revoker, uint256 timestamp);

    /// @notice Emitted when a force withdrawal from strategies occurs
    event ForceWithdrawExecuted(uint256 totalRecovered, uint256 totalLoss);

    /// @notice Emitted when a user performs an emergency withdrawal
    event EmergencyWithdrawal(address indexed user, uint256 shares, uint256 assets);

    /// @notice Emitted when emergency auto-revokes after timeout
    event EmergencyAutoRevoked(uint256 timestamp);

    // ─── Errors ────────────────────────────────────────────────────────

    /// @notice Thrown when emergency is already active
    error EmergencyAlreadyActive();

    /// @notice Thrown when no emergency is active
    error NoActiveEmergency();

    /// @notice Thrown when emergency cannot be revoked yet
    error EmergencyCannotBeRevoked();

    /// @notice Thrown when action is not allowed during emergency
    error ActionNotAllowedDuringEmergency();

    /// @notice Thrown when the auto-revoke timer has not expired
    error AutoRevokeTimerNotExpired();

    // ─── View Functions ────────────────────────────────────────────────

    /// @notice Returns the current emergency state
    function emergencyState() external view returns (EmergencyState);

    /// @notice Returns the timestamp when the emergency was declared
    function emergencyDeclaredAt() external view returns (uint256);

    /// @notice Returns the auto-revoke duration (default 72 hours)
    function autoRevokeDuration() external view returns (uint256);

    /// @notice Returns whether deposits are currently paused due to emergency
    function isDepositsPaused() external view returns (bool);

    /// @notice Returns the time remaining until auto-revoke, or 0 if not in emergency
    function timeUntilAutoRevoke() external view returns (uint256);

    // ─── Mutative Functions ────────────────────────────────────────────

    /// @notice Declares an emergency — pauses deposits, begins strategy unwinding
    function declareEmergency() external;

    /// @notice Force-withdraws all assets from all strategies back to vault
    /// @return totalRecovered The total assets recovered
    /// @return totalLoss The total loss incurred during forced withdrawal
    function forceWithdrawAll() external returns (uint256 totalRecovered, uint256 totalLoss);

    /// @notice Allows a user to emergency-withdraw their pro-rata share
    /// @param shares The shares to redeem
    /// @return assets The assets returned to the user
    function emergencyWithdraw(uint256 shares) external returns (uint256 assets);

    /// @notice Revokes the emergency and resumes normal operations
    function revokeEmergency() external;

    /// @notice Triggers auto-revoke if the timeout has passed
    function autoRevoke() external;
}
