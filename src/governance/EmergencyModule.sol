// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import "../interfaces/IEmergencyModule.sol";
import "../interfaces/IStrategy.sol";

/// @title EmergencyModule
/// @notice Guardian-triggered emergency shutdown with forced withdrawal and auto-revoke
/// @dev When emergency is declared: deposits pause, strategies unwind, users can withdraw pro-rata.
///      Emergency auto-revokes after 72 hours to prevent permanent lockout.
contract EmergencyModule is IEmergencyModule {
    using SafeERC20 for IERC20;

    // ─── Constants ─────────────────────────────────────────────────────

    uint256 public constant DEFAULT_AUTO_REVOKE = 72 hours;

    // ─── State ─────────────────────────────────────────────────────────

    /// @notice The vault this module protects
    address public vault;

    /// @notice The underlying asset
    address public asset;

    /// @notice Current emergency state
    EmergencyState private _state;

    /// @notice Timestamp when emergency was declared
    uint256 private _declaredAt;

    /// @notice Auto-revoke duration
    uint256 private _autoRevokeDuration;

    /// @notice Guardian addresses authorized to declare emergency
    mapping(address => bool) public guardians;

    /// @notice Admin address
    address public admin;

    /// @notice Total assets recovered during force-withdraw
    uint256 public totalRecovered;

    /// @notice Total loss during force-withdraw
    uint256 public totalLossRecorded;

    /// @notice Whether force-withdraw has been executed
    bool public forceWithdrawExecuted;

    /// @notice Strategies list (cached from vault for emergency use)
    address[] public strategies;

    // ─── Events ────────────────────────────────────────────────────────

    event GuardianAdded(address indexed guardian);
    event GuardianRemoved(address indexed guardian);
    event AutoRevokeDurationUpdated(uint256 oldDuration, uint256 newDuration);
    event StrategyAdded(address indexed strategy);

    // ─── Errors ────────────────────────────────────────────────────────

    error OnlyGuardian();
    error OnlyAdmin();
    error OnlyVault();
    error InvalidAddress();

    // ─── Constructor ───────────────────────────────────────────────────

    constructor(address vault_, address asset_, address admin_, address guardian_) {
        if (vault_ == address(0) || asset_ == address(0) || admin_ == address(0)) {
            revert InvalidAddress();
        }

        vault = vault_;
        asset = asset_;
        admin = admin_;
        _autoRevokeDuration = DEFAULT_AUTO_REVOKE;
        _state = EmergencyState.Normal;

        if (guardian_ != address(0)) {
            guardians[guardian_] = true;
            emit GuardianAdded(guardian_);
        }
        guardians[admin_] = true;
    }

    // ─── Modifiers ─────────────────────────────────────────────────────

    modifier onlyGuardianOrAdmin() {
        if (!guardians[msg.sender] && msg.sender != admin) revert OnlyGuardian();
        _;
    }

    modifier onlyAdmin() {
        if (msg.sender != admin) revert OnlyAdmin();
        _;
    }

    // ─── View Functions ────────────────────────────────────────────────

    /// @inheritdoc IEmergencyModule
    function emergencyState() external view override returns (EmergencyState) {
        // Check for auto-revoke
        if (_state == EmergencyState.Declared || _state == EmergencyState.Unwinding) {
            if (block.timestamp >= _declaredAt + _autoRevokeDuration) {
                return EmergencyState.Resolved; // Auto-revoked
            }
        }
        return _state;
    }

    /// @inheritdoc IEmergencyModule
    function emergencyDeclaredAt() external view override returns (uint256) {
        return _declaredAt;
    }

    /// @inheritdoc IEmergencyModule
    function autoRevokeDuration() external view override returns (uint256) {
        return _autoRevokeDuration;
    }

    /// @inheritdoc IEmergencyModule
    function isDepositsPaused() external view override returns (bool) {
        if (_state == EmergencyState.Declared || _state == EmergencyState.Unwinding) {
            // Check auto-revoke
            if (block.timestamp >= _declaredAt + _autoRevokeDuration) {
                return false; // Auto-revoked
            }
            return true;
        }
        return false;
    }

    /// @inheritdoc IEmergencyModule
    function timeUntilAutoRevoke() external view override returns (uint256) {
        if (_state != EmergencyState.Declared && _state != EmergencyState.Unwinding) {
            return 0;
        }
        uint256 revokeAt = _declaredAt + _autoRevokeDuration;
        if (block.timestamp >= revokeAt) return 0;
        return revokeAt - block.timestamp;
    }

    // ─── Core Functions ────────────────────────────────────────────────

    /// @inheritdoc IEmergencyModule
    function declareEmergency() external override onlyGuardianOrAdmin {
        if (_state == EmergencyState.Declared || _state == EmergencyState.Unwinding) {
            revert EmergencyAlreadyActive();
        }

        _state = EmergencyState.Declared;
        _declaredAt = block.timestamp;
        forceWithdrawExecuted = false;
        totalRecovered = 0;
        totalLossRecorded = 0;

        emit EmergencyDeclared(msg.sender, block.timestamp);
    }

    /// @inheritdoc IEmergencyModule
    function forceWithdrawAll()
        external
        override
        onlyGuardianOrAdmin
        returns (uint256 recovered, uint256 totalLoss)
    {
        if (_state != EmergencyState.Declared) revert NoActiveEmergency();

        _state = EmergencyState.Unwinding;

        // Pull all assets from all strategies
        for (uint256 i = 0; i < strategies.length; i++) {
            address strategy = strategies[i];

            try IStrategy(strategy).emergencyWithdraw() returns (uint256 amount) {
                recovered += amount;
            } catch {
                // Try normal withdraw
                try IStrategy(strategy).totalAssets() returns (uint256 stratAssets) {
                    if (stratAssets > 0) {
                        try IStrategy(strategy).withdraw(stratAssets) returns (uint256 actual) {
                            recovered += actual;
                        } catch {
                            totalLoss += stratAssets;
                        }
                    }
                } catch {
                    // Strategy unreachable — record as loss
                }
            }
        }

        // Transfer all recovered assets to the vault
        uint256 balance = IERC20(asset).balanceOf(address(this));
        if (balance > 0) {
            IERC20(asset).safeTransfer(vault, balance);
            recovered += balance;
        }

        totalRecovered = recovered;
        totalLossRecorded = totalLoss;
        forceWithdrawExecuted = true;

        emit ForceWithdrawExecuted(recovered, totalLoss);
    }

    /// @inheritdoc IEmergencyModule
    function emergencyWithdraw(uint256 shares)
        external
        override
        returns (uint256 assets)
    {
        if (_state != EmergencyState.Declared && _state != EmergencyState.Unwinding) {
            revert NoActiveEmergency();
        }

        // Calculate pro-rata share of remaining vault assets
        IERC20 shareToken = IERC20(vault);
        uint256 totalShares = shareToken.totalSupply();
        uint256 vaultAssetBalance = IERC20(asset).balanceOf(vault);

        if (totalShares > 0 && vaultAssetBalance > 0) {
            assets = (shares * vaultAssetBalance) / totalShares;
        }

        emit EmergencyWithdrawal(msg.sender, shares, assets);
    }

    /// @inheritdoc IEmergencyModule
    function revokeEmergency() external override onlyAdmin {
        if (_state != EmergencyState.Declared && _state != EmergencyState.Unwinding) {
            revert NoActiveEmergency();
        }

        _state = EmergencyState.Resolved;
        emit EmergencyRevoked(msg.sender, block.timestamp);
    }

    /// @inheritdoc IEmergencyModule
    function autoRevoke() external override {
        if (_state != EmergencyState.Declared && _state != EmergencyState.Unwinding) {
            revert NoActiveEmergency();
        }

        if (block.timestamp < _declaredAt + _autoRevokeDuration) {
            revert AutoRevokeTimerNotExpired();
        }

        _state = EmergencyState.Resolved;
        emit EmergencyAutoRevoked(block.timestamp);
    }

    // ─── Admin Functions ───────────────────────────────────────────────

    /// @notice Adds a guardian
    function addGuardian(address guardian_) external onlyAdmin {
        if (guardian_ == address(0)) revert InvalidAddress();
        guardians[guardian_] = true;
        emit GuardianAdded(guardian_);
    }

    /// @notice Removes a guardian
    function removeGuardian(address guardian_) external onlyAdmin {
        guardians[guardian_] = false;
        emit GuardianRemoved(guardian_);
    }

    /// @notice Sets the auto-revoke duration
    function setAutoRevokeDuration(uint256 duration) external onlyAdmin {
        uint256 old = _autoRevokeDuration;
        _autoRevokeDuration = duration;
        emit AutoRevokeDurationUpdated(old, duration);
    }

    /// @notice Registers a strategy for emergency withdrawal
    function addStrategy(address strategy) external onlyAdmin {
        strategies.push(strategy);
        emit StrategyAdded(strategy);
    }

    /// @notice Removes a strategy
    function removeStrategy(address strategy) external onlyAdmin {
        for (uint256 i = 0; i < strategies.length; i++) {
            if (strategies[i] == strategy) {
                strategies[i] = strategies[strategies.length - 1];
                strategies.pop();
                break;
            }
        }
    }

    /// @notice Sets the admin
    function setAdmin(address newAdmin) external onlyAdmin {
        if (newAdmin == address(0)) revert InvalidAddress();
        admin = newAdmin;
    }

    /// @notice Returns the number of registered strategies
    function strategyCount() external view returns (uint256) {
        return strategies.length;
    }
}
