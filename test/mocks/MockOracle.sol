// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title MockOracle
/// @notice Controllable price oracle for testing
contract MockOracle {
    struct PriceInfo {
        int256 price;
        uint256 updatedAt;
        uint8 decimals;
        uint80 roundId;
    }

    mapping(address => PriceInfo) public prices;
    uint8 public defaultDecimals;
    bool public shouldRevert;

    constructor() {
        defaultDecimals = 8;
    }

    function setPrice(address token, int256 price) external {
        prices[token] = PriceInfo({
            price: price,
            updatedAt: block.timestamp,
            decimals: defaultDecimals,
            roundId: 1
        });
    }

    function setPriceWithTimestamp(address token, int256 price, uint256 updatedAt) external {
        prices[token] = PriceInfo({
            price: price,
            updatedAt: updatedAt,
            decimals: defaultDecimals,
            roundId: 1
        });
    }

    function setShouldRevert(bool revert_) external {
        shouldRevert = revert_;
    }

    function setDecimals(uint8 dec) external {
        defaultDecimals = dec;
    }

    // Chainlink AggregatorV3 interface
    function latestRoundData() external view returns (
        uint80 roundId,
        int256 answer,
        uint256 startedAt,
        uint256 updatedAt,
        uint80 answeredInRound
    ) {
        require(!shouldRevert, "MockOracle: reverted");
        // Return a default price if none set
        return (1, 100000000, block.timestamp, block.timestamp, 1);
    }

    function decimals() external view returns (uint8) {
        return defaultDecimals;
    }

    // Generic price getter
    function getPrice() external view returns (uint256) {
        require(!shouldRevert, "MockOracle: reverted");
        return 1e18; // 1.0 in 18 decimals
    }

    function getPrice(address token) external view returns (uint256 price, uint256 timestamp) {
        PriceInfo storage info = prices[token];
        if (info.price > 0) {
            price = uint256(info.price);
            timestamp = info.updatedAt;
        } else {
            price = 1e18;
            timestamp = block.timestamp;
        }
    }
}
