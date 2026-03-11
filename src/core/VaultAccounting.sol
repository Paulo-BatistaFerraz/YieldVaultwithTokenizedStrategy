// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "./VaultStorage.sol";
import "../libraries/PercentageMath.sol";
import "../libraries/TimeLib.sol";
import "../libraries/FixedPointMath.sol";

/// @title VaultAccounting
/// @notice Tracks totalAssets across strategies, high-water mark, and harvest reporting
/// @dev Called by strategies after harvest to report gains/losses. Updates HWM and triggers fee calculation.
abstract contract VaultAccounting is VaultStorage {
    using PercentageMath for uint256;
    using TimeLib for uint256;
    using FixedPointMath for uint256;

    // ─── Events ────────────────────────────────────────────────────────

    /// @notice Emitted when a strategy reports gains/losses
    event StrategyReported(
        address indexed strategy,
        uint256 gain,
        uint256 loss,
        uint256 debtPayment,
        uint256 totalDebt
    );

    /// @notice Emitted when the high-water mark is updated
    event HighWaterMarkUpdated(uint256 oldHwm, uint256 newHwm);

    /// @notice Emitted when total idle is updated
    event TotalIdleUpdated(uint256 newTotalIdle);

    /// @notice Emitted when total debt is updated
    event TotalDebtUpdated(uint256 newTotalDebt);

    /// @notice Emitted when an accounting snapshot is taken
    event AccountingSnapshot(
        uint256 totalAssets,
        uint256 totalIdle,
        uint256 totalDebt,
        uint256 pricePerShare,
        uint256 timestamp
    );

    // ─── Errors ────────────────────────────────────────────────────────

    error InvalidStrategyReport(address strategy);
    error StrategyNotRegistered(address strategy);
    error ExcessiveLoss(uint256 loss, uint256 maxAllowed);
    error InsufficientIdleForDeployment(uint256 requested, uint256 available);

    // ─── View Functions ────────────────────────────────────────────────

    /// @notice Returns total assets under management (idle + deployed)
    function _totalAssets() internal view returns (uint256) {
        return _totalIdle + _totalDebt;
    }

    /// @notice Returns the current high-water mark for performance fees
    function _getHighWaterMark() internal view returns (uint256) {
        return _highWaterMark;
    }

    /// @notice Returns the time since last harvest
    function _timeSinceLastHarvest() internal view returns (uint256) {
        if (_lastHarvestTime == 0) return 0;
        return block.timestamp - _lastHarvestTime;
    }

    /// @notice Returns the debt info for a specific strategy
    function _getStrategyDebtInfo(address strategy)
        internal
        view
        returns (StrategyDebtInfo memory)
    {
        return _strategyDebt[strategy];
    }

    /// @notice Returns the current value per share in WAD precision
    /// @param totalSupply_ The current total supply of shares
    function _currentPricePerShare(uint256 totalSupply_) internal view returns (uint256) {
        if (totalSupply_ == 0) return 1e18;
        return (_totalAssets() * 1e18) / totalSupply_;
    }

    // ─── Report Function ──────────────────────────────────────────────

    /// @notice Process a strategy's harvest report
    /// @dev Called after a strategy harvests — updates debt, HWM, and calculates fees
    /// @param strategy The reporting strategy address
    /// @param gain The profit generated since last report
    /// @param loss The loss incurred since last report
    /// @param debtPayment The amount of debt being repaid
    /// @param totalSupply_ The current total supply (passed to avoid re-reading)
    /// @return feeableGain The gain amount subject to performance fees
    function _processReport(
        address strategy,
        uint256 gain,
        uint256 loss,
        uint256 debtPayment,
        uint256 totalSupply_
    ) internal returns (uint256 feeableGain) {
        if (!_isStrategy[strategy]) revert StrategyNotRegistered(strategy);

        StrategyDebtInfo storage debtInfo = _strategyDebt[strategy];

        // Update cumulative gain/loss
        debtInfo.totalGain += gain;
        debtInfo.totalLoss += loss;

        // Process gain: increase strategy debt by the net gain
        if (gain > 0) {
            debtInfo.totalDebt += gain;
            _totalDebt += gain;
        }

        // Process loss: decrease strategy debt by the loss
        if (loss > 0) {
            uint256 debtReduction = loss > debtInfo.totalDebt ? debtInfo.totalDebt : loss;
            debtInfo.totalDebt -= debtReduction;
            _totalDebt -= debtReduction;
        }

        // Process debt payment: strategy returns capital to vault
        if (debtPayment > 0) {
            uint256 paymentReduction = debtPayment > debtInfo.totalDebt
                ? debtInfo.totalDebt
                : debtPayment;
            debtInfo.totalDebt -= paymentReduction;
            _totalDebt -= paymentReduction;
            _totalIdle += debtPayment;
        }

        debtInfo.lastReport = block.timestamp;

        // Calculate feeable gain (gain above high-water mark)
        uint256 currentPPS = _currentPricePerShare(totalSupply_);
        if (currentPPS > _highWaterMark && _highWaterMark > 0) {
            feeableGain = gain; // Full gain is feeable since PPS is above HWM
        } else if (_highWaterMark == 0) {
            // First harvest — set HWM, no performance fee
            feeableGain = 0;
        }

        // Update high-water mark if PPS has increased
        uint256 oldHwm = _highWaterMark;
        if (currentPPS > _highWaterMark) {
            _highWaterMark = currentPPS;
            emit HighWaterMarkUpdated(oldHwm, currentPPS);
        }

        _lastHarvestTime = block.timestamp;

        emit StrategyReported(strategy, gain, loss, debtPayment, debtInfo.totalDebt);
        emit AccountingSnapshot(
            _totalAssets(),
            _totalIdle,
            _totalDebt,
            currentPPS,
            block.timestamp
        );

        return feeableGain;
    }

    // ─── Capital Management ────────────────────────────────────────────

    /// @notice Records capital deployment to a strategy
    /// @param strategy The strategy receiving capital
    /// @param amount The amount being deployed
    function _recordDeployment(address strategy, uint256 amount) internal {
        if (!_isStrategy[strategy]) revert StrategyNotRegistered(strategy);
        if (amount > _totalIdle) revert InsufficientIdleForDeployment(amount, _totalIdle);

        _strategyDebt[strategy].totalDebt += amount;
        _totalDebt += amount;
        _totalIdle -= amount;

        emit TotalIdleUpdated(_totalIdle);
        emit TotalDebtUpdated(_totalDebt);
    }

    /// @notice Records capital withdrawal from a strategy
    /// @param strategy The strategy returning capital
    /// @param amount The amount being returned
    function _recordWithdrawal(address strategy, uint256 amount) internal {
        if (!_isStrategy[strategy]) revert StrategyNotRegistered(strategy);

        StrategyDebtInfo storage debtInfo = _strategyDebt[strategy];
        uint256 debtReduction = amount > debtInfo.totalDebt ? debtInfo.totalDebt : amount;
        debtInfo.totalDebt -= debtReduction;
        _totalDebt -= debtReduction;
        _totalIdle += amount;

        emit TotalIdleUpdated(_totalIdle);
        emit TotalDebtUpdated(_totalDebt);
    }

    // ─── Idle Buffer Management ────────────────────────────────────────

    /// @notice Calculates how much should be kept idle based on buffer config
    /// @return targetIdle The target idle amount
    function _targetIdleAmount() internal view returns (uint256 targetIdle) {
        uint256 total = _totalAssets();
        targetIdle = total.percentMul(_config.idleBufferBps);
    }

    /// @notice Calculates excess idle above the target buffer
    /// @return excess The amount that can be deployed to strategies
    function _excessIdle() internal view returns (uint256 excess) {
        uint256 target = _targetIdleAmount();
        if (_totalIdle > target) {
            excess = _totalIdle - target;
        }
    }

    /// @notice Calculates deficit below the target idle buffer
    /// @return deficit The amount that should be pulled from strategies
    function _idleDeficit() internal view returns (uint256 deficit) {
        uint256 target = _targetIdleAmount();
        if (_totalIdle < target) {
            deficit = target - _totalIdle;
        }
    }

    // ─── Strategy Registration ─────────────────────────────────────────

    /// @notice Registers a new strategy in accounting
    function _registerStrategy(address strategy) internal {
        _isStrategy[strategy] = true;
        _strategies.push(strategy);
        _strategyDebt[strategy] = StrategyDebtInfo({
            totalDebt: 0,
            totalGain: 0,
            totalLoss: 0,
            lastReport: block.timestamp,
            debtRatio: 0
        });
    }

    /// @notice Unregisters a strategy from accounting
    /// @dev Strategy must have zero debt before removal
    function _unregisterStrategy(address strategy) internal {
        _isStrategy[strategy] = false;

        // Remove from array
        uint256 len = _strategies.length;
        for (uint256 i = 0; i < len; i++) {
            if (_strategies[i] == strategy) {
                _strategies[i] = _strategies[len - 1];
                _strategies.pop();
                break;
            }
        }
    }

    /// @notice Returns all registered strategy addresses
    function _getStrategies() internal view returns (address[] memory) {
        return _strategies;
    }
}
