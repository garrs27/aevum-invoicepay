#!/usr/bin/env bash
# Deploy InvoicePay to Aevum Testnet (chain 44005).
#
# Prerequisites:
#   1. A TEST-ONLY deployer wallet funded with tQDAY from the faucet
#      (web: https://faucet.qday.info — recipient must hold ~0.0001 ETH or
#       1 USDT/USDC on Ethereum mainnet; or Discord /faucet — 1 tQDAY + 5 tUSD8,
#       no mainnet balance needed).
#   2. DEPLOYER_KEY env var set to that wallet's private key. Never commit it.
#
# Usage:  DEPLOYER_KEY=0x... ./script/deploy-aevum.sh
set -euo pipefail

RPC="${AEVUM_RPC:-https://rpc-test.qday.info}"
TUSD8="0x456569838f1d43009A91ebA4263147Afd7233483" # real tUSD8 on Aevum Testnet

: "${DEPLOYER_KEY:?Set DEPLOYER_KEY to a funded test-wallet private key}"

echo "Chain ID (expect 44005): $(cast chain-id --rpc-url "$RPC")"
echo "Deployer: $(cast wallet address --private-key "$DEPLOYER_KEY")"
echo "Deployer tQDAY balance: $(cast balance "$(cast wallet address --private-key "$DEPLOYER_KEY")" --rpc-url "$RPC")"

# Aevum uses legacy (type 0) transactions, like QDay's own faucet.
forge create src/InvoicePay.sol:InvoicePay \
  --rpc-url "$RPC" \
  --private-key "$DEPLOYER_KEY" \
  --legacy \
  --constructor-args "$TUSD8"
