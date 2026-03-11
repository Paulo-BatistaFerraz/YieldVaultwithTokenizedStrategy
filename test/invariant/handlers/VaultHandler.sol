// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "../../../src/core/VaultCore.sol";
import "../../mocks/MockERC20.sol";

/// @title VaultHandler
/// @notice Actor contract that performs random deposit/withdraw/mint/redeem operations
///         on the vault during invariant testing campaigns
/// @dev Each function is a "target" that the invariant fuzzer can call with random params
contract VaultHandler is CommonBase, StdCheats, StdUtils {
    // ─── State ──────────────────────────────────────────────────────────

    VaultCore public vault;
    MockERC20 public asset;

    /// @notice Array of actors to impersonate during operations
    address[] public actors;

    /// @notice Ghost variable: total assets ever deposited (across all actors)
    uint256 public ghost_totalDeposited;

    /// @notice Ghost variable: total assets ever withdrawn (across all actors)
    uint256 public ghost_totalWithdrawn;

    /// @notice Ghost variable: tracks each actor's cumulative deposit
    mapping(address => uint256) public ghost_depositedByActor;

    /// @notice Ghost variable: tracks each actor's cumulative withdrawal
    mapping(address => uint256) public ghost_withdrawnByActor;

    /// @notice Number of successful deposits
    uint256 public ghost_depositCount;

    /// @notice Number of successful withdrawals
    uint256 public ghost_withdrawCount;

    /// @notice Number of successful mints
    uint256 public ghost_mintCount;

    /// @notice Number of successful redeems
    uint256 public ghost_redeemCount;

    /// @notice Number of reverted calls (for tracking handler health)
    uint256 public ghost_revertCount;

    /// @notice Sum of all shares minted to actors (excluding fee shares)
    uint256 public ghost_totalSharesMinted;

    /// @notice Sum of all shares burned from actors
    uint256 public ghost_totalSharesBurned;

    /// @notice Snapshot of price-per-share after the last harvest
    uint256 public ghost_lastPricePerShare;

    /// @notice Whether PPS has ever decreased (should remain false)
    bool public ghost_ppsDecreased;

    // ─── Constructor ────────────────────────────────────────────────────

    constructor(VaultCore vault_, MockERC20 asset_, address[] memory actors_) {
        vault = vault_;
        asset = asset_;
        actors = actors_;

        // Fund all actors and approve vault
        for (uint256 i = 0; i < actors_.length; i++) {
            asset.mint(actors_[i], 100_000_000e18);
            vm.prank(actors_[i]);
            asset.approve(address(vault_), type(uint256).max);
        }

        ghost_lastPricePerShare = 1e18;
    }

    // ─── Modifier ────────────────────────────────────────────────────

    /// @notice Selects a random actor from the actors array based on seed
    modifier useActor(uint256 seed) {
        address actor = actors[seed % actors.length];
        vm.startPrank(actor);
        _;
        vm.stopPrank();
    }

    // ─── Target Functions ───────────────────────────────────────────────

    /// @notice Deposits a random amount of assets into the vault
    /// @param seed Used to select actor
    /// @param amount The fuzzed deposit amount (bounded internally)
    function deposit(uint256 seed, uint256 amount) external useActor(seed) {
        address actor = actors[seed % actors.length];
        uint256 maxDep = vault.maxDeposit(actor);
        if (maxDep == 0) {
            ghost_revertCount++;
            return;
        }

        amount = bound(amount, 1e6, maxDep > 1e30 ? 1e30 : maxDep);

        // Ensure actor has enough tokens
        uint256 actorBalance = asset.balanceOf(actor);
        if (actorBalance < amount) {
            ghost_revertCount++;
            return;
        }

        try vault.deposit(amount, actor) returns (uint256 shares) {
            ghost_totalDeposited += amount;
            ghost_depositedByActor[actor] += amount;
            ghost_depositCount++;
            ghost_totalSharesMinted += shares;

            _trackPricePerShare();
        } catch {
            ghost_revertCount++;
        }
    }

    /// @notice Withdraws a random amount of assets from the vault
    /// @param seed Used to select actor
    /// @param amount The fuzzed withdrawal amount (bounded internally)
    function withdraw(uint256 seed, uint256 amount) external useActor(seed) {
        address actor = actors[seed % actors.length];
        uint256 maxWith = vault.maxWithdraw(actor);
        if (maxWith == 0) {
            ghost_revertCount++;
            return;
        }

        amount = bound(amount, 1, maxWith);

        try vault.withdraw(amount, actor, actor) returns (uint256 shares) {
            ghost_totalWithdrawn += amount;
            ghost_withdrawnByActor[actor] += amount;
            ghost_withdrawCount++;
            ghost_totalSharesBurned += shares;

            _trackPricePerShare();
        } catch {
            ghost_revertCount++;
        }
    }

    /// @notice Mints exact shares by depositing the required assets
    /// @param seed Used to select actor
    /// @param shares The fuzzed share amount (bounded internally)
    function mint(uint256 seed, uint256 shares) external useActor(seed) {
        address actor = actors[seed % actors.length];
        uint256 maxMint_ = vault.maxMint(actor);
        if (maxMint_ == 0) {
            ghost_revertCount++;
            return;
        }

        shares = bound(shares, 1e6, maxMint_ > 1e30 ? 1e30 : maxMint_);

        uint256 requiredAssets = vault.previewMint(shares);
        uint256 actorBalance = asset.balanceOf(actor);
        if (actorBalance < requiredAssets + requiredAssets / 100) {
            ghost_revertCount++;
            return;
        }

        try vault.mint(shares, actor) returns (uint256 assetsUsed) {
            ghost_totalDeposited += assetsUsed;
            ghost_depositedByActor[actor] += assetsUsed;
            ghost_mintCount++;
            ghost_totalSharesMinted += shares;

            _trackPricePerShare();
        } catch {
            ghost_revertCount++;
        }
    }

    /// @notice Redeems exact shares for assets
    /// @param seed Used to select actor
    /// @param shares The fuzzed share amount (bounded internally)
    function redeem(uint256 seed, uint256 shares) external useActor(seed) {
        address actor = actors[seed % actors.length];
        uint256 maxRedeem_ = vault.maxRedeem(actor);
        if (maxRedeem_ == 0) {
            ghost_revertCount++;
            return;
        }

        shares = bound(shares, 1, maxRedeem_);

        try vault.redeem(shares, actor, actor) returns (uint256 assets) {
            ghost_totalWithdrawn += assets;
            ghost_withdrawnByActor[actor] += assets;
            ghost_redeemCount++;
            ghost_totalSharesBurned += shares;

            _trackPricePerShare();
        } catch {
            ghost_revertCount++;
        }
    }

    /// @notice Transfers shares between actors (to test share accounting invariants)
    /// @param seed Used to select sender
    /// @param receiverSeed Used to select receiver
    /// @param amount Fuzzed share amount
    function transfer(uint256 seed, uint256 receiverSeed, uint256 amount) external useActor(seed) {
        address sender = actors[seed % actors.length];
        address receiver = actors[receiverSeed % actors.length];
        if (sender == receiver) {
            ghost_revertCount++;
            return;
        }

        uint256 senderBal = vault.balanceOf(sender);
        if (senderBal == 0) {
            ghost_revertCount++;
            return;
        }

        amount = bound(amount, 1, senderBal);

        try vault.transfer(receiver, amount) returns (bool success) {
            if (!success) ghost_revertCount++;
            // Transfer doesn't change totalSupply — no ghost update needed
        } catch {
            ghost_revertCount++;
        }
    }

    // ─── Internal Helpers ───────────────────────────────────────────────

    /// @notice Tracks price per share and detects any decreases
    function _trackPricePerShare() internal {
        uint256 supply = vault.totalSupply();
        if (supply == 0) return;

        uint256 currentPPS = (vault.totalAssets() * 1e18) / supply;

        // We only flag a decrease if it's more than rounding dust (2 wei per share)
        if (currentPPS + 2 < ghost_lastPricePerShare) {
            ghost_ppsDecreased = true;
        }

        ghost_lastPricePerShare = currentPPS;
    }

    // ─── View Helpers for Invariant Assertions ──────────────────────────

    /// @notice Returns the total number of operations executed
    function totalOperations() external view returns (uint256) {
        return ghost_depositCount + ghost_withdrawCount + ghost_mintCount + ghost_redeemCount;
    }

    /// @notice Returns the sum of all actor share balances
    function sumOfAllShareBalances() external view returns (uint256 total) {
        for (uint256 i = 0; i < actors.length; i++) {
            total += vault.balanceOf(actors[i]);
        }
    }

    /// @notice Returns the number of actors
    function actorCount() external view returns (uint256) {
        return actors.length;
    }

    /// @notice Returns all actors
    function getActors() external view returns (address[] memory) {
        return actors;
    }
}
