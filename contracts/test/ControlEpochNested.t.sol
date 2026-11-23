// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Test} from "forge-std/Test.sol";
import {SpendGrant} from "../src/SpendGrant.sol";
import {SpendGrantV2} from "../src/SpendGrantV2.sol";
import {ControlEpochResolver} from "../src/ControlEpochResolver.sol";
import {IControlEpoch} from "../src/interfaces/IControlEpoch.sol";
import {TestAgentToken} from "../src/TestAgentToken.sol";
import {Mini6551Registry, MiniAccount} from "./mocks/Mini6551.sol";

/// @notice The case the standard exists for: an employee (C) held inside another employee's (P's) ERC-6551 account.
/// The owner sells P, C never moves, and P comes back. A grant bound to C's own epoch (SpendGrant v1) revives; a
/// grant bound to the control fingerprint (SpendGrantV2) does not. The wallet follows Tokenbound AccountV3's rules,
/// so its permissions, keyed by the root owner and never cleared, revive too.
contract ControlEpochNestedTest is Test {
    Mini6551Registry reg;
    MiniAccount impl;
    ControlEpochResolver resolver;
    SpendGrant v1;
    SpendGrantV2 v2;
    TestAgentToken nft;
    uint256 alicePk;
    address alice;
    uint256 quoterPk;
    address quoter;
    address operator = makeAddr("operator");
    address bob = makeAddr("bob");
    address vendor = makeAddr("vendor");
    uint256 parent;
    uint256 child;
    address acctP;
    MiniAccount acctC;
    uint256 minters;

    function setUp() public {
        vm.warp(1_800_000_000);
        (alice, alicePk) = makeAddrAndKey("alice");
        (quoter, quoterPk) = makeAddrAndKey("quoter");
        reg = new Mini6551Registry();
        impl = new MiniAccount();
        address[] memory impls = new address[](1);
        impls[0] = address(impl);
        resolver = new ControlEpochResolver(address(reg), impls, address(0), address(0));
        v1 = new SpendGrant();
        v2 = new SpendGrantV2(IControlEpoch(address(resolver)));
        nft = new TestAgentToken();
        parent = _mint(alice);
        child = _mint(alice);
        acctP = reg.createAccount(address(impl), bytes32(0), block.chainid, address(nft), parent);
        _move(alice, acctP, child);
        acctC = MiniAccount(payable(reg.createAccount(address(impl), bytes32(0), block.chainid, address(nft), child)));
        vm.deal(address(acctC), 10 ether);
        address[] memory c = new address[](2);
        c[0] = address(v1);
        c[1] = address(v2);
        bool[] memory p = new bool[](2);
        p[0] = true;
        p[1] = true;
        vm.prank(alice);
        acctC.setPermissions(c, p);
    }

    function _mint(address to) internal returns (uint256 id) {
        address m = address(uint160(0xB0B000 + ++minters));
        vm.prank(m);
        id = nft.mint();
        vm.prank(m);
        nft.transferFrom(m, to, id);
    }

    function _move(address from, address to, uint256 id) internal {
        vm.prank(from);
        nft.transferFrom(from, to, id);
    }

    function _sig(uint256 pk, bytes32 h) internal pure returns (bytes memory) {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(pk, h);
        return abi.encodePacked(r, s, v);
    }

    function _g1() internal view returns (SpendGrant.Grant memory) {
        return SpendGrant.Grant(address(nft), child, nft.ownershipEpoch(child), acctP, address(acctC), operator, quoter, address(0), 1 ether, 2 ether, 5 ether, 0.5 ether, 1, uint64(block.timestamp + 30 days));
    }

    function _g2() internal view returns (SpendGrantV2.Grant memory) {
        return SpendGrantV2.Grant(address(nft), child, resolver.controlOf(address(nft), child).fingerprint, alice, address(acctC), operator, quoter, address(0), 1 ether, 2 ether, 5 ether, 0.5 ether, 1, uint64(block.timestamp + 30 days));
    }

    function _pay1(SpendGrant.Grant memory g, bytes memory gs, bytes32 id) internal {
        SpendGrant.Quote memory q = SpendGrant.Quote(v1.hashGrant(g), id, vendor, 0.1 ether, uint64(block.timestamp + 15 minutes), id);
        bytes memory qs = _sig(quoterPk, v1.hashQuote(q));
        vm.prank(operator);
        v1.pay(g, gs, q, qs);
    }

    function _pay2(SpendGrantV2.Grant memory g, bytes memory gs, bytes32 id) internal {
        SpendGrantV2.Quote memory q = SpendGrantV2.Quote(v2.hashGrant(g), id, vendor, 0.1 ether, uint64(block.timestamp + 15 minutes), id);
        bytes memory qs = _sig(quoterPk, v2.hashQuote(q));
        vm.prank(operator);
        v2.pay(g, gs, q, qs);
    }

    function _try1(SpendGrant.Grant memory g, bytes memory gs, bytes32 id) internal returns (bool ok, bytes4 err) {
        SpendGrant.Quote memory q = SpendGrant.Quote(v1.hashGrant(g), id, vendor, 0.1 ether, uint64(block.timestamp + 15 minutes), id);
        bytes memory qs = _sig(quoterPk, v1.hashQuote(q));
        vm.prank(operator);
        try v1.pay(g, gs, q, qs) {
            ok = true;
        } catch (bytes memory e) {
            err = bytes4(e);
        }
    }

    function _try2(SpendGrantV2.Grant memory g, bytes memory gs, bytes32 id) internal returns (bool ok, bytes4 err) {
        SpendGrantV2.Quote memory q = SpendGrantV2.Quote(v2.hashGrant(g), id, vendor, 0.1 ether, uint64(block.timestamp + 15 minutes), id);
        bytes memory qs = _sig(quoterPk, v2.hashQuote(q));
        vm.prank(operator);
        try v2.pay(g, gs, q, qs) {
            ok = true;
        } catch (bytes memory e) {
            err = bytes4(e);
        }
    }

    function test_parentRoundTrip_revivesTheEpochGrant_notTheControlGrant() public {
        SpendGrant.Grant memory g1 = _g1();
        SpendGrantV2.Grant memory g2 = _g2();
        bytes memory s1 = _sig(alicePk, v1.hashGrant(g1));
        bytes memory s2 = _sig(alicePk, v2.hashGrant(g2));
        _pay1(g1, s1, "v1-a");
        _pay2(g2, s2, "v2-a");
        uint256 childEpoch = nft.ownershipEpoch(child);

        _move(alice, bob, parent); // alice sells P; C stays in P's account
        (bool ok, bytes4 err) = _try1(g1, s1, "v1-b");
        assertFalse(ok);
        assertEq(err, SpendGrant.BadHolderSignature.selector, "v1 dies while bob holds P");
        (ok, err) = _try2(g2, s2, "v2-b");
        assertFalse(ok);
        assertEq(err, SpendGrantV2.NotCurrentHolder.selector);
        assertFalse(acctC.valid(address(v1)), "the wallet permission is dormant under bob");

        _move(bob, alice, parent); // P comes back
        assertEq(nft.ownershipEpoch(child), childEpoch, "C never moved");
        assertTrue(acctC.valid(address(v1)), "the wallet permission revived");
        (ok,) = _try1(g1, s1, "v1-c");
        assertTrue(ok, "v1: the old grant pays again");
        (ok, err) = _try2(g2, s2, "v2-c");
        assertFalse(ok);
        assertEq(err, SpendGrantV2.ControlChanged.selector, "v2: the old grant stays dead");

        SpendGrantV2.Grant memory fresh = _g2();
        _pay2(fresh, _sig(alicePk, v2.hashGrant(fresh)), "v2-d");
    }

    function test_childAloneMovingOut_killsBoth() public {
        SpendGrant.Grant memory g1 = _g1();
        SpendGrantV2.Grant memory g2 = _g2();
        bytes memory s1 = _sig(alicePk, v1.hashGrant(g1));
        bytes memory s2 = _sig(alicePk, v2.hashGrant(g2));
        vm.prank(alice);
        MiniAccount(payable(acctP)).execute(address(nft), 0, abi.encodeCall(nft.transferFrom, (acctP, alice, child)), 0);
        (bool ok, bytes4 err) = _try1(g1, s1, "x");
        assertFalse(ok);
        assertEq(err, SpendGrant.NotCurrentHolder.selector);
        (ok, err) = _try2(g2, s2, "y");
        assertFalse(ok);
        assertEq(err, SpendGrantV2.ControlChanged.selector, "same root, new path");
    }

    function test_revoke_byTheCurrentRoot() public {
        SpendGrantV2.Grant memory g2 = _g2();
        vm.expectRevert(SpendGrantV2.NotHolderOrOwner.selector);
        vm.prank(acctP);
        v2.revoke(g2);
        vm.prank(alice);
        v2.revoke(g2);
        assertTrue(v2.revoked(v2.hashGrant(g2)));
        // after a sale, the new root can end the old holder's grant; the direct owner (P's account) still cannot
        SpendGrantV2.Grant memory g3 = _g2();
        g3.nonce = 2;
        _move(alice, bob, parent);
        vm.expectRevert(SpendGrantV2.NotHolderOrOwner.selector);
        vm.prank(acctP);
        v2.revoke(g3);
        vm.prank(bob);
        v2.revoke(g3);
        assertTrue(v2.revoked(v2.hashGrant(g3)));
    }

    function testFuzz_anyParentRoundTrip_killsTheControlGrant(uint8 hops) public {
        SpendGrantV2.Grant memory g2 = _g2();
        bytes memory s2 = _sig(alicePk, v2.hashGrant(g2));
        uint256 n = bound(hops, 1, 6);
        for (uint256 i; i < n; ++i) {
            _move(alice, bob, parent);
            _move(bob, alice, parent);
        }
        (bool ok, bytes4 err) = _try2(g2, s2, "z");
        assertFalse(ok);
        assertEq(err, SpendGrantV2.ControlChanged.selector);
    }
}
