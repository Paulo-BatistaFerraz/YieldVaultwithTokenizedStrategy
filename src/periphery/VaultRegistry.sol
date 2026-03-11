// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "@openzeppelin/contracts/access/AccessControl.sol";

/// @title VaultRegistry
/// @notice On-chain registry of all deployed vaults for frontend discovery
/// @dev Simple registry with register/deregister/query functionality
contract VaultRegistry is AccessControl {
    // ─── Constants ─────────────────────────────────────────────────────

    bytes32 public constant ADMIN_ROLE = keccak256("ADMIN_ROLE");
    bytes32 public constant REGISTRAR_ROLE = keccak256("REGISTRAR_ROLE");

    // ─── State ─────────────────────────────────────────────────────────

    /// @notice All registered vault addresses
    address[] private _vaults;

    /// @notice Whether a vault is registered
    mapping(address => bool) public isRegistered;

    /// @notice Vault index in the array (for O(1) removal)
    mapping(address => uint256) private _vaultIndex;

    /// @notice Vault-to-asset mapping
    mapping(address => address) public vaultAsset;

    /// @notice Asset-to-vaults mapping
    mapping(address => address[]) private _assetVaults;

    /// @notice Vault tags/labels for categorization
    mapping(address => string) public vaultTag;

    // ─── Events ────────────────────────────────────────────────────────

    event VaultRegistered(address indexed vault, address indexed asset, string tag);
    event VaultDeregistered(address indexed vault);
    event VaultTagUpdated(address indexed vault, string tag);

    // ─── Errors ────────────────────────────────────────────────────────

    error VaultAlreadyRegistered(address vault);
    error VaultNotRegistered(address vault);
    error InvalidAddress();

    // ─── Constructor ───────────────────────────────────────────────────

    constructor(address admin_) {
        _grantRole(DEFAULT_ADMIN_ROLE, admin_);
        _grantRole(ADMIN_ROLE, admin_);
        _grantRole(REGISTRAR_ROLE, admin_);
    }

    // ─── Core Functions ────────────────────────────────────────────────

    /// @notice Registers a vault
    /// @param vault The vault address to register
    function register(address vault) external onlyRole(REGISTRAR_ROLE) {
        if (vault == address(0)) revert InvalidAddress();
        if (isRegistered[vault]) revert VaultAlreadyRegistered(vault);

        isRegistered[vault] = true;
        _vaultIndex[vault] = _vaults.length;
        _vaults.push(vault);

        // Try to get the asset from the vault
        (bool success, bytes memory data) = vault.staticcall(
            abi.encodeWithSignature("asset()")
        );
        if (success && data.length >= 32) {
            address asset_ = abi.decode(data, (address));
            vaultAsset[vault] = asset_;
            _assetVaults[asset_].push(vault);
        }

        emit VaultRegistered(vault, vaultAsset[vault], "");
    }

    /// @notice Registers a vault with asset and tag
    function registerWithDetails(
        address vault,
        address asset_,
        string calldata tag
    ) external onlyRole(REGISTRAR_ROLE) {
        if (vault == address(0)) revert InvalidAddress();
        if (isRegistered[vault]) revert VaultAlreadyRegistered(vault);

        isRegistered[vault] = true;
        _vaultIndex[vault] = _vaults.length;
        _vaults.push(vault);
        vaultAsset[vault] = asset_;
        vaultTag[vault] = tag;

        if (asset_ != address(0)) {
            _assetVaults[asset_].push(vault);
        }

        emit VaultRegistered(vault, asset_, tag);
    }

    /// @notice Deregisters a vault
    /// @param vault The vault to deregister
    function deregister(address vault) external onlyRole(ADMIN_ROLE) {
        if (!isRegistered[vault]) revert VaultNotRegistered(vault);

        isRegistered[vault] = false;

        // Swap and pop from array
        uint256 index = _vaultIndex[vault];
        uint256 lastIndex = _vaults.length - 1;

        if (index != lastIndex) {
            address lastVault = _vaults[lastIndex];
            _vaults[index] = lastVault;
            _vaultIndex[lastVault] = index;
        }

        _vaults.pop();
        delete _vaultIndex[vault];

        // Remove from asset vaults
        address asset_ = vaultAsset[vault];
        if (asset_ != address(0)) {
            address[] storage assetVaultList = _assetVaults[asset_];
            for (uint256 i = 0; i < assetVaultList.length; i++) {
                if (assetVaultList[i] == vault) {
                    assetVaultList[i] = assetVaultList[assetVaultList.length - 1];
                    assetVaultList.pop();
                    break;
                }
            }
        }

        emit VaultDeregistered(vault);
    }

    /// @notice Updates a vault's tag
    function setVaultTag(address vault, string calldata tag) external onlyRole(ADMIN_ROLE) {
        if (!isRegistered[vault]) revert VaultNotRegistered(vault);
        vaultTag[vault] = tag;
        emit VaultTagUpdated(vault, tag);
    }

    // ─── View Functions ────────────────────────────────────────────────

    /// @notice Returns all registered vault addresses
    function getAllVaults() external view returns (address[] memory) {
        return _vaults;
    }

    /// @notice Returns the number of registered vaults
    function vaultCount() external view returns (uint256) {
        return _vaults.length;
    }

    /// @notice Returns vaults for a given asset
    function getVaultsByAsset(address asset_) external view returns (address[] memory) {
        return _assetVaults[asset_];
    }

    /// @notice Returns vault at a given index
    function vaultAt(uint256 index) external view returns (address) {
        return _vaults[index];
    }
}
