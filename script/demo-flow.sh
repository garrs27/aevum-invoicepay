#!/usr/bin/env bash
# End-to-end demo of the standard invoice flow against a deployed InvoicePay.
#
# Usage:
#   INVOICEPAY=0x... MERCHANT_KEY=0x... BUYER_KEY=0x... ./script/demo-flow.sh
# Optional: RPC (default Aevum testnet), AMOUNT (default 25000000 = 25 tUSD8).
set -euo pipefail

RPC="${RPC:-https://rpc-test.qday.info}"
TUSD8="0x456569838f1d43009A91ebA4263147Afd7233483"
AMOUNT="${AMOUNT:-25000000}"

: "${INVOICEPAY:?Set INVOICEPAY to the deployed InvoicePay address}"
: "${MERCHANT_KEY:?Set MERCHANT_KEY}"
: "${BUYER_KEY:?Set BUYER_KEY}"

MERCHANT="$(cast wallet address --private-key "$MERCHANT_KEY")"
BUYER="$(cast wallet address --private-key "$BUYER_KEY")"

echo "== 1. Merchant registers its payee name (Confirmation of Payee) =="
cast send "$INVOICEPAY" 'registerName(string)' "Warung Kopi Bu Sari" \
  --rpc-url "$RPC" --private-key "$MERCHANT_KEY" --legacy > /dev/null
cast call "$INVOICEPAY" 'nameOf(address)(string)' "$MERCHANT" --rpc-url "$RPC"

echo "== 2. Merchant creates an invoice for $AMOUNT tUSD8 base units =="
cast send "$INVOICEPAY" 'createInvoice(uint256,uint64,bytes32)(uint256)' \
  "$AMOUNT" 0 "$(cast keccak 'INV-001')" \
  --rpc-url "$RPC" --private-key "$MERCHANT_KEY" --legacy > /dev/null
ID="$(cast call "$INVOICEPAY" 'invoiceCount()(uint256)' --rpc-url "$RPC")"
echo "Invoice id: $ID"

echo "== 3. Buyer approves exactly the invoice amount =="
cast send "$TUSD8" 'approve(address,uint256)' "$INVOICEPAY" "$AMOUNT" \
  --rpc-url "$RPC" --private-key "$BUYER_KEY" --legacy > /dev/null

echo "== 4. Buyer pays; funds go straight to the merchant =="
cast send "$INVOICEPAY" 'pay(uint256)' "$ID" \
  --rpc-url "$RPC" --private-key "$BUYER_KEY" --legacy

echo "== 5. Receipt check (payer, amount, paidAt) =="
cast call "$INVOICEPAY" 'paymentOf(uint256)(address,uint256,uint64)' "$ID" --rpc-url "$RPC"
echo "Merchant tUSD8 balance:"
cast call "$TUSD8" 'balanceOf(address)(uint256)' "$MERCHANT" --rpc-url "$RPC"
