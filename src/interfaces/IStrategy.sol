// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title IStrategy
/// @notice Interface for yield-generating strategies that deploy vault capital
/// @dev All strategies must implement this interface to be compatible with the vault
interface IStrategy {
    // ─── Structs ───────────────────────────────────────────────────────

    struct StrategyParams {
        uint256 totalDebt;          // Total assets the vault has given this strategy
        uint256 totalGain;          // Cumulative gains reported
        uint256 totalLoss;          // Cumulative losses reported
        uint256 lastReport;         // Timestamp of last report
        uint256 debtRatio;          // Percentage of vault assets allocated (in BPS)
        uint256 minDebtPerHarvest;  // Minimum assets to deploy per harvest
        uint256 maxDebtPerHarvest;  // Maximum assets to deploy per harvest
    }

    struct HarvestReport {
        uint256 gain;
        uint256 loss;
        uint256 debtPayment;
        uint256 timestamp;
    }

    // ─── Events ────────────────────────────────────────────────────────

    /// @notice Emitted when strategy harvests yield
    event Harvested(uint256 profit, uint256 loss, uint256 debtPayment, uint256 debtOutstanding);

    /// @notice Emitted when assets are deposited into the strategy
    event StrategyDeposited(uint256 amount);

    /// @notice Emitted when assets are withdrawn from the strategy
    event StrategyWithdrawn(uint256 amount);

    /// @notice Emitted when strategy performs emergency withdrawal
    event EmergencyWithdrawalExecuted(uint256 amountRecovered);

    /// @notice Emitted when strategy health check status changes
    event HealthCheckUpdated(bool enabled, uint256 maxLossBps);

    // ─── Errors ────────────────────────────────────────────────────────

    /// @notice Thrown when caller is not the vault
    error OnlyVault();

    /// @notice Thrown when caller is not the vault or router
    error OnlyVaultOrRouter();

    /// @notice Thrown when strategy is not active
    error StrategyNotActive();

    /// @notice Thrown when health check fails
    error HealthCheckFailed(uint256 loss, uint256 maxAllowedLoss);

    /// @notice Thrown when withdraw amount exceeds strategy balance
    error InsufficientStrategyBalance(uint256 requested, uint256 available);

    // ─── View Functions ────────────────────────────────────────────────

    /// @notice Returns the address of the vault this strategy serves
    function vault() external view returns (address);

    /// @notice Returns the address of the asset (want token) this strategy works with
    function want() external view returns (address);

    /// @notice Returns the total assets managed by this strategy (deployed + idle)
    function totalAssets() external view returns (uint256);

    /// @notice Returns the estimated total assets (may use oracle pricing)
    function estimatedTotalAssets() external view returns (uint256);

    /// @notice Returns whether the strategy is active and accepting deposits
    function isActive() external view returns (bool);

    /// @notice Returns the timestamp of the last harvest
    function lastHarvestTimestamp() external view returns (uint256);

    /// @notice Returns whether health check is enabled and the max loss tolerance
    function healthCheck() external view returns (bool enabled, uint256 maxLossBps);

    /// @notice Returns the name of this strategy
    function strategyName() external view returns (string memory);

    // ─── Mutative Functions ────────────────────────────────────────────

    /// @notice Deposits assets into the strategy's yield source
    /// @param amount The amount of want tokens to deploy
    function deposit(uint256 amount) external;

    /// @notice Withdraws assets from the strategy back to the vault
    /// @param amount The amount of want tokens to withdraw
    /// @return actualAmount The actual amount withdrawn (may differ due to slippage)
    function withdraw(uint256 amount) external returns (uint256 actualAmount);

    /// @notice Harvests yield, reports gains/losses to vault
    /// @return report The harvest report containing gain, loss, and debt payment
    function harvest() external returns (HarvestReport memory report);

    /// @notice Emergency withdrawal — pulls all assets regardless of conditions
    /// @return recovered The amount of assets recovered
    function emergencyWithdraw() external returns (uint256 recovered);

    /// @notice Migrate all assets to a new strategy
    /// @param newStrategy The address of the replacement strategy
    function migrate(address newStrategy) external;

    /// @notice Sets health check parameters
    /// @param enabled Whether health check is enabled
    /// @param maxLossBps Maximum allowed loss in basis points
    function setHealthCheck(bool enabled, uint256 maxLossBps) external;
}
