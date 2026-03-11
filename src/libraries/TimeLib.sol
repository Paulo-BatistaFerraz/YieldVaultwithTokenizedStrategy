// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title TimeLib
/// @notice Block-based time calculation utilities and epoch boundary helpers
/// @dev Used by fee calculations and deposit queue timing
library TimeLib {
    // ─── Constants ─────────────────────────────────────────────────────

    /// @notice Seconds in a year (365.25 days to account for leap years)
    uint256 internal constant SECONDS_PER_YEAR = 365.25 days;

    /// @notice Seconds in a day
    uint256 internal constant SECONDS_PER_DAY = 1 days;

    /// @notice Seconds in an hour
    uint256 internal constant SECONDS_PER_HOUR = 1 hours;

    /// @notice Default epoch length (1 day)
    uint256 internal constant DEFAULT_EPOCH_LENGTH = 1 days;

    // ─── Errors ────────────────────────────────────────────────────────

    error InvalidEpochLength();
    error TimestampInFuture(uint256 timestamp, uint256 blockTimestamp);

    // ─── Epoch Functions ───────────────────────────────────────────────

    /// @notice Calculates the current epoch ID based on block timestamp
    /// @param epochLength The length of each epoch in seconds
    /// @return epochId The current epoch number
    function currentEpoch(uint256 epochLength) internal view returns (uint256 epochId) {
        if (epochLength == 0) revert InvalidEpochLength();
        epochId = block.timestamp / epochLength;
    }

    /// @notice Returns the start timestamp of a given epoch
    /// @param epochId The epoch number
    /// @param epochLength The length of each epoch in seconds
    /// @return start The start timestamp of the epoch
    function epochStart(uint256 epochId, uint256 epochLength) internal pure returns (uint256 start) {
        if (epochLength == 0) revert InvalidEpochLength();
        start = epochId * epochLength;
    }

    /// @notice Returns the end timestamp of a given epoch
    /// @param epochId The epoch number
    /// @param epochLength The length of each epoch in seconds
    /// @return end The end timestamp of the epoch (exclusive)
    function epochEnd(uint256 epochId, uint256 epochLength) internal pure returns (uint256 end) {
        if (epochLength == 0) revert InvalidEpochLength();
        end = (epochId + 1) * epochLength;
    }

    /// @notice Returns seconds elapsed since the start of the current epoch
    /// @param epochLength The length of each epoch in seconds
    /// @return elapsed Seconds into the current epoch
    function secondsSinceEpoch(uint256 epochLength) internal view returns (uint256 elapsed) {
        if (epochLength == 0) revert InvalidEpochLength();
        elapsed = block.timestamp % epochLength;
    }

    /// @notice Returns seconds remaining until the end of the current epoch
    /// @param epochLength The length of each epoch in seconds
    /// @return remaining Seconds until epoch end
    function secondsUntilEpochEnd(uint256 epochLength) internal view returns (uint256 remaining) {
        if (epochLength == 0) revert InvalidEpochLength();
        remaining = epochLength - (block.timestamp % epochLength);
    }

    // ─── Time Delta Functions ──────────────────────────────────────────

    /// @notice Calculates the time elapsed since a given timestamp
    /// @param since The starting timestamp
    /// @return delta The time elapsed in seconds
    function timeSince(uint256 since) internal view returns (uint256 delta) {
        if (since > block.timestamp) return 0;
        delta = block.timestamp - since;
    }

    /// @notice Calculates the time elapsed between two timestamps
    /// @param from The start timestamp
    /// @param to The end timestamp
    /// @return delta The time difference in seconds
    function timeBetween(uint256 from, uint256 to) internal pure returns (uint256 delta) {
        if (from > to) return 0;
        delta = to - from;
    }

    /// @notice Returns the pro-rata fraction of a year that has elapsed
    /// @param timeDelta The time period in seconds
    /// @return fraction The fraction of a year (WAD precision, 1e18 = 1 year)
    function yearFraction(uint256 timeDelta) internal pure returns (uint256 fraction) {
        fraction = (timeDelta * 1e18) / SECONDS_PER_YEAR;
    }

    /// @notice Checks if a deadline has passed
    /// @param deadline The deadline timestamp
    /// @return expired True if the deadline has passed
    function isExpired(uint256 deadline) internal view returns (bool expired) {
        expired = block.timestamp >= deadline;
    }
}
