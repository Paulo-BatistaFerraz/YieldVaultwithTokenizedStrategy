// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title IStrategyRouter
/// @notice Interface for routing vault capital across multiple strategies
/// @dev The router manages strategy allocation weights and capital distribution
interface IStrategyRouter {
    // ─── Structs ───────────────────────────────────────────────────────

    struct StrategyAllocation {
        address strategy;
        uint256 targetWeight;    // Target allocation weight in BPS (out of 10000)
        uint256 currentDebt;     // Current amount deployed to this strategy
        bool isActive;
    }

    struct RebalanceResult {
        address strategy;
        int256 delta;            // Positive = deposit more, negative = withdraw
    }

    // ─── Events ────────────────────────────────────────────────────────

    /// @notice Emitted when a strategy is added to the router
    event StrategyAdded(address indexed strategy, uint256 weight);

    /// @notice Emitted when a strategy is removed from the router
    event StrategyRemoved(address indexed strategy);

    /// @notice Emitted when strategy weights are updated
    event WeightsUpdated(address[] strategies, uint256[] weights);

    /// @notice Emitted when capital is allocated to a strategy
    event Allocated(address indexed strategy, uint256 amount);

    /// @notice Emitted when capital is deallocated from a strategy
    event Deallocated(address indexed strategy, uint256 amount);

    /// @notice Emitted when rebalancing is executed
    event Rebalanced(RebalanceResult[] results);

    // ─── Errors ────────────────────────────────────────────────────────

    /// @notice Thrown when too many strategies are added
    error TooManyStrategies(uint256 count, uint256 max);

    /// @notice Thrown when strategy is already registered
    error StrategyAlreadyExists(address strategy);

    /// @notice Thrown when strategy is not registered
    error StrategyNotFound(address strategy);

    /// @notice Thrown when weights don't sum to 10000
    error InvalidWeights(uint256 totalWeight);

    /// @notice Thrown when allocation amount is zero
    error ZeroAllocation();

    /// @notice Thrown when there are no active strategies
    error NoActiveStrategies();

    // ─── View Functions ────────────────────────────────────────────────

    /// @notice Returns the address of the vault this router serves
    function vault() external view returns (address);

    /// @notice Returns all registered strategies
    function getStrategies() external view returns (address[] memory);

    /// @notice Returns the allocation details for a specific strategy
    function getStrategyAllocation(address strategy) external view returns (StrategyAllocation memory);

    /// @notice Returns the total assets deployed across all strategies
    function totalDeployed() external view returns (uint256);

    /// @notice Returns the number of active strategies
    function activeStrategyCount() external view returns (uint256);

    /// @notice Returns the maximum number of strategies allowed
    function maxStrategies() external view returns (uint256);

    /// @notice Calculates the rebalance deltas needed to align with target weights
    function calculateRebalance() external view returns (RebalanceResult[] memory);

    // ─── Mutative Functions ────────────────────────────────────────────

    /// @notice Adds a new strategy with a target weight
    /// @param strategy The strategy contract address
    /// @param weight The target weight in BPS
    function addStrategy(address strategy, uint256 weight) external;

    /// @notice Removes a strategy, withdrawing all its assets first
    /// @param strategy The strategy to remove
    function removeStrategy(address strategy) external;

    /// @notice Updates target weights for all strategies
    /// @param strategies Array of strategy addresses
    /// @param weights Array of weights in BPS (must sum to 10000)
    function setWeights(address[] calldata strategies, uint256[] calldata weights) external;

    /// @notice Allocates assets across strategies according to weights
    /// @param amount Total amount to allocate
    function allocate(uint256 amount) external;

    /// @notice Deallocates assets from strategies (least-performing first)
    /// @param amount Total amount to withdraw from strategies
    /// @return actualAmount The actual amount retrieved
    function deallocate(uint256 amount) external returns (uint256 actualAmount);

    /// @notice Rebalances all strategies to match target weights
    function rebalance() external;

    /// @notice Harvests all active strategies
    function harvestAll() external;
}
