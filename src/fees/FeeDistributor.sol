// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import "@openzeppelin/contracts/access/AccessControl.sol";
import "../libraries/PercentageMath.sol";

/// @title FeeDistributor
/// @notice Distributes collected fee shares to treasury, strategist, and referrer
/// @dev Uses a pull pattern — recipients claim their accumulated fees
contract FeeDistributor is AccessControl {
    using SafeERC20 for IERC20;
    using PercentageMath for uint256;

    // ─── Constants ─────────────────────────────────────────────────────

    bytes32 public constant ADMIN_ROLE = keccak256("ADMIN_ROLE");
    bytes32 public constant VAULT_ROLE = keccak256("VAULT_ROLE");

    uint256 public constant SPLIT_BASIS = 10_000;

    // ─── Structs ───────────────────────────────────────────────────────

    struct FeeRecipients {
        address treasury;
        address strategist;
        address referrer;
    }

    struct FeeSplit {
        uint256 treasuryBps;   // e.g., 7000 = 70%
        uint256 strategistBps; // e.g., 2000 = 20%
        uint256 referrerBps;   // e.g., 1000 = 10%
    }

    // ─── State ─────────────────────────────────────────────────────────

    /// @notice The vault share token used for fee distribution
    address public vaultShareToken;

    /// @notice Fee recipients
    FeeRecipients public recipients;

    /// @notice Fee split configuration
    FeeSplit public feeSplit;

    /// @notice Accumulated unclaimed fees per recipient
    mapping(address => uint256) public unclaimedFees;

    /// @notice Total fees distributed all-time
    uint256 public totalDistributed;

    /// @notice Total fees claimed all-time
    uint256 public totalClaimed;

    // ─── Events ────────────────────────────────────────────────────────

    event FeesDistributed(
        uint256 totalShares,
        uint256 treasuryShare,
        uint256 strategistShare,
        uint256 referrerShare
    );

    event FeesClaimed(address indexed recipient, uint256 amount);
    event RecipientsUpdated(address treasury, address strategist, address referrer);
    event SplitUpdated(uint256 treasuryBps, uint256 strategistBps, uint256 referrerBps);

    // ─── Errors ────────────────────────────────────────────────────────

    error InvalidSplit(uint256 total);
    error InvalidRecipient();
    error NoFeesToClaim();
    error OnlyVault();
    error ZeroAddress();

    // ─── Constructor ───────────────────────────────────────────────────

    constructor(
        address admin_,
        address vaultShareToken_,
        address treasury_,
        address strategist_,
        address referrer_
    ) {
        _grantRole(DEFAULT_ADMIN_ROLE, admin_);
        _grantRole(ADMIN_ROLE, admin_);

        vaultShareToken = vaultShareToken_;

        recipients = FeeRecipients({
            treasury: treasury_,
            strategist: strategist_,
            referrer: referrer_
        });

        // Default split: 70/20/10
        feeSplit = FeeSplit({
            treasuryBps: 7000,
            strategistBps: 2000,
            referrerBps: 1000
        });
    }

    // ─── Core Functions ────────────────────────────────────────────────

    /// @notice Distributes fee shares to recipients based on configured split
    /// @param feeShares The total fee shares to distribute
    function distribute(uint256 feeShares) external {
        if (feeShares == 0) return;

        // Transfer fee shares from sender (vault) to this contract
        IERC20(vaultShareToken).safeTransferFrom(msg.sender, address(this), feeShares);

        // Calculate splits
        uint256 treasuryAmount = feeShares.percentMulDown(feeSplit.treasuryBps);
        uint256 strategistAmount = feeShares.percentMulDown(feeSplit.strategistBps);
        uint256 referrerAmount = feeShares - treasuryAmount - strategistAmount; // Remainder to referrer

        // If no referrer, give their share to treasury
        if (recipients.referrer == address(0)) {
            treasuryAmount += referrerAmount;
            referrerAmount = 0;
        }

        // Accumulate for pull-based claiming
        if (treasuryAmount > 0 && recipients.treasury != address(0)) {
            unclaimedFees[recipients.treasury] += treasuryAmount;
        }
        if (strategistAmount > 0 && recipients.strategist != address(0)) {
            unclaimedFees[recipients.strategist] += strategistAmount;
        }
        if (referrerAmount > 0 && recipients.referrer != address(0)) {
            unclaimedFees[recipients.referrer] += referrerAmount;
        }

        totalDistributed += feeShares;

        emit FeesDistributed(feeShares, treasuryAmount, strategistAmount, referrerAmount);
    }

    /// @notice Allows a recipient to claim their accumulated fees
    function claimFees() external {
        uint256 amount = unclaimedFees[msg.sender];
        if (amount == 0) revert NoFeesToClaim();

        unclaimedFees[msg.sender] = 0;
        totalClaimed += amount;

        IERC20(vaultShareToken).safeTransfer(msg.sender, amount);

        emit FeesClaimed(msg.sender, amount);
    }

    /// @notice Claims fees on behalf of a recipient (admin function)
    /// @param recipient The recipient to claim for
    function claimFeesFor(address recipient) external onlyRole(ADMIN_ROLE) {
        uint256 amount = unclaimedFees[recipient];
        if (amount == 0) revert NoFeesToClaim();

        unclaimedFees[recipient] = 0;
        totalClaimed += amount;

        IERC20(vaultShareToken).safeTransfer(recipient, amount);

        emit FeesClaimed(recipient, amount);
    }

    // ─── Admin Functions ───────────────────────────────────────────────

    /// @notice Updates fee recipients
    function setRecipients(
        address treasury_,
        address strategist_,
        address referrer_
    ) external onlyRole(ADMIN_ROLE) {
        if (treasury_ == address(0)) revert ZeroAddress();

        recipients = FeeRecipients({
            treasury: treasury_,
            strategist: strategist_,
            referrer: referrer_
        });

        emit RecipientsUpdated(treasury_, strategist_, referrer_);
    }

    /// @notice Updates the fee split percentages
    /// @param treasuryBps Treasury share in BPS
    /// @param strategistBps Strategist share in BPS
    /// @param referrerBps Referrer share in BPS
    function setSplit(
        uint256 treasuryBps,
        uint256 strategistBps,
        uint256 referrerBps
    ) external onlyRole(ADMIN_ROLE) {
        uint256 total = treasuryBps + strategistBps + referrerBps;
        if (total != SPLIT_BASIS) revert InvalidSplit(total);

        feeSplit = FeeSplit({
            treasuryBps: treasuryBps,
            strategistBps: strategistBps,
            referrerBps: referrerBps
        });

        emit SplitUpdated(treasuryBps, strategistBps, referrerBps);
    }

    /// @notice Sets the vault share token address
    function setVaultShareToken(address token) external onlyRole(ADMIN_ROLE) {
        if (token == address(0)) revert ZeroAddress();
        vaultShareToken = token;
    }

    // ─── View Functions ────────────────────────────────────────────────

    /// @notice Returns the unclaimed fees for a recipient
    function getUnclaimedFees(address recipient) external view returns (uint256) {
        return unclaimedFees[recipient];
    }

    /// @notice Returns the current fee split
    function getFeeSplit() external view returns (FeeSplit memory) {
        return feeSplit;
    }

    /// @notice Returns the current fee recipients
    function getRecipients() external view returns (FeeRecipients memory) {
        return recipients;
    }

    /// @notice Returns total pending (unclaimed) fees across all recipients
    function totalPendingFees() external view returns (uint256 total) {
        if (recipients.treasury != address(0)) {
            total += unclaimedFees[recipients.treasury];
        }
        if (recipients.strategist != address(0)) {
            total += unclaimedFees[recipients.strategist];
        }
        if (recipients.referrer != address(0)) {
            total += unclaimedFees[recipients.referrer];
        }
    }
}
