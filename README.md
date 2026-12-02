# InvoicePay — stablecoin invoice payments on Aevum Testnet

**Aevum Builder Challenge #1** (QDay × PQA Labs) · Tracks: **Invoice Payments** + **Confirmation of Payee**

One complete stablecoin payment flow, end to end: a merchant issues an invoice for an
exact amount of **tUSD8**, the payer settles it — with a classic approval *or* with a
single gasless EIP-3009 signature — funds land directly with the merchant, and the
on-chain `Paid` event plus `paymentOf(id)` form a verifiable receipt anyone can check.

## The problem

Small merchants and freelancers invoicing in stablecoins today paste a wallet address
into a chat message and then reconcile payments by hand: wrong amounts, missing memos,
payments to look-alike addresses, and no receipt either side can prove. InvoicePay moves
the invoice itself on-chain, so the amount, the payee, the deadline and the receipt are
all enforced by the contract instead of by trust and screenshots.

## How it works

```
Merchant                          InvoicePay (Aevum)                     Payer
   |  registerName("Warung Kopi…")     |                                    |
   |---------------------------------->|                                    |
   |  createInvoice(25 tUSD8, due, ref)|                                    |
   |---------------------------------->|  id = 1, status Open               |
   |                                   |<---- nameOf(merchant) -------------|  check payee name
   |                                   |<---- approve(InvoicePay, 25) -----|  (standard path)
   |                                   |<---- pay(1) ------------------------|  exact amount pulled
   |<=========== 25 tUSD8 =============|  Paid(1, payer, merchant, 25)      |  receipt event
   |                                   |<---- paymentOf(1) ------------------|  verify receipt
```

**Standard path (2 transactions, payer pays gas):** `approve` then `pay(id)`.
The contract pulls *exactly* `invoice.amount` — the amount lives in the invoice, not in
the pay call, so underpaying (or "paying" 0.000001 to flip a paid flag, a weakness the
official starter kit documents in its own checkout) is impossible here.

**Gasless path (1 signature, 0 gas for the payer):** the payer signs an EIP-3009
`ReceiveWithAuthorization` off-chain; any relayer submits `payWithAuthorization(...)`.
The signature's nonce must equal `invoiceNonce(id)`, binding it to that one invoice, and
`receiveWithAuthorization` means only InvoicePay can pull the funds — the signature
cannot be front-run into a plain transfer. The payer needs no tQDAY and grants no
standing allowance.

**Safety & controls**

- Each invoice settles **exactly once** (idempotent by construction).
- Invoices can **expire** (`dueAt`) and merchants can **cancel** while open; paid
  invoices are final.
- **Confirmation of Payee:** merchants register a display name on-chain
  (`registerName` / `nameOf`) so payers verify who they're paying before signing.
  (QDay's ERC-8004 registry is still in internal testing for this challenge, so the
  mapping lives in this contract, as the starter-kit docs advise.)
- Checks-effects-interactions ordering + a reentrancy guard on both payment paths.
- Receipts are amount-bearing: apps must check `paymentOf(id)`, never a flag alone.

## Contracts

| Contract | Purpose |
| --- | --- |
| `src/InvoicePay.sol` | The payment flow: invoices, both payment paths, payee-name registry, receipts. |
| `src/MockUSD8.sol` | Local test double for tUSD8: ERC-20, 6 decimals, USDC-style EIP-3009 with the same EIP-712 domain (`name: "tUSD8"`, `version: "2"`). **Local testing only** — on Aevum the real tUSD8 is used. |

## Network (Aevum Testnet)

| | |
| --- | --- |
| Chain ID | `44005` |
| RPC | `https://rpc-test.qday.info` (HTTPS only, legacy type-0 transactions) |
| Explorer | https://explorer-test.qday.info |
| Gas token | tQDAY (18 decimals, ~1 gwei) |
| tUSD8 | `0x456569838f1d43009A91ebA4263147Afd7233483` (ERC-20, 6 decimals, EIP-2612 + EIP-3009) |
| EVM version | **Shanghai** (Cancun opcodes revert — `evm_version = "shanghai"` is set in `foundry.toml`) |

## Run it locally (no funds needed)

Requires Foundry. The repo is dependency-free (tests use a minimal cheatcode
interface instead of forge-std), so no downloads are needed beyond `forge` itself.

```bash
forge build   # compiles with Shanghai EVM target
forge test    # 9 tests: standard flow, gasless flow, replay/underpay/expiry/cancel rules, payee names
```

## Deploy to Aevum Testnet

1. Create a **test-only** wallet and fund it from the faucet
   (https://faucet.qday.info — 5 tQDAY per claim, recipient must hold ~0.0001 ETH or
   1 USDT/USDC on Ethereum mainnet; or the QDay Discord `/faucet` — 1 tQDAY + 5 tUSD8,
   no mainnet balance needed).
2. Deploy (explorer verification is not available on Aevum yet, so the address and
   this repo's commit are the record):

```bash
DEPLOYER_KEY=0x... ./script/deploy-aevum.sh
```

3. Run the demo flow against the deployment:

```bash
INVOICEPAY=0x... MERCHANT_KEY=0x... BUYER_KEY=0x... ./script/demo-flow.sh
```

**Deployed address:** _pending faucet funding — see STATUS/submission notes._
**Demo transactions:** _added here after the testnet run._

## Design notes & limitations

- Prices/amounts are set by the merchant at invoice creation; the contract does not
  do price discovery (same stance as the starter kit's Checkout).
- The gasless relayer here is "anyone can relay"; a production relayer should add
  the starter kit's rails (per-order price checks, rate limits, daily caps).
- Roadmap: partial payments & instalments, multi-invoice batch settlement for
  payroll, refund path with merchant-signed vouchers, migration of the payee-name
  registry to QDay's ERC-8004 registry once it opens, mainnet deployment at QDay
  mainnet launch (Q1 2027).

## License & credit

MIT (see `LICENSE`). Written from scratch for this challenge during the build
window (Nov 16 – Dec 11, 2026). Design cross-checked against the official
[Aevum Starter Kit](https://github.com/qday-io/aevum-starter-kit) documentation
(MIT, PQA Labs) — in particular its documented checkout weaknesses, which this
contract deliberately fixes. No starter-kit code is vendored. Third-party
dependencies: none.
