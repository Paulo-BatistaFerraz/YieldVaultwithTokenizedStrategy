// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import "../interfaces/IStrategy.sol";
import "../libraries/PercentageMath.sol";

/// @title StrategyMigrator
/// @notice Safely migrates assets from one strategy to another using a pull-then-push pattern
/// @dev Performs old.withdraw(all) -> new.deposit(all). Reverts if loss exceeds tolerance.
contract StrategyMigrator {
    using SafeERC20 for IERC20;
    using PercentageMath for uint256;

    // ─── Structs ───────────────────────────────────────────────────────

    struct MigrationPlan {
        address oldStrategy;
        address newStrategy;
        address asset;
        uint256 expectedAssets;
        uint256 maxMigrationLossBps;
        uint256 preparedAt;
        bool executed;
        bool cancelled;
    }

    // ─── State ─────────────────────────────────────────────────────────

    /// @notice The vault address
    address public vault;

    /// @notice Admin address
    address public admin;

    /// @notice Default maximum acceptable loss during migration (in BPS)
    uint256 public defaultMaxMigrationLoss;

    /// @notice Next migration plan ID
    uint256 public nextMigrationId;

    /// @notice Migration plans
    mapping(uint256 => MigrationPlan) public migrations;

    /// @notice Minimum time between prepare and execute (safety delay)
    uint256 public migrationDelay;

    // ─── Events ────────────────────────────────────────────────────────

    event MigrationPrepared(
        uint256 indexed migrationId,
        address indexed oldStrategy,
        address indexed newStrategy,
        uint256 expectedAssets
    );

    event MigrationExecuted(
        uint256 indexed migrationId,
        address indexed oldStrategy,
        address indexed newStrategy,
        uint256 assetsTransferred,
        uint256 loss
    );

    event MigrationCancelled(uint256 indexed migrationId);

    event DefaultMaxLossUpdated(uint256 oldMax, uint256 newMax);
    event MigrationDelayUpdated(uint256 oldDelay, uint256 newDelay);

    // ─── Errors ────────────────────────────────────────────────────────

    error OnlyVaultOrAdmin();
    error InvalidMigration(uint256 migrationId);
    error MigrationNotReady(uint256 migrationId, uint256 readyAt);
    error MigrationAlreadyExecuted(uint256 migrationId);
    error MigrationCancelled_(uint256 migrationId);
    error ExcessiveMigrationLoss(uint256 loss, uint256 maxLoss);
    error InvalidAddress();
    error SameStrategy();

    // ─── Constructor ───────────────────────────────────────────────────

    constructor(address vault_, address admin_) {
        if (vault_ == address(0)) revert InvalidAddress();
        vault = vault_;
        admin = admin_ != address(0) ? admin_ : vault_;
        defaultMaxMigrationLoss = 100; // 1% default
        migrationDelay = 3600; // 1 hour safety delay
    }

    // ─── Modifiers ─────────────────────────────────────────────────────

    modifier onlyVaultOrAdmin() {
        if (msg.sender != vault && msg.sender != admin) revert OnlyVaultOrAdmin();
        _;
    }

    // ─── Core Functions ────────────────────────────────────────────────

    /// @notice Prepares a migration plan — signals the old strategy
    /// @param oldStrategy The strategy to migrate from
    /// @param newStrategy The strategy to migrate to
    /// @param maxLossBps Maximum acceptable loss in BPS (0 = use default)
    /// @return migrationId The ID of the prepared migration
    function prepareMigration(
        address oldStrategy,
        address newStrategy,
        uint256 maxLossBps
    ) external onlyVaultOrAdmin returns (uint256 migrationId) {
        if (oldStrategy == address(0) || newStrategy == address(0)) revert InvalidAddress();
        if (oldStrategy == newStrategy) revert SameStrategy();

        uint256 expectedAssets = IStrategy(oldStrategy).totalAssets();

        migrationId = nextMigrationId++;
        migrations[migrationId] = MigrationPlan({
            oldStrategy: oldStrategy,
            newStrategy: newStrategy,
            asset: IStrategy(oldStrategy).want(),
            expectedAssets: expectedAssets,
            maxMigrationLossBps: maxLossBps > 0 ? maxLossBps : defaultMaxMigrationLoss,
            preparedAt: block.timestamp,
            executed: false,
            cancelled: false
        });

        emit MigrationPrepared(migrationId, oldStrategy, newStrategy, expectedAssets);
    }

    /// @notice Executes a prepared migration
    /// @param migrationId The migration to execute
    /// @return assetsTransferred The amount of assets actually transferred
    function executeMigration(uint256 migrationId)
        external
        onlyVaultOrAdmin
        returns (uint256 assetsTransferred)
    {
        MigrationPlan storage plan = migrations[migrationId];

        if (plan.oldStrategy == address(0)) revert InvalidMigration(migrationId);
        if (plan.executed) revert MigrationAlreadyExecuted(migrationId);
        if (plan.cancelled) revert MigrationCancelled_(migrationId);

        // Check delay
        uint256 readyAt = plan.preparedAt + migrationDelay;
        if (block.timestamp < readyAt) revert MigrationNotReady(migrationId, readyAt);

        address oldStrategy = plan.oldStrategy;
        address newStrategy = plan.newStrategy;
        address assetAddr = plan.asset;

        // Step 1: Withdraw all from old strategy
        uint256 balBefore = IERC20(assetAddr).balanceOf(address(this));

        // Try migrate first (strategy-level migration)
        try IStrategy(oldStrategy).migrate(newStrategy) {
            // Strategy handled the migration internally
        } catch {
            // Fallback: manual withdraw + deposit
            try IStrategy(oldStrategy).emergencyWithdraw() returns (uint256) {
                // Assets should be in the migrator now or in the vault
            } catch {
                try IStrategy(oldStrategy).withdraw(plan.expectedAssets) returns (uint256) {
                    // Withdrawn to migrator
                } catch {
                    revert InvalidMigration(migrationId);
                }
            }
        }

        uint256 balAfter = IERC20(assetAddr).balanceOf(address(this));
        assetsTransferred = balAfter - balBefore;

        // Also check if assets went directly to new strategy
        uint256 newStrategyAssets = IStrategy(newStrategy).totalAssets();

        // Step 2: Check loss tolerance
        uint256 totalRecovered = assetsTransferred + newStrategyAssets;
        if (totalRecovered < plan.expectedAssets) {
            uint256 loss = plan.expectedAssets - totalRecovered;
            uint256 maxLoss = plan.expectedAssets.percentMul(plan.maxMigrationLossBps);
            if (loss > maxLoss) {
                revert ExcessiveMigrationLoss(loss, maxLoss);
            }
        }

        // Step 3: Deposit recovered assets into new strategy
        if (assetsTransferred > 0) {
            IERC20(assetAddr).approve(newStrategy, assetsTransferred);
            IStrategy(newStrategy).deposit(assetsTransferred);
        }

        plan.executed = true;

        uint256 actualLoss = plan.expectedAssets > totalRecovered
            ? plan.expectedAssets - totalRecovered
            : 0;

        emit MigrationExecuted(
            migrationId,
            oldStrategy,
            newStrategy,
            assetsTransferred,
            actualLoss
        );
    }

    /// @notice Cancels a prepared migration
    /// @param migrationId The migration to cancel
    function cancelMigration(uint256 migrationId) external onlyVaultOrAdmin {
        MigrationPlan storage plan = migrations[migrationId];
        if (plan.oldStrategy == address(0)) revert InvalidMigration(migrationId);
        if (plan.executed) revert MigrationAlreadyExecuted(migrationId);

        plan.cancelled = true;

        emit MigrationCancelled(migrationId);
    }

    // ─── Admin Functions ───────────────────────────────────────────────

    /// @notice Sets the default max migration loss
    function setDefaultMaxLoss(uint256 newMaxBps) external onlyVaultOrAdmin {
        uint256 old = defaultMaxMigrationLoss;
        defaultMaxMigrationLoss = newMaxBps;
        emit DefaultMaxLossUpdated(old, newMaxBps);
    }

    /// @notice Sets the migration delay
    function setMigrationDelay(uint256 newDelay) external onlyVaultOrAdmin {
        uint256 old = migrationDelay;
        migrationDelay = newDelay;
        emit MigrationDelayUpdated(old, newDelay);
    }

    /// @notice Sets a new admin
    function setAdmin(address newAdmin) external onlyVaultOrAdmin {
        if (newAdmin == address(0)) revert InvalidAddress();
        admin = newAdmin;
    }

    // ─── View Functions ────────────────────────────────────────────────

    /// @notice Returns a migration plan
    function getMigration(uint256 migrationId) external view returns (MigrationPlan memory) {
        return migrations[migrationId];
    }

    /// @notice Returns whether a migration is ready to execute
    function isMigrationReady(uint256 migrationId) external view returns (bool) {
        MigrationPlan storage plan = migrations[migrationId];
        return !plan.executed &&
               !plan.cancelled &&
               plan.oldStrategy != address(0) &&
               block.timestamp >= plan.preparedAt + migrationDelay;
    }
}
