// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Test} from "forge-std/Test.sol";
import {ControlReceipts} from "../src/ControlReceipts.sol";
import {ControlEpochResolver} from "../src/ControlEpochResolver.sol";
import {IControlEpoch} from "../src/interfaces/IControlEpoch.sol";
import {TestAgentToken} from "../src/TestAgentToken.sol";
import {Mini6551Registry, MiniAccount} from "./mocks/Mini6551.sol";

contract ControlReceiptsTest is Test {
    Mini6551Registry reg;
    MiniAccount impl;
    ControlEpochResolver resolver;
    ControlReceipts book;
    TestAgentToken nft;
    uint256 alicePk;
    address alice;
    uint256 bobPk;
    address bob;
    uint256 evePk;
    address eve;
    uint256 parent;
    uint256 child;
    uint256 sibling;
    address acctP;
    address acctSibling;
    uint256 minters;

    function setUp() public {
        vm.warp(1_800_000_000);
        (alice, alicePk) = makeAddrAndKey("alice");
        (bob, bobPk) = makeAddrAndKey("bob");
        (eve, evePk) = makeAddrAndKey("eve");
        reg = new Mini6551Registry();
        impl = new MiniAccount();
        address[] memory impls = new address[](1);
        impls[0] = address(impl);
        resolver = new ControlEpochResolver(address(reg), impls, address(0), address(0));
        book = new ControlReceipts(IControlEpoch(address(resolver)));
        nft = new TestAgentToken();
        parent = _mint(alice);
        child = _mint(alice);
        sibling = _mint(alice);
        acctP = _acct(parent);
        _move(alice, acctP, child);
        _move(alice, acctP, sibling);
        acctSibling = _acct(sibling);
    }

    function _mint(address to) internal returns (uint256 id) {
        address m = address(uint160(0xC0C000 + ++minters));
        vm.prank(m);
        id = nft.mint();
        vm.prank(m);
        nft.transferFrom(m, to, id);
    }

    function _acct(uint256 id) internal returns (address) {
        return reg.createAccount(address(impl), bytes32(0), block.chainid, address(nft), id);
    }

    function _move(address from, address to, uint256 id) internal {
        vm.prank(from);
        nft.transferFrom(from, to, id);
    }

    function _sig(uint256 pk, bytes32 h) internal pure returns (bytes memory) {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(pk, h);
        return abi.encodePacked(r, s, v);
    }

    function _claim(bytes32 digest) internal view returns (ControlReceipts.Claim memory) {
        return ControlReceipts.Claim(address(nft), child, resolver.controlOf(address(nft), child).fingerprint, digest, "job", uint64(block.timestamp + 1 days));
    }

    function _try(ControlReceipts.Claim memory c, uint256 producerPk, address evaluator, uint256 evaluatorPk, uint8 verdict)
        internal
        returns (bool ok, bytes4 err)
    {
        bytes32 ch = book.hashClaim(c);
        ControlReceipts.Verdict memory v = ControlReceipts.Verdict(ch, evaluator, verdict, "evidence");
        bytes memory ps = _sig(producerPk, ch);
        bytes memory es = _sig(evaluatorPk, book.hashVerdict(v));
        try book.record(c, ps, v, es) {
            ok = true;
        } catch (bytes memory e) {
            err = bytes4(e);
        }
    }

    function test_acceptsAnIndependentEvaluator_andAttributesTheReceipt() public {
        ControlReceipts.Claim memory c = _claim("w1");
        bytes32 ch = book.hashClaim(c);
        ControlReceipts.Verdict memory v = ControlReceipts.Verdict(ch, eve, 1, "evidence");
        vm.expectEmit(address(book));
        emit ControlReceipts.Receipt(ch, address(nft), child, c.control, true, alice, eve, 1, "w1", "job", "evidence");
        book.record(c, _sig(alicePk, ch), v, _sig(evePk, book.hashVerdict(v)));
        assertEq(book.acceptedUnder(c.control), 1);
        assertTrue(book.recorded(address(nft), child, "w1"));
        (bool ok,) = _try(_claim("w2"), alicePk, eve, evePk, 2);
        assertTrue(ok);
        assertEq(book.rejectedUnder(c.control), 1);
    }

    function test_refusesEveryEvaluatorInsideTheProducersTree() public {
        (bool ok, bytes4 err) = _try(_claim("a"), alicePk, alice, alicePk, 1);
        assertEq(err, ControlReceipts.SelfValidation.selector, "the root");
        (ok, err) = _try(_claim("b"), alicePk, acctP, alicePk, 1);
        assertEq(err, ControlReceipts.SelfValidation.selector, "the parent's account");
        (ok, err) = _try(_claim("c"), alicePk, acctSibling, alicePk, 1);
        assertFalse(ok);
        assertEq(err, ControlReceipts.SelfValidation.selector, "a sibling agent passes any address check, not this one");
    }

    function test_acceptsAContractEvaluatorUnderAnotherRoot() public {
        uint256 bobs = _mint(bob);
        address acctBob = _acct(bobs);
        (bool ok,) = _try(_claim("c1"), alicePk, acctBob, bobPk, 1);
        assertTrue(ok, "bob signs for his agent's account through ERC-1271");
    }

    function test_oneReceiptPerPieceOfWork() public {
        (bool ok,) = _try(_claim("same"), alicePk, eve, evePk, 1);
        assertTrue(ok);
        (bool ok2, bytes4 err) = _try(_claim("same"), alicePk, bob, bobPk, 2);
        assertFalse(ok2);
        assertEq(err, ControlReceipts.DuplicateWork.selector);
    }

    function test_cannotBackfillAPreviousControl_andTheNewControlStartsAtZero() public {
        ControlReceipts.Claim memory old = _claim("before");
        (bool ok,) = _try(old, alicePk, eve, evePk, 1);
        assertTrue(ok);
        _move(alice, bob, parent);
        _move(bob, alice, parent);
        (bool ok2, bytes4 err) = _try(_claim("before-2"), alicePk, eve, evePk, 1);
        assertTrue(ok2, "a claim made now names the new control");
        ControlReceipts.Claim memory stale = old;
        stale.workDigest = "late";
        (ok2, err) = _try(stale, alicePk, eve, evePk, 1);
        assertFalse(ok2);
        assertEq(err, ControlReceipts.ControlChanged.selector);
        bytes32 now_ = resolver.controlOf(address(nft), child).fingerprint;
        assertEq(book.acceptedUnder(old.control), 1);
        assertEq(book.acceptedUnder(now_), 1, "only what was earned since the round trip");
    }

    function test_refusesBadSignaturesVerdictsAndExpiry() public {
        (bool ok, bytes4 err) = _try(_claim("p"), bobPk, eve, evePk, 1);
        assertEq(err, ControlReceipts.BadProducerSignature.selector, "only the current root produces");
        (ok, err) = _try(_claim("e"), alicePk, eve, bobPk, 1);
        assertEq(err, ControlReceipts.BadEvaluatorSignature.selector);
        (ok, err) = _try(_claim("v0"), alicePk, eve, evePk, 0);
        assertEq(err, ControlReceipts.BadVerdict.selector);
        (ok, err) = _try(_claim("v3"), alicePk, eve, evePk, 3);
        assertEq(err, ControlReceipts.BadVerdict.selector);
        ControlReceipts.Claim memory c = _claim("h");
        bytes32 ch = book.hashClaim(c);
        ControlReceipts.Verdict memory wrong = ControlReceipts.Verdict(keccak256("other"), eve, 1, "");
        bytes memory ps = _sig(alicePk, ch);
        bytes memory es = _sig(evePk, book.hashVerdict(wrong));
        vm.expectRevert(ControlReceipts.BadVerdict.selector);
        book.record(c, ps, wrong, es);
        ControlReceipts.Claim memory late = _claim("late");
        vm.warp(block.timestamp + 2 days);
        (ok, err) = _try(late, alicePk, eve, evePk, 1);
        assertFalse(ok);
        assertEq(err, ControlReceipts.ClaimExpired.selector);
    }
}
