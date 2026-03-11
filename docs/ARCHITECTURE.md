# ERC-4626 Yield Vault with Tokenized Strategy — Full Architecture

> **Target:** ~10,000 lines of Solidity + Tests | Foundry project | 6 subsystems | Production-grade DeFi

---

## What We're Building

A fully-featured ERC-4626 tokenized yield vault that accepts user deposits, deploys capital into configurable DeFi strategies (auto-compounding LP, lending, staking), and returns yield to depositors via share-price appreciation. The vault issues ERC-20 shares representing proportional ownership of the underlying strategy returns.

```
┌─────────────────────┐                           ┌──────────────────────────────────────────┐
│      DEPOSITORS     │                           │           YIELD VAULT (ERC-4626)          │
│                     │   deposit(assets)         │                                          │
│  User A ──────────────────────────────────────▶ │  VaultCore.sol                           │
│  User B ──────────────────────────────────────▶ │    │                                     │
│  User C ──────────────────────────────────────▶ │    ├── ShareAccounting (mint/burn)        │
│                     │   withdraw(shares)         │    ├── FeeManager (mgmt + perf fees)     │
│  User A ◀──────────────────────────────────────  │    ├── DepositGuard (caps, whitelist)    │
│                     │                           │    │                                     │
│                     │                           │    ▼                                     │
│                     │                           │  StrategyRouter.sol                      │
│                     │                           │    ├── CompoundingStrategy.sol            │
│                     │                           │    ├── LendingStrategy.sol                │
│                     │                           │    └── StakingStrategy.sol                │
│                     │                           │                                          │
│                     │                           │  Governance & Emergency                   │
│                     │                           │    ├── VaultGovernor.sol                  │
│                     │                           │    ├── EmergencyModule.sol                │
│                     │                           │    └── Timelock.sol                      │
└─────────────────────┘                           └──────────────────────────────────────────┘
                                                              │
                                                              ▼
                                                  ┌──────────────────────────┐
                                                  │   EXTERNAL PROTOCOLS     │
                                                  │  (Mocked in tests)       │
                                                  │                          │
                                                  │  Uniswap V2/V3 (LP)     │
                                                  │  Aave/Compound (Lending) │
                                                  │  Lido/Rocket (Staking)   │
                                                  └──────────────────────────┘
```

---

## The 6 Subsystems

| # | Subsystem | What It Does | Lines |
|---|-----------|-------------|-------|
| 1 | **Vault Core** | ERC-4626 compliant vault — deposit, withdraw, mint, redeem, share accounting, preview functions | ~2,000 |
| 2 | **Strategy Engine** | Pluggable strategy pattern — base interface, 3 concrete strategies, routing, allocation | ~2,500 |
| 3 | **Fee Management** | Management fees, performance fees, fee-on-deposit/withdraw, fee distribution | ~800 |
| 4 | **Access & Security** | Role-based access, deposit caps, whitelist/blacklist, pausable, reentrancy guards | ~1,000 |
| 5 | **Governance & Emergency** | Timelock, strategy migration, emergency shutdown, guardian multisig patterns | ~1,200 |
| 6 | **Periphery & Helpers** | Oracle adapter, math libraries, swap router interface, event indexing helpers | ~800 |
| — | **Tests & Scripts** | Unit tests, integration tests, fuzz tests, invariant tests, deployment scripts | ~2,500 |
| | | **Total** | **~10,800** |

---

## Complete Folder Tree

Every file listed below will be created.

```
yield-vault-erc4626/
│
├── foundry.toml                                  # Foundry config — solc 0.8.24, optimizer, remappings
├── remappings.txt                                # @openzeppelin/, @solmate/, forge-std/
│
├── docs/
│   └── ARCHITECTURE.md                           # ← YOU ARE HERE
│
├── src/
│   │
│   ├── interfaces/                               ── INTERFACES ──
│   │   ├── IERC4626Extended.sol                  # Extended ERC-4626 with additional view functions
│   │   ├── IStrategy.sol                         # Strategy interface — deposit, withdraw, totalAssets, harvest
│   │   ├── IStrategyRouter.sol                   # Router interface — allocate, deallocate, rebalance
│   │   ├── IFeeManager.sol                       # Fee calculation interface
│   │   ├── IOracle.sol                           # Price oracle interface for asset valuation
│   │   └── IEmergencyModule.sol                  # Emergency actions interface
│   │
│   ├── core/                                     ── SUBSYSTEM 1: VAULT CORE ──
│   │   ├── VaultCore.sol                         # Main ERC-4626 vault — all deposit/withdraw/mint/redeem logic
│   │   ├── ShareMath.sol                         # Share-to-asset conversion math with rounding control
│   │   ├── VaultAccounting.sol                   # Track totalAssets across strategies, high-water mark
│   │   ├── VaultStorage.sol                      # Storage layout (upgradeable-ready, gap slots)
│   │   └── DepositQueue.sol                      # Queued deposits for epoch-based vaults (optional mode)
│   │
│   ├── strategies/                               ── SUBSYSTEM 2: STRATEGY ENGINE ──
│   │   ├── BaseStrategy.sol                      # Abstract base — common hooks, health checks, reporting
│   │   ├── CompoundingStrategy.sol               # Auto-compound LP rewards back into position
│   │   ├── LendingStrategy.sol                   # Deploy to lending protocol, harvest interest
│   │   ├── StakingStrategy.sol                   # Liquid staking strategy — stake ETH, hold stETH
│   │   ├── StrategyRouter.sol                    # Allocate capital across strategies by weight
│   │   └── StrategyMigrator.sol                  # Safely migrate between strategies (pull → push)
│   │
│   ├── fees/                                     ── SUBSYSTEM 3: FEE MANAGEMENT ──
│   │   ├── FeeManager.sol                        # Calculate mgmt (annualized) + performance (HWM) fees
│   │   ├── FeeDistributor.sol                    # Distribute collected fees to treasury, strategist, referrers
│   │   └── FeeRegistry.sol                       # Store fee tiers per vault, per depositor class
│   │
│   ├── security/                                 ── SUBSYSTEM 4: ACCESS & SECURITY ──
│   │   ├── VaultAccessControl.sol                # Roles: ADMIN, STRATEGIST, GUARDIAN, KEEPER
│   │   ├── DepositGuard.sol                      # Max deposit cap, per-user caps, whitelist mode
│   │   ├── WithdrawQueue.sol                     # Queued withdrawals when liquidity is locked in strategy
│   │   └── ReentrancyGuardExtended.sol           # Cross-function reentrancy protection
│   │
│   ├── governance/                               ── SUBSYSTEM 5: GOVERNANCE & EMERGENCY ──
│   │   ├── VaultGovernor.sol                     # Propose/vote on strategy changes, fee updates
│   │   ├── Timelock.sol                          # Time-delayed execution of governance actions
│   │   ├── EmergencyModule.sol                   # Emergency shutdown — freeze deposits, force-withdraw all
│   │   └── GuardianMultisig.sol                  # M-of-N guardian approval for emergency actions
│   │
│   ├── periphery/                                ── SUBSYSTEM 6: PERIPHERY & HELPERS ──
│   │   ├── OracleAdapter.sol                     # Chainlink/TWAP oracle wrapper for asset pricing
│   │   ├── SwapRouter.sol                        # DEX aggregator interface for strategy swaps
│   │   ├── VaultFactory.sol                      # Deploy new vault instances via CREATE2
│   │   └── VaultRegistry.sol                     # On-chain registry of all deployed vaults
│   │
│   └── libraries/                                ── MATH & UTILITY LIBRARIES ──
│       ├── FixedPointMath.sol                    # WAD (1e18) and RAY (1e27) math with overflow checks
│       ├── ShareMathLib.sol                      # convertToShares/convertToAssets with rounding modes
│       ├── SafeCastLib.sol                       # Safe uint256 ↔ uint128/uint64/uint32 casting
│       ├── PercentageMath.sol                    # Basis-point arithmetic (10000 = 100%)
│       └── TimeLib.sol                           # Block-based time calculations, epoch boundaries
│
├── test/
│   │
│   ├── unit/                                     ── UNIT TESTS ──
│   │   ├── VaultCore.t.sol                       # Deposit/withdraw/mint/redeem, share math, edge cases
│   │   ├── ShareMath.t.sol                       # Rounding modes, zero-share edge cases, inflation attack
│   │   ├── VaultAccounting.t.sol                 # Total assets tracking, high-water mark
│   │   ├── CompoundingStrategy.t.sol             # Harvest, compound, reward accrual
│   │   ├── LendingStrategy.t.sol                 # Deposit/withdraw from lending pool, interest calc
│   │   ├── StakingStrategy.t.sol                 # Stake/unstake, reward distribution
│   │   ├── StrategyRouter.t.sol                  # Weight-based allocation, rebalancing
│   │   ├── FeeManager.t.sol                      # Management fee annualization, performance fee HWM
│   │   ├── FeeDistributor.t.sol                  # Fee splits, treasury/strategist distribution
│   │   ├── DepositGuard.t.sol                    # Caps, whitelist, blacklist
│   │   ├── WithdrawQueue.t.sol                   # Queued withdrawals, claim processing
│   │   ├── VaultGovernor.t.sol                   # Proposal lifecycle, voting, execution
│   │   ├── Timelock.t.sol                        # Delay enforcement, cancellation
│   │   ├── EmergencyModule.t.sol                 # Emergency shutdown, forced withdrawals
│   │   └── OracleAdapter.t.sol                   # Price feed, staleness checks
│   │
│   ├── integration/                              ── INTEGRATION TESTS ──
│   │   ├── VaultLifecycle.t.sol                  # Full lifecycle: deploy → deposit → harvest → withdraw
│   │   ├── StrategyMigration.t.sol               # Migrate from Strategy A to Strategy B safely
│   │   ├── MultiUserScenarios.t.sol              # 10+ users depositing/withdrawing concurrently
│   │   ├── EmergencyScenarios.t.sol              # Emergency shutdown → all users recover funds
│   │   └── FeeAccrual.t.sol                      # Fee accrual over multiple harvest cycles
│   │
│   ├── fuzz/                                     ── FUZZ TESTS ──
│   │   ├── VaultCoreFuzz.t.sol                   # Random deposit/withdraw sequences maintain invariants
│   │   ├── ShareMathFuzz.t.sol                   # Share conversion never loses more than 1 wei
│   │   └── FeeManagerFuzz.t.sol                  # Fee calculation bounded, never exceeds 100%
│   │
│   ├── invariant/                                ── INVARIANT TESTS ──
│   │   ├── VaultInvariant.t.sol                  # totalAssets >= sum(user_shares * pricePerShare)
│   │   ├── handlers/
│   │   │   ├── VaultHandler.sol                  # Actor that calls deposit/withdraw/harvest
│   │   │   └── StrategyHandler.sol               # Actor that calls strategy operations
│   │   └── InvariantBase.t.sol                   # Base setup for invariant test campaigns
│   │
│   └── mocks/                                    ── TEST MOCKS ──
│       ├── MockERC20.sol                         # Mintable ERC-20 for testing
│       ├── MockStrategy.sol                      # Strategy that simulates configurable yield
│       ├── MockLendingPool.sol                   # Fake lending pool (deposit → earn interest)
│       ├── MockDEX.sol                           # Fake DEX for swap testing
│       ├── MockOracle.sol                        # Controllable price oracle
│       └── MockStaking.sol                       # Fake staking protocol
│
├── script/
│   ├── Deploy.s.sol                              # Full deployment script — vault + strategies + periphery
│   ├── DeployFactory.s.sol                       # Deploy vault factory
│   ├── ConfigureVault.s.sol                      # Post-deploy configuration — set fees, caps, strategies
│   └── UpgradeStrategy.s.sol                     # Strategy migration script
│
└── README.md                                     # Project overview, build, test, deploy instructions
```

---

## Subsystem 1: Vault Core (~2,000 lines)

**Purpose:** ERC-4626 compliant tokenized vault. Handles deposits, withdrawals, share minting/burning, and asset accounting. This is the heart of the system.

```
  User                   VaultCore                          StrategyRouter
   │                        │                                     │
   │── deposit(assets) ───▶ │                                     │
   │                        │── transferFrom(user, vault) ──▶ ERC20
   │                        │── calculateShares(assets) ────▶ ShareMath
   │                        │── mint(shares, user) ──────────▶ ERC20 (vault shares)
   │                        │── deployToStrategy(assets) ───▶ │
   │◀── shares ────────────  │                                     │
   │                        │                                     │
   │── withdraw(assets) ──▶ │                                     │
   │                        │── convertToShares(assets) ────▶ ShareMath
   │                        │── withdrawFromStrategy(assets)─▶ │
   │                        │── burn(shares, user) ──────────▶ ERC20
   │                        │── transfer(user, assets) ──────▶ ERC20
   │◀── assets ────────────  │                                     │
```

### Files

| File | Lines | What It Does |
|------|-------|-------------|
| `VaultCore.sol` | ~600 | Main vault contract. Inherits ERC-4626 (OpenZeppelin). Overrides `deposit()`, `mint()`, `withdraw()`, `redeem()` with custom hooks. Calls StrategyRouter for capital deployment. Implements `totalAssets()` by querying all strategies. Includes harvest trigger on deposit/withdraw |
| `ShareMath.sol` | ~300 | `convertToShares(assets, rounding)`, `convertToAssets(shares, rounding)`. Handles zero-supply edge case (first depositor gets 1:1). Virtual share offset to prevent inflation/donation attacks (EIP-4626 mitigation). Uses `mulDiv` from OpenZeppelin for precision |
| `VaultAccounting.sol` | ~400 | Tracks `totalDebt` (amount deployed to strategies), `totalIdle` (amount sitting in vault), `highWaterMark` for performance fees. `report(strategy, gain, loss)` — called by strategies after harvest. Updates HWM, calculates performance fee, adjusts totalDebt |
| `VaultStorage.sol` | ~200 | Storage layout contract for potential proxy upgradeability. All state variables in one place with `__gap` slots. `VaultConfig` struct: `{asset, strategyRouter, feeManager, depositGuard, maxTotalAssets, depositPeriod}` |
| `DepositQueue.sol` | ~350 | Optional epoch-based deposit queue. `requestDeposit(assets)` → queued. `processDeposits()` — keeper-callable, processes batch. Useful when strategy requires batch deployment (e.g., entering LP at specific price). `cancelRequest()`. `claimShares()` after processing |

### Key Design Decisions
- **Virtual share offset** (OpenZeppelin's 10^decimalsOffset) to prevent the classic ERC-4626 inflation attack
- **Harvest on interaction** — every deposit/withdraw triggers `_harvestIfNeeded()` to ensure share price is up-to-date
- **Idle buffer** — vault keeps configurable % idle for instant withdrawals without touching strategy
- **Two-step withdrawal** available via WithdrawQueue when liquidity is locked

---

## Subsystem 2: Strategy Engine (~2,500 lines)

**Purpose:** Pluggable strategy pattern allowing the vault to deploy assets into different DeFi protocols. Each strategy implements a common interface and reports gains/losses back to the vault.

```
                    ┌──────────────┐
                    │ BaseStrategy │ (abstract)
                    │              │
                    │  deposit()   │
                    │  withdraw()  │
                    │  harvest()   │
                    │  totalAssets()│
                    │  migrate()   │
                    └──────┬───────┘
                           │
            ┌──────────────┼──────────────┐
            │              │              │
  ┌─────────▼─────┐ ┌─────▼──────┐ ┌────▼─────────┐
  │ Compounding   │ │  Lending   │ │   Staking    │
  │ Strategy      │ │  Strategy  │ │   Strategy   │
  │               │ │            │ │              │
  │ LP + auto-    │ │ Aave/Comp  │ │ Liquid stak  │
  │ compound      │ │ deposit    │ │ ETH → stETH  │
  └───────────────┘ └────────────┘ └──────────────┘
```

### Files

| File | Lines | What It Does |
|------|-------|-------------|
| `BaseStrategy.sol` | ~500 | Abstract contract all strategies inherit. Hooks: `_deposit()`, `_withdraw()`, `_harvest()`, `_totalAssets()`, `_emergencyWithdraw()`. Health check system: `doHealthCheck` flag, `maxReportLoss` tolerance. Only vault or router can call. Implements ERC-165 for interface detection. Emits `Harvested(gain, loss, debtPayment)` |
| `CompoundingStrategy.sol` | ~600 | Auto-compounding LP strategy. `_deposit()` → add liquidity to DEX pair (via SwapRouter). `_harvest()` → claim LP rewards → swap reward tokens to want token → add more liquidity. `_withdraw()` → remove liquidity → return assets. Tracks: `lpTokenBalance`, `pendingRewards`, `lastHarvestTime`. Configurable: `compoundThreshold`, `slippageTolerance` |
| `LendingStrategy.sol` | ~500 | Lending protocol strategy. `_deposit()` → supply to lending pool → receive aTokens/cTokens. `_harvest()` → calculate accrued interest, claim COMP/AAVE rewards if any → swap to want token. `_withdraw()` → redeem aTokens. Tracks: `suppliedAmount`, `accruedInterest`. Handles utilization-based withdraw limits |
| `StakingStrategy.sol` | ~400 | Liquid staking strategy. `_deposit()` → stake ETH/token → receive staked derivative (stETH, rETH). `_harvest()` → calculate staking rewards from derivative price appreciation. `_withdraw()` → unstake or swap derivative for underlying. Handles unbonding periods via queue |
| `StrategyRouter.sol` | ~350 | Routes capital to strategies by configured weights. `allocate(amount)` → splits across active strategies proportionally. `deallocate(amount)` → withdraws from strategies (least-performing first). `rebalance()` — realigns actual allocation to target weights. `addStrategy(addr, weight)`, `removeStrategy(addr)`, `setWeights()`. Max 10 strategies |
| `StrategyMigrator.sol` | ~250 | Safely migrate assets from old strategy to new. `prepareMigration(old, new)` — signals old strategy. `executeMigration()` — `old.withdraw(all) → new.deposit(all)`. Reverts if loss exceeds `maxMigrationLoss`. Emits `StrategyMigrated(old, new, amount)` |

### Key Design Decisions
- **Strategy-as-contract** — each strategy is a separate deployed contract, not a library
- **Pull pattern** — vault "pulls" assets back from strategy, strategy never pushes uninvited
- **Health checks** — strategy reverts harvest if loss exceeds threshold (prevents bad oracle/hack propagation)
- **Weight-based routing** — simple, gas-efficient, and easy to reason about for governance

---

## Subsystem 3: Fee Management (~800 lines)

**Purpose:** Calculate and distribute fees. Supports management fees (annualized on AUM) and performance fees (on gains above high-water mark).

```
  Harvest Trigger
       │
       ▼
  FeeManager.calculateFees(timeDelta, gain, totalAssets, hwm)
       │
       ├── managementFee = totalAssets * mgmtRate * timeDelta / YEAR
       ├── performanceFee = max(0, gain - hwmDelta) * perfRate
       │
       ▼
  FeeDistributor.distribute(totalFee)
       │
       ├── 70% → Treasury
       ├── 20% → Strategist
       └── 10% → Referrer (if set)
```

### Files

| File | Lines | What It Does |
|------|-------|-------------|
| `FeeManager.sol` | ~350 | `calculateManagementFee(totalAssets, lastReport, now)` — pro-rata annualized (in BPS). `calculatePerformanceFee(gain, highWaterMark)` — only on gains above HWM. `totalFees()` view. Fee caps: mgmt ≤ 500 BPS (5%), perf ≤ 5000 BPS (50%). Fees taken as vault shares (mint to fee recipient) |
| `FeeDistributor.sol` | ~250 | `distribute(feeShares)` — mints vault shares to each recipient per split. `setRecipients(treasury, strategist, referrer)`. `setSplit(treasuryBps, strategistBps, referrerBps)` — must sum to 10000. `claimFees(recipient)` — pull pattern for fee claims |
| `FeeRegistry.sol` | ~200 | On-chain registry of fee configurations per vault. `setFeeConfig(vault, mgmtFee, perfFee, depositFee, withdrawFee)`. Allows different fee tiers (institutional vs retail). `getFeeConfig(vault, depositor) → FeeConfig`. Admin-only updates with timelock |

### Key Design Decisions
- **Fees as shares** — management/performance fees mint new vault shares (dilution), not direct asset withdrawal
- **High-water mark** — performance fees only on NEW gains, prevents double-charging after drawdown
- **Fee caps** — hardcoded max fees prevent governance from setting exploitative rates

---

## Subsystem 4: Access & Security (~1,000 lines)

**Purpose:** Role-based access control, deposit limits, withdrawal queuing, and reentrancy protection.

### Files

| File | Lines | What It Does |
|------|-------|-------------|
| `VaultAccessControl.sol` | ~300 | Extends OpenZeppelin AccessControl. Roles: `ADMIN_ROLE` (deploy, configure), `STRATEGIST_ROLE` (harvest, rebalance), `GUARDIAN_ROLE` (pause, emergency), `KEEPER_ROLE` (process queues, compound). Role hierarchy: Admin > Guardian > Strategist > Keeper. `grantRole`, `revokeRole`, `renounceRole` |
| `DepositGuard.sol` | ~300 | `maxTotalAssets` — vault-wide deposit cap. `maxDepositPerUser` — per-address cap. `whitelistMode` — if enabled, only whitelisted addresses can deposit. `blacklist` — banned addresses. `checkDeposit(caller, receiver, assets) → bool`. Emits `DepositGuardUpdated` |
| `WithdrawQueue.sol` | ~250 | When vault has insufficient idle liquidity: `requestWithdraw(shares) → requestId`. Keeper calls `processWithdrawals()` after strategy returns funds. `claimWithdrawal(requestId)` — user gets their assets. `cancelRequest(requestId)`. FIFO processing. Max queue depth configurable |
| `ReentrancyGuardExtended.sol` | ~150 | Extends OpenZeppelin ReentrancyGuard with cross-function protection. `nonReentrantDeposit`, `nonReentrantWithdraw`, `nonReentrantHarvest` — separate locks to prevent deposit-during-withdraw attacks while allowing independent operations |

---

## Subsystem 5: Governance & Emergency (~1,200 lines)

**Purpose:** Decentralized governance for vault configuration changes, time-locked execution, and emergency shutdown capabilities.

### Files

| File | Lines | What It Does |
|------|-------|-------------|
| `VaultGovernor.sol` | ~400 | Proposal system: `propose(targets, values, calldatas, description)`. Voting: token-weighted (vault shares). States: Pending → Active → Succeeded → Queued → Executed. `quorum` (4% of total supply), `votingDelay` (1 day), `votingPeriod` (3 days). Tracks: proposals mapping, vote receipts |
| `Timelock.sol` | ~300 | `schedule(target, value, data, delay)` — min delay configurable (default 48h). `execute()` — only after delay. `cancel()` — by guardian. `getTimestamp(id)` — check when executable. Prevents instant parameter changes. All governance actions route through timelock |
| `EmergencyModule.sol` | ~300 | Guardian-triggered emergency shutdown. `declareEmergency()` — pauses all deposits, starts unwinding strategies. `forceWithdrawAll()` — pulls all assets from strategies back to vault. `emergencyWithdraw(user)` — user can withdraw pro-rata even during emergency. `revokeEmergency()` — resume normal operations. 72h auto-revoke timer |
| `GuardianMultisig.sol` | ~200 | Lightweight M-of-N multisig for guardian actions. `submitAction(target, data)` → `confirmAction(actionId)` → auto-executes when M confirmations reached. `revokeConfirmation()`. `changeThreshold()`. Max 10 guardians, min threshold 2. No external dependency (not Gnosis Safe — custom lightweight impl) |

---

## Subsystem 6: Periphery & Helpers (~800 lines)

### Files

| File | Lines | What It Does |
|------|-------|-------------|
| `OracleAdapter.sol` | ~250 | Wraps Chainlink AggregatorV3. `getPrice(token) → (price, timestamp)`. Staleness check: reverts if price older than `maxStaleness`. Fallback to TWAP oracle if Chainlink down. `setFeed(token, aggregator)`. Supports multi-hop pricing (e.g., TOKEN → ETH → USD) |
| `SwapRouter.sol` | ~200 | Abstraction over DEX swaps. `swap(tokenIn, tokenOut, amountIn, minAmountOut) → amountOut`. Supports: direct swap, multi-hop, exact-output. Uses `approve → call → verify` pattern. Configurable DEX addresses. Slippage protection via `minAmountOut` |
| `VaultFactory.sol` | ~200 | `createVault(asset, name, symbol, config) → address`. Uses CREATE2 for deterministic addresses. `getVault(salt) → address`. Emits `VaultCreated(vault, asset, deployer)`. Initializes vault with default strategy and fee config |
| `VaultRegistry.sol` | ~150 | On-chain registry: `register(vault)`, `deregister(vault)`, `isRegistered(vault)`, `getAllVaults() → address[]`, `getVaultsByAsset(token) → address[]`. Helps frontend discovery |

---

## Libraries (~500 lines)

| File | Lines | What It Does |
|------|-------|-------------|
| `FixedPointMath.sol` | ~150 | WAD (1e18) math: `mulWad`, `divWad`, `mulWadDown`, `mulWadUp`. RAY (1e27): `mulRay`, `divRay`. Overflow-safe using Solidity 0.8+ checked math. Gas-optimized with assembly for hot paths |
| `ShareMathLib.sol` | ~120 | `convertToShares(assets, totalAssets, totalSupply, rounding)`, `convertToAssets(shares, totalAssets, totalSupply, rounding)`. Rounding enum: `{Down, Up}`. Handles totalSupply=0, totalAssets=0 edge cases |
| `SafeCastLib.sol` | ~80 | `toUint128(uint256)`, `toUint64(uint256)`, `toUint32(uint256)`, `toInt256(uint256)`. Reverts on overflow with custom error messages |
| `PercentageMath.sol` | ~80 | `percentMul(value, bps)`, `percentDiv(value, bps)`. BPS base = 10000. Half-up rounding. `MAX_BPS = 10000` |
| `TimeLib.sol` | ~70 | `currentEpoch(epochLength) → epochId`, `epochStart(epochId, epochLength)`, `secondsSinceEpoch()`. Used by fee calculations and deposit queue timing |

---

## Test Suite (~2,500 lines)

### Unit Tests (~1,200 lines)

| File | Tests | What It Verifies |
|------|-------|-----------------|
| `VaultCore.t.sol` | 25+ | deposit → correct shares, withdraw → correct assets, mint → redeem round trip, maxDeposit/maxWithdraw limits, preview functions match actual, zero-deposit reverts, first depositor edge case |
| `ShareMath.t.sol` | 15+ | Inflation attack mitigation with virtual offset, rounding favors vault (round down for shares, round up for assets), zero supply handling |
| `CompoundingStrategy.t.sol` | 15+ | Deposit → LP tokens received, harvest → rewards compounded, withdraw → assets returned minus slippage, health check reverts on excessive loss |
| `LendingStrategy.t.sol` | 12+ | Supply → aTokens minted, interest accrual over time, withdraw honors utilization limits, reward claiming |
| `FeeManager.t.sol` | 15+ | Management fee pro-rata calculation, performance fee only above HWM, fee caps enforced, zero-gain → no perf fee, multiple harvest cycles |
| `DepositGuard.t.sol` | 10+ | Vault cap respected, per-user cap, whitelist mode blocks non-whitelisted, blacklist blocks banned |
| `Timelock.t.sol` | 8+ | Execute before delay reverts, execute after delay succeeds, cancel works, re-schedule after cancel |
| `EmergencyModule.t.sol` | 10+ | Emergency pauses deposits, force-withdraw returns all assets, users can emergency-withdraw, auto-revoke after 72h |

### Integration Tests (~600 lines)

| File | Tests | What It Verifies |
|------|-------|-----------------|
| `VaultLifecycle.t.sol` | 5+ | Deploy vault → configure strategy → 3 users deposit → 5 harvests → users withdraw → vault empty. Share price monotonically increases (after fees) |
| `StrategyMigration.t.sol` | 3+ | Old strategy → migration → new strategy. No user loss. Shares unaffected. totalAssets unchanged |
| `MultiUserScenarios.t.sol` | 5+ | 10 users, random deposit/withdraw over 50 blocks. Invariant: sum(shares * pricePerShare) ≤ totalAssets + 10 wei |
| `EmergencyScenarios.t.sol` | 3+ | Strategy reports 50% loss → emergency → all users withdraw remaining pro-rata |

### Fuzz Tests (~400 lines)

| File | What It Fuzz Tests |
|------|-------------------|
| `VaultCoreFuzz.t.sol` | Random (assets, shares) → deposit, withdraw, mint, redeem sequences. Invariant: totalAssets ≥ 0, totalSupply consistent |
| `ShareMathFuzz.t.sol` | Random (assets, totalAssets, totalSupply) → convertToShares → convertToAssets loses ≤ 1 wei |
| `FeeManagerFuzz.t.sol` | Random (gain, timeDelta, totalAssets) → fees never exceed 100% of gain, management fee ≤ 5% annualized |

### Invariant Tests (~300 lines)

| Invariant | Description |
|-----------|-------------|
| `totalAssets() ≥ totalIdle + totalDebt` | Vault accounting never under-reports |
| `sum(balanceOf[user]) == totalSupply` | Share balances sum correctly |
| `pricePerShare never decreases` (after fees) | Share price monotonically non-decreasing |
| `no tokens stuck` | After all withdrawals, vault balance ≈ 0 |

---

## Deployment Scripts

| File | What It Does |
|------|-------------|
| `Deploy.s.sol` | Deploy: VaultCore → StrategyRouter → CompoundingStrategy → LendingStrategy → FeeManager → DepositGuard → EmergencyModule. Wire them together. Transfer ownership to multisig |
| `DeployFactory.s.sol` | Deploy VaultFactory + VaultRegistry. Register factory in registry |
| `ConfigureVault.s.sol` | Post-deploy: set fee rates, deposit caps, whitelist addresses, activate strategies with weights |
| `UpgradeStrategy.s.sol` | Execute strategy migration: add new strategy → migrate assets → remove old strategy |

---

## Line Count Estimate

| Category | Files | Lines |
|----------|-------|-------|
| **Interfaces** (src/interfaces/) | 6 | ~400 |
| **Core** (src/core/) | 5 | ~1,850 |
| **Strategies** (src/strategies/) | 6 | ~2,600 |
| **Fees** (src/fees/) | 3 | ~800 |
| **Security** (src/security/) | 4 | ~1,000 |
| **Governance** (src/governance/) | 4 | ~1,200 |
| **Periphery** (src/periphery/) | 4 | ~800 |
| **Libraries** (src/libraries/) | 5 | ~500 |
| **Unit Tests** (test/unit/) | 15 | ~1,200 |
| **Integration Tests** (test/integration/) | 5 | ~600 |
| **Fuzz Tests** (test/fuzz/) | 3 | ~400 |
| **Invariant Tests** (test/invariant/) | 4 | ~300 |
| **Mocks** (test/mocks/) | 6 | ~500 |
| **Scripts** (script/) | 4 | ~400 |
| **Config** (foundry.toml, remappings) | 2 | ~50 |
| **Total** | **76 files** | **~10,800** |

---

## Build & Run

```bash
# Install Foundry
curl -L https://foundry.paradigm.xyz | bash
foundryup

# Install dependencies
forge install OpenZeppelin/openzeppelin-contracts
forge install transmissions11/solmate
forge install foundry-rs/forge-std

# Build
forge build

# Run all tests
forge test

# Run with verbosity
forge test -vvvv

# Run specific test file
forge test --match-path test/unit/VaultCore.t.sol

# Run fuzz tests with more runs
forge test --match-path test/fuzz/ --fuzz-runs 10000

# Run invariant tests
forge test --match-path test/invariant/

# Gas report
forge test --gas-report

# Deploy to local anvil
anvil &
forge script script/Deploy.s.sol --rpc-url http://localhost:8545 --broadcast

# Coverage
forge coverage
```

---

## Interview Talking Points

| Topic | Key Points |
|-------|-----------|
| **ERC-4626 Compliance** | Full standard implementation with all 9 required functions. Virtual share offset for inflation attack prevention. Preview functions match actual execution within 1 wei |
| **Strategy Pattern** | Pluggable strategies via common interface. Pull-based architecture. Health checks prevent bad harvests from propagating. Weight-based routing is gas-efficient and governance-friendly |
| **Fee Architecture** | Fees-as-shares model (dilution, not extraction). HWM prevents double-charging. Pro-rata annualized management fees. Hardcoded caps for depositor protection |
| **Security Model** | Role hierarchy (Admin > Guardian > Strategist > Keeper). Timelock on all governance. Emergency module with auto-revoke. Cross-function reentrancy guards. Deposit caps and whitelist support |
| **DeFi + Tokenization** | ERC-4626 is the bridge — deposits become tradeable ERC-20 shares (tokenization) that represent yield-bearing positions (DeFi). One standard, two Galaxy pillars |
| **Testing Philosophy** | 4-layer test suite: unit → integration → fuzz → invariant. Fuzz ensures no edge case breaks math. Invariant tests run over random operation sequences |
