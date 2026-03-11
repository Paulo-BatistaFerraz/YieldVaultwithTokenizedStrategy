// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title VaultStorage
/// @notice Storage layout contract for the ERC-4626 vault
/// @dev All state variables are defined here for upgrade-safe storage layout.
///      Uses __gap slots for future storage expansion.
abstract contract VaultStorage {
    // ─── Structs ───────────────────────────────────────────────────────

    /// @notice Core vault configuration
    struct VaultConfig {
        address asset;              // The underlying ERC-20 asset
        address strategyRouter;     // Address of the strategy router
        address feeManager;         // Address of the fee manager
        address depositGuard;       // Address of the deposit guard
        address emergencyModule;    // Address of the emergency module
        uint256 maxTotalAssets;     // Maximum assets the vault will accept
        uint256 idleBufferBps;      // Target idle buffer (in BPS, e.g., 1000 = 10%)
        uint256 depositPeriod;      // Epoch length for queued deposits (0 = instant)
        uint256 harvestCooldown;    // Minimum seconds between harvests
    }

    /// @notice Per-strategy debt tracking
    struct StrategyDebtInfo {
        uint256 totalDebt;          // Total assets deployed to this strategy
        uint256 totalGain;          // Cumulative gains from this strategy
        uint256 totalLoss;          // Cumulative losses from this strategy
        uint256 lastReport;         // Timestamp of last report
        uint256 debtRatio;          // Target allocation in BPS
    }

    // ─── State Variables ───────────────────────────────────────────────

    /// @notice Vault configuration struct
    VaultConfig internal _config;

    /// @notice Total assets sitting idle in the vault (not deployed)
    uint256 internal _totalIdle;

    /// @notice Total assets deployed across all strategies
    uint256 internal _totalDebt;

    /// @notice High-water mark for performance fee calculation
    uint256 internal _highWaterMark;

    /// @notice Timestamp of the last harvest/report
    uint256 internal _lastHarvestTime;

    /// @notice Whether the vault is in emergency shutdown mode
    bool internal _isShutdown;

    /// @notice Whether the vault has been initialized
    bool internal _initialized;

    /// @notice Per-strategy debt tracking
    mapping(address => StrategyDebtInfo) internal _strategyDebt;

    /// @notice List of all strategies that have been added
    address[] internal _strategies;

    /// @notice Whether a strategy address is registered
    mapping(address => bool) internal _isStrategy;

    /// @notice Total cumulative management fees collected (in asset units)
    uint256 internal _totalManagementFeesCollected;

    /// @notice Total cumulative performance fees collected (in asset units)
    uint256 internal _totalPerformanceFeesCollected;

    /// @notice Nonce for deposit queue request IDs
    uint256 internal _depositQueueNonce;

    /// @notice Nonce for withdraw queue request IDs
    uint256 internal _withdrawQueueNonce;

    // ─── Gap ───────────────────────────────────────────────────────────

    /// @dev Reserved storage slots for future upgrades
    uint256[40] private __gap;

    // ─── Events ────────────────────────────────────────────────────────

    /// @notice Emitted when vault configuration is updated
    event VaultConfigUpdated(string indexed field, uint256 value);
    event VaultConfigAddressUpdated(string indexed field, address value);

    // ─── Errors ────────────────────────────────────────────────────────

    error AlreadyInitialized();
    error NotInitialized();

    // ─── Internal Helpers ──────────────────────────────────────────────

    /// @notice Returns the vault configuration
    function _getConfig() internal view returns (VaultConfig memory) {
        return _config;
    }

    /// @notice Updates a strategy's debt tracking after a report
    /// @param strategy The strategy address
    /// @param gain The gain from the harvest
    /// @param loss The loss from the harvest
    function _updateStrategyDebt(
        address strategy,
        uint256 gain,
        uint256 loss
    ) internal {
        StrategyDebtInfo storage info = _strategyDebt[strategy];
        info.totalGain += gain;
        info.totalLoss += loss;
        info.lastReport = block.timestamp;

        if (gain > loss) {
            uint256 netGain = gain - loss;
            info.totalDebt += netGain;
            _totalDebt += netGain;
        } else if (loss > gain) {
            uint256 netLoss = loss - gain;
            uint256 debtReduction = netLoss > info.totalDebt ? info.totalDebt : netLoss;
            info.totalDebt -= debtReduction;
            _totalDebt -= debtReduction;
        }
    }

    /// @notice Increases a strategy's debt when capital is deployed
    /// @param strategy The strategy address
    /// @param amount The amount deployed
    function _increaseStrategyDebt(address strategy, uint256 amount) internal {
        _strategyDebt[strategy].totalDebt += amount;
        _totalDebt += amount;
        _totalIdle -= amount;
    }

    /// @notice Decreases a strategy's debt when capital is withdrawn
    /// @param strategy The strategy address
    /// @param amount The amount withdrawn
    function _decreaseStrategyDebt(address strategy, uint256 amount) internal {
        StrategyDebtInfo storage info = _strategyDebt[strategy];
        uint256 debtReduction = amount > info.totalDebt ? info.totalDebt : amount;
        info.totalDebt -= debtReduction;
        _totalDebt -= debtReduction;
        _totalIdle += amount;
    }
}
