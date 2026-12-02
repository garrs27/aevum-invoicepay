// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

/// @notice Minimal ERC-20 surface used by InvoicePay.
interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

/// @notice EIP-3009 surface (USDC-style signed transfers), implemented by tUSD8 on Aevum.
interface IERC3009 {
    function receiveWithAuthorization(
        address from,
        address to,
        uint256 value,
        uint256 validAfter,
        uint256 validBefore,
        bytes32 nonce,
        uint8 v,
        bytes32 r,
        bytes32 s
    ) external;
}

/// @title InvoicePay — one complete stablecoin invoice payment flow on Aevum Testnet
/// @notice A merchant creates an invoice for an exact tUSD8 amount. A payer settles it
///         either with a classic approve + pay, or gaslessly with a single EIP-3009
///         signature relayed by anyone. Funds move straight to the merchant and the
///         `Paid` event is the verifiable receipt.
///
/// @dev Design notes (and deliberate differences from a naive checkout):
///      - The amount lives in the invoice, not in the pay call. Underpaying or
///        "paying" 0.000001 to flip a paid flag is impossible: `pay` always pulls
///        exactly `invoice.amount`.
///      - Each invoice can be settled exactly once (idempotent by construction).
///      - Gasless signatures are bound to one invoice: the EIP-3009 nonce must equal
///        `invoiceNonce(id)`, so a relayer cannot replay a signature against a
///        different invoice, and `receiveWithAuthorization` ensures only this
///        contract can pull the funds (no front-running into a plain transfer).
///      - Confirmation of Payee: merchants register a display name on-chain and
///        payers can check `nameOf(merchant)` before signing anything. (QDay's
///        ERC-8004 registry is not open for this challenge, so the mapping lives
///        in this contract, as the starter-kit docs advise.)
///      - Invoices can expire (`dueAt`) and can be cancelled by the merchant while
///        still open. Paid invoices can never be cancelled or re-opened.
contract InvoicePay {
    enum Status {
        None,
        Open,
        Paid,
        Cancelled
    }

    struct Invoice {
        address merchant;
        uint256 amount; // tUSD8 base units (6 decimals)
        uint64 dueAt; // 0 = no expiry
        Status status;
        address payer;
        uint64 paidAt;
        bytes32 refHash; // hash of an off-chain reference (invoice no., memo, ...)
    }

    IERC20 public immutable token;
    uint256 public invoiceCount;
    mapping(uint256 => Invoice) private _invoices;
    mapping(address => string) private _payeeNames;

    bool private _entered;

    event InvoiceCreated(uint256 indexed id, address indexed merchant, uint256 amount, uint64 dueAt, bytes32 refHash);
    event Paid(uint256 indexed id, address indexed payer, address indexed merchant, uint256 amount);
    event InvoiceCancelled(uint256 indexed id);
    event NameRegistered(address indexed account, string name);

    error InvoiceNotFound(uint256 id);
    error InvoiceNotOpen(uint256 id);
    error InvoiceExpired(uint256 id);
    error InvalidAmount();
    error OnlyMerchant();
    error TransferFailed();
    error BadNonce();
    error Reentrant();

    modifier nonReentrant() {
        if (_entered) revert Reentrant();
        _entered = true;
        _;
        _entered = false;
    }

    constructor(address token_) {
        token = IERC20(token_);
    }

    // ------------------------------------------------------------------
    // Merchant side
    // ------------------------------------------------------------------

    /// @notice Create an invoice for an exact amount of tUSD8.
    /// @param amount  Amount in tUSD8 base units (6 decimals), must be > 0.
    /// @param dueAt   Unix timestamp after which the invoice can no longer be paid; 0 = never expires.
    /// @param refHash Hash of any off-chain reference (invoice number, order id, memo).
    /// @return id     The new invoice id (starts at 1).
    function createInvoice(uint256 amount, uint64 dueAt, bytes32 refHash) external returns (uint256 id) {
        if (amount == 0) revert InvalidAmount();
        id = ++invoiceCount;
        _invoices[id] = Invoice({
            merchant: msg.sender,
            amount: amount,
            dueAt: dueAt,
            status: Status.Open,
            payer: address(0),
            paidAt: 0,
            refHash: refHash
        });
        emit InvoiceCreated(id, msg.sender, amount, dueAt, refHash);
    }

    /// @notice Cancel an open invoice. Only the merchant, only while open.
    function cancelInvoice(uint256 id) external {
        Invoice storage inv = _invoices[id];
        if (inv.status == Status.None) revert InvoiceNotFound(id);
        if (msg.sender != inv.merchant) revert OnlyMerchant();
        if (inv.status != Status.Open) revert InvoiceNotOpen(id);
        inv.status = Status.Cancelled;
        emit InvoiceCancelled(id);
    }

    /// @notice Confirmation of Payee: bind a display name to your address so payers
    ///         can verify who they are paying before they sign.
    function registerName(string calldata name) external {
        _payeeNames[msg.sender] = name;
        emit NameRegistered(msg.sender, name);
    }

    // ------------------------------------------------------------------
    // Payer side
    // ------------------------------------------------------------------

    /// @notice Pay an invoice with a classic ERC-20 approval. Pulls exactly the
    ///         invoice amount from the payer straight to the merchant.
    function pay(uint256 id) external nonReentrant {
        Invoice storage inv = _openInvoice(id);
        address merchant = inv.merchant;
        uint256 amount = inv.amount;

        // Effects before interaction: the invoice is settled exactly once.
        inv.status = Status.Paid;
        inv.payer = msg.sender;
        inv.paidAt = uint64(block.timestamp);

        if (!token.transferFrom(msg.sender, merchant, amount)) revert TransferFailed();
        emit Paid(id, msg.sender, merchant, amount);
    }

    /// @notice The EIP-3009 nonce a payer must sign for this invoice. Binding the
    ///         signature to the invoice id stops cross-invoice replay.
    function invoiceNonce(uint256 id) public view returns (bytes32) {
        return keccak256(abi.encode(address(this), id));
    }

    /// @notice Gasless payment: the payer signs an EIP-3009 ReceiveWithAuthorization
    ///         off-chain; anyone (a relayer) submits it and pays the gas. The payer
    ///         needs no tQDAY and gives no standing allowance.
    function payWithAuthorization(
        uint256 id,
        address from,
        uint256 validAfter,
        uint256 validBefore,
        bytes32 nonce,
        uint8 v,
        bytes32 r,
        bytes32 s
    ) external nonReentrant {
        if (nonce != invoiceNonce(id)) revert BadNonce();
        Invoice storage inv = _openInvoice(id);
        address merchant = inv.merchant;
        uint256 amount = inv.amount;

        inv.status = Status.Paid;
        inv.payer = from;
        inv.paidAt = uint64(block.timestamp);

        // Only this contract can receive via receiveWithAuthorization, so the
        // signature cannot be front-run into a plain transfer elsewhere.
        IERC3009(address(token)).receiveWithAuthorization(
            from, address(this), amount, validAfter, validBefore, nonce, v, r, s
        );
        if (!token.transfer(merchant, amount)) revert TransferFailed();
        emit Paid(id, from, merchant, amount);
    }

    // ------------------------------------------------------------------
    // Views (receipts & checks for apps, relayers and judges)
    // ------------------------------------------------------------------

    function invoiceOf(uint256 id) external view returns (Invoice memory) {
        return _invoices[id];
    }

    function isPaid(uint256 id) external view returns (bool) {
        return _invoices[id].status == Status.Paid;
    }

    /// @notice Receipt check: who paid, how much, and when. Amount is part of the
    ///         receipt — never trust a paid flag alone.
    function paymentOf(uint256 id) external view returns (address payer, uint256 amount, uint64 paidAt) {
        Invoice storage inv = _invoices[id];
        return (inv.payer, inv.amount, inv.paidAt);
    }

    /// @notice Confirmation of Payee lookup.
    function nameOf(address account) external view returns (string memory) {
        return _payeeNames[account];
    }

    // ------------------------------------------------------------------
    // Internals
    // ------------------------------------------------------------------

    function _openInvoice(uint256 id) internal view returns (Invoice storage inv) {
        inv = _invoices[id];
        if (inv.status == Status.None) revert InvoiceNotFound(id);
        if (inv.status != Status.Open) revert InvoiceNotOpen(id);
        if (inv.dueAt != 0 && block.timestamp > inv.dueAt) revert InvoiceExpired(id);
    }
}
