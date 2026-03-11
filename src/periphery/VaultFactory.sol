// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "@openzeppelin/contracts/access/AccessControl.sol";
import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "../core/VaultCore.sol";

/// @title VaultFactory
/// @notice Deploys new VaultCore instances using CREATE2 for deterministic addresses
/// @dev Allows permissioned vault creation with configurable default parameters
contract VaultFactory is AccessControl {
    // ─── Constants ─────────────────────────────────────────────────────

    bytes32 public constant ADMIN_ROLE = keccak256("ADMIN_ROLE");
    bytes32 public constant DEPLOYER_ROLE = keccak256("DEPLOYER_ROLE");

    // ─── Structs ───────────────────────────────────────────────────────

    struct VaultDeployParams {
        address asset;
        string name;
        string symbol;
        address admin;
        uint256 maxTotalAssets;
        uint256 idleBufferBps;
    }

    struct DeployedVault {
        address vault;
        address asset;
        address deployer;
        uint256 deployedAt;
        bytes32 salt;
    }

    // ─── State ─────────────────────────────────────────────────────────

    /// @notice Registry contract for auto-registration
    address public registry;

    /// @notice All deployed vaults
    DeployedVault[] public deployedVaults;

    /// @notice Vault address => deployed info
    mapping(address => DeployedVault) public vaultInfo;

    /// @notice Salt => vault address (for deterministic lookup)
    mapping(bytes32 => address) public getVault;

    /// @notice Total vaults deployed
    uint256 public totalVaultsDeployed;

    /// @notice Default fee manager to assign to new vaults
    address public defaultFeeManager;

    /// @notice Default deposit guard to assign to new vaults
    address public defaultDepositGuard;

    // ─── Events ────────────────────────────────────────────────────────

    event VaultCreated(
        address indexed vault,
        address indexed asset,
        address indexed deployer,
        string name,
        string symbol,
        bytes32 salt
    );

    event RegistryUpdated(address indexed oldRegistry, address indexed newRegistry);
    event DefaultsUpdated(address feeManager, address depositGuard);

    // ─── Errors ────────────────────────────────────────────────────────

    error VaultAlreadyExists(bytes32 salt);
    error InvalidAsset();
    error DeploymentFailed();

    // ─── Constructor ───────────────────────────────────────────────────

    constructor(address admin_) {
        _grantRole(DEFAULT_ADMIN_ROLE, admin_);
        _grantRole(ADMIN_ROLE, admin_);
        _grantRole(DEPLOYER_ROLE, admin_);
    }

    // ─── Core Functions ────────────────────────────────────────────────

    /// @notice Creates a new vault with deterministic address via CREATE2
    /// @param params The vault deployment parameters
    /// @param salt A unique salt for CREATE2 address generation
    /// @return vault The address of the newly deployed vault
    function createVault(
        VaultDeployParams calldata params,
        bytes32 salt
    ) external onlyRole(DEPLOYER_ROLE) returns (address vault) {
        if (params.asset == address(0)) revert InvalidAsset();
        if (getVault[salt] != address(0)) revert VaultAlreadyExists(salt);

        // Deploy vault using CREATE2
        bytes memory bytecode = abi.encodePacked(
            type(VaultCore).creationCode,
            abi.encode(
                IERC20(params.asset),
                params.name,
                params.symbol,
                params.admin != address(0) ? params.admin : msg.sender
            )
        );

        assembly {
            vault := create2(0, add(bytecode, 32), mload(bytecode), salt)
        }

        if (vault == address(0)) revert DeploymentFailed();

        // Configure vault with defaults
        if (params.maxTotalAssets > 0) {
            VaultCore(vault).setMaxTotalAssets(params.maxTotalAssets);
        }
        if (params.idleBufferBps > 0) {
            VaultCore(vault).setIdleBuffer(params.idleBufferBps);
        }
        if (defaultFeeManager != address(0)) {
            VaultCore(vault).setFeeManager(defaultFeeManager);
        }

        // Record deployment
        DeployedVault memory info = DeployedVault({
            vault: vault,
            asset: params.asset,
            deployer: msg.sender,
            deployedAt: block.timestamp,
            salt: salt
        });

        deployedVaults.push(info);
        vaultInfo[vault] = info;
        getVault[salt] = vault;
        totalVaultsDeployed++;

        // Auto-register in registry if set
        if (registry != address(0)) {
            (bool success,) = registry.call(
                abi.encodeWithSignature("register(address)", vault)
            );
            success; // Don't revert if registry call fails
        }

        emit VaultCreated(vault, params.asset, msg.sender, params.name, params.symbol, salt);
    }

    /// @notice Predicts the address of a vault that would be deployed with the given params
    /// @param params The deployment parameters
    /// @param salt The CREATE2 salt
    /// @return predicted The predicted vault address
    function predictVaultAddress(
        VaultDeployParams calldata params,
        bytes32 salt
    ) external view returns (address predicted) {
        bytes memory bytecode = abi.encodePacked(
            type(VaultCore).creationCode,
            abi.encode(
                IERC20(params.asset),
                params.name,
                params.symbol,
                params.admin != address(0) ? params.admin : msg.sender
            )
        );

        bytes32 hash = keccak256(
            abi.encodePacked(
                bytes1(0xff),
                address(this),
                salt,
                keccak256(bytecode)
            )
        );

        predicted = address(uint160(uint256(hash)));
    }

    // ─── Admin Functions ───────────────────────────────────────────────

    /// @notice Sets the registry address
    function setRegistry(address registry_) external onlyRole(ADMIN_ROLE) {
        address old = registry;
        registry = registry_;
        emit RegistryUpdated(old, registry_);
    }

    /// @notice Sets default configurations for new vaults
    function setDefaults(
        address feeManager_,
        address depositGuard_
    ) external onlyRole(ADMIN_ROLE) {
        defaultFeeManager = feeManager_;
        defaultDepositGuard = depositGuard_;
        emit DefaultsUpdated(feeManager_, depositGuard_);
    }

    // ─── View Functions ────────────────────────────────────────────────

    /// @notice Returns all deployed vaults
    function getAllVaults() external view returns (DeployedVault[] memory) {
        return deployedVaults;
    }

    /// @notice Returns deployed vault info by index
    function getVaultByIndex(uint256 index) external view returns (DeployedVault memory) {
        return deployedVaults[index];
    }

    /// @notice Returns all vault addresses for a given asset
    function getVaultsByAsset(address asset_) external view returns (address[] memory vaults) {
        uint256 count = 0;
        for (uint256 i = 0; i < deployedVaults.length; i++) {
            if (deployedVaults[i].asset == asset_) count++;
        }

        vaults = new address[](count);
        uint256 j = 0;
        for (uint256 i = 0; i < deployedVaults.length; i++) {
            if (deployedVaults[i].asset == asset_) {
                vaults[j++] = deployedVaults[i].vault;
            }
        }
    }
}
