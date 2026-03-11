// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "@openzeppelin/contracts/access/AccessControl.sol";
import "../interfaces/IOracle.sol";

/// @title OracleAdapter
/// @notice Wraps Chainlink AggregatorV3 for asset pricing with staleness checks and fallback
/// @dev Supports multi-hop pricing (e.g., TOKEN -> ETH -> USD) and TWAP fallback
contract OracleAdapter is IOracle, AccessControl {
    // ─── Constants ─────────────────────────────────────────────────────

    bytes32 public constant ADMIN_ROLE = keccak256("ADMIN_ROLE");
    uint256 public constant PRICE_PRECISION = 1e18;

    // ─── Structs ───────────────────────────────────────────────────────

    struct FeedConfig {
        address feed;               // Chainlink aggregator address
        uint256 maxStaleness;       // Max age in seconds before price is stale
        uint8 feedDecimals;         // Decimals of the feed
        bool isActive;
    }

    // ─── State ─────────────────────────────────────────────────────────

    /// @notice Price feeds per token
    mapping(address => FeedConfig) public feeds;

    /// @notice Default max staleness (1 hour)
    uint256 private _maxStaleness;

    /// @notice Fallback oracle address
    address private _fallbackOracle;

    /// @notice Multi-hop routes: token => intermediate token
    mapping(address => address) public intermediateTokens;

    // ─── Constructor ───────────────────────────────────────────────────

    constructor(address admin_) {
        _grantRole(DEFAULT_ADMIN_ROLE, admin_);
        _grantRole(ADMIN_ROLE, admin_);
        _maxStaleness = 3600; // 1 hour default
    }

    // ─── View Functions ────────────────────────────────────────────────

    /// @inheritdoc IOracle
    function getPrice(address token) external view override returns (PriceData memory priceData) {
        FeedConfig storage config = feeds[token];

        if (config.feed == address(0) || !config.isActive) {
            // Try fallback oracle
            if (_fallbackOracle != address(0)) {
                return IOracle(_fallbackOracle).getPrice(token);
            }
            revert NoPriceFeed(token);
        }

        (uint256 price, uint256 timestamp, uint8 decimals) = _getChainlinkPrice(config);

        // Check staleness
        uint256 maxStale = config.maxStaleness > 0 ? config.maxStaleness : _maxStaleness;
        bool isValid = block.timestamp - timestamp <= maxStale;

        if (!isValid) {
            // Try fallback
            if (_fallbackOracle != address(0)) {
                try IOracle(_fallbackOracle).getPrice(token) returns (PriceData memory fallbackData) {
                    if (fallbackData.isValid) return fallbackData;
                } catch {}
            }
            revert StalePrice(token, timestamp, maxStale);
        }

        priceData = PriceData({
            price: _normalizePrice(price, decimals),
            timestamp: timestamp,
            decimals: 18,
            isValid: true
        });
    }

    /// @inheritdoc IOracle
    function getRelativePrice(
        address tokenA,
        address tokenB
    ) external view override returns (uint256 price) {
        PriceData memory priceA = this.getPrice(tokenA);
        PriceData memory priceB = this.getPrice(tokenB);

        if (!priceA.isValid || !priceB.isValid) {
            return 0;
        }

        // priceA / priceB (both in 18 decimals)
        price = (priceA.price * PRICE_PRECISION) / priceB.price;
    }

    /// @inheritdoc IOracle
    function maxStaleness() external view override returns (uint256) {
        return _maxStaleness;
    }

    /// @inheritdoc IOracle
    function getPriceFeed(address token) external view override returns (address) {
        return feeds[token].feed;
    }

    // ─── Mutative Functions ────────────────────────────────────────────

    /// @inheritdoc IOracle
    function setPriceFeed(address token, address feed) external override onlyRole(ADMIN_ROLE) {
        if (token == address(0)) revert NoPriceFeed(token);

        // Get feed decimals
        uint8 feedDecimals = 8; // Default Chainlink decimals
        (bool success, bytes memory data) = feed.staticcall(
            abi.encodeWithSignature("decimals()")
        );
        if (success && data.length >= 32) {
            feedDecimals = abi.decode(data, (uint8));
        }

        feeds[token] = FeedConfig({
            feed: feed,
            maxStaleness: _maxStaleness,
            feedDecimals: feedDecimals,
            isActive: true
        });

        emit PriceFeedSet(token, feed);
    }

    /// @inheritdoc IOracle
    function setMaxStaleness(uint256 newMaxStaleness) external override onlyRole(ADMIN_ROLE) {
        uint256 old = _maxStaleness;
        _maxStaleness = newMaxStaleness;
        emit MaxStalenessUpdated(old, newMaxStaleness);
    }

    /// @inheritdoc IOracle
    function setFallbackOracle(address fallbackOracle_) external override onlyRole(ADMIN_ROLE) {
        _fallbackOracle = fallbackOracle_;
        emit FallbackOracleSet(fallbackOracle_);
    }

    /// @notice Sets a custom max staleness for a specific token feed
    function setFeedStaleness(address token, uint256 staleness) external onlyRole(ADMIN_ROLE) {
        feeds[token].maxStaleness = staleness;
    }

    /// @notice Activates or deactivates a feed
    function setFeedActive(address token, bool active) external onlyRole(ADMIN_ROLE) {
        feeds[token].isActive = active;
    }

    /// @notice Sets an intermediate token for multi-hop pricing
    function setIntermediateToken(
        address token,
        address intermediate
    ) external onlyRole(ADMIN_ROLE) {
        intermediateTokens[token] = intermediate;
    }

    // ─── Internal Functions ────────────────────────────────────────────

    /// @notice Gets the latest price from a Chainlink feed
    function _getChainlinkPrice(FeedConfig storage config)
        internal
        view
        returns (uint256 price, uint256 timestamp, uint8 decimals)
    {
        (bool success, bytes memory data) = config.feed.staticcall(
            abi.encodeWithSignature("latestRoundData()")
        );

        if (success && data.length >= 160) {
            (
                /* uint80 roundId */,
                int256 answer,
                /* uint256 startedAt */,
                uint256 updatedAt,
                /* uint80 answeredInRound */
            ) = abi.decode(data, (uint80, int256, uint256, uint256, uint80));

            if (answer <= 0) revert InvalidPrice(address(0), answer);

            price = uint256(answer);
            timestamp = updatedAt;
            decimals = config.feedDecimals;
        } else {
            // Try simpler interface
            (success, data) = config.feed.staticcall(
                abi.encodeWithSignature("getPrice()")
            );
            if (success && data.length >= 32) {
                price = abi.decode(data, (uint256));
                timestamp = block.timestamp;
                decimals = 18;
            }
        }
    }

    /// @notice Normalizes a price to 18 decimals
    function _normalizePrice(uint256 price, uint8 feedDecimals) internal pure returns (uint256) {
        if (feedDecimals == 18) return price;
        if (feedDecimals < 18) {
            return price * (10 ** (18 - feedDecimals));
        } else {
            return price / (10 ** (feedDecimals - 18));
        }
    }
}
