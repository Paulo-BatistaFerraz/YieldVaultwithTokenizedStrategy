// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

/// @title WithdrawQueue
/// @notice FIFO queue for processing withdrawals when vault has insufficient idle liquidity
/// @dev When the vault cannot immediately fulfill a withdrawal, users can queue their request.
///      A keeper processes the queue after strategies return funds.
contract WithdrawQueue {
    using SafeERC20 for IERC20;

    // ─── Structs ───────────────────────────────────────────────────────

    struct WithdrawRequest {
        address owner;           // The address that requested the withdrawal
        address receiver;        // The address that will receive assets
        uint256 shares;          // Number of shares to burn
        uint256 assets;          // Estimated assets at time of request
        uint256 requestedAt;     // Timestamp of the request
        bool processed;          // Whether the request has been processed
        bool cancelled;          // Whether the request was cancelled
    }

    // ─── State ─────────────────────────────────────────────────────────

    /// @notice The vault address
    address public vault;

    /// @notice The vault share token
    address public shareToken;

    /// @notice Maximum number of requests in the queue
    uint256 public maxQueueDepth;

    /// @notice Current number of pending requests
    uint256 public pendingCount;

    /// @notice Next request ID to assign
    uint256 public nextRequestId;

    /// @notice Next request ID to process (FIFO head)
    uint256 public nextProcessId;

    /// @notice Total shares currently queued for withdrawal
    uint256 public totalQueuedShares;

    /// @notice Request storage
    mapping(uint256 => WithdrawRequest) public requests;

    /// @notice User's active request IDs
    mapping(address => uint256[]) public userRequestIds;

    // ─── Events ────────────────────────────────────────────────────────

    /// @notice Emitted when a withdrawal request is submitted
    event WithdrawRequested(
        uint256 indexed requestId,
        address indexed owner,
        address indexed receiver,
        uint256 shares,
        uint256 estimatedAssets
    );

    /// @notice Emitted when a withdrawal request is processed
    event WithdrawProcessed(
        uint256 indexed requestId,
        address indexed owner,
        uint256 shares,
        uint256 assets
    );

    /// @notice Emitted when a withdrawal request is cancelled
    event WithdrawCancelled(uint256 indexed requestId, address indexed owner);

    /// @notice Emitted when batch processing completes
    event BatchProcessed(uint256 count, uint256 totalAssets);

    // ─── Errors ────────────────────────────────────────────────────────

    error OnlyVault();
    error QueueFull();
    error InvalidRequestId(uint256 requestId);
    error RequestAlreadyProcessed(uint256 requestId);
    error RequestAlreadyCancelled(uint256 requestId);
    error NotRequestOwner(uint256 requestId, address caller);
    error NoRequestsToProcess();
    error InsufficientFundsForProcessing(uint256 needed, uint256 available);
    error ZeroShares();

    // ─── Constructor ───────────────────────────────────────────────────

    constructor(address vault_, address shareToken_, uint256 maxDepth) {
        vault = vault_;
        shareToken = shareToken_;
        maxQueueDepth = maxDepth > 0 ? maxDepth : 100;
    }

    // ─── Modifiers ─────────────────────────────────────────────────────

    modifier onlyVault() {
        if (msg.sender != vault) revert OnlyVault();
        _;
    }

    // ─── Core Functions ────────────────────────────────────────────────

    /// @notice Submits a withdrawal request to the queue
    /// @param owner The owner of the shares being withdrawn
    /// @param receiver The address that will receive the assets
    /// @param shares The number of shares to burn
    /// @param estimatedAssets The estimated asset value at time of request
    /// @return requestId The ID of the created request
    function requestWithdraw(
        address owner,
        address receiver,
        uint256 shares,
        uint256 estimatedAssets
    ) external onlyVault returns (uint256 requestId) {
        if (shares == 0) revert ZeroShares();
        if (pendingCount >= maxQueueDepth) revert QueueFull();

        requestId = nextRequestId++;

        requests[requestId] = WithdrawRequest({
            owner: owner,
            receiver: receiver,
            shares: shares,
            assets: estimatedAssets,
            requestedAt: block.timestamp,
            processed: false,
            cancelled: false
        });

        userRequestIds[owner].push(requestId);
        pendingCount++;
        totalQueuedShares += shares;

        emit WithdrawRequested(requestId, owner, receiver, shares, estimatedAssets);
    }

    /// @notice Processes pending withdrawal requests in FIFO order
    /// @param maxCount Maximum number of requests to process in this batch
    /// @param availableAssets The assets available in the vault for processing
    /// @param convertShares Function callback to get asset value per share (passed as actual amount)
    /// @return processedCount Number of requests processed
    /// @return totalAssetsUsed Total assets distributed
    function processWithdrawals(
        uint256 maxCount,
        uint256 availableAssets,
        function(uint256) external view returns (uint256) convertShares
    ) external onlyVault returns (uint256 processedCount, uint256 totalAssetsUsed) {
        uint256 remaining = availableAssets;

        for (uint256 i = 0; i < maxCount && nextProcessId < nextRequestId; i++) {
            WithdrawRequest storage req = requests[nextProcessId];

            // Skip cancelled requests
            if (req.cancelled) {
                nextProcessId++;
                continue;
            }

            // Skip already processed
            if (req.processed) {
                nextProcessId++;
                continue;
            }

            // Calculate current asset value for shares
            uint256 assetsOwed = convertShares(req.shares);

            // Stop if insufficient funds
            if (assetsOwed > remaining) break;

            // Process this request
            req.processed = true;
            req.assets = assetsOwed;
            remaining -= assetsOwed;
            totalAssetsUsed += assetsOwed;
            processedCount++;
            pendingCount--;
            totalQueuedShares -= req.shares;

            emit WithdrawProcessed(nextProcessId, req.owner, req.shares, assetsOwed);
            nextProcessId++;
        }

        if (processedCount > 0) {
            emit BatchProcessed(processedCount, totalAssetsUsed);
        }
    }

    /// @notice Simplified processWithdrawals without callback — uses stored estimated assets
    /// @param maxCount Maximum requests to process
    /// @param availableAssets Available assets for processing
    /// @return processedCount Number processed
    /// @return totalAssetsUsed Total assets distributed
    function processWithdrawalsSimple(
        uint256 maxCount,
        uint256 availableAssets
    ) external onlyVault returns (uint256 processedCount, uint256 totalAssetsUsed) {
        uint256 remaining = availableAssets;

        for (uint256 i = 0; i < maxCount && nextProcessId < nextRequestId; i++) {
            WithdrawRequest storage req = requests[nextProcessId];

            if (req.cancelled || req.processed) {
                nextProcessId++;
                continue;
            }

            if (req.assets > remaining) break;

            req.processed = true;
            remaining -= req.assets;
            totalAssetsUsed += req.assets;
            processedCount++;
            pendingCount--;
            totalQueuedShares -= req.shares;

            emit WithdrawProcessed(nextProcessId, req.owner, req.shares, req.assets);
            nextProcessId++;
        }

        if (processedCount > 0) {
            emit BatchProcessed(processedCount, totalAssetsUsed);
        }
    }

    /// @notice Allows a user to claim their processed withdrawal
    /// @param requestId The request ID to claim
    /// @return assets The assets to transfer to the user
    /// @return receiver The receiver address
    function claimWithdrawal(uint256 requestId)
        external
        returns (uint256 assets, address receiver)
    {
        WithdrawRequest storage req = requests[requestId];
        if (req.owner == address(0)) revert InvalidRequestId(requestId);
        if (!req.processed) revert InvalidRequestId(requestId);
        if (req.cancelled) revert RequestAlreadyCancelled(requestId);
        if (msg.sender != req.owner && msg.sender != vault) {
            revert NotRequestOwner(requestId, msg.sender);
        }

        assets = req.assets;
        receiver = req.receiver;

        // Mark as fully claimed by zeroing the assets
        req.assets = 0;
    }

    /// @notice Cancels a pending withdrawal request
    /// @param requestId The request ID to cancel
    function cancelRequest(uint256 requestId) external {
        WithdrawRequest storage req = requests[requestId];
        if (req.owner == address(0)) revert InvalidRequestId(requestId);
        if (req.processed) revert RequestAlreadyProcessed(requestId);
        if (req.cancelled) revert RequestAlreadyCancelled(requestId);
        if (msg.sender != req.owner && msg.sender != vault) {
            revert NotRequestOwner(requestId, msg.sender);
        }

        req.cancelled = true;
        pendingCount--;
        totalQueuedShares -= req.shares;

        emit WithdrawCancelled(requestId, req.owner);
    }

    // ─── View Functions ────────────────────────────────────────────────

    /// @notice Returns all request IDs for a user
    function getUserRequests(address user) external view returns (uint256[] memory) {
        return userRequestIds[user];
    }

    /// @notice Returns the details of a specific request
    function getRequest(uint256 requestId) external view returns (WithdrawRequest memory) {
        return requests[requestId];
    }

    /// @notice Returns whether there are pending requests
    function hasPendingRequests() external view returns (bool) {
        return pendingCount > 0;
    }

    /// @notice Returns the estimated assets needed to process all pending requests
    function totalPendingAssets() external view returns (uint256 total) {
        for (uint256 i = nextProcessId; i < nextRequestId; i++) {
            WithdrawRequest storage req = requests[i];
            if (!req.cancelled && !req.processed) {
                total += req.assets;
            }
        }
    }
}
