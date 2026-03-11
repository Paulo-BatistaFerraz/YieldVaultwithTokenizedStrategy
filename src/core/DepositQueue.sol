// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import "../libraries/TimeLib.sol";

/// @title DepositQueue
/// @notice Optional epoch-based deposit queue for batch processing
/// @dev Useful when strategies require batch deployment (e.g., entering LP at specific price).
///      Users request deposits, a keeper processes them at epoch boundaries.
contract DepositQueue {
    using SafeERC20 for IERC20;
    using TimeLib for uint256;

    // ─── Structs ───────────────────────────────────────────────────────

    struct DepositRequest {
        address depositor;       // Who deposited the assets
        address receiver;        // Who receives the shares
        uint256 assets;          // Amount of assets deposited
        uint256 shares;          // Shares minted (0 until processed)
        uint256 epochId;         // Epoch this request belongs to
        uint256 requestedAt;     // Timestamp
        bool processed;          // Whether shares have been minted
        bool cancelled;          // Whether the request was cancelled
    }

    struct EpochInfo {
        uint256 totalAssets;     // Total assets queued in this epoch
        uint256 totalShares;     // Total shares minted for this epoch (set on processing)
        uint256 processedAt;     // When the epoch was processed
        bool isProcessed;        // Whether the epoch has been processed
    }

    // ─── State ─────────────────────────────────────────────────────────

    /// @notice The vault address
    address public vault;

    /// @notice The underlying asset
    IERC20 public asset;

    /// @notice Epoch length in seconds
    uint256 public epochLength;

    /// @notice Next request ID
    uint256 public nextRequestId;

    /// @notice All deposit requests
    mapping(uint256 => DepositRequest) public requests;

    /// @notice Epoch information
    mapping(uint256 => EpochInfo) public epochs;

    /// @notice Request IDs per epoch
    mapping(uint256 => uint256[]) public epochRequests;

    /// @notice User's request IDs
    mapping(address => uint256[]) public userRequests;

    /// @notice Total assets currently queued (not yet processed)
    uint256 public totalQueued;

    // ─── Events ────────────────────────────────────────────────────────

    event DepositRequested(
        uint256 indexed requestId,
        address indexed depositor,
        address indexed receiver,
        uint256 assets,
        uint256 epochId
    );

    event DepositsProcessed(
        uint256 indexed epochId,
        uint256 totalAssets,
        uint256 totalShares,
        uint256 requestCount
    );

    event DepositCancelled(uint256 indexed requestId, address indexed depositor, uint256 assets);

    event SharesClaimed(uint256 indexed requestId, address indexed receiver, uint256 shares);

    event EpochLengthUpdated(uint256 oldLength, uint256 newLength);

    // ─── Errors ────────────────────────────────────────────────────────

    error OnlyVault();
    error ZeroAmount();
    error RequestNotFound(uint256 requestId);
    error RequestAlreadyProcessed();
    error RequestAlreadyCancelled();
    error NotRequestOwner(uint256 requestId);
    error EpochNotProcessed(uint256 epochId);
    error EpochAlreadyProcessed(uint256 epochId);
    error CurrentEpochNotFinished();
    error SharesAlreadyClaimed(uint256 requestId);
    error InvalidEpochLength();

    // ─── Constructor ───────────────────────────────────────────────────

    constructor(address vault_, address asset_, uint256 epochLength_) {
        if (epochLength_ == 0) revert InvalidEpochLength();
        vault = vault_;
        asset = IERC20(asset_);
        epochLength = epochLength_;
    }

    // ─── Modifiers ─────────────────────────────────────────────────────

    modifier onlyVault() {
        if (msg.sender != vault) revert OnlyVault();
        _;
    }

    // ─── Core Functions ────────────────────────────────────────────────

    /// @notice Request a deposit into the vault queue
    /// @param depositor The address providing assets
    /// @param receiver The address receiving shares
    /// @param assets The amount of assets to deposit
    /// @return requestId The unique request identifier
    function requestDeposit(
        address depositor,
        address receiver,
        uint256 assets
    ) external onlyVault returns (uint256 requestId) {
        if (assets == 0) revert ZeroAmount();

        uint256 currentEpochId = TimeLib.currentEpoch(epochLength);
        requestId = nextRequestId++;

        requests[requestId] = DepositRequest({
            depositor: depositor,
            receiver: receiver,
            assets: assets,
            shares: 0,
            epochId: currentEpochId,
            requestedAt: block.timestamp,
            processed: false,
            cancelled: false
        });

        epochs[currentEpochId].totalAssets += assets;
        epochRequests[currentEpochId].push(requestId);
        userRequests[depositor].push(requestId);
        totalQueued += assets;

        emit DepositRequested(requestId, depositor, receiver, assets, currentEpochId);
    }

    /// @notice Process all deposits for a completed epoch
    /// @param epochId The epoch to process
    /// @param totalSharesMinted The total shares minted for all assets in this epoch
    function processDeposits(
        uint256 epochId,
        uint256 totalSharesMinted
    ) external onlyVault {
        EpochInfo storage epoch = epochs[epochId];
        if (epoch.isProcessed) revert EpochAlreadyProcessed(epochId);

        // Ensure epoch has finished
        uint256 currentEpochId = TimeLib.currentEpoch(epochLength);
        if (epochId >= currentEpochId) revert CurrentEpochNotFinished();

        uint256 epochTotal = epoch.totalAssets;
        uint256[] storage reqIds = epochRequests[epochId];
        uint256 processedCount = 0;

        for (uint256 i = 0; i < reqIds.length; i++) {
            DepositRequest storage req = requests[reqIds[i]];
            if (req.cancelled) continue;

            // Pro-rata share allocation
            uint256 userShares = (req.assets * totalSharesMinted) / epochTotal;
            req.shares = userShares;
            req.processed = true;
            processedCount++;
        }

        epoch.totalShares = totalSharesMinted;
        epoch.processedAt = block.timestamp;
        epoch.isProcessed = true;
        totalQueued -= epochTotal;

        emit DepositsProcessed(epochId, epochTotal, totalSharesMinted, processedCount);
    }

    /// @notice Cancel a pending deposit request
    /// @param requestId The request to cancel
    /// @return assets The assets being returned
    function cancelRequest(uint256 requestId) external returns (uint256 assets) {
        DepositRequest storage req = requests[requestId];
        if (req.depositor == address(0)) revert RequestNotFound(requestId);
        if (req.processed) revert RequestAlreadyProcessed();
        if (req.cancelled) revert RequestAlreadyCancelled();
        if (msg.sender != req.depositor && msg.sender != vault) {
            revert NotRequestOwner(requestId);
        }

        req.cancelled = true;
        assets = req.assets;

        epochs[req.epochId].totalAssets -= assets;
        totalQueued -= assets;

        emit DepositCancelled(requestId, req.depositor, assets);
    }

    /// @notice Claim minted shares from a processed deposit request
    /// @param requestId The request to claim
    /// @return shares The shares to transfer
    /// @return receiver The receiver address
    function claimShares(uint256 requestId)
        external
        returns (uint256 shares, address receiver)
    {
        DepositRequest storage req = requests[requestId];
        if (req.depositor == address(0)) revert RequestNotFound(requestId);
        if (!req.processed) revert EpochNotProcessed(req.epochId);
        if (req.cancelled) revert RequestAlreadyCancelled();
        if (req.shares == 0) revert SharesAlreadyClaimed(requestId);
        if (msg.sender != req.depositor && msg.sender != req.receiver && msg.sender != vault) {
            revert NotRequestOwner(requestId);
        }

        shares = req.shares;
        receiver = req.receiver;
        req.shares = 0; // Mark as claimed

        emit SharesClaimed(requestId, receiver, shares);
    }

    // ─── View Functions ────────────────────────────────────────────────

    /// @notice Returns the current epoch ID
    function currentEpochId() external view returns (uint256) {
        return TimeLib.currentEpoch(epochLength);
    }

    /// @notice Returns the total assets queued in a specific epoch
    function getEpochAssets(uint256 epochId) external view returns (uint256) {
        return epochs[epochId].totalAssets;
    }

    /// @notice Returns request IDs for a specific epoch
    function getEpochRequestIds(uint256 epochId) external view returns (uint256[] memory) {
        return epochRequests[epochId];
    }

    /// @notice Returns all request IDs for a user
    function getUserRequestIds(address user) external view returns (uint256[] memory) {
        return userRequests[user];
    }

    /// @notice Returns whether a specific epoch has been processed
    function isEpochProcessed(uint256 epochId) external view returns (bool) {
        return epochs[epochId].isProcessed;
    }

    /// @notice Sets the epoch length (vault-only)
    function setEpochLength(uint256 newLength) external onlyVault {
        if (newLength == 0) revert InvalidEpochLength();
        uint256 old = epochLength;
        epochLength = newLength;
        emit EpochLengthUpdated(old, newLength);
    }
}
