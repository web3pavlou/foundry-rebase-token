#!/bin/bash
set -euo pipefail

# =========================
# Constants
# =========================
AMOUNT=100000
LOCAL_TOKEN_DECIMALS=18

# If your script contract names differ, change these:
CONFIGURE_POOL_CONTRACT="ConfigurePool"      # script/ConfigurePool.s.sol:<THIS>
BRIDGE_CONTRACT="BridgeTokenScript"          # script/BridgeToken.s.sol:<THIS>
DEPLOYER_CONTRACT="TokenAndPoolDeployer"     # script/Deployer.s.sol:<THIS>
VAULT_DEPLOYER_CONTRACT="VaultDeployer"      # script/Deployer.s.sol:<THIS>

ZKSYNC_REGISTRY_MODULE_OWNER_CUSTOM="0x3139687Ee9938422F57933C3CDB3E21EE43c4d0F"
ZKSYNC_TOKEN_ADMIN_REGISTRY="0xc7777f12258014866c677Bdb679D0b007405b7DF"
ZKSYNC_ROUTER="0xA1fdA8aa9A8C4b945C45aD30647b01f07D7A0B16"
ZKSYNC_RMN_PROXY_ADDRESS="0x3DA20FD3D8a8f8c1f1A5fD03648147143608C467"
ZKSYNC_SEPOLIA_CHAIN_SELECTOR="6898391096552792247"
ZKSYNC_LINK_ADDRESS="0x23A1aFD896c8c8876AF46aDc38521f4432658d1e"

SEPOLIA_REGISTRY_MODULE_OWNER_CUSTOM="0x62e731218d0D47305aba2BE3751E7EE9E5520790"
SEPOLIA_TOKEN_ADMIN_REGISTRY="0x95F29FEE11c5C55d26cCcf1DB6772DE953B37B82"
SEPOLIA_ROUTER="0x0BF3dE8c5D3e8A2B34D2BEeB17ABfCeBaf363A59"
SEPOLIA_RNM_PROXY_ADDRESS="0xba3f6251de62dED61Ff98590cB2fDf6871FbB991"
SEPOLIA_CHAIN_SELECTOR="16015286601757825753"
SEPOLIA_LINK_ADDRESS="0x779877A7B0D9E8603169DdbD7836e478b4624789"

# =========================
# Env
# =========================
source .env

: "${ZKSYNC_SEPOLIA_RPC_URL:?Missing ZKSYNC_SEPOLIA_RPC_URL in .env}"
: "${SEPOLIA_RPC_URL:?Missing SEPOLIA_RPC_URL in .env}"

# =========================
# 1) ZKsync: deploy token + pool + permissions
# =========================
echo "Compiling (ZKsync)..."
forge build --zksync

echo "Deploying RebaseToken on ZKsync..."
ZKSYNC_REBASE_TOKEN_ADDRESS=$(
  forge create src/RebaseToken.sol:RebaseToken \
    --rpc-url "${ZKSYNC_SEPOLIA_RPC_URL}" \
    --account default \
    --legacy \
    --zksync \
    --broadcast \
  | awk '/Deployed to:/ {print $3}'
)
[[ -n "${ZKSYNC_REBASE_TOKEN_ADDRESS}" ]] || { echo "ZKsync RebaseToken deploy failed"; exit 1; }
echo "ZKsync rebase token address: ${ZKSYNC_REBASE_TOKEN_ADDRESS}"

echo "Deploying RebaseTokenPool on ZKsync..."
ZKSYNC_POOL_ADDRESS=$(
  forge create src/RebaseTokenPool.sol:RebaseTokenPool \
    --rpc-url "${ZKSYNC_SEPOLIA_RPC_URL}" \
    --account default \
    --legacy \
    --zksync \
    --broadcast \
    --constructor-args "${ZKSYNC_REBASE_TOKEN_ADDRESS}" "${LOCAL_TOKEN_DECIMALS}" "[]" "${ZKSYNC_RMN_PROXY_ADDRESS}" "${ZKSYNC_ROUTER}" \
  | awk '/Deployed to:/ {print $3}'
)
[[ -n "${ZKSYNC_POOL_ADDRESS}" ]] || { echo "ZKsync Pool deploy failed"; exit 1; }
echo "ZKsync pool address: ${ZKSYNC_POOL_ADDRESS}"

echo "Granting mint/burn role to pool on ZKsync..."
cast send \
  --rpc-url "${ZKSYNC_SEPOLIA_RPC_URL}" \
  --account default \
  "${ZKSYNC_REBASE_TOKEN_ADDRESS}" \
  "grantMintAndBurnRole(address)" \
  "${ZKSYNC_POOL_ADDRESS}"

echo "Setting CCIP roles/permissions on ZKsync..."
cast send \
  --rpc-url "${ZKSYNC_SEPOLIA_RPC_URL}" \
  --account default \
  "${ZKSYNC_REGISTRY_MODULE_OWNER_CUSTOM}" \
  "registerAdminViaOwner(address)" \
  "${ZKSYNC_REBASE_TOKEN_ADDRESS}"

cast send \
  --rpc-url "${ZKSYNC_SEPOLIA_RPC_URL}" \
  --account default \
  "${ZKSYNC_TOKEN_ADMIN_REGISTRY}" \
  "acceptAdminRole(address)" \
  "${ZKSYNC_REBASE_TOKEN_ADDRESS}"

cast send \
  --rpc-url "${ZKSYNC_SEPOLIA_RPC_URL}" \
  --account default \
  "${ZKSYNC_TOKEN_ADMIN_REGISTRY}" \
  "setPool(address,address)" \
  "${ZKSYNC_REBASE_TOKEN_ADDRESS}" \
  "${ZKSYNC_POOL_ADDRESS}"

echo "✅ ZKsync token + pool deployed and registered."

# =========================
# 2) Sepolia: deploy token + pool + vault (via your scripts)
# =========================
echo "Running deploy script on Sepolia..."
output=$(
  forge script "./script/Deployer.s.sol:${DEPLOYER_CONTRACT}" \
    --rpc-url "${SEPOLIA_RPC_URL}" \
    --account default \
    --broadcast
)

# Extract addresses (adjust grep patterns if your deploy script logs differ)
SEPOLIA_REBASE_TOKEN_ADDRESS=$(echo "$output" | grep -E 'token: contract RebaseToken' | awk '{print $4}' | tail -n 1)
SEPOLIA_POOL_ADDRESS=$(echo "$output" | grep -E 'pool: contract RebaseTokenPool' | awk '{print $4}' | tail -n 1)

[[ -n "${SEPOLIA_REBASE_TOKEN_ADDRESS}" ]] || { echo "Could not parse Sepolia token address from output"; exit 1; }
[[ -n "${SEPOLIA_POOL_ADDRESS}" ]] || { echo "Could not parse Sepolia pool address from output"; exit 1; }

echo "Sepolia rebase token address: ${SEPOLIA_REBASE_TOKEN_ADDRESS}"
echo "Sepolia pool address: ${SEPOLIA_POOL_ADDRESS}"

echo "Deploying vault on Sepolia..."
VAULT_ADDRESS=$(
  forge script "./script/Deployer.s.sol:${VAULT_DEPLOYER_CONTRACT}" \
    --rpc-url "${SEPOLIA_RPC_URL}" \
    --account default \
    --broadcast \
    --sig "run(address)" \
    "${SEPOLIA_REBASE_TOKEN_ADDRESS}" \
  | grep -E 'vault: contract Vault' | awk '{print $NF}' | tail -n 1
)
[[ -n "${VAULT_ADDRESS}" ]] || { echo "Could not parse Vault address"; exit 1; }
echo "Vault address: ${VAULT_ADDRESS}"

# =========================
# 3) Configure pools (both directions) using your ConfigurePool script
# =========================
echo "Configuring pool on Sepolia (remote = ZKsync)..."
forge script "./script/ConfigurePool.s.sol:${CONFIGURE_POOL_CONTRACT}" \
  --rpc-url "${SEPOLIA_RPC_URL}" \
  --account default \
  --broadcast \
  --sig "run(address,uint64,address,address,bool,uint128,uint128,bool,uint128,uint128)" \
  "${SEPOLIA_POOL_ADDRESS}" \
  "${ZKSYNC_SEPOLIA_CHAIN_SELECTOR}" \
  "${ZKSYNC_POOL_ADDRESS}" \
  "${ZKSYNC_REBASE_TOKEN_ADDRESS}" \
  false 0 0 false 0 0

echo "Configuring pool on ZKsync (remote = Sepolia)..."
forge script "./script/ConfigurePool.s.sol:${CONFIGURE_POOL_CONTRACT}" \
  --zksync \
  --rpc-url "${ZKSYNC_SEPOLIA_RPC_URL}" \
  --account default \
  --broadcast \
  --sig "run(address,uint64,address,address,bool,uint128,uint128,bool,uint128,uint128)" \
  "${ZKSYNC_POOL_ADDRESS}" \
  "${SEPOLIA_CHAIN_SELECTOR}" \
  "${SEPOLIA_POOL_ADDRESS}" \
  "${SEPOLIA_REBASE_TOKEN_ADDRESS}" \
  false 0 0 false 0 0

echo "✅ Pools configured both ways."

# =========================
# 4) Deposit funds to Vault on Sepolia
# =========================
echo "Depositing ${AMOUNT} wei into Vault on Sepolia..."
cast send \
  --rpc-url "${SEPOLIA_RPC_URL}" \
  --account default \
  --value "${AMOUNT}" \
  "${VAULT_ADDRESS}" \
  "deposit()"

# =========================
# 5) Bridge Sepolia -> ZKsync
# =========================
SENDER="$(cast wallet address --account default)"

echo "Sepolia ERC20 balance before bridging:"
SEPOLIA_BALANCE_BEFORE=$(cast erc20 balance --rpc-url "${SEPOLIA_RPC_URL}" "${SEPOLIA_REBASE_TOKEN_ADDRESS}" "${SENDER}")
echo "${SEPOLIA_BALANCE_BEFORE}"

echo "Bridging via BridgeToken script..."
forge script script/BridgeTokens.s.sol:BridgeToken \
  --rpc-url "${SEPOLIA_RPC_URL}" \
  --account default \
  --broadcast \
  --sig "run(address,uint64,address,uint256,address,address)" \
  "$(cast wallet address --account default)" \
  "${ZKSYNC_SEPOLIA_CHAIN_SELECTOR}" \
  "${SEPOLIA_REBASE_TOKEN_ADDRESS}" \
  "${AMOUNT}" \
  "${SEPOLIA_LINK_ADDRESS}" \
  "${SEPOLIA_ROUTER}"


echo "Sepolia ERC20 balance after bridging:"
SEPOLIA_BALANCE_AFTER=$(cast erc20 balance --rpc-url "${SEPOLIA_RPC_URL}" "${SEPOLIA_REBASE_TOKEN_ADDRESS}" "${SENDER}")
echo "${SEPOLIA_BALANCE_AFTER}"

echo "✅ Done."
