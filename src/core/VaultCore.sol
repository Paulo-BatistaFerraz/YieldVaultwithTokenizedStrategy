// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "@openzeppelin/contracts/token/ERC20/extensions/ERC4626.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import "@openzeppelin/contracts/utils/math/Math.sol";
import "../interfaces/IERC4626Extended.sol";
import "../interfaces/IStrategy.sol";
import "../interfaces/IFeeManager.sol";
import "./VaultAccounting.sol";
import "./ShareMath.sol";
import "../security/ReentrancyGuardExtended.sol";
import "../security/VaultAccessControl.sol";
import "../security/DepositGuard.sol";
import "../libraries/PercentageMath.sol";
import "../libraries/FixedPointMath.sol";

/// @title VaultCore
/// @notice Main ERC-4626 tokenized yield vault — handles deposits, withdrawals, share minting/burning,
///         and coordinates with strategies for capital deployment
/// @dev Inherits ERC4626 (OpenZeppelin), VaultAccounting, ShareMath, ReentrancyGuardExtended,
///      and VaultAccessControl. Implements virtual share offset to prevent inflation attacks.
contract VaultCore is
    ERC4626,
    VaultAccounting,
    ReentrancyGuardExtended,
    VaultAccessControl
{
    using SafeERC20 for IERC20;
    using Math for uint256;
    using PercentageMath for uint256;
    using FixedPointMath for uint256;

    // ─── Constants ─────────────────────────────────────────────────────

    /// @notice Decimal offset for virtual shares (inflation attack prevention)
    uint8 private constant _DECIMALS_OFFSET = 3;

    /// @notice Minimum harvest interval in seconds
    uint256 private constant MIN_HARVEST_COOLDOWN = 60;

    /// @notice Default idle buffer: 10%
    uint256 private constant DEFAULT_IDLE_BUFFER_BPS = 1000;

    // ─── Events ────────────────────────────────────────────────────────

    event Harvested(
        address indexed strategy,
        uint256 gain,
        uint256 loss,
        uint256 feeShares
    );

    event StrategyRouterUpdated(address indexed oldRouter, address indexed newRouter);
    event FeeManagerUpdated(address indexed oldManager, address indexed newManager);
    event DepositGuardUpdated(address indexed oldGuard, address indexed newGuard);
    event EmergencyModuleUpdated(address indexed oldModule, address indexed newModule);
    event IdleBufferUpdated(uint256 oldBps, uint256 newBps);
    event MaxTotalAssetsUpdated(uint256 oldMax, uint256 newMax);
    event HarvestCooldownUpdated(uint256 oldCooldown, uint256 newCooldown);
    event VaultShutdown(address indexed caller);
    event VaultResumed(address indexed caller);
    event CapitalDeployed(address indexed strategy, uint256 amount);
    event CapitalWithdrawn(address indexed strategy, uint256 amount);
    event DepositWithFee(address indexed sender, address indexed receiver, uint256 assets, uint256 fee, uint256 shares);
    event WithdrawWithFee(address indexed sender, address indexed receiver, uint256 assets, uint256 fee, uint256 shares);

    // ─── Errors ────────────────────────────────────────────────────────

    error VaultIsShutdown();
    error VaultNotShutdown();
    error ZeroAmount();
    error InvalidAddress();
    error ExceedsMaxTotalAssets(uint256 totalAfter, uint256 max);
    error HarvestCooldownActive(uint256 nextHarvestTime);
    error StrategyAlreadyRegistered(address strategy);
    error InsufficientVaultBalance(uint256 requested, uint256 available);
    error SlippageExceeded(uint256 expected, uint256 actual);
    error InvalidIdleBuffer(uint256 bps);
    error DepositGuardRejected();

    // ─── Constructor ───────────────────────────────────────────────────

    /// @notice Initializes the vault with an underlying asset and configuration
    /// @param asset_ The underlying ERC-20 asset
    /// @param name_ The vault share token name
    /// @param symbol_ The vault share token symbol
    /// @param admin_ The initial admin address
    constructor(
        IERC20 asset_,
        string memory name_,
        string memory symbol_,
        address admin_
    )
        ERC4626(asset_)
        ERC20(name_, symbol_)
        VaultAccessControl(admin_)
    {
        _config.asset = address(asset_);
        _config.maxTotalAssets = type(uint256).max;
        _config.idleBufferBps = DEFAULT_IDLE_BUFFER_BPS;
        _config.harvestCooldown = 3600; // 1 hour default
        _highWaterMark = 1e18; // Start at 1:1
        _lastHarvestTime = block.timestamp;
        _initialized = true;
    }

    // ─── ERC-4626 Overrides ────────────────────────────────────────────

    /// @notice Returns total assets under management (idle + deployed)
    function totalAssets() public view override(ERC4626) returns (uint256) {
        return _totalIdle + _totalDebt;
    }

    /// @notice Returns the decimal offset for virtual shares
    function _decimalsOffset() internal pure override returns (uint8) {
        return _DECIMALS_OFFSET;
    }

    /// @notice Returns maximum assets a user can deposit
    function maxDeposit(address receiver) public view override returns (uint256) {
        if (_isShutdown) return 0;
        if (paused()) return 0;

        uint256 currentTotal = totalAssets();
        if (currentTotal >= _config.maxTotalAssets) return 0;

        uint256 vaultRemaining = _config.maxTotalAssets - currentTotal;

        // Check deposit guard limits
        if (_config.depositGuard != address(0)) {
            uint256 guardMax = DepositGuard(_config.depositGuard).getMaxDeposit(
                receiver, currentTotal
            );
            return vaultRemaining < guardMax ? vaultRemaining : guardMax;
        }

        return vaultRemaining;
    }

    /// @notice Returns maximum shares a user can mint
    function maxMint(address receiver) public view override returns (uint256) {
        uint256 maxDep = maxDeposit(receiver);
        if (maxDep == type(uint256).max) return type(uint256).max;
        return convertToShares(maxDep);
    }

    /// @notice Returns maximum assets a user can withdraw
    function maxWithdraw(address owner) public view override returns (uint256) {
        return convertToAssets(balanceOf(owner));
    }

    /// @notice Returns maximum shares a user can redeem
    function maxRedeem(address owner) public view override returns (uint256) {
        return balanceOf(owner);
    }

    // ─── Deposit Functions ─────────────────────────────────────────────

    /// @notice Deposits assets and mints vault shares
    /// @param assets The amount of assets to deposit
    /// @param receiver The address receiving the minted shares
    /// @return shares The number of shares minted
    function deposit(uint256 assets, address receiver)
        public
        override
        nonReentrantDeposit
        returns (uint256 shares)
    {
        if (_isShutdown) revert VaultIsShutdown();
        if (assets == 0) revert ZeroAmount();
        if (receiver == address(0)) revert InvalidAddress();

        // Check deposit guard
        _checkDepositGuard(msg.sender, receiver, assets);

        // Harvest if needed to ensure share price is up-to-date
        _harvestIfNeeded();

        // Calculate deposit fee
        uint256 fee = _calculateDepositFee(assets);
        uint256 netAssets = assets - fee;

        // Preview shares for net assets (after fee)
        shares = previewDeposit(netAssets);
        if (shares == 0) revert ZeroAmount();

        // Transfer assets from sender
        SafeERC20.safeTransferFrom(IERC20(asset()), msg.sender, address(this), assets);

        // Mint shares to receiver
        _mint(receiver, shares);

        // Update accounting
        _totalIdle += netAssets;

        // Handle deposit fee
        if (fee > 0) {
            _totalIdle += fee;
            _mintFeeShares(fee);
        }

        // Record in deposit guard
        if (_config.depositGuard != address(0)) {
            DepositGuard(_config.depositGuard).recordDeposit(receiver, assets);
        }

        // Deploy excess idle to strategies
        _deployExcessIdle();

        emit Deposit(msg.sender, receiver, assets, shares);
        if (fee > 0) {
            emit DepositWithFee(msg.sender, receiver, assets, fee, shares);
        }
    }

    /// @notice Mints exact shares by depositing assets
    /// @param shares The exact number of shares to mint
    /// @param receiver The address receiving the shares
    /// @return assets The amount of assets deposited
    function mint(uint256 shares, address receiver)
        public
        override
        nonReentrantDeposit
        returns (uint256 assets)
    {
        if (_isShutdown) revert VaultIsShutdown();
        if (shares == 0) revert ZeroAmount();
        if (receiver == address(0)) revert InvalidAddress();

        _harvestIfNeeded();

        assets = previewMint(shares);

        // Check deposit guard
        _checkDepositGuard(msg.sender, receiver, assets);

        // Calculate deposit fee on the assets
        uint256 fee = _calculateDepositFee(assets);
        uint256 totalRequired = assets + fee;

        SafeERC20.safeTransferFrom(IERC20(asset()), msg.sender, address(this), totalRequired);
        _mint(receiver, shares);

        _totalIdle += assets;

        if (fee > 0) {
            _totalIdle += fee;
            _mintFeeShares(fee);
        }

        if (_config.depositGuard != address(0)) {
            DepositGuard(_config.depositGuard).recordDeposit(receiver, totalRequired);
        }

        _deployExcessIdle();

        emit Deposit(msg.sender, receiver, totalRequired, shares);
    }

    // ─── Withdraw Functions ────────────────────────────────────────────

    /// @notice Withdraws exact assets by burning shares
    /// @param assets The exact amount of assets to withdraw
    /// @param receiver The address receiving the assets
    /// @param owner The address whose shares are burned
    /// @return shares The number of shares burned
    function withdraw(uint256 assets, address receiver, address owner)
        public
        override
        nonReentrantWithdraw
        returns (uint256 shares)
    {
        if (assets == 0) revert ZeroAmount();
        if (receiver == address(0)) revert InvalidAddress();

        _harvestIfNeeded();

        // Calculate withdrawal fee
        uint256 fee = _calculateWithdrawFee(assets);
        uint256 totalNeeded = assets + fee;

        shares = previewWithdraw(totalNeeded);

        // Check allowance if caller is not owner
        if (msg.sender != owner) {
            _spendAllowance(owner, msg.sender, shares);
        }

        // Ensure sufficient idle
        _ensureSufficientIdle(totalNeeded);

        _burn(owner, shares);
        _totalIdle -= totalNeeded;

        // Transfer assets to receiver (minus fee)
        SafeERC20.safeTransfer(IERC20(asset()), receiver, assets);

        // Handle withdrawal fee
        if (fee > 0) {
            _mintFeeShares(fee);
        }

        if (_config.depositGuard != address(0)) {
            DepositGuard(_config.depositGuard).recordWithdrawal(owner, assets);
        }

        emit Withdraw(msg.sender, receiver, owner, assets, shares);
        if (fee > 0) {
            emit WithdrawWithFee(msg.sender, receiver, assets, fee, shares);
        }
    }

    /// @notice Redeems exact shares for assets
    /// @param shares The exact number of shares to redeem
    /// @param receiver The address receiving the assets
    /// @param owner The address whose shares are burned
    /// @return assets The amount of assets returned
    function redeem(uint256 shares, address receiver, address owner)
        public
        override
        nonReentrantWithdraw
        returns (uint256 assets)
    {
        if (shares == 0) revert ZeroAmount();
        if (receiver == address(0)) revert InvalidAddress();

        _harvestIfNeeded();

        assets = previewRedeem(shares);

        if (msg.sender != owner) {
            _spendAllowance(owner, msg.sender, shares);
        }

        // Calculate withdrawal fee
        uint256 fee = _calculateWithdrawFee(assets);
        uint256 netAssets = assets - fee;

        _ensureSufficientIdle(assets);

        _burn(owner, shares);
        _totalIdle -= assets;

        SafeERC20.safeTransfer(IERC20(asset()), receiver, netAssets);

        if (fee > 0) {
            _mintFeeShares(fee);
        }

        if (_config.depositGuard != address(0)) {
            DepositGuard(_config.depositGuard).recordWithdrawal(owner, netAssets);
        }

        emit Withdraw(msg.sender, receiver, owner, netAssets, shares);
    }

    // ─── Harvest Functions ─────────────────────────────────────────────

    /// @notice Triggers a harvest on all active strategies
    function harvest() external onlyStrategistOrKeeper nonReentrantHarvest {
        _executeHarvest();
    }

    /// @notice Harvests a specific strategy
    /// @param strategy The strategy to harvest
    function harvestStrategy(address strategy)
        external
        onlyStrategistOrKeeper
        nonReentrantHarvest
    {
        if (!_isStrategy[strategy]) revert VaultAccounting.StrategyNotRegistered(strategy);
        _harvestSingle(strategy);
    }

    // ─── Public View Functions ─────────────────────────────────────────

    /// @notice Returns the current price per share in WAD (1e18)
    function pricePerShare() external view returns (uint256) {
        uint256 supply = totalSupply();
        if (supply == 0) return 1e18;
        return (totalAssets() * 1e18) / supply;
    }

    /// @notice Returns the high-water mark
    function highWaterMark() external view returns (uint256) {
        return _highWaterMark;
    }

    /// @notice Returns total idle assets
    function totalIdle() external view returns (uint256) {
        return _totalIdle;
    }

    /// @notice Returns total debt across strategies
    function totalDebt() external view returns (uint256) {
        return _totalDebt;
    }

    /// @notice Returns last harvest timestamp
    function lastHarvestTime() external view returns (uint256) {
        return _lastHarvestTime;
    }

    /// @notice Returns whether vault is shut down
    function isShutdown() external view returns (bool) {
        return _isShutdown;
    }

    /// @notice Returns the idle buffer in BPS
    function idleBufferBps() external view returns (uint256) {
        return _config.idleBufferBps;
    }

    /// @notice Returns the vault state in a single call
    function getVaultState() external view returns (
        uint256 totalIdle_,
        uint256 totalDebt_,
        uint256 totalAssets_,
        uint256 pricePerShare_,
        uint256 lastHarvest_,
        bool shutdown_
    ) {
        totalIdle_ = _totalIdle;
        totalDebt_ = _totalDebt;
        totalAssets_ = totalAssets();
        uint256 supply = totalSupply();
        pricePerShare_ = supply == 0 ? 1e18 : (totalAssets_ * 1e18) / supply;
        lastHarvest_ = _lastHarvestTime;
        shutdown_ = _isShutdown;
    }

    /// @notice Returns all registered strategies
    function getStrategies() external view returns (address[] memory) {
        return _strategies;
    }

    /// @notice Returns strategy debt info
    function getStrategyDebt(address strategy) external view returns (VaultStorage.StrategyDebtInfo memory) {
        return _strategyDebt[strategy];
    }

    // ─── Admin Functions ───────────────────────────────────────────────

    /// @notice Sets the strategy router address
    function setStrategyRouter(address router) external onlyAdmin {
        if (router == address(0)) revert InvalidAddress();
        address old = _config.strategyRouter;
        _config.strategyRouter = router;
        emit StrategyRouterUpdated(old, router);
    }

    /// @notice Sets the fee manager address
    function setFeeManager(address manager) external onlyAdmin {
        if (manager == address(0)) revert InvalidAddress();
        address old = _config.feeManager;
        _config.feeManager = manager;
        emit FeeManagerUpdated(old, manager);
    }

    /// @notice Sets the deposit guard address
    function setDepositGuard(address guard) external onlyAdmin {
        address old = _config.depositGuard;
        _config.depositGuard = guard;
        emit DepositGuardUpdated(old, guard);
    }

    /// @notice Sets the emergency module address
    function setEmergencyModule(address module) external onlyAdmin {
        address old = _config.emergencyModule;
        _config.emergencyModule = module;
        emit EmergencyModuleUpdated(old, module);
    }

    /// @notice Sets the idle buffer percentage
    function setIdleBuffer(uint256 bps) external onlyAdmin {
        if (bps > 10_000) revert InvalidIdleBuffer(bps);
        uint256 old = _config.idleBufferBps;
        _config.idleBufferBps = bps;
        emit IdleBufferUpdated(old, bps);
    }

    /// @notice Sets the max total assets cap
    function setMaxTotalAssets(uint256 max) external onlyAdmin {
        uint256 old = _config.maxTotalAssets;
        _config.maxTotalAssets = max;
        emit MaxTotalAssetsUpdated(old, max);
    }

    /// @notice Sets the harvest cooldown period
    function setHarvestCooldown(uint256 cooldown) external onlyAdmin {
        uint256 old = _config.harvestCooldown;
        _config.harvestCooldown = cooldown;
        emit HarvestCooldownUpdated(old, cooldown);
    }

    /// @notice Registers a strategy in the vault
    function addStrategy(address strategy) external onlyAdmin {
        if (strategy == address(0)) revert InvalidAddress();
        if (_isStrategy[strategy]) revert StrategyAlreadyRegistered(strategy);
        _registerStrategy(strategy);
    }

    /// @notice Removes a strategy from the vault
    function removeStrategy(address strategy) external onlyAdmin {
        if (!_isStrategy[strategy]) revert VaultAccounting.StrategyNotRegistered(strategy);
        // Ensure zero debt before removal
        if (_strategyDebt[strategy].totalDebt > 0) {
            // Pull remaining assets
            uint256 debt = _strategyDebt[strategy].totalDebt;
            try IStrategy(strategy).withdraw(debt) returns (uint256 recovered) {
                _recordWithdrawal(strategy, recovered);
            } catch {
                // If withdraw fails, emergency withdraw
                try IStrategy(strategy).emergencyWithdraw() returns (uint256 recovered) {
                    _recordWithdrawal(strategy, recovered);
                } catch {}
            }
        }
        _unregisterStrategy(strategy);
    }

    /// @notice Initiates emergency shutdown
    function shutdown() external onlyAdminOrGuardian {
        if (_isShutdown) revert VaultIsShutdown();
        _isShutdown = true;
        emit VaultShutdown(msg.sender);
    }

    /// @notice Resumes normal operations after shutdown
    function resume() external onlyAdmin {
        if (!_isShutdown) revert VaultNotShutdown();
        _isShutdown = false;
        emit VaultResumed(msg.sender);
    }

    /// @notice Force deploys idle to a specific strategy (admin override)
    function deployToStrategy(address strategy, uint256 amount) external onlyStrategist {
        if (!_isStrategy[strategy]) revert VaultAccounting.StrategyNotRegistered(strategy);
        if (amount > _totalIdle) revert InsufficientVaultBalance(amount, _totalIdle);

        SafeERC20.safeTransfer(IERC20(asset()), strategy, amount);
        IStrategy(strategy).deposit(amount);
        _recordDeployment(strategy, amount);

        emit CapitalDeployed(strategy, amount);
    }

    /// @notice Force withdraws from a specific strategy (admin override)
    function withdrawFromStrategy(address strategy, uint256 amount) external onlyStrategist {
        if (!_isStrategy[strategy]) revert VaultAccounting.StrategyNotRegistered(strategy);

        uint256 recovered = IStrategy(strategy).withdraw(amount);
        _recordWithdrawal(strategy, recovered);

        emit CapitalWithdrawn(strategy, recovered);
    }

    // ─── Internal Functions ────────────────────────────────────────────

    /// @notice Checks deposit against the deposit guard
    function _checkDepositGuard(address caller, address receiver, uint256 assets) internal view {
        if (_config.depositGuard == address(0)) return;

        try DepositGuard(_config.depositGuard).checkDeposit(
            caller, receiver, assets, totalAssets()
        ) returns (bool allowed) {
            if (!allowed) revert DepositGuardRejected();
        } catch {
            revert DepositGuardRejected();
        }
    }

    /// @notice Triggers harvest if cooldown has passed
    function _harvestIfNeeded() internal {
        if (_config.harvestCooldown == 0) return;
        if (block.timestamp < _lastHarvestTime + _config.harvestCooldown) return;
        if (_strategies.length == 0) return;

        _executeHarvest();
    }

    /// @notice Executes harvest across all strategies
    function _executeHarvest() internal {
        uint256 len = _strategies.length;
        for (uint256 i = 0; i < len; i++) {
            _harvestSingle(_strategies[i]);
        }
    }

    /// @notice Harvests a single strategy
    function _harvestSingle(address strategy) internal {
        try IStrategy(strategy).harvest() returns (IStrategy.HarvestReport memory report) {
            uint256 feeableGain = _processReport(
                strategy,
                report.gain,
                report.loss,
                report.debtPayment,
                totalSupply()
            );

            uint256 feeShares = 0;
            if (feeableGain > 0 && _config.feeManager != address(0)) {
                uint256 timeDelta = _timeSinceLastHarvest();
                (IFeeManager.FeeCalculation memory feeCalc,) = IFeeManager(_config.feeManager)
                    .collectFees(totalAssets(), feeableGain, timeDelta, _highWaterMark);

                if (feeCalc.totalFee > 0) {
                    feeShares = _mintFeeShares(feeCalc.totalFee);
                }
            }

            emit Harvested(strategy, report.gain, report.loss, feeShares);
        } catch {
            // Strategy harvest failed — log but don't revert the entire operation
        }
    }

    /// @notice Mints fee shares equivalent to a given asset amount
    /// @param feeInAssets The fee amount in asset terms
    /// @return feeShares The number of shares minted
    function _mintFeeShares(uint256 feeInAssets) internal returns (uint256 feeShares) {
        if (feeInAssets == 0) return 0;

        // Convert fee assets to shares
        feeShares = convertToShares(feeInAssets);
        if (feeShares == 0) return 0;

        // Determine fee recipient (fee manager or admin)
        address feeRecipient = _config.feeManager != address(0)
            ? _config.feeManager
            : msg.sender;

        _mint(feeRecipient, feeShares);
    }

    /// @notice Ensures the vault has enough idle liquidity for a withdrawal
    function _ensureSufficientIdle(uint256 amount) internal {
        if (_totalIdle >= amount) return;

        uint256 deficit = amount - _totalIdle;

        // Pull from strategies to cover deficit
        uint256 len = _strategies.length;
        for (uint256 i = 0; i < len && deficit > 0; i++) {
            address strategy = _strategies[i];
            uint256 stratDebt = _strategyDebt[strategy].totalDebt;

            if (stratDebt == 0) continue;

            uint256 toWithdraw = deficit > stratDebt ? stratDebt : deficit;
            try IStrategy(strategy).withdraw(toWithdraw) returns (uint256 recovered) {
                _recordWithdrawal(strategy, recovered);
                deficit = recovered >= deficit ? 0 : deficit - recovered;
            } catch {
                continue;
            }
        }

        if (_totalIdle < amount) {
            revert InsufficientVaultBalance(amount, _totalIdle);
        }
    }

    /// @notice Deploys excess idle capital to strategies via the router
    function _deployExcessIdle() internal {
        if (_isShutdown) return;
        if (_config.strategyRouter == address(0)) return;

        uint256 excess = _excessIdle();
        if (excess == 0) return;

        // Deploy via strategy router
        SafeERC20.safeTransfer(IERC20(asset()), _config.strategyRouter, excess);
        _totalIdle -= excess;
        _totalDebt += excess;
    }

    /// @notice Calculates deposit fee
    function _calculateDepositFee(uint256 assets) internal view returns (uint256) {
        if (_config.feeManager == address(0)) return 0;
        try IFeeManager(_config.feeManager).calculateDepositFee(assets) returns (uint256 fee) {
            return fee;
        } catch {
            return 0;
        }
    }

    /// @notice Calculates withdrawal fee
    function _calculateWithdrawFee(uint256 assets) internal view returns (uint256) {
        if (_config.feeManager == address(0)) return 0;
        try IFeeManager(_config.feeManager).calculateWithdrawFee(assets) returns (uint256 fee) {
            return fee;
        } catch {
            return 0;
        }
    }
}
