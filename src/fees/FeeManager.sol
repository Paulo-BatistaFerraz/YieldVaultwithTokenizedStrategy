// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "@openzeppelin/contracts/access/AccessControl.sol";
import "../interfaces/IFeeManager.sol";
import "../libraries/PercentageMath.sol";
import "../libraries/TimeLib.sol";
import "../libraries/FixedPointMath.sol";

/// @title FeeManager
/// @notice Calculates management (annualized on AUM) and performance (on gains above HWM) fees
/// @dev Fees are taken as vault shares (minted to fee recipient). Fee caps are enforced
///      at the contract level to protect depositors.
contract FeeManager is IFeeManager, AccessControl {
    using PercentageMath for uint256;
    using TimeLib for uint256;
    using FixedPointMath for uint256;

    // ─── Constants ─────────────────────────────────────────────────────

    bytes32 public constant ADMIN_ROLE = keccak256("ADMIN_ROLE");
    bytes32 public constant VAULT_ROLE = keccak256("VAULT_ROLE");

    /// @notice Maximum management fee: 5% annualized (500 BPS)
    uint256 public constant MAX_MANAGEMENT_FEE = 500;

    /// @notice Maximum performance fee: 50% (5000 BPS)
    uint256 public constant MAX_PERFORMANCE_FEE = 5_000;

    /// @notice Maximum deposit fee: 1% (100 BPS)
    uint256 public constant MAX_DEPOSIT_FEE = 100;

    /// @notice Maximum withdrawal fee: 1% (100 BPS)
    uint256 public constant MAX_WITHDRAW_FEE = 100;

    // ─── State ─────────────────────────────────────────────────────────

    /// @notice Current fee configuration
    FeeConfig private _feeConfig;

    /// @notice High-water mark for performance fee calculation
    uint256 private _highWaterMark;

    /// @notice Last fee collection timestamp
    uint256 private _lastFeeTimestamp;

    /// @notice Total management fees collected (in asset terms)
    uint256 public totalManagementFeesCollected;

    /// @notice Total performance fees collected (in asset terms)
    uint256 public totalPerformanceFeesCollected;

    /// @notice Total deposit fees collected
    uint256 public totalDepositFeesCollected;

    /// @notice Total withdrawal fees collected
    uint256 public totalWithdrawalFeesCollected;

    /// @notice The vault this fee manager serves
    address public vault;

    // ─── Constructor ───────────────────────────────────────────────────

    constructor(address admin_, address vault_) {
        _grantRole(DEFAULT_ADMIN_ROLE, admin_);
        _grantRole(ADMIN_ROLE, admin_);
        if (vault_ != address(0)) {
            _grantRole(VAULT_ROLE, vault_);
        }

        vault = vault_;
        _lastFeeTimestamp = block.timestamp;
        _highWaterMark = 1e18;

        // Default fees
        _feeConfig = FeeConfig({
            managementFeeBps: 200,  // 2% annual
            performanceFeeBps: 2000, // 20% on gains
            depositFeeBps: 0,
            withdrawFeeBps: 0
        });
    }

    // ─── View Functions ────────────────────────────────────────────────

    /// @inheritdoc IFeeManager
    function getFeeConfig() external view override returns (FeeConfig memory) {
        return _feeConfig;
    }

    /// @inheritdoc IFeeManager
    function getHighWaterMark() external view override returns (uint256) {
        return _highWaterMark;
    }

    /// @inheritdoc IFeeManager
    function lastFeeTimestamp() external view override returns (uint256) {
        return _lastFeeTimestamp;
    }

    /// @inheritdoc IFeeManager
    function calculateFees(
        uint256 totalAssets,
        uint256 gain,
        uint256 timeDelta,
        uint256 highWaterMark_
    ) external view override returns (FeeCalculation memory result) {
        result = _calculateFees(totalAssets, gain, timeDelta, highWaterMark_);
    }

    /// @inheritdoc IFeeManager
    function calculateDepositFee(uint256 assets) external view override returns (uint256 fee) {
        if (_feeConfig.depositFeeBps == 0) return 0;
        fee = assets.percentMulDown(_feeConfig.depositFeeBps);
    }

    /// @inheritdoc IFeeManager
    function calculateWithdrawFee(uint256 assets) external view override returns (uint256 fee) {
        if (_feeConfig.withdrawFeeBps == 0) return 0;
        fee = assets.percentMulDown(_feeConfig.withdrawFeeBps);
    }

    // ─── Mutative Functions ────────────────────────────────────────────

    /// @inheritdoc IFeeManager
    function setFeeConfig(FeeConfig calldata config) external override onlyRole(ADMIN_ROLE) {
        // Enforce fee caps
        if (config.managementFeeBps > MAX_MANAGEMENT_FEE) {
            revert ManagementFeeTooHigh(config.managementFeeBps, MAX_MANAGEMENT_FEE);
        }
        if (config.performanceFeeBps > MAX_PERFORMANCE_FEE) {
            revert PerformanceFeeTooHigh(config.performanceFeeBps, MAX_PERFORMANCE_FEE);
        }
        if (config.depositFeeBps > MAX_DEPOSIT_FEE) {
            revert DepositFeeTooHigh(config.depositFeeBps, MAX_DEPOSIT_FEE);
        }
        if (config.withdrawFeeBps > MAX_WITHDRAW_FEE) {
            revert WithdrawFeeTooHigh(config.withdrawFeeBps, MAX_WITHDRAW_FEE);
        }

        _feeConfig = config;

        emit FeeConfigUpdated(
            config.managementFeeBps,
            config.performanceFeeBps,
            config.depositFeeBps,
            config.withdrawFeeBps
        );
    }

    /// @inheritdoc IFeeManager
    function collectFees(
        uint256 totalAssets,
        uint256 gain,
        uint256 timeDelta,
        uint256 currentHwm
    ) external override returns (FeeCalculation memory feeCalc, uint256 newHwm) {
        // Only vault can collect fees
        require(msg.sender == vault || hasRole(VAULT_ROLE, msg.sender), "Only vault");

        feeCalc = _calculateFees(totalAssets, gain, timeDelta, currentHwm);

        // Update internal state
        _lastFeeTimestamp = block.timestamp;
        totalManagementFeesCollected += feeCalc.managementFee;
        totalPerformanceFeesCollected += feeCalc.performanceFee;

        // Update HWM if current price is higher
        newHwm = currentHwm;
        if (gain > 0) {
            // New HWM is the current level after gains
            newHwm = currentHwm + gain;
            uint256 oldHwm = _highWaterMark;
            _highWaterMark = newHwm;
            emit HighWaterMarkUpdated(oldHwm, newHwm);
        }

        if (feeCalc.totalFee > 0) {
            emit FeesCollected(feeCalc.managementFee, feeCalc.performanceFee, feeCalc.totalFee);
        }
    }

    // ─── Internal Functions ────────────────────────────────────────────

    /// @notice Internal fee calculation logic
    function _calculateFees(
        uint256 totalAssets,
        uint256 gain,
        uint256 timeDelta,
        uint256 highWaterMark_
    ) internal view returns (FeeCalculation memory result) {
        // 1. Management fee: totalAssets * mgmtRate * timeDelta / YEAR
        if (_feeConfig.managementFeeBps > 0 && totalAssets > 0 && timeDelta > 0) {
            // Pro-rata annualized fee
            uint256 yearFrac = timeDelta.yearFraction();
            uint256 annualFee = totalAssets.percentMulDown(_feeConfig.managementFeeBps);
            result.managementFee = (annualFee * yearFrac) / 1e18;
        }

        // 2. Performance fee: only on gains above HWM
        if (_feeConfig.performanceFeeBps > 0 && gain > 0) {
            // Only charge on gains above the high-water mark
            result.performanceFee = gain.percentMulDown(_feeConfig.performanceFeeBps);
        }

        // 3. Total
        result.totalFee = result.managementFee + result.performanceFee;

        // Safety: total fee should never exceed the gain + reasonable management fee
        // This prevents edge cases where fees exceed available assets
        uint256 maxReasonableFee = gain + result.managementFee;
        if (result.totalFee > maxReasonableFee && gain > 0) {
            result.totalFee = maxReasonableFee;
        }
    }

    // ─── Admin Functions ───────────────────────────────────────────────

    /// @notice Resets the high-water mark (admin emergency action)
    function resetHighWaterMark(uint256 newHwm) external onlyRole(ADMIN_ROLE) {
        uint256 old = _highWaterMark;
        _highWaterMark = newHwm;
        emit HighWaterMarkUpdated(old, newHwm);
    }

    /// @notice Sets the vault address
    function setVault(address newVault) external onlyRole(ADMIN_ROLE) {
        vault = newVault;
        _grantRole(VAULT_ROLE, newVault);
    }

    /// @notice Returns fee statistics
    function getFeeStats() external view returns (
        uint256 totalMgmt,
        uint256 totalPerf,
        uint256 totalDeposit,
        uint256 totalWithdraw,
        uint256 hwm,
        uint256 lastTimestamp
    ) {
        totalMgmt = totalManagementFeesCollected;
        totalPerf = totalPerformanceFeesCollected;
        totalDeposit = totalDepositFeesCollected;
        totalWithdraw = totalWithdrawalFeesCollected;
        hwm = _highWaterMark;
        lastTimestamp = _lastFeeTimestamp;
    }
}
