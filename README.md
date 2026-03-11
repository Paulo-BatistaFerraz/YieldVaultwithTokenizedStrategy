# ERC-4626 Yield Vault with Tokenized Strategy

A production-grade ERC-4626 tokenized yield vault built with Solidity 0.8.24 and Foundry. The vault accepts user deposits, deploys capital into configurable DeFi strategies (auto-compounding LP, lending, staking), and returns yield via share-price appreciation.

## Architecture

The system is organized into 6 subsystems across ~76 files and ~10,000 lines of Solidity:

| Subsystem | Description | Key Files |
|-----------|-------------|-----------|
| **Vault Core** | ERC-4626 vault with deposit/withdraw/mint/redeem, share accounting, virtual offset | `VaultCore.sol`, `VaultAccounting.sol`, `ShareMath.sol` |
| **Strategy Engine** | Pluggable strategies with router-based allocation | `BaseStrategy.sol`, `CompoundingStrategy.sol`, `LendingStrategy.sol`, `StakingStrategy.sol`, `StrategyRouter.sol` |
| **Fee Management** | Management + performance fees via share dilution | `FeeManager.sol`, `FeeDistributor.sol`, `FeeRegistry.sol` |
| **Access & Security** | Role-based access, deposit guards, withdrawal queue, reentrancy protection | `VaultAccessControl.sol`, `DepositGuard.sol`, `WithdrawQueue.sol` |
| **Governance** | Timelock, proposal voting, emergency shutdown, guardian multisig | `VaultGovernor.sol`, `Timelock.sol`, `EmergencyModule.sol`, `GuardianMultisig.sol` |
| **Periphery** | Oracle adapter, swap router, vault factory, registry | `OracleAdapter.sol`, `SwapRouter.sol`, `VaultFactory.sol`, `VaultRegistry.sol` |

```
src/
├── core/           VaultCore, VaultAccounting, VaultStorage, ShareMath, DepositQueue
├── strategies/     BaseStrategy, Compounding, Lending, Staking, Router, Migrator
├── fees/           FeeManager, FeeDistributor, FeeRegistry
├── security/       AccessControl, DepositGuard, WithdrawQueue, ReentrancyGuard
├── governance/     Governor, Timelock, EmergencyModule, GuardianMultisig
├── periphery/      OracleAdapter, SwapRouter, VaultFactory, VaultRegistry
├── interfaces/     IERC4626Extended, IStrategy, IStrategyRouter, IFeeManager, IOracle, IEmergencyModule
└── libraries/      FixedPointMath, ShareMathLib, SafeCastLib, PercentageMath, TimeLib
```

## Key Design Decisions

- **Virtual Share Offset** (decimals offset = 3) prevents ERC-4626 inflation attacks
- **Fees as Shares** — management and performance fees mint new vault shares (dilution model), never extract underlying assets
- **High-Water Mark** — performance fees only charged on new gains above the previous peak
- **Pull-Based Architecture** — vault pulls assets from strategies on demand, not push
- **Cross-Function Reentrancy Guards** — separate locks for deposit/withdraw/harvest prevent cross-function attacks
- **Weight-Based Strategy Routing** — up to 10 strategies with configurable allocation weights

## Build & Test

### Prerequisites

- [Foundry](https://getfoundry.sh/)

### Install

```bash
git clone <repo-url>
cd yield-vault-erc4626
forge install
```

### Build

```bash
forge build
```

### Test

```bash
# Run all tests
forge test

# Run with verbose output
forge test -vvvv

# Run specific test suite
forge test --match-path test/unit/VaultCore.t.sol
forge test --match-path test/fuzz/
forge test --match-path test/invariant/

# Run with more fuzz iterations
forge test --match-path test/fuzz/ --fuzz-runs 10000

# Gas report
forge test --gas-report

# Coverage
forge coverage
```

### Test Suite Structure

| Category | Files | Description |
|----------|-------|-------------|
| **Unit Tests** | 15 | Individual contract behavior verification |
| **Integration Tests** | 5 | Multi-contract interaction scenarios (lifecycle, migration, multi-user, emergency, fees) |
| **Fuzz Tests** | 3 | Property-based testing with random inputs (share math, fee bounds, vault round-trips) |
| **Invariant Tests** | 4 | Stateful invariant campaigns with handler actors (accounting identity, supply consistency, PPS monotonicity) |
| **Mocks** | 6 | Configurable test doubles (ERC20, Strategy, LendingPool, DEX, Oracle, Staking) |

### Key Invariants Tested

- `totalAssets() == totalIdle + totalDebt` (accounting identity)
- `sum(balanceOf[user]) <= totalSupply` (share consistency)
- `vault.balanceOf(asset) >= totalIdle` (solvency)
- `maxWithdraw(user) <= convertToAssets(balanceOf(user))` (withdrawal bounds)
- No stuck tokens when vault is empty

## Deploy

### Local (Anvil)

```bash
anvil &

export UNDERLYING_ASSET=<USDC_ADDRESS>
forge script script/Deploy.s.sol --rpc-url http://localhost:8545 --broadcast
```

### Testnet/Mainnet

```bash
export PRIVATE_KEY=<deployer_key>
export ADMIN=<admin_address>
export GUARDIAN=<guardian_address>
export TREASURY=<treasury_address>
export KEEPER=<keeper_address>
export STRATEGIST=<strategist_address>
export UNDERLYING_ASSET=<asset_address>

forge script script/Deploy.s.sol --rpc-url <RPC_URL> --broadcast --verify
```

### Post-Deploy Configuration

```bash
export VAULT_ADDRESS=<deployed_vault>
export STRATEGY_ROUTER=<deployed_router>
export FEE_MANAGER=<deployed_fee_manager>
export DEPOSIT_GUARD=<deployed_guard>
export ADMIN_PRIVATE_KEY=<admin_key>

forge script script/ConfigureVault.s.sol --rpc-url <RPC_URL> --broadcast
```

### Strategy Migration

```bash
export OLD_STRATEGY=<old_strategy_address>
export NEW_STRATEGY=<new_strategy_address>
export MAX_MIGRATION_LOSS_BPS=100  # 1% max acceptable loss

forge script script/UpgradeStrategy.s.sol --rpc-url <RPC_URL> --broadcast
```

## Role Hierarchy

```
ADMIN_ROLE (DEFAULT_ADMIN)
├── GUARDIAN_ROLE     — pause, emergency shutdown
├── STRATEGIST_ROLE   — harvest, deploy, rebalance
└── KEEPER_ROLE       — process queues, compound
```

## Fee Structure

| Fee | Default | Max | Description |
|-----|---------|-----|-------------|
| Management | 2% | 5% | Annualized, pro-rata per harvest |
| Performance | 20% | 50% | On gains above high-water mark |
| Deposit | 0% | 1% | On deposit (optional) |
| Withdrawal | 0% | 1% | On withdrawal (optional) |

## Security Considerations

- All admin functions are role-gated via OpenZeppelin AccessControl
- Timelock on governance actions with configurable delay (default 48h)
- Emergency module with 72-hour auto-revoke safety
- M-of-N guardian multisig for critical operations
- Deposit caps (vault-wide and per-user) via DepositGuard
- Blacklist/whitelist support for regulated deployments
- Cross-function reentrancy guards (deposit/withdraw/harvest isolated)
- Custom errors for gas-efficient reverts
- NatSpec documentation on all public/external functions

## License

MIT
