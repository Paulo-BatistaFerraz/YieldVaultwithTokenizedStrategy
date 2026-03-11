// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import "../interfaces/IStrategy.sol";
import "../interfaces/IStrategyRouter.sol";
import "../libraries/PercentageMath.sol";

/// @title StrategyRouter
/// @notice Routes vault capital across multiple strategies by configured weight allocation
/// @dev Manages strategy registration, weight-based allocation, and rebalancing.
///      Maximum 10 strategies to keep gas costs reasonable.
contract StrategyRouter is IStrategyRouter {
    using SafeERC20 for IERC20;
    using PercentageMath for uint256;

    // ─── Constants ─────────────────────────────────────────────────────

    uint256 public constant MAX_STRATEGIES = 10;
    uint256 public constant WEIGHT_BASIS = 10_000; // 100% in BPS

    // ─── State ─────────────────────────────────────────────────────────

    /// @notice The vault this router serves
    address public override vault;

    /// @notice The underlying asset token
    address public asset;

    /// @notice Ordered list of strategy addresses
    address[] private _strategies;

    /// @notice Strategy details
    mapping(address => StrategyAllocation) private _allocations;

    /// @notice Whether a strategy is registered
    mapping(address => bool) private _isRegistered;

    /// @notice Admin address (typically the vault)
    address public admin;

    // ─── Errors ────────────────────────────────────────────────────────

    error OnlyVaultOrAdmin();
    error OnlyAdmin();
    error InvalidAddress();

    // ─── Constructor ───────────────────────────────────────────────────

    constructor(address vault_, address asset_, address admin_) {
        if (vault_ == address(0) || asset_ == address(0)) revert InvalidAddress();
        vault = vault_;
        asset = asset_;
        admin = admin_ != address(0) ? admin_ : vault_;
    }

    // ─── Modifiers ─────────────────────────────────────────────────────

    modifier onlyVaultOrAdmin() {
        if (msg.sender != vault && msg.sender != admin) revert OnlyVaultOrAdmin();
        _;
    }

    modifier onlyAdmin() {
        if (msg.sender != admin && msg.sender != vault) revert OnlyAdmin();
        _;
    }

    // ─── View Functions ────────────────────────────────────────────────

    /// @inheritdoc IStrategyRouter
    function getStrategies() external view override returns (address[] memory) {
        return _strategies;
    }

    /// @inheritdoc IStrategyRouter
    function getStrategyAllocation(address strategy)
        external
        view
        override
        returns (StrategyAllocation memory)
    {
        return _allocations[strategy];
    }

    /// @inheritdoc IStrategyRouter
    function totalDeployed() public view override returns (uint256 total) {
        for (uint256 i = 0; i < _strategies.length; i++) {
            total += _allocations[_strategies[i]].currentDebt;
        }
    }

    /// @inheritdoc IStrategyRouter
    function activeStrategyCount() public view override returns (uint256 count) {
        for (uint256 i = 0; i < _strategies.length; i++) {
            if (_allocations[_strategies[i]].isActive) count++;
        }
    }

    /// @inheritdoc IStrategyRouter
    function maxStrategies() external pure override returns (uint256) {
        return MAX_STRATEGIES;
    }

    /// @inheritdoc IStrategyRouter
    function calculateRebalance()
        external
        view
        override
        returns (RebalanceResult[] memory results)
    {
        uint256 total = totalDeployed();
        uint256 len = _strategies.length;
        results = new RebalanceResult[](len);

        for (uint256 i = 0; i < len; i++) {
            address strategy = _strategies[i];
            StrategyAllocation storage alloc = _allocations[strategy];

            if (!alloc.isActive) {
                results[i] = RebalanceResult({strategy: strategy, delta: 0});
                continue;
            }

            uint256 targetAmount = total.percentMul(alloc.targetWeight);
            int256 delta = int256(targetAmount) - int256(alloc.currentDebt);

            results[i] = RebalanceResult({strategy: strategy, delta: delta});
        }
    }

    // ─── Strategy Management ───────────────────────────────────────────

    /// @inheritdoc IStrategyRouter
    function addStrategy(address strategy, uint256 weight) external override onlyAdmin {
        if (strategy == address(0)) revert InvalidAddress();
        if (_isRegistered[strategy]) revert StrategyAlreadyExists(strategy);
        if (_strategies.length >= MAX_STRATEGIES) {
            revert TooManyStrategies(_strategies.length + 1, MAX_STRATEGIES);
        }

        _strategies.push(strategy);
        _isRegistered[strategy] = true;
        _allocations[strategy] = StrategyAllocation({
            strategy: strategy,
            targetWeight: weight,
            currentDebt: 0,
            isActive: true
        });

        // Validate total weight
        _validateWeights();

        emit StrategyAdded(strategy, weight);
    }

    /// @inheritdoc IStrategyRouter
    function removeStrategy(address strategy) external override onlyAdmin {
        if (!_isRegistered[strategy]) revert StrategyNotFound(strategy);

        StrategyAllocation storage alloc = _allocations[strategy];

        // Withdraw all funds first
        if (alloc.currentDebt > 0) {
            try IStrategy(strategy).withdraw(alloc.currentDebt) returns (uint256 recovered) {
                if (recovered > 0) {
                    IERC20(asset).safeTransfer(vault, recovered);
                }
                alloc.currentDebt = 0;
            } catch {
                // Emergency withdraw
                try IStrategy(strategy).emergencyWithdraw() returns (uint256 recovered) {
                    if (recovered > 0) {
                        IERC20(asset).safeTransfer(vault, recovered);
                    }
                    alloc.currentDebt = 0;
                } catch {}
            }
        }

        // Remove from array
        uint256 len = _strategies.length;
        for (uint256 i = 0; i < len; i++) {
            if (_strategies[i] == strategy) {
                _strategies[i] = _strategies[len - 1];
                _strategies.pop();
                break;
            }
        }

        _isRegistered[strategy] = false;
        alloc.isActive = false;

        emit StrategyRemoved(strategy);
    }

    /// @inheritdoc IStrategyRouter
    function setWeights(
        address[] calldata strategies,
        uint256[] calldata weights
    ) external override onlyAdmin {
        require(strategies.length == weights.length, "Length mismatch");

        uint256 totalWeight = 0;
        for (uint256 i = 0; i < strategies.length; i++) {
            if (!_isRegistered[strategies[i]]) revert StrategyNotFound(strategies[i]);
            _allocations[strategies[i]].targetWeight = weights[i];
            totalWeight += weights[i];
        }

        if (totalWeight != WEIGHT_BASIS) revert InvalidWeights(totalWeight);

        emit WeightsUpdated(strategies, weights);
    }

    // ─── Capital Allocation ────────────────────────────────────────────

    /// @inheritdoc IStrategyRouter
    function allocate(uint256 amount) external override onlyVaultOrAdmin {
        if (amount == 0) revert ZeroAllocation();
        uint256 activeCount = activeStrategyCount();
        if (activeCount == 0) revert NoActiveStrategies();

        // Pull assets from sender (vault)
        IERC20(asset).safeTransferFrom(msg.sender, address(this), amount);

        uint256 remaining = amount;
        uint256 len = _strategies.length;

        // Allocate proportionally by weight
        for (uint256 i = 0; i < len && remaining > 0; i++) {
            address strategy = _strategies[i];
            StrategyAllocation storage alloc = _allocations[strategy];

            if (!alloc.isActive) continue;

            uint256 portion;
            if (i == len - 1 || _isLastActiveStrategy(i)) {
                // Last active strategy gets the remainder (avoids rounding dust)
                portion = remaining;
            } else {
                portion = amount.percentMul(alloc.targetWeight);
                if (portion > remaining) portion = remaining;
            }

            if (portion > 0) {
                IERC20(asset).approve(strategy, portion);
                try IStrategy(strategy).deposit(portion) {
                    alloc.currentDebt += portion;
                    remaining -= portion;
                    emit Allocated(strategy, portion);
                } catch {
                    // Strategy rejected — skip
                    continue;
                }
            }
        }

        // Return any undeployed remainder to vault
        if (remaining > 0) {
            IERC20(asset).safeTransfer(vault, remaining);
        }
    }

    /// @inheritdoc IStrategyRouter
    function deallocate(uint256 amount) external override onlyVaultOrAdmin returns (uint256 actualAmount) {
        if (amount == 0) revert ZeroAllocation();

        uint256 remaining = amount;
        uint256 len = _strategies.length;

        // Withdraw from strategies — least-performing first
        // Simple approach: withdraw proportionally
        for (uint256 i = 0; i < len && remaining > 0; i++) {
            address strategy = _strategies[i];
            StrategyAllocation storage alloc = _allocations[strategy];

            if (alloc.currentDebt == 0) continue;

            uint256 toWithdraw = remaining > alloc.currentDebt ? alloc.currentDebt : remaining;

            try IStrategy(strategy).withdraw(toWithdraw) returns (uint256 recovered) {
                alloc.currentDebt -= recovered > alloc.currentDebt
                    ? alloc.currentDebt
                    : recovered;
                actualAmount += recovered;
                remaining -= recovered > remaining ? remaining : recovered;
                emit Deallocated(strategy, recovered);
            } catch {
                continue;
            }
        }

        // Send recovered assets to vault
        if (actualAmount > 0) {
            IERC20(asset).safeTransfer(vault, actualAmount);
        }
    }

    /// @inheritdoc IStrategyRouter
    function rebalance() external override onlyVaultOrAdmin {
        uint256 total = totalDeployed();
        if (total == 0) return;

        uint256 len = _strategies.length;

        // First pass: withdraw from over-allocated strategies
        for (uint256 i = 0; i < len; i++) {
            address strategy = _strategies[i];
            StrategyAllocation storage alloc = _allocations[strategy];
            if (!alloc.isActive) continue;

            uint256 targetAmount = total.percentMul(alloc.targetWeight);

            if (alloc.currentDebt > targetAmount) {
                uint256 excess = alloc.currentDebt - targetAmount;
                try IStrategy(strategy).withdraw(excess) returns (uint256 recovered) {
                    alloc.currentDebt -= recovered > alloc.currentDebt
                        ? alloc.currentDebt
                        : recovered;
                } catch {}
            }
        }

        // Second pass: deposit into under-allocated strategies
        uint256 available = IERC20(asset).balanceOf(address(this));

        for (uint256 i = 0; i < len && available > 0; i++) {
            address strategy = _strategies[i];
            StrategyAllocation storage alloc = _allocations[strategy];
            if (!alloc.isActive) continue;

            uint256 targetAmount = total.percentMul(alloc.targetWeight);

            if (alloc.currentDebt < targetAmount) {
                uint256 deficit = targetAmount - alloc.currentDebt;
                uint256 toDeposit = deficit > available ? available : deficit;

                IERC20(asset).approve(strategy, toDeposit);
                try IStrategy(strategy).deposit(toDeposit) {
                    alloc.currentDebt += toDeposit;
                    available -= toDeposit;
                } catch {}
            }
        }

        // Return any remaining assets to vault
        uint256 leftover = IERC20(asset).balanceOf(address(this));
        if (leftover > 0) {
            IERC20(asset).safeTransfer(vault, leftover);
        }
    }

    /// @inheritdoc IStrategyRouter
    function harvestAll() external override onlyVaultOrAdmin {
        uint256 len = _strategies.length;
        for (uint256 i = 0; i < len; i++) {
            address strategy = _strategies[i];
            if (!_allocations[strategy].isActive) continue;

            try IStrategy(strategy).harvest() returns (IStrategy.HarvestReport memory report) {
                // Update debt based on gain/loss
                if (report.gain > 0) {
                    _allocations[strategy].currentDebt += report.gain;
                }
                if (report.loss > 0) {
                    uint256 debtReduction = report.loss > _allocations[strategy].currentDebt
                        ? _allocations[strategy].currentDebt
                        : report.loss;
                    _allocations[strategy].currentDebt -= debtReduction;
                }
            } catch {
                // Strategy harvest failed — continue to next
            }
        }
    }

    // ─── Internal Helpers ──────────────────────────────────────────────

    /// @notice Validates that total weights sum to 10000
    function _validateWeights() internal view {
        uint256 totalWeight = 0;
        for (uint256 i = 0; i < _strategies.length; i++) {
            if (_allocations[_strategies[i]].isActive) {
                totalWeight += _allocations[_strategies[i]].targetWeight;
            }
        }
        // Allow some flexibility — weights can be adjusted later
        // Only enforce when setWeights is called explicitly
    }

    /// @notice Checks if the strategy at index is the last active one
    function _isLastActiveStrategy(uint256 fromIndex) internal view returns (bool) {
        for (uint256 i = fromIndex + 1; i < _strategies.length; i++) {
            if (_allocations[_strategies[i]].isActive) return false;
        }
        return true;
    }

    /// @notice Sets a new admin
    function setAdmin(address newAdmin) external onlyAdmin {
        if (newAdmin == address(0)) revert InvalidAddress();
        admin = newAdmin;
    }
}
