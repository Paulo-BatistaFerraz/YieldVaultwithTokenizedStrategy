// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "@openzeppelin/contracts/interfaces/IERC4626.sol";

/// @title IERC4626Extended
/// @notice Extended ERC-4626 interface with additional view functions for vault introspection
/// @dev Extends the standard IERC-4626 with strategy, fee, and accounting views
interface IERC4626Extended is IERC4626 {
    // ─── Structs ───────────────────────────────────────────────────────

    struct VaultState {
        uint256 totalIdle;
        uint256 totalDebt;
        uint256 totalAssets;
        uint256 pricePerShare;
        uint256 lastHarvestTime;
        bool isShutdown;
    }

    // ─── Events ────────────────────────────────────────────────────────

    /// @notice Emitted when vault harvests strategy gains/losses
    event Harvested(address indexed strategy, uint256 gain, uint256 loss, uint256 feeShares);

    /// @notice Emitted when vault idle buffer percentage is updated
    event IdleBufferUpdated(uint256 oldBuffer, uint256 newBuffer);

    /// @notice Emitted when vault max total assets cap is updated
    event MaxTotalAssetsUpdated(uint256 oldMax, uint256 newMax);

    /// @notice Emitted when vault is shut down or resumed
    event VaultShutdownStatusChanged(bool isShutdown);

    /// @notice Emitted when the strategy router is updated
    event StrategyRouterUpdated(address indexed oldRouter, address indexed newRouter);

    // ─── Errors ────────────────────────────────────────────────────────

    /// @notice Thrown when deposit exceeds vault-wide cap
    error ExceedsMaxTotalAssets(uint256 requested, uint256 max);

    /// @notice Thrown when vault is in shutdown mode
    error VaultIsShutdown();

    /// @notice Thrown when a zero-amount operation is attempted
    error ZeroAmount();

    /// @notice Thrown when caller is not authorized
    error Unauthorized(address caller);

    /// @notice Thrown when an invalid address is provided
    error InvalidAddress();

    /// @notice Thrown when slippage tolerance is exceeded
    error SlippageExceeded(uint256 expected, uint256 actual);

    // ─── View Functions ────────────────────────────────────────────────

    /// @notice Returns the total amount of assets held idle in the vault (not deployed)
    function totalIdle() external view returns (uint256);

    /// @notice Returns the total amount of assets deployed across all strategies
    function totalDebt() external view returns (uint256);

    /// @notice Returns the current price per share in asset terms (1e18 precision)
    function pricePerShare() external view returns (uint256);

    /// @notice Returns the high-water mark for performance fee calculation
    function highWaterMark() external view returns (uint256);

    /// @notice Returns the last harvest timestamp
    function lastHarvestTime() external view returns (uint256);

    /// @notice Returns whether the vault is in emergency shutdown
    function isShutdown() external view returns (bool);

    /// @notice Returns the target idle buffer percentage in basis points
    function idleBufferBps() external view returns (uint256);

    /// @notice Returns the full vault state in a single call
    function getVaultState() external view returns (VaultState memory);

    // ─── Mutative Functions ────────────────────────────────────────────

    /// @notice Triggers a harvest on all strategies if conditions are met
    function harvest() external;

    /// @notice Sets the idle buffer percentage
    /// @param bps The buffer in basis points (e.g., 1000 = 10%)
    function setIdleBuffer(uint256 bps) external;

    /// @notice Sets the max total assets the vault will accept
    /// @param max The maximum total asset cap
    function setMaxTotalAssets(uint256 max) external;
}
