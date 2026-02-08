
# Rebase Token (Foundry) — Cross-Chain Rebasing ERC20 via Chainlink CCIP

## About

This repo is a **Foundry** project that implements a simple **rebasing/interest-accruing ERC20** and bridges it **cross-chain** using **Chainlink CCIP Token Pools**.

At a high level:

- **`RebaseToken`**: ERC20 that accrues **linear interest** per user using a stored per-user interest rate + last-updated timestamp.
- **`Vault`**: minimal ETH vault that mints/burns `RebaseToken` on deposit/redeem.
- **`RebaseTokenPool`**: a **CCIP TokenPool** that enables **burn/mint** bridging and forwards the user’s interest-rate context cross-chain (via packed `sourcePoolData`).
- **Scripts**:
  - `Deployer.s.sol`: deploy token + pool + register admin/pool in TokenAdminRegistry
  - `ConfigurePool.s.sol`: configure remote chain + allowed pool + rate limits
  - `BridgeTokens.s.sol`: send tokens cross-chain via CCIP router
  - `bridgeToZkSync.sh`: end-to-end “deploy + configure + deposit + bridge” helper

> ⚠️ **Educational code**. Unaudited. Do not use in production.

---

## Getting Started

### Prerequisites

- **Foundry** (`forge`, `cast`)
- If you’re deploying to **zkSync Era testnet**:
  - Foundry zkSync support (so `forge build --zksync` works)
  - `zksolc` installed (your logs show `zksolc-1.5.15` working)

### Accounts / Funding

Your scripts use `--account default`, so make sure you have a Foundry keystore account named `default`:

```bash
cast wallet new --keystore ./keystore.json
# or import an existing key
cast wallet import default --interactive
````

Fund that address with:

* **Sepolia ETH**
* **Sepolia LINK** (used as CCIP fee token in `BridgeTokens.s.sol`)
* **zkSync Sepolia ETH** (for deployment/config txs)

### Environment variables

Create a local `.env` file (don’t commit it):

```bash
# Required
SEPOLIA_RPC_URL="https://..."
ZKSYNC_SEPOLIA_RPC_URL="https://..."

# Optional (only if you verify contracts)
ETHERSCAN_API_KEY="..."
ZKSYNC_VERIFIER_URL="..."
```

Load it:

```bash
source .env
```

---

## Install


Build (EVM):

```bash
forge clean
forge build
```

Build (zkSync):

```bash
forge build --zksync
```

---

## Testing

Run all tests:

```bash
forge test -vvv
```

Run a single test file:

```bash
forge test --match-path test/RebaseToken.t.sol -vvv
forge test --match-path test/CrossChain.t.sol -vvv
```

> Note: some cross-chain tests rely on Chainlink Local Simulator / fork assumptions.

---

## Deployment

### One-command end-to-end (Sepolia ↔ zkSync Sepolia)

Use the provided bash script:

```bash
chmod +x ./bridgeToZkSync.sh
./bridgeToZkSync.sh
```

This script:

1. Deploys `RebaseToken` + `RebaseTokenPool` on **zkSync Sepolia**
2. Registers token admin + sets pool in **TokenAdminRegistry**
3. Deploys token/pool + vault on **Sepolia**
4. Configures pools both directions via `ConfigurePool.s.sol`
5. Deposits into the vault
6. Bridges tokens from **Sepolia → zkSync Sepolia** via `BridgeTokens.s.sol`



### Verifying your CCIP send (getting the messageId)

The CCIP Explorer typically indexes the **router event** that contains a `messageId`.
If you need it from-chain, fetch logs from the **Sepolia Router** tx and decode the CCIP send event.

Practical workflow:

1. Get the receipt:

```bash
cast receipt <CCIP_SEND_TX_HASH> --rpc-url "$SEPOLIA_RPC_URL"
```

2. Pull logs for the router address and decode with the Router ABI/event signature (or use `cast run` / `cast logs` and match the CCIP “send requested” event).

> If your tx `to` is not the Router, you’re not calling `ccipSend` on the router you think you are.

---

## License

MIT


