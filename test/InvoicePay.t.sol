// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {InvoicePay} from "../src/InvoicePay.sol";
import {MockUSD8} from "../src/MockUSD8.sol";

/// @notice Minimal Foundry cheatcode interface — keeps this repo dependency-free
///         (no forge-std download needed to run the tests).
interface Vm {
    function prank(address msgSender) external;
    function warp(uint256 newTimestamp) external;
    function addr(uint256 privateKey) external returns (address);
    function sign(uint256 privateKey, bytes32 digest) external returns (uint8 v, bytes32 r, bytes32 s);
    function expectRevert() external;
    function expectEmit(bool checkTopic1, bool checkTopic2, bool checkTopic3, bool checkData) external;
}

/// @notice Tiny assertion harness (revert = test failure, like forge-std's asserts).
abstract contract MiniTest {
    Vm internal constant vm = Vm(0x7109709ECfa91a80626fF3989D68f67F5b1DD12D);

    function assertEq(uint256 a, uint256 b, string memory what) internal pure {
        require(a == b, string.concat("assertEq failed: ", what));
    }

    function assertEq(address a, address b, string memory what) internal pure {
        require(a == b, string.concat("assertEq failed: ", what));
    }

    function assertTrue(bool cond, string memory what) internal pure {
        require(cond, string.concat("assertTrue failed: ", what));
    }

    function assertEqStr(string memory a, string memory b, string memory what) internal pure {
        require(keccak256(bytes(a)) == keccak256(bytes(b)), string.concat("assertEqStr failed: ", what));
    }
}

contract InvoicePayTest is MiniTest {
    MockUSD8 internal token;
    InvoicePay internal pay;

    address internal merchant = address(0x1001);
    address internal buyer = address(0x1002);
    address internal relayer = address(0x1003);

    uint256 internal constant AMOUNT = 25_000_000; // 25 tUSD8 (6 decimals)

    function setUp() public {
        token = new MockUSD8();
        pay = new InvoicePay(address(token));
        token.mint(buyer, 100_000_000); // 100 tUSD8
    }

    function _createInvoice() internal returns (uint256 id) {
        vm.prank(merchant);
        id = pay.createInvoice(AMOUNT, 0, keccak256("INV-001"));
    }

    // 1. The full standard flow: create -> approve -> pay -> receipt.
    function testStandardFlowEndToEnd() public {
        uint256 id = _createInvoice();

        vm.prank(buyer);
        token.approve(address(pay), AMOUNT);
        vm.prank(buyer);
        pay.pay(id);

        assertEq(token.balanceOf(merchant), AMOUNT, "merchant received exact amount");
        assertEq(token.balanceOf(buyer), 100_000_000 - AMOUNT, "buyer debited exact amount");
        assertTrue(pay.isPaid(id), "invoice marked paid");
        (address payer, uint256 paidAmount, uint64 paidAt) = pay.paymentOf(id);
        assertEq(payer, buyer, "receipt payer");
        assertEq(paidAmount, AMOUNT, "receipt amount");
        assertTrue(paidAt > 0, "receipt timestamp set");
    }

    // 2. Idempotency: an invoice settles exactly once.
    function testCannotPayTwice() public {
        uint256 id = _createInvoice();
        vm.prank(buyer);
        token.approve(address(pay), AMOUNT * 2);
        vm.prank(buyer);
        pay.pay(id);

        vm.prank(buyer);
        vm.expectRevert();
        pay.pay(id);
    }

    // 3. The amount is fixed by the invoice: a too-small allowance cannot settle it
    //    (no "pay 0.000001 and flip the flag" attack).
    function testUnderfundedApprovalCannotSettle() public {
        uint256 id = _createInvoice();
        vm.prank(buyer);
        token.approve(address(pay), 1); // 0.000001 tUSD8
        vm.prank(buyer);
        vm.expectRevert();
        pay.pay(id);
        assertTrue(!pay.isPaid(id), "invoice still open");
    }

    // 4. Expiry is enforced.
    function testExpiredInvoiceCannotBePaid() public {
        vm.prank(merchant);
        uint256 id = pay.createInvoice(AMOUNT, uint64(block.timestamp + 1 hours), bytes32(0));
        vm.warp(block.timestamp + 2 hours);
        vm.prank(buyer);
        token.approve(address(pay), AMOUNT);
        vm.prank(buyer);
        vm.expectRevert();
        pay.pay(id);
    }

    // 5. Only the merchant can cancel, and a paid invoice cannot be cancelled.
    function testCancelRules() public {
        uint256 id = _createInvoice();

        vm.prank(buyer);
        vm.expectRevert();
        pay.cancelInvoice(id);

        vm.prank(merchant);
        pay.cancelInvoice(id);

        vm.prank(buyer);
        token.approve(address(pay), AMOUNT);
        vm.prank(buyer);
        vm.expectRevert();
        pay.pay(id); // cancelled invoices cannot be paid
    }

    // 6. Gasless flow: buyer signs EIP-3009 off-chain, a relayer submits.
    //    Buyer needs no allowance and pays no gas.
    function testGaslessFlowEndToEnd() public {
        uint256 buyerKey = 0xB0B;
        address signer = vm.addr(buyerKey);
        token.mint(signer, AMOUNT);

        uint256 id = _createInvoice();
        bytes32 nonce = pay.invoiceNonce(id);
        uint256 validAfter = 0;
        uint256 validBefore = block.timestamp + 1 hours;

        bytes32 structHash = keccak256(
            abi.encode(token.RECEIVE_WITH_AUTHORIZATION_TYPEHASH(), signer, address(pay), AMOUNT, validAfter, validBefore, nonce)
        );
        bytes32 digest = keccak256(abi.encodePacked("\x19\x01", token.DOMAIN_SEPARATOR(), structHash));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(buyerKey, digest);

        vm.prank(relayer);
        pay.payWithAuthorization(id, signer, validAfter, validBefore, nonce, v, r, s);

        assertEq(token.balanceOf(merchant), AMOUNT, "merchant paid via relayer");
        assertEq(token.balanceOf(signer), 0, "signer debited");
        assertTrue(pay.isPaid(id), "invoice paid gaslessly");

        // Replay: the same signature can never settle another (or the same) invoice.
        uint256 id2 = _createInvoice();
        vm.prank(relayer);
        vm.expectRevert();
        pay.payWithAuthorization(id2, signer, validAfter, validBefore, nonce, v, r, s);
    }

    // 7. A signature bound to a different invoice id is rejected (BadNonce).
    function testGaslessWrongNonceReverts() public {
        uint256 buyerKey = 0xB0B;
        address signer = vm.addr(buyerKey);
        token.mint(signer, AMOUNT);

        uint256 id = _createInvoice();
        bytes32 wrongNonce = pay.invoiceNonce(999);
        bytes32 structHash = keccak256(
            abi.encode(token.RECEIVE_WITH_AUTHORIZATION_TYPEHASH(), signer, address(pay), AMOUNT, 0, block.timestamp + 1 hours, wrongNonce)
        );
        bytes32 digest = keccak256(abi.encodePacked("\x19\x01", token.DOMAIN_SEPARATOR(), structHash));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(buyerKey, digest);

        vm.expectRevert();
        pay.payWithAuthorization(id, signer, 0, block.timestamp + 1 hours, wrongNonce, v, r, s);
    }

    // 8. Confirmation of Payee: name registry round-trip.
    function testConfirmationOfPayee() public {
        vm.prank(merchant);
        pay.registerName("Warung Kopi Bu Sari");
        assertEqStr(pay.nameOf(merchant), "Warung Kopi Bu Sari", "payee name resolves");
        assertEqStr(pay.nameOf(buyer), "", "unregistered address has no name");
    }

    // 9. Zero-amount invoices are rejected.
    function testZeroAmountInvoiceReverts() public {
        vm.prank(merchant);
        vm.expectRevert();
        pay.createInvoice(0, 0, bytes32(0));
    }
}
