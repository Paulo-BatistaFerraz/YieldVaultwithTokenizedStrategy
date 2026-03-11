// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "@openzeppelin/contracts/access/AccessControl.sol";

/// @title DepositGuard
/// @notice Enforces deposit caps, per-user limits, whitelist/blacklist
/// @dev Used by VaultCore to validate deposits before processing
contract DepositGuard is AccessControl {
    // ─── Constants ─────────────────────────────────────────────────────

    bytes32 public constant ADMIN_ROLE = keccak256("ADMIN_ROLE");
    bytes32 public constant GUARDIAN_ROLE = keccak256("GUARDIAN_ROLE");

    // ─── State ─────────────────────────────────────────────────────────

    /// @notice Maximum total assets the vault will accept
    uint256 public maxTotalAssets;

    /// @notice Maximum deposit per address (0 = unlimited)
    uint256 public maxDepositPerUser;

    /// @notice Whether whitelist mode is enabled
    bool public whitelistMode;

    /// @notice Whether the deposit guard is active
    bool public isActive;

    /// @notice Whitelisted addresses (can deposit when whitelist mode is on)
    mapping(address => bool) public whitelisted;

    /// @notice Blacklisted addresses (can never deposit)
    mapping(address => bool) public blacklisted;

    /// @notice Total deposited per user address
    mapping(address => uint256) public userDeposits;

    /// @notice Address of the vault this guard protects
    address public vault;

    // ─── Events ────────────────────────────────────────────────────────

    /// @notice Emitted when the deposit guard configuration is updated
    event DepositGuardUpdated(
        uint256 maxTotalAssets,
        uint256 maxDepositPerUser,
        bool whitelistMode
    );

    /// @notice Emitted when an address is whitelisted or removed from whitelist
    event WhitelistUpdated(address indexed account, bool status);

    /// @notice Emitted when an address is blacklisted or removed from blacklist
    event BlacklistUpdated(address indexed account, bool status);

    /// @notice Emitted when max total assets is updated
    event MaxTotalAssetsUpdated(uint256 oldMax, uint256 newMax);

    /// @notice Emitted when max deposit per user is updated
    event MaxDepositPerUserUpdated(uint256 oldMax, uint256 newMax);

    /// @notice Emitted when whitelist mode is toggled
    event WhitelistModeToggled(bool enabled);

    /// @notice Emitted when the guard is activated or deactivated
    event GuardActiveStatusChanged(bool active);

    // ─── Errors ────────────────────────────────────────────────────────

    error ExceedsVaultCap(uint256 totalAfterDeposit, uint256 cap);
    error ExceedsUserCap(uint256 userTotalAfterDeposit, uint256 cap);
    error AddressNotWhitelisted(address account);
    error AddressBlacklisted(address account);
    error GuardNotActive();
    error OnlyVault();
    error InvalidCap();
    error ZeroAddress();

    // ─── Constructor ───────────────────────────────────────────────────

    constructor(address admin, address vault_) {
        if (admin == address(0) || vault_ == address(0)) revert ZeroAddress();

        _grantRole(DEFAULT_ADMIN_ROLE, admin);
        _grantRole(ADMIN_ROLE, admin);

        vault = vault_;
        isActive = true;
        maxTotalAssets = type(uint256).max; // No cap by default
        maxDepositPerUser = 0; // No per-user cap by default
        whitelistMode = false;
    }

    // ─── Core Check Function ───────────────────────────────────────────

    /// @notice Validates a deposit against all guard rules
    /// @param caller The address initiating the deposit
    /// @param receiver The address receiving shares
    /// @param assets The amount of assets being deposited
    /// @param currentTotalAssets The vault's current total assets
    /// @return allowed Whether the deposit is allowed
    function checkDeposit(
        address caller,
        address receiver,
        uint256 assets,
        uint256 currentTotalAssets
    ) external view returns (bool allowed) {
        if (!isActive) return true; // Guard disabled — allow all

        // Check blacklist (both caller and receiver)
        if (blacklisted[caller]) revert AddressBlacklisted(caller);
        if (blacklisted[receiver]) revert AddressBlacklisted(receiver);

        // Check whitelist mode
        if (whitelistMode) {
            if (!whitelisted[caller]) revert AddressNotWhitelisted(caller);
        }

        // Check vault-wide cap
        uint256 totalAfter = currentTotalAssets + assets;
        if (totalAfter > maxTotalAssets) {
            revert ExceedsVaultCap(totalAfter, maxTotalAssets);
        }

        // Check per-user cap
        if (maxDepositPerUser > 0) {
            uint256 userTotalAfter = userDeposits[receiver] + assets;
            if (userTotalAfter > maxDepositPerUser) {
                revert ExceedsUserCap(userTotalAfter, maxDepositPerUser);
            }
        }

        return true;
    }

    /// @notice Records a successful deposit for per-user tracking
    /// @param receiver The address that received shares
    /// @param assets The amount deposited
    function recordDeposit(address receiver, uint256 assets) external {
        if (msg.sender != vault) revert OnlyVault();
        userDeposits[receiver] += assets;
    }

    /// @notice Records a withdrawal for per-user tracking
    /// @param owner The address withdrawing
    /// @param assets The amount withdrawn
    function recordWithdrawal(address owner, uint256 assets) external {
        if (msg.sender != vault) revert OnlyVault();
        if (userDeposits[owner] >= assets) {
            userDeposits[owner] -= assets;
        } else {
            userDeposits[owner] = 0;
        }
    }

    // ─── Admin Functions ───────────────────────────────────────────────

    /// @notice Returns the maximum deposit a user can make given current state
    /// @param user The user address
    /// @param currentTotalAssets Current vault total assets
    /// @return maxDeposit The maximum additional deposit allowed
    function getMaxDeposit(
        address user,
        uint256 currentTotalAssets
    ) external view returns (uint256 maxDeposit) {
        if (!isActive) return type(uint256).max;
        if (blacklisted[user]) return 0;
        if (whitelistMode && !whitelisted[user]) return 0;

        // Vault-wide remaining capacity
        uint256 vaultRemaining = maxTotalAssets > currentTotalAssets
            ? maxTotalAssets - currentTotalAssets
            : 0;

        // Per-user remaining capacity
        uint256 userRemaining = type(uint256).max;
        if (maxDepositPerUser > 0) {
            userRemaining = maxDepositPerUser > userDeposits[user]
                ? maxDepositPerUser - userDeposits[user]
                : 0;
        }

        maxDeposit = vaultRemaining < userRemaining ? vaultRemaining : userRemaining;
    }

    /// @notice Sets the maximum total assets cap
    function setMaxTotalAssets(uint256 newMax) external onlyRole(ADMIN_ROLE) {
        uint256 oldMax = maxTotalAssets;
        maxTotalAssets = newMax;
        emit MaxTotalAssetsUpdated(oldMax, newMax);
    }

    /// @notice Sets the maximum deposit per user
    function setMaxDepositPerUser(uint256 newMax) external onlyRole(ADMIN_ROLE) {
        uint256 oldMax = maxDepositPerUser;
        maxDepositPerUser = newMax;
        emit MaxDepositPerUserUpdated(oldMax, newMax);
    }

    /// @notice Toggles whitelist mode
    function setWhitelistMode(bool enabled) external onlyRole(ADMIN_ROLE) {
        whitelistMode = enabled;
        emit WhitelistModeToggled(enabled);
    }

    /// @notice Adds or removes an address from the whitelist
    function setWhitelist(address account, bool status) external onlyRole(ADMIN_ROLE) {
        if (account == address(0)) revert ZeroAddress();
        whitelisted[account] = status;
        emit WhitelistUpdated(account, status);
    }

    /// @notice Batch whitelist update
    function setWhitelistBatch(
        address[] calldata accounts,
        bool status
    ) external onlyRole(ADMIN_ROLE) {
        for (uint256 i = 0; i < accounts.length; i++) {
            if (accounts[i] == address(0)) revert ZeroAddress();
            whitelisted[accounts[i]] = status;
            emit WhitelistUpdated(accounts[i], status);
        }
    }

    /// @notice Adds or removes an address from the blacklist
    function setBlacklist(address account, bool status)
        external
        onlyRole(ADMIN_ROLE)
    {
        if (account == address(0)) revert ZeroAddress();
        blacklisted[account] = status;
        emit BlacklistUpdated(account, status);
    }

    /// @notice Activates or deactivates the guard
    function setActive(bool active) external onlyRole(ADMIN_ROLE) {
        isActive = active;
        emit GuardActiveStatusChanged(active);
    }

    /// @notice Updates the vault address (only callable by admin, for migration)
    function setVault(address newVault) external onlyRole(ADMIN_ROLE) {
        if (newVault == address(0)) revert ZeroAddress();
        vault = newVault;
    }
}
