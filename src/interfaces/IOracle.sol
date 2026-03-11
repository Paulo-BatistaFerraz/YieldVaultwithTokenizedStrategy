// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title IOracle
/// @notice Interface for price oracles used in asset valuation
/// @dev Supports both Chainlink-style feeds and TWAP oracles
interface IOracle {
    // ─── Structs ───────────────────────────────────────────────────────

    struct PriceData {
        uint256 price;           // Price with 18 decimal precision
        uint256 timestamp;       // When the price was last updated
        uint8 decimals;          // Decimals of the price feed
        bool isValid;            // Whether the price passed staleness checks
    }

    // ─── Events ────────────────────────────────────────────────────────

    /// @notice Emitted when a price feed is set for a token
    event PriceFeedSet(address indexed token, address indexed feed);

    /// @notice Emitted when max staleness is updated
    event MaxStalenessUpdated(uint256 oldStaleness, uint256 newStaleness);

    /// @notice Emitted when fallback oracle is set
    event FallbackOracleSet(address indexed fallbackOracle);

    // ─── Errors ────────────────────────────────────────────────────────

    /// @notice Thrown when price is stale (older than maxStaleness)
    error StalePrice(address token, uint256 lastUpdate, uint256 maxStaleness);

    /// @notice Thrown when no price feed is set for token
    error NoPriceFeed(address token);

    /// @notice Thrown when price is invalid (zero or negative)
    error InvalidPrice(address token, int256 price);

    /// @notice Thrown when the oracle round is incomplete
    error IncompleteRound(uint80 roundId);

    // ─── View Functions ────────────────────────────────────────────────

    /// @notice Returns the latest price for a token in 18-decimal precision
    /// @param token The token address to get price for
    /// @return priceData The price data including timestamp and validity
    function getPrice(address token) external view returns (PriceData memory priceData);

    /// @notice Returns the price of tokenA denominated in tokenB
    /// @param tokenA The base token
    /// @param tokenB The quote token
    /// @return price The relative price with 18 decimals
    function getRelativePrice(address tokenA, address tokenB) external view returns (uint256 price);

    /// @notice Returns the maximum staleness period in seconds
    function maxStaleness() external view returns (uint256);

    /// @notice Returns the price feed address for a given token
    function getPriceFeed(address token) external view returns (address);

    // ─── Mutative Functions ────────────────────────────────────────────

    /// @notice Sets the Chainlink price feed for a token
    /// @param token The token address
    /// @param feed The Chainlink aggregator address
    function setPriceFeed(address token, address feed) external;

    /// @notice Updates the maximum staleness period
    /// @param newMaxStaleness The new staleness threshold in seconds
    function setMaxStaleness(uint256 newMaxStaleness) external;

    /// @notice Sets the fallback oracle to use when primary is down
    /// @param fallbackOracle The fallback oracle address
    function setFallbackOracle(address fallbackOracle) external;
}
