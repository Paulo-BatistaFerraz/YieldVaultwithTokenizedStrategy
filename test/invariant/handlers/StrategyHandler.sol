// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "../../../src/core/VaultCore.sol";
import "../../mocks/MockERC20.sol";
import "../../mocks/MockStrategy.sol";

/// @title StrategyHandler
/// @notice Actor contract that performs strategy-level operations during invariant testing:
///         harvest, deploy, withdraw, simulate yield, and simulate loss
/// @dev Called by the invariant fuzzer to exercise strategy interactions with the vault
contract StrategyHandler is CommonBase, StdCheats, StdUtils {
    // ─── State ──────────────────────────────────────────────────────────

    VaultCore public vault;
    MockERC20 public asset;
    MockStrategy public strategy;
    address public admin;

    /// @notice Ghost variable: total yield generated across all harvests
    uint256 public ghost_totalYieldGenerated;

    /// @notice Ghost variable: total losses reported across all harvests
    uint256 public ghost_totalLossReported;

    /// @notice Ghost variable: number of successful harvests
    uint256 public ghost_harvestCount;

    /// @notice Ghost variable: total capital deployed to strategy
    uint256 public ghost_totalDeployed;

    /// @notice Ghost variable: total capital withdrawn from strategy
    uint256 public ghost_totalRecovered;

    /// @notice Ghost variable: total yield simulated (minted to strategy)
    uint256 public ghost_totalYieldSimulated;

    /// @notice Ghost variable: total loss simulated (burned from strategy)
    uint256 public ghost_totalLossSimulated;

    /// @notice Ghost variable: number of reverted operations
    uint256 public ghost_revertCount;

    /// @notice Snapshot of vault totalAssets before last harvest
    uint256 public ghost_preHarvestTotalAssets;

    /// @notice Snapshot of vault totalAssets after last harvest
    uint256 public ghost_postHarvestTotalAssets;

    // ─── Constructor ────────────────────────────────────────────────────

    constructor(
        VaultCore vault_,
        MockERC20 asset_,
        MockStrategy strategy_,
        address admin_
    ) {
        vault = vault_;
        asset = asset_;
        strategy = strategy_;
        admin = admin_;
    }

    // ─── Target Functions ───────────────────────────────────────────────

    /// @notice Simulates yield generation and triggers a harvest
    /// @param yieldAmount The amount of yield to simulate (bounded internally)
    function simulateYieldAndHarvest(uint256 yieldAmount) external {
        uint256 stratBal = asset.balanceOf(address(strategy));
        if (stratBal == 0) {
            ghost_revertCount++;
            return;
        }

        // Bound yield to a reasonable percentage of strategy balance (0-20%)
        yieldAmount = bound(yieldAmount, 0, stratBal / 5);

        if (yieldAmount > 0) {
            // Mint yield tokens directly to the strategy
            asset.mint(address(strategy), yieldAmount);
            strategy.setGain(yieldAmount);
            ghost_totalYieldSimulated += yieldAmount;
            ghost_totalYieldGenerated += yieldAmount;
        }

        ghost_preHarvestTotalAssets = vault.totalAssets();

        vm.prank(admin);
        try vault.harvest() {
            ghost_harvestCount++;
            ghost_postHarvestTotalAssets = vault.totalAssets();
        } catch {
            ghost_revertCount++;
        }
    }

    /// @notice Simulates a loss event on the strategy and harvests
    /// @param lossAmount The loss to simulate (bounded internally)
    function simulateLossAndHarvest(uint256 lossAmount) external {
        uint256 stratBal = asset.balanceOf(address(strategy));
        if (stratBal == 0) {
            ghost_revertCount++;
            return;
        }

        // Bound loss to at most 10% of strategy balance
        lossAmount = bound(lossAmount, 0, stratBal / 10);

        if (lossAmount > 0) {
            // Burn tokens from strategy to simulate loss
            asset.burn(address(strategy), lossAmount);
            strategy.setLoss(lossAmount);
            ghost_totalLossSimulated += lossAmount;
            ghost_totalLossReported += lossAmount;
        }

        ghost_preHarvestTotalAssets = vault.totalAssets();

        vm.prank(admin);
        try vault.harvest() {
            ghost_harvestCount++;
            ghost_postHarvestTotalAssets = vault.totalAssets();
        } catch {
            ghost_revertCount++;
        }
    }

    /// @notice Deploys idle capital from vault to the strategy
    /// @param amount The amount to deploy (bounded internally)
    function deployToStrategy(uint256 amount) external {
        uint256 idle = vault.totalIdle();
        if (idle == 0) {
            ghost_revertCount++;
            return;
        }

        // Keep some idle — deploy at most 80% of idle
        uint256 maxDeploy = (idle * 80) / 100;
        if (maxDeploy == 0) {
            ghost_revertCount++;
            return;
        }
        amount = bound(amount, 1, maxDeploy);

        vm.prank(admin);
        try vault.deployToStrategy(address(strategy), amount) {
            ghost_totalDeployed += amount;
        } catch {
            ghost_revertCount++;
        }
    }

    /// @notice Withdraws capital from strategy back to vault
    /// @param amount The amount to withdraw (bounded internally)
    function withdrawFromStrategy(uint256 amount) external {
        uint256 stratBal = asset.balanceOf(address(strategy));
        if (stratBal == 0) {
            ghost_revertCount++;
            return;
        }

        amount = bound(amount, 1, stratBal);

        vm.prank(admin);
        try vault.withdrawFromStrategy(address(strategy), amount) {
            ghost_totalRecovered += amount;
        } catch {
            ghost_revertCount++;
        }
    }

    /// @notice Triggers a plain harvest without yield or loss simulation
    function harvestOnly() external {
        ghost_preHarvestTotalAssets = vault.totalAssets();

        vm.prank(admin);
        try vault.harvest() {
            ghost_harvestCount++;
            ghost_postHarvestTotalAssets = vault.totalAssets();
        } catch {
            ghost_revertCount++;
        }
    }

    /// @notice Advances the block timestamp to bypass harvest cooldowns
    /// @param timeDelta The seconds to warp forward (bounded internally)
    function warpTime(uint256 timeDelta) external {
        timeDelta = bound(timeDelta, 1 hours, 30 days);
        vm.warp(block.timestamp + timeDelta);
    }

    // ─── View Helpers ───────────────────────────────────────────────────

    /// @notice Returns the total net yield (yield - loss)
    function netYield() external view returns (int256) {
        return int256(ghost_totalYieldGenerated) - int256(ghost_totalLossReported);
    }

    /// @notice Returns total strategy operations count
    function totalOperations() external view returns (uint256) {
        return ghost_harvestCount + ghost_totalDeployed + ghost_totalRecovered;
    }
}
