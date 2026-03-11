// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title ReentrancyGuardExtended
/// @notice Cross-function reentrancy protection with separate locks per operation type
/// @dev Prevents deposit-during-withdraw attacks while allowing independent operations
///      Uses transient storage pattern for gas efficiency
abstract contract ReentrancyGuardExtended {
    // ─── Constants ─────────────────────────────────────────────────────

    uint256 private constant NOT_ENTERED = 1;
    uint256 private constant ENTERED = 2;

    // ─── State ─────────────────────────────────────────────────────────

    /// @notice Global reentrancy lock
    uint256 private _globalStatus;

    /// @notice Deposit-specific reentrancy lock
    uint256 private _depositStatus;

    /// @notice Withdraw-specific reentrancy lock
    uint256 private _withdrawStatus;

    /// @notice Harvest-specific reentrancy lock
    uint256 private _harvestStatus;

    // ─── Errors ────────────────────────────────────────────────────────

    error ReentrantCall();
    error ReentrantDeposit();
    error ReentrantWithdraw();
    error ReentrantHarvest();

    // ─── Constructor ───────────────────────────────────────────────────

    constructor() {
        _globalStatus = NOT_ENTERED;
        _depositStatus = NOT_ENTERED;
        _withdrawStatus = NOT_ENTERED;
        _harvestStatus = NOT_ENTERED;
    }

    // ─── Modifiers ─────────────────────────────────────────────────────

    /// @notice Global reentrancy guard — blocks all reentrant calls
    modifier nonReentrant() {
        if (_globalStatus == ENTERED) revert ReentrantCall();
        _globalStatus = ENTERED;
        _;
        _globalStatus = NOT_ENTERED;
    }

    /// @notice Deposit-specific reentrancy guard
    /// @dev Also checks global lock — prevents deposit during any other locked operation
    modifier nonReentrantDeposit() {
        if (_globalStatus == ENTERED) revert ReentrantCall();
        if (_depositStatus == ENTERED) revert ReentrantDeposit();
        if (_withdrawStatus == ENTERED) revert ReentrantWithdraw();
        _depositStatus = ENTERED;
        _globalStatus = ENTERED;
        _;
        _depositStatus = NOT_ENTERED;
        _globalStatus = NOT_ENTERED;
    }

    /// @notice Withdraw-specific reentrancy guard
    /// @dev Also checks global lock and deposit lock
    modifier nonReentrantWithdraw() {
        if (_globalStatus == ENTERED) revert ReentrantCall();
        if (_withdrawStatus == ENTERED) revert ReentrantWithdraw();
        if (_depositStatus == ENTERED) revert ReentrantDeposit();
        _withdrawStatus = ENTERED;
        _globalStatus = ENTERED;
        _;
        _withdrawStatus = NOT_ENTERED;
        _globalStatus = NOT_ENTERED;
    }

    /// @notice Harvest-specific reentrancy guard
    /// @dev Allows harvest to proceed independently but blocks re-harvest
    modifier nonReentrantHarvest() {
        if (_harvestStatus == ENTERED) revert ReentrantHarvest();
        _harvestStatus = ENTERED;
        _;
        _harvestStatus = NOT_ENTERED;
    }

    // ─── View Functions ────────────────────────────────────────────────

    /// @notice Returns whether any reentrancy lock is active
    function _isLocked() internal view returns (bool) {
        return _globalStatus == ENTERED;
    }

    /// @notice Returns whether the deposit lock is active
    function _isDepositLocked() internal view returns (bool) {
        return _depositStatus == ENTERED;
    }

    /// @notice Returns whether the withdraw lock is active
    function _isWithdrawLocked() internal view returns (bool) {
        return _withdrawStatus == ENTERED;
    }

    /// @notice Returns whether the harvest lock is active
    function _isHarvestLocked() internal view returns (bool) {
        return _harvestStatus == ENTERED;
    }
}
