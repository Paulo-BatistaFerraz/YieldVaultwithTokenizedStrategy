// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title IFeeManager
/// @notice Interface for calculating management and performance fees
/// @dev Fees are taken as vault shares (minted to fee recipients)
interface IFeeManager {
    // ─── Structs ───────────────────────────────────────────────────────

    struct FeeConfig {
        uint256 managementFeeBps;    // Annual management fee in BPS (max 500 = 5%)
        uint256 performanceFeeBps;   // Performance fee on gains in BPS (max 5000 = 50%)
        uint256 depositFeeBps;       // One-time deposit fee in BPS (max 100 = 1%)
        uint256 withdrawFeeBps;      // One-time withdrawal fee in BPS (max 100 = 1%)
    }

    struct FeeCalculation {
        uint256 managementFee;
        uint256 performanceFee;
        uint256 totalFee;
    }

    // ─── Events ────────────────────────────────────────────────────────

    /// @notice Emitted when fee config is updated
    event FeeConfigUpdated(
        uint256 managementFeeBps,
        uint256 performanceFeeBps,
        uint256 depositFeeBps,
        uint256 withdrawFeeBps
    );

    /// @notice Emitted when fees are collected
    event FeesCollected(uint256 managementFee, uint256 performanceFee, uint256 totalFeeShares);

    /// @notice Emitted when high water mark is updated
    event HighWaterMarkUpdated(uint256 oldHwm, uint256 newHwm);

    // ─── Errors ────────────────────────────────────────────────────────

    /// @notice Thrown when management fee exceeds maximum
    error ManagementFeeTooHigh(uint256 fee, uint256 max);

    /// @notice Thrown when performance fee exceeds maximum
    error PerformanceFeeTooHigh(uint256 fee, uint256 max);

    /// @notice Thrown when deposit fee exceeds maximum
    error DepositFeeTooHigh(uint256 fee, uint256 max);

    /// @notice Thrown when withdrawal fee exceeds maximum
    error WithdrawFeeTooHigh(uint256 fee, uint256 max);

    // ─── View Functions ────────────────────────────────────────────────

    /// @notice Returns the current fee configuration
    function getFeeConfig() external view returns (FeeConfig memory);

    /// @notice Returns the current high water mark
    function getHighWaterMark() external view returns (uint256);

    /// @notice Returns the last fee report timestamp
    function lastFeeTimestamp() external view returns (uint256);

    /// @notice Calculates fees that would be charged given current state
    /// @param totalAssets Current total assets under management
    /// @param gain The gain since last harvest
    /// @param timeDelta Seconds since last fee calculation
    /// @param highWaterMark Current high water mark
    /// @return result The calculated fees
    function calculateFees(
        uint256 totalAssets,
        uint256 gain,
        uint256 timeDelta,
        uint256 highWaterMark
    ) external view returns (FeeCalculation memory result);

    /// @notice Calculates the deposit fee for a given amount
    /// @param assets The deposit amount
    /// @return fee The fee amount to charge
    function calculateDepositFee(uint256 assets) external view returns (uint256 fee);

    /// @notice Calculates the withdrawal fee for a given amount
    /// @param assets The withdrawal amount
    /// @return fee The fee amount to charge
    function calculateWithdrawFee(uint256 assets) external view returns (uint256 fee);

    // ─── Mutative Functions ────────────────────────────────────────────

    /// @notice Updates fee configuration
    /// @param config The new fee configuration
    function setFeeConfig(FeeConfig calldata config) external;

    /// @notice Records fees collected and updates internal state
    /// @param totalAssets Current total assets
    /// @param gain The gain amount
    /// @param timeDelta Time elapsed since last fee
    /// @param currentHwm Current high water mark
    /// @return feeCalc The calculated fees
    /// @return newHwm The updated high water mark
    function collectFees(
        uint256 totalAssets,
        uint256 gain,
        uint256 timeDelta,
        uint256 currentHwm
    ) external returns (FeeCalculation memory feeCalc, uint256 newHwm);
}
