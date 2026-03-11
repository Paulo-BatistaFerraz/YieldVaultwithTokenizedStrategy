// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import "@openzeppelin/contracts/utils/introspection/ERC165.sol";
import "../interfaces/IStrategy.sol";
import "../libraries/PercentageMath.sol";

/// @title BaseStrategy
/// @notice Abstract base contract all strategies inherit from
/// @dev Provides common hooks, health checks, access control, and reporting infrastructure.
///      Concrete strategies must implement _deposit, _withdraw, _harvest, _totalAssets, _emergencyWithdraw.
abstract contract BaseStrategy is IStrategy, ERC165 {
    using SafeERC20 for IERC20;
    using PercentageMath for uint256;

    // ─── Constants ─────────────────────────────────────────────────────

    /// @notice Maximum allowable loss in basis points for health check (default 1%)
    uint256 public constant DEFAULT_MAX_REPORT_LOSS = 100;

    /// @notice Maximum configurable loss tolerance
    uint256 public constant MAX_LOSS_TOLERANCE = 10_000;

    // ─── State ─────────────────────────────────────────────────────────

    /// @notice The vault that owns this strategy
    address public override vault;

    /// @notice The asset (want token) this strategy manages
    address public override want;

    /// @notice Human-readable strategy name
    string private _strategyName;

    /// @notice Whether the strategy is active
    bool private _isActive;

    /// @notice Whether health check is enabled
    bool private _healthCheckEnabled;

    /// @notice Maximum allowed loss per harvest in BPS
    uint256 private _maxReportLoss;

    /// @notice Timestamp of last harvest
    uint256 private _lastHarvest;

    /// @notice The strategist address (receives portion of fees)
    address public strategist;

    /// @notice The keeper address (can trigger harvests)
    address public keeper;

    /// @notice Minimum time between harvests
    uint256 public minHarvestInterval;

    /// @notice Total gain ever reported
    uint256 public cumulativeGain;

    /// @notice Total loss ever reported
    uint256 public cumulativeLoss;

    /// @notice Emergency mode — stops all operations except emergency withdraw
    bool public emergencyMode;

    // ─── Events ────────────────────────────────────────────────────────

    event StrategyActivated();
    event StrategyDeactivated();
    event StrategistUpdated(address indexed oldStrategist, address indexed newStrategist);
    event KeeperUpdated(address indexed oldKeeper, address indexed newKeeper);
    event MinHarvestIntervalUpdated(uint256 oldInterval, uint256 newInterval);
    event EmergencyModeEnabled();
    event EmergencyModeDisabled();

    // ─── Errors ────────────────────────────────────────────────────────

    error OnlyStrategist();
    error OnlyKeeper();
    error EmergencyModeActive();
    error StrategyInactive();
    error HarvestTooSoon(uint256 nextAllowed);
    error InvalidMaxLoss(uint256 maxLoss);

    // ─── Constructor ───────────────────────────────────────────────────

    constructor(
        address vault_,
        address want_,
        string memory name_
    ) {
        if (vault_ == address(0) || want_ == address(0)) {
            revert IStrategy.OnlyVault();
        }

        vault = vault_;
        want = want_;
        _strategyName = name_;
        _isActive = true;
        _healthCheckEnabled = true;
        _maxReportLoss = DEFAULT_MAX_REPORT_LOSS;
        _lastHarvest = block.timestamp;
        strategist = msg.sender;
        keeper = msg.sender;
        minHarvestInterval = 3600; // 1 hour default
    }

    // ─── Modifiers ─────────────────────────────────────────────────────

    modifier onlyVault() {
        if (msg.sender != vault) revert IStrategy.OnlyVault();
        _;
    }

    modifier onlyVaultOrRouter() {
        if (msg.sender != vault) revert IStrategy.OnlyVaultOrRouter();
        _;
    }

    modifier onlyAuthorized() {
        if (
            msg.sender != vault &&
            msg.sender != strategist &&
            msg.sender != keeper
        ) revert OnlyKeeper();
        _;
    }

    modifier onlyStrategistOrVault() {
        if (msg.sender != vault && msg.sender != strategist) {
            revert OnlyStrategist();
        }
        _;
    }

    modifier whenActive() {
        if (!_isActive) revert StrategyInactive();
        if (emergencyMode) revert EmergencyModeActive();
        _;
    }

    // ─── IStrategy Implementation ──────────────────────────────────────

    /// @inheritdoc IStrategy
    function strategyName() external view override returns (string memory) {
        return _strategyName;
    }

    /// @inheritdoc IStrategy
    function isActive() external view override returns (bool) {
        return _isActive && !emergencyMode;
    }

    /// @inheritdoc IStrategy
    function lastHarvestTimestamp() external view override returns (uint256) {
        return _lastHarvest;
    }

    /// @inheritdoc IStrategy
    function healthCheck() external view override returns (bool enabled, uint256 maxLossBps) {
        return (_healthCheckEnabled, _maxReportLoss);
    }

    /// @inheritdoc IStrategy
    function totalAssets() external view override returns (uint256) {
        return _totalAssets();
    }

    /// @inheritdoc IStrategy
    function estimatedTotalAssets() external view override returns (uint256) {
        return _estimatedTotalAssets();
    }

    /// @inheritdoc IStrategy
    function deposit(uint256 amount) external override onlyVaultOrRouter whenActive {
        if (amount == 0) return;

        // Transfer want tokens from vault
        IERC20(want).safeTransferFrom(msg.sender, address(this), amount);

        // Deploy into yield source
        _deposit(amount);

        emit StrategyDeposited(amount);
    }

    /// @inheritdoc IStrategy
    function withdraw(uint256 amount) external override onlyVaultOrRouter returns (uint256 actualAmount) {
        if (amount == 0) return 0;

        uint256 balBefore = IERC20(want).balanceOf(address(this));

        // First, check idle balance
        uint256 idle = IERC20(want).balanceOf(address(this));
        if (idle >= amount) {
            IERC20(want).safeTransfer(vault, amount);
            return amount;
        }

        // Need to withdraw from yield source
        uint256 needed = amount - idle;
        _withdraw(needed);

        uint256 balAfter = IERC20(want).balanceOf(address(this));
        actualAmount = balAfter > balBefore ? balAfter - balBefore + idle : idle;

        // Cap at requested amount
        if (actualAmount > amount) actualAmount = amount;

        if (actualAmount > 0) {
            IERC20(want).safeTransfer(vault, actualAmount);
        }

        emit StrategyWithdrawn(actualAmount);
    }

    /// @inheritdoc IStrategy
    function harvest() external override onlyAuthorized returns (HarvestReport memory report) {
        // Check harvest interval
        if (
            minHarvestInterval > 0 &&
            block.timestamp < _lastHarvest + minHarvestInterval &&
            msg.sender != vault
        ) {
            revert HarvestTooSoon(_lastHarvest + minHarvestInterval);
        }

        uint256 totalBefore = _totalAssets();

        // Execute strategy-specific harvest logic
        (uint256 profit, uint256 loss, uint256 debtPayment) = _harvest();

        // Health check — revert if loss exceeds tolerance
        if (_healthCheckEnabled && loss > 0) {
            uint256 maxAllowedLoss = totalBefore.percentMul(_maxReportLoss);
            if (loss > maxAllowedLoss) {
                revert IStrategy.HealthCheckFailed(loss, maxAllowedLoss);
            }
        }

        // Update cumulative tracking
        cumulativeGain += profit;
        cumulativeLoss += loss;
        _lastHarvest = block.timestamp;

        report = HarvestReport({
            gain: profit,
            loss: loss,
            debtPayment: debtPayment,
            timestamp: block.timestamp
        });

        emit Harvested(profit, loss, debtPayment, _outstandingDebt());
    }

    /// @inheritdoc IStrategy
    function emergencyWithdraw() external override onlyVaultOrRouter returns (uint256 recovered) {
        recovered = _emergencyWithdraw();
        _isActive = false;
        emergencyMode = true;

        if (recovered > 0) {
            IERC20(want).safeTransfer(vault, recovered);
        }

        emit EmergencyWithdrawalExecuted(recovered);
    }

    /// @inheritdoc IStrategy
    function migrate(address newStrategy) external override onlyVault {
        uint256 balance = _totalAssets();

        // Withdraw everything from yield source
        _emergencyWithdraw();

        // Transfer all want tokens to new strategy
        uint256 wantBalance = IERC20(want).balanceOf(address(this));
        if (wantBalance > 0) {
            IERC20(want).safeTransfer(newStrategy, wantBalance);
        }

        // Custom migration hook
        _onMigrate(newStrategy, balance);

        _isActive = false;
    }

    /// @inheritdoc IStrategy
    function setHealthCheck(bool enabled, uint256 maxLossBps) external override onlyStrategistOrVault {
        if (maxLossBps > MAX_LOSS_TOLERANCE) revert InvalidMaxLoss(maxLossBps);
        _healthCheckEnabled = enabled;
        _maxReportLoss = maxLossBps;
        emit HealthCheckUpdated(enabled, maxLossBps);
    }

    // ─── ERC-165 ───────────────────────────────────────────────────────

    function supportsInterface(bytes4 interfaceId)
        public
        view
        override(ERC165)
        returns (bool)
    {
        return interfaceId == type(IStrategy).interfaceId || super.supportsInterface(interfaceId);
    }

    // ─── Admin Functions ───────────────────────────────────────────────

    /// @notice Activates the strategy
    function activate() external onlyStrategistOrVault {
        _isActive = true;
        emit StrategyActivated();
    }

    /// @notice Deactivates the strategy
    function deactivate() external onlyStrategistOrVault {
        _isActive = false;
        emit StrategyDeactivated();
    }

    /// @notice Sets the strategist address
    function setStrategist(address newStrategist) external onlyStrategistOrVault {
        address old = strategist;
        strategist = newStrategist;
        emit StrategistUpdated(old, newStrategist);
    }

    /// @notice Sets the keeper address
    function setKeeper(address newKeeper) external onlyStrategistOrVault {
        address old = keeper;
        keeper = newKeeper;
        emit KeeperUpdated(old, newKeeper);
    }

    /// @notice Sets the minimum harvest interval
    function setMinHarvestInterval(uint256 interval) external onlyStrategistOrVault {
        uint256 old = minHarvestInterval;
        minHarvestInterval = interval;
        emit MinHarvestIntervalUpdated(old, interval);
    }

    /// @notice Enables emergency mode
    function enableEmergencyMode() external onlyStrategistOrVault {
        emergencyMode = true;
        emit EmergencyModeEnabled();
    }

    /// @notice Disables emergency mode
    function disableEmergencyMode() external onlyStrategistOrVault {
        emergencyMode = false;
        emit EmergencyModeDisabled();
    }

    /// @notice Rescues stuck tokens (not the want token)
    function rescueToken(address token, uint256 amount) external onlyStrategistOrVault {
        require(token != want, "Cannot rescue want token");
        IERC20(token).safeTransfer(vault, amount);
    }

    // ─── Abstract Functions (must be implemented by concrete strategies) ──

    /// @notice Deploys assets into the yield source
    function _deposit(uint256 amount) internal virtual;

    /// @notice Withdraws assets from the yield source
    function _withdraw(uint256 amount) internal virtual;

    /// @notice Harvests yield — swap rewards, calculate gains/losses
    /// @return profit The profit in want tokens
    /// @return loss The loss in want tokens
    /// @return debtPayment Any debt being repaid to vault
    function _harvest() internal virtual returns (uint256 profit, uint256 loss, uint256 debtPayment);

    /// @notice Returns the total assets under management by this strategy
    function _totalAssets() internal view virtual returns (uint256);

    /// @notice Estimated total assets (may differ from _totalAssets if using oracle pricing)
    function _estimatedTotalAssets() internal view virtual returns (uint256) {
        return _totalAssets();
    }

    /// @notice Emergency withdrawal — pull everything out regardless
    function _emergencyWithdraw() internal virtual returns (uint256 recovered);

    /// @notice Hook called during migration to a new strategy
    function _onMigrate(address newStrategy, uint256 amount) internal virtual {}

    /// @notice Returns the outstanding debt owed to the vault
    function _outstandingDebt() internal view virtual returns (uint256) {
        return 0;
    }
}
