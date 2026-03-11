// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import "../../src/interfaces/IStrategy.sol";

/// @title MockStrategy
/// @notice Configurable mock strategy for testing — simulates yield with adjustable gain/loss
contract MockStrategy is IStrategy {
    using SafeERC20 for IERC20;

    address public override vault;
    address public override want;
    string private _name;
    bool private _isActive;
    bool private _healthCheckEnabled;
    uint256 private _maxReportLoss;
    uint256 private _lastHarvest;

    uint256 public totalDeposited;
    uint256 public configuredGain;   // Gain to report on next harvest
    uint256 public configuredLoss;   // Loss to report on next harvest
    uint256 public harvestCount;
    bool public emergencyMode;

    constructor(address vault_, address want_, string memory name_) {
        vault = vault_;
        want = want_;
        _name = name_;
        _isActive = true;
        _healthCheckEnabled = true;
        _maxReportLoss = 1000;
        _lastHarvest = block.timestamp;
    }

    function strategyName() external view override returns (string memory) { return _name; }
    function isActive() external view override returns (bool) { return _isActive && !emergencyMode; }
    function lastHarvestTimestamp() external view override returns (uint256) { return _lastHarvest; }
    function healthCheck() external view override returns (bool, uint256) { return (_healthCheckEnabled, _maxReportLoss); }

    function totalAssets() external view override returns (uint256) {
        return IERC20(want).balanceOf(address(this));
    }

    function estimatedTotalAssets() external view override returns (uint256) {
        return IERC20(want).balanceOf(address(this)) + configuredGain;
    }

    function deposit(uint256 amount) external override {
        IERC20(want).safeTransferFrom(msg.sender, address(this), amount);
        totalDeposited += amount;
        emit StrategyDeposited(amount);
    }

    function withdraw(uint256 amount) external override returns (uint256) {
        uint256 bal = IERC20(want).balanceOf(address(this));
        uint256 toSend = amount > bal ? bal : amount;
        if (toSend > 0) {
            IERC20(want).safeTransfer(vault, toSend);
        }
        emit StrategyWithdrawn(toSend);
        return toSend;
    }

    function harvest() external override returns (HarvestReport memory report) {
        uint256 gain = configuredGain;
        uint256 loss = configuredLoss;

        // Reset configured values
        configuredGain = 0;
        configuredLoss = 0;
        harvestCount++;
        _lastHarvest = block.timestamp;

        report = HarvestReport({
            gain: gain,
            loss: loss,
            debtPayment: 0,
            timestamp: block.timestamp
        });

        emit Harvested(gain, loss, 0, 0);
    }

    function emergencyWithdraw() external override returns (uint256 recovered) {
        recovered = IERC20(want).balanceOf(address(this));
        if (recovered > 0) {
            IERC20(want).safeTransfer(vault, recovered);
        }
        _isActive = false;
        emergencyMode = true;
        emit EmergencyWithdrawalExecuted(recovered);
    }

    function migrate(address newStrategy) external override {
        uint256 bal = IERC20(want).balanceOf(address(this));
        if (bal > 0) {
            IERC20(want).safeTransfer(newStrategy, bal);
        }
        _isActive = false;
    }

    function setHealthCheck(bool enabled, uint256 maxLossBps) external override {
        _healthCheckEnabled = enabled;
        _maxReportLoss = maxLossBps;
        emit HealthCheckUpdated(enabled, maxLossBps);
    }

    // ─── Test Helpers ──────────────────────────────────────────────────

    function setGain(uint256 gain) external { configuredGain = gain; }
    function setLoss(uint256 loss) external { configuredLoss = loss; }
    function setActive(bool active) external { _isActive = active; }

    /// @notice Simulates receiving yield (mints tokens to strategy)
    function simulateYield(uint256 amount) external {
        // Caller should mint tokens to this address via MockERC20
        configuredGain = amount;
    }
}
