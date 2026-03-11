// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "@openzeppelin/contracts/access/AccessControl.sol";
import "../interfaces/IFeeManager.sol";

/// @title FeeRegistry
/// @notice On-chain registry of fee configurations per vault and per depositor class
/// @dev Allows different fee tiers (institutional vs retail). Admin-only updates with timelock awareness.
contract FeeRegistry is AccessControl {
    // ─── Constants ─────────────────────────────────────────────────────

    bytes32 public constant ADMIN_ROLE = keccak256("ADMIN_ROLE");

    uint256 public constant MAX_MANAGEMENT_FEE = 500;
    uint256 public constant MAX_PERFORMANCE_FEE = 5_000;
    uint256 public constant MAX_DEPOSIT_FEE = 100;
    uint256 public constant MAX_WITHDRAW_FEE = 100;

    // ─── Enums ─────────────────────────────────────────────────────────

    enum DepositorClass {
        Retail,        // Default class
        Institutional, // Large deposits, lower fees
        Partner,       // Strategic partners, custom fees
        Exempt         // No fees (e.g., treasury, team)
    }

    // ─── Structs ───────────────────────────────────────────────────────

    struct VaultFeeConfig {
        IFeeManager.FeeConfig defaultFees;
        bool isConfigured;
        uint256 lastUpdated;
    }

    struct DepositorOverride {
        IFeeManager.FeeConfig fees;
        DepositorClass class;
        bool hasOverride;
    }

    // ─── State ─────────────────────────────────────────────────────────

    /// @notice Default fee config used when no vault-specific config exists
    IFeeManager.FeeConfig public globalDefaultFees;

    /// @notice Per-vault fee configurations
    mapping(address => VaultFeeConfig) public vaultFees;

    /// @notice Per-vault, per-depositor fee overrides
    mapping(address => mapping(address => DepositorOverride)) public depositorOverrides;

    /// @notice Per-class fee configurations (applied when no individual override exists)
    mapping(DepositorClass => IFeeManager.FeeConfig) public classFees;

    /// @notice Depositor class assignments
    mapping(address => DepositorClass) public depositorClasses;

    /// @notice All registered vaults
    address[] public registeredVaults;

    /// @notice Whether a vault is registered
    mapping(address => bool) public isRegistered;

    // ─── Events ────────────────────────────────────────────────────────

    event VaultFeeConfigSet(
        address indexed vault,
        uint256 mgmtFee,
        uint256 perfFee,
        uint256 depositFee,
        uint256 withdrawFee
    );

    event DepositorOverrideSet(
        address indexed vault,
        address indexed depositor,
        DepositorClass class
    );

    event ClassFeesSet(DepositorClass indexed class, uint256 mgmtFee, uint256 perfFee);
    event DepositorClassAssigned(address indexed depositor, DepositorClass class);
    event GlobalDefaultFeesUpdated(uint256 mgmtFee, uint256 perfFee);

    // ─── Errors ────────────────────────────────────────────────────────

    error FeesTooHigh(string feeType, uint256 value, uint256 max);
    error VaultNotRegistered(address vault);
    error VaultAlreadyRegistered(address vault);

    // ─── Constructor ───────────────────────────────────────────────────

    constructor(address admin_) {
        _grantRole(DEFAULT_ADMIN_ROLE, admin_);
        _grantRole(ADMIN_ROLE, admin_);

        // Set reasonable global defaults
        globalDefaultFees = IFeeManager.FeeConfig({
            managementFeeBps: 200,  // 2%
            performanceFeeBps: 2000, // 20%
            depositFeeBps: 0,
            withdrawFeeBps: 0
        });

        // Institutional class gets lower fees
        classFees[DepositorClass.Institutional] = IFeeManager.FeeConfig({
            managementFeeBps: 100,  // 1%
            performanceFeeBps: 1500, // 15%
            depositFeeBps: 0,
            withdrawFeeBps: 0
        });

        // Partners get even lower
        classFees[DepositorClass.Partner] = IFeeManager.FeeConfig({
            managementFeeBps: 50,    // 0.5%
            performanceFeeBps: 1000, // 10%
            depositFeeBps: 0,
            withdrawFeeBps: 0
        });

        // Exempt class pays no fees
        classFees[DepositorClass.Exempt] = IFeeManager.FeeConfig({
            managementFeeBps: 0,
            performanceFeeBps: 0,
            depositFeeBps: 0,
            withdrawFeeBps: 0
        });
    }

    // ─── Core Functions ────────────────────────────────────────────────

    /// @notice Returns the effective fee config for a specific vault and depositor
    /// @param vault The vault address
    /// @param depositor The depositor address
    /// @return config The resolved fee configuration
    function getFeeConfig(
        address vault,
        address depositor
    ) external view returns (IFeeManager.FeeConfig memory config) {
        // Priority 1: Individual depositor override
        DepositorOverride storage override_ = depositorOverrides[vault][depositor];
        if (override_.hasOverride) {
            return override_.fees;
        }

        // Priority 2: Depositor class fees
        DepositorClass class = depositorClasses[depositor];
        if (class != DepositorClass.Retail) {
            return classFees[class];
        }

        // Priority 3: Vault-specific default
        VaultFeeConfig storage vaultConfig = vaultFees[vault];
        if (vaultConfig.isConfigured) {
            return vaultConfig.defaultFees;
        }

        // Priority 4: Global default
        return globalDefaultFees;
    }

    /// @notice Sets fee configuration for a specific vault
    function setFeeConfig(
        address vault,
        uint256 mgmtFee,
        uint256 perfFee,
        uint256 depositFee,
        uint256 withdrawFee
    ) external onlyRole(ADMIN_ROLE) {
        _validateFees(mgmtFee, perfFee, depositFee, withdrawFee);

        if (!isRegistered[vault]) {
            isRegistered[vault] = true;
            registeredVaults.push(vault);
        }

        vaultFees[vault] = VaultFeeConfig({
            defaultFees: IFeeManager.FeeConfig({
                managementFeeBps: mgmtFee,
                performanceFeeBps: perfFee,
                depositFeeBps: depositFee,
                withdrawFeeBps: withdrawFee
            }),
            isConfigured: true,
            lastUpdated: block.timestamp
        });

        emit VaultFeeConfigSet(vault, mgmtFee, perfFee, depositFee, withdrawFee);
    }

    /// @notice Sets a fee override for a specific depositor in a vault
    function setDepositorOverride(
        address vault,
        address depositor,
        uint256 mgmtFee,
        uint256 perfFee,
        uint256 depositFee,
        uint256 withdrawFee,
        DepositorClass class
    ) external onlyRole(ADMIN_ROLE) {
        _validateFees(mgmtFee, perfFee, depositFee, withdrawFee);

        depositorOverrides[vault][depositor] = DepositorOverride({
            fees: IFeeManager.FeeConfig({
                managementFeeBps: mgmtFee,
                performanceFeeBps: perfFee,
                depositFeeBps: depositFee,
                withdrawFeeBps: withdrawFee
            }),
            class: class,
            hasOverride: true
        });

        emit DepositorOverrideSet(vault, depositor, class);
    }

    /// @notice Assigns a depositor class to an address
    function setDepositorClass(
        address depositor,
        DepositorClass class
    ) external onlyRole(ADMIN_ROLE) {
        depositorClasses[depositor] = class;
        emit DepositorClassAssigned(depositor, class);
    }

    /// @notice Sets fees for a depositor class
    function setClassFees(
        DepositorClass class,
        uint256 mgmtFee,
        uint256 perfFee,
        uint256 depositFee,
        uint256 withdrawFee
    ) external onlyRole(ADMIN_ROLE) {
        _validateFees(mgmtFee, perfFee, depositFee, withdrawFee);

        classFees[class] = IFeeManager.FeeConfig({
            managementFeeBps: mgmtFee,
            performanceFeeBps: perfFee,
            depositFeeBps: depositFee,
            withdrawFeeBps: withdrawFee
        });

        emit ClassFeesSet(class, mgmtFee, perfFee);
    }

    /// @notice Updates the global default fees
    function setGlobalDefaultFees(
        uint256 mgmtFee,
        uint256 perfFee,
        uint256 depositFee,
        uint256 withdrawFee
    ) external onlyRole(ADMIN_ROLE) {
        _validateFees(mgmtFee, perfFee, depositFee, withdrawFee);

        globalDefaultFees = IFeeManager.FeeConfig({
            managementFeeBps: mgmtFee,
            performanceFeeBps: perfFee,
            depositFeeBps: depositFee,
            withdrawFeeBps: withdrawFee
        });

        emit GlobalDefaultFeesUpdated(mgmtFee, perfFee);
    }

    /// @notice Removes a depositor override
    function removeDepositorOverride(
        address vault,
        address depositor
    ) external onlyRole(ADMIN_ROLE) {
        delete depositorOverrides[vault][depositor];
    }

    // ─── View Functions ────────────────────────────────────────────────

    /// @notice Returns all registered vault addresses
    function getAllVaults() external view returns (address[] memory) {
        return registeredVaults;
    }

    /// @notice Returns the number of registered vaults
    function vaultCount() external view returns (uint256) {
        return registeredVaults.length;
    }

    // ─── Internal ──────────────────────────────────────────────────────

    function _validateFees(
        uint256 mgmtFee,
        uint256 perfFee,
        uint256 depositFee,
        uint256 withdrawFee
    ) internal pure {
        if (mgmtFee > MAX_MANAGEMENT_FEE) revert FeesTooHigh("management", mgmtFee, MAX_MANAGEMENT_FEE);
        if (perfFee > MAX_PERFORMANCE_FEE) revert FeesTooHigh("performance", perfFee, MAX_PERFORMANCE_FEE);
        if (depositFee > MAX_DEPOSIT_FEE) revert FeesTooHigh("deposit", depositFee, MAX_DEPOSIT_FEE);
        if (withdrawFee > MAX_WITHDRAW_FEE) revert FeesTooHigh("withdraw", withdrawFee, MAX_WITHDRAW_FEE);
    }
}
