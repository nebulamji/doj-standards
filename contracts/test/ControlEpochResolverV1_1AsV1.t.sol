// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

// v1.1 with no epoch sources must behave exactly as v1: every v1 resolver test, run against v1.1.

import {Test} from "forge-std/Test.sol";
import {ControlEpochResolverV1_1 as ControlEpochResolver} from "../src/ControlEpochResolverV1_1.sol";
import {IControlEpoch} from "../src/interfaces/IControlEpoch.sol";
import {IERC8217Bindings} from "../src/interfaces/IERC8217Bindings.sol";
import {TestAgentToken} from "../src/TestAgentToken.sol";
import {PlainNFT, MockAdapter} from "./mocks/Mocks.sol";
import {Mini6551Registry, MiniAccount, RawAccountDeployer, Nonce5008NFT, MiniSafe, SilentNFT, SilentWallet, HalfSafe, OwnersOnly} from "./mocks/Mini6551.sol";

/// @dev MockAdapter plus the binding hash the resolver commits to.
contract HashingAdapterV11 is MockAdapter {
    function bindingHashOf(uint256 agentId) external view returns (bytes32) {
        IERC8217Bindings.Binding memory b = this.bindingOf(agentId);
        return keccak256(abi.encode(b.standard, b.boundAddress, b.tokenId));
    }
}

contract ControlEpochResolverV1_1AsV1Test is Test {
    ControlEpochResolver r;
    Mini6551Registry reg;
    MiniAccount impl;
    TestAgentToken nft;
    address alice = makeAddr("alice");
    address bob = makeAddr("bob");
    address eve = makeAddr("eve");

    function setUp() public {
        reg = new Mini6551Registry();
        impl = new MiniAccount();
        address[] memory impls = new address[](1);
        impls[0] = address(impl);
        r = new ControlEpochResolver(address(reg), impls, address(0), address(0), new address[](0));
        nft = new TestAgentToken();
    }

    uint256 minters;

    /// @dev TestAgentToken limits mints per address, so each token is minted by a fresh key and handed over.
    function _mint(address to) internal returns (uint256 id) {
        address m = address(uint160(0xA11CE000 + ++minters));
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

    function _fp(uint256 id) internal view returns (bytes32) {
        return r.controlOf(address(nft), id).fingerprint;
    }

    function test_direct_matchesTheEncoding() public {
        uint256 id = _mint(alice);
        IControlEpoch.Control memory c = r.controlOf(address(nft), id);
        bytes32 h = keccak256(abi.encode(keccak256(abi.encode(r.TAG(), block.chainid)), address(nft), id, nft.ownershipEpoch(id), true));
        assertEq(c.fingerprint, keccak256(abi.encode(h, alice, bytes32(0), bytes32(0))));
        assertEq(c.root, alice);
        assertEq(c.depth, 0);
        assertTrue(c.guarded);
    }

    function test_nested_rootIsTheParentsOwner_andTheEncodingCoversEveryHop() public {
        uint256 parent = _mint(alice);
        uint256 child = _mint(alice);
        address acctP = _acct(parent);
        _move(alice, acctP, child);
        IControlEpoch.Control memory c = r.controlOf(address(nft), child);
        assertEq(c.root, alice);
        assertEq(c.depth, 1);
        assertTrue(c.guarded);
        bytes32 h = keccak256(abi.encode(keccak256(abi.encode(r.TAG(), block.chainid)), address(nft), child, nft.ownershipEpoch(child), true));
        h = keccak256(abi.encode(h, acctP, address(nft), parent, nft.ownershipEpoch(parent), true));
        assertEq(c.fingerprint, keccak256(abi.encode(h, alice, bytes32(0), bytes32(0))));
    }

    function test_parentRoundTrip_changesTheChildsControl_thoughTheChildNeverMoved() public {
        uint256 parent = _mint(alice);
        uint256 child = _mint(alice);
        address acctP = _acct(parent);
        _move(alice, acctP, child);
        uint256 childEpoch = nft.ownershipEpoch(child);
        bytes32 before = _fp(child);
        _move(alice, bob, parent);
        assertEq(r.controlOf(address(nft), child).root, bob);
        _move(bob, alice, parent);
        assertEq(nft.ownershipEpoch(child), childEpoch, "the child's own epoch never moved");
        assertEq(r.controlOf(address(nft), child).root, alice);
        assertTrue(_fp(child) != before, "same root, new control");
    }

    function test_childRoundTrip_changesControl() public {
        uint256 id = _mint(alice);
        bytes32 before = _fp(id);
        _move(alice, bob, id);
        _move(bob, alice, id);
        assertTrue(_fp(id) != before);
    }

    function test_deeperAncestorRoundTrip_changesControl() public {
        uint256 a = _mint(alice);
        uint256 b = _mint(alice);
        uint256 c = _mint(alice);
        _move(alice, _acct(a), b);
        _move(alice, _acct(b), c);
        assertEq(r.controlOf(address(nft), c).depth, 2);
        bytes32 before = _fp(c);
        _move(alice, bob, a);
        _move(bob, alice, a);
        assertTrue(_fp(c) != before);
    }

    function test_moveWithinTheSameRoot_isStillAChangeOfPath() public {
        uint256 parent = _mint(alice);
        uint256 child = _mint(alice);
        bytes32 direct = _fp(child);
        _move(alice, _acct(parent), child);
        assertEq(r.controlOf(address(nft), child).root, alice);
        assertTrue(_fp(child) != direct);
    }

    function test_unguarded_tokenWithoutEpoch_orAncestorWithoutEpoch() public {
        PlainNFT plain = new PlainNFT();
        plain.mint(alice, 1);
        assertFalse(r.controlOf(address(plain), 1).guarded);
        // a guarded child inside a plain parent's account
        address[] memory impls = new address[](1);
        impls[0] = address(impl);
        address acctPlain = reg.createAccount(address(impl), bytes32(0), block.chainid, address(plain), 1);
        uint256 child = _mint(alice);
        _move(alice, acctPlain, child);
        IControlEpoch.Control memory c = r.controlOf(address(nft), child);
        assertEq(c.root, alice);
        assertFalse(c.guarded);
    }

    function test_erc5008Nonce_isAnEpoch() public {
        Nonce5008NFT n = new Nonce5008NFT();
        n.mint(alice, 7);
        IControlEpoch.Control memory c = r.controlOf(address(n), 7);
        assertTrue(c.guarded);
        vm.prank(alice);
        n.transferFrom(alice, bob, 7);
        vm.prank(bob);
        n.transferFrom(bob, alice, 7);
        assertTrue(r.controlOf(address(n), 7).fingerprint != c.fingerprint);
    }

    function test_accountShapedCode_notFromTheRegistry_isNotWalked() public {
        uint256 parent = _mint(alice);
        RawAccountDeployer d = new RawAccountDeployer();
        address fake = d.deploy(reg.initCode(address(impl), bytes32(0), block.chainid, address(nft), parent));
        assertEq(fake.code.length, 173);
        uint256 child = _mint(alice);
        _move(alice, fake, child);
        IControlEpoch.Control memory c = r.controlOf(address(nft), child);
        assertEq(c.root, fake, "stops at the unregistered account");
        assertFalse(c.guarded, "an opaque account root is unguarded");
    }

    function test_unlistedImplementation_isNotWalked() public {
        MiniAccount other = new MiniAccount();
        uint256 parent = _mint(alice);
        address acct = reg.createAccount(address(other), bytes32(0), block.chainid, address(nft), parent);
        uint256 child = _mint(alice);
        _move(alice, acct, child);
        IControlEpoch.Control memory c = r.controlOf(address(nft), child);
        assertEq(c.root, acct);
        assertFalse(c.guarded);
    }

    function test_foreignChainAccount_isNotWalked() public {
        uint256 parent = _mint(alice);
        address acct = reg.createAccount(address(impl), bytes32(0), block.chainid + 1, address(nft), parent);
        uint256 child = _mint(alice);
        vm.prank(alice);
        nft.transferFrom(alice, acct, child);
        IControlEpoch.Control memory c = r.controlOf(address(nft), child);
        assertEq(c.root, acct);
        assertFalse(c.guarded);
    }

    function test_depthLimit_andCycles() public {
        uint256 prev = _mint(alice);
        uint256 first = prev;
        for (uint256 i; i < 9; ++i) {
            uint256 next = _mint(alice);
            _move(alice, _acct(next), prev);
            prev = next;
        }
        vm.expectRevert(ControlEpochResolver.TooDeep.selector);
        r.controlOf(address(nft), first);
        // a token sent into its own account
        uint256 self = _mint(alice);
        _move(alice, _acct(self), self);
        vm.expectRevert(ControlEpochResolver.TooDeep.selector);
        r.controlOf(address(nft), self);
    }

    function test_rootCode_7702Redelegation_changesControl_balanceDoesNot() public {
        uint256 id = _mint(alice);
        bytes32 before = _fp(id);
        vm.deal(alice, 5 ether);
        assertEq(_fp(id), before, "balance is not control");
        vm.etch(alice, abi.encodePacked(hex"ef0100", address(0x1234)));
        bytes32 delegated = _fp(id);
        assertTrue(delegated != before);
        vm.etch(alice, abi.encodePacked(hex"ef0100", address(0x5678)));
        assertTrue(_fp(id) != delegated, "re-delegation is a change of control");
    }

    function test_safeRoot_signerRotationChangesControl_andOwnersAreNotIndependent() public {
        address[] memory o = new address[](2);
        o[0] = alice;
        o[1] = bob;
        MiniSafe safe = new MiniSafe(o);
        uint256 id = _mint(alice);
        _move(alice, address(safe), id);
        bytes32 before = _fp(id);
        assertFalse(r.independent(bob, address(nft), id), "a Safe owner is not independent");
        assertTrue(r.independent(eve, address(nft), id));
        o[1] = eve;
        safe.rotate(o);
        assertTrue(_fp(id) != before, "signer rotation is a change of control");
        assertFalse(r.independent(eve, address(nft), id));
    }

    function test_independence_isResolvedThroughTheTree() public {
        uint256 parent = _mint(alice);
        uint256 child = _mint(alice);
        uint256 sibling = _mint(alice);
        address acctP = _acct(parent);
        _move(alice, acctP, child);
        _move(alice, acctP, sibling);
        address acctSibling = _acct(sibling);
        assertFalse(r.independent(alice, address(nft), child), "the root");
        assertFalse(r.independent(acctP, address(nft), child), "the parent's account");
        assertFalse(r.independent(acctSibling, address(nft), child), "a sibling's account: not the owner, not the agent, same root");
        assertFalse(r.independent(_acct(child), address(nft), child), "its own account");
        assertTrue(r.independent(bob, address(nft), child));
        uint256 bobs = _mint(bob);
        assertTrue(r.independent(_acct(bobs), address(nft), child), "an account under another root");
    }

    function test_rootOf() public {
        uint256 parent = _mint(alice);
        uint256 child = _mint(alice);
        address acctP = _acct(parent);
        _move(alice, acctP, child);
        assertEq(r.rootOf(alice), alice);
        assertEq(r.rootOf(acctP), alice);
        assertEq(r.rootOf(_acct(child)), alice);
    }

    function test_agent_followsTheBinding() public {
        PlainNFT agents = new PlainNFT();
        HashingAdapterV11 adapter = new HashingAdapterV11();
        address[] memory impls = new address[](1);
        impls[0] = address(impl);
        ControlEpochResolver ra = new ControlEpochResolver(address(reg), impls, address(agents), address(adapter), new address[](0));
        uint256 id = _mint(alice);
        agents.mint(address(adapter), 42);
        adapter.bind(42, IERC8217Bindings.Standard.ERC721, address(nft), id);
        IControlEpoch.Control memory c = ra.controlOfAgent(42);
        assertEq(c.root, alice);
        assertTrue(c.guarded);
        assertTrue(c.fingerprint != ra.controlOf(address(nft), id).fingerprint, "the agent path is tagged");
        bytes32 before = c.fingerprint;
        _move(alice, bob, id);
        _move(bob, alice, id);
        assertTrue(ra.controlOfAgent(42).fingerprint != before, "a round trip of the bound token moves the agent");
        // an agent held directly, not through the binder
        agents.mint(alice, 43);
        IControlEpoch.Control memory d = ra.controlOfAgent(43);
        assertEq(d.root, alice);
        assertFalse(d.guarded, "the identity registry reports no epoch");
        // only ERC-721 bindings are followed
        agents.mint(address(adapter), 44);
        adapter.bind(44, IERC8217Bindings.Standard.ERC1155, address(nft), id);
        vm.expectRevert(ControlEpochResolver.UnsupportedBinding.selector);
        ra.controlOfAgent(44);
    }

    function _layout(bytes10 header, bytes15 footer, uint256 tokenWord) internal view returns (bytes memory) {
        return abi.encodePacked(header, address(impl), footer, abi.encode(bytes32(0), block.chainid, tokenWord, uint256(1)));
    }

    function test_onlyTheExactAccountLayoutCountsAsAnAccount() public {
        bytes10 h = 0x363d3d373d3d3d363d73;
        bytes15 f = 0x5af43d82803e903d91602b57fd5bf3;
        bytes[3] memory bad = [
            _layout(bytes10(0), f, uint256(uint160(address(nft)))),
            _layout(h, bytes15(0), uint256(uint160(address(nft)))),
            _layout(h, f, uint256(uint160(address(nft))) | (uint256(1) << 200))
        ];
        // the exact layout followed by more code is not an account either
        address longer = address(0xD00DFF);
        vm.etch(longer, bytes.concat(_layout(h, f, uint256(uint160(address(nft)))), hex"00"));
        uint256 lid = _mint(longer);
        assertTrue(r.controlOf(address(nft), lid).guarded, "174 bytes: a plain contract root");
        for (uint256 i; i < bad.length; ++i) {
            address holder = address(uint160(0xD00D00 + i));
            vm.etch(holder, bad[i]);
            assertEq(holder.code.length, 173);
            uint256 id = _mint(holder);
            IControlEpoch.Control memory c = r.controlOf(address(nft), id);
            assertEq(c.root, holder);
            assertTrue(c.guarded, "a plain contract root, not an opaque account");
        }
    }

    function test_silentContracts_neitherRevertNorCount() public {
        SilentNFT s = new SilentNFT();
        s.set(1, alice);
        IControlEpoch.Control memory c = r.controlOf(address(s), 1);
        assertEq(c.root, alice);
        assertFalse(c.guarded, "no ERC-165 answer is no epoch");
        SilentWallet w = new SilentWallet();
        uint256 id = _mint(address(w));
        c = r.controlOf(address(nft), id);
        assertEq(c.root, address(w));
        assertTrue(c.guarded);
        HalfSafe hs = new HalfSafe();
        uint256 id2 = _mint(address(hs));
        bytes32 h = keccak256(abi.encode(keccak256(abi.encode(r.TAG(), block.chainid)), address(nft), id2, nft.ownershipEpoch(id2), true));
        assertEq(_fp(id2), keccak256(abi.encode(h, address(hs), address(hs).codehash, bytes32(0))), "not a Safe: no signer set");
    }

    function test_malformedThreshold_isNotASafe_andDoesNotRevert() public {
        OwnersOnly o = new OwnersOnly();
        uint256 id = _mint(address(o));
        bytes32 h = keccak256(abi.encode(keccak256(abi.encode(r.TAG(), block.chainid)), address(nft), id, nft.ownershipEpoch(id), true));
        assertEq(_fp(id), keccak256(abi.encode(h, address(o), address(o).codehash, bytes32(0))));
        assertTrue(r.independent(address(0xB0B), address(nft), id), "its getOwners list is not a Safe's signer set");
    }

    function test_contractRootWithoutOwners_hasNoSignerSet() public {
        MiniSafe empty = new MiniSafe(new address[](0));
        uint256 id = _mint(address(empty));
        bytes32 h = keccak256(abi.encode(keccak256(abi.encode(r.TAG(), block.chainid)), address(nft), id, nft.ownershipEpoch(id), true));
        assertEq(_fp(id), keccak256(abi.encode(h, address(empty), address(empty).codehash, bytes32(0))));
        address[] memory o = new address[](1);
        o[0] = bob;
        MiniSafe one = new MiniSafe(o);
        uint256 id2 = _mint(address(one));
        bytes32 h2 = keccak256(abi.encode(keccak256(abi.encode(r.TAG(), block.chainid)), address(nft), id2, nft.ownershipEpoch(id2), true));
        assertEq(_fp(id2), keccak256(abi.encode(h2, address(one), address(one).codehash, keccak256(abi.encode(uint256(1), o)))));
    }

    function test_rootOf_cycleIsTooDeep() public {
        uint256 self = _mint(alice);
        address a = _acct(self);
        _move(alice, a, self);
        vm.expectRevert(ControlEpochResolver.TooDeep.selector);
        r.rootOf(a);
    }

    function test_agent_matchesTheEncoding() public {
        PlainNFT agents = new PlainNFT();
        HashingAdapterV11 adapter = new HashingAdapterV11();
        address[] memory impls = new address[](1);
        impls[0] = address(impl);
        ControlEpochResolver ra = new ControlEpochResolver(address(reg), impls, address(agents), address(adapter), new address[](0));
        uint256 id = _mint(alice);
        agents.mint(address(adapter), 42);
        adapter.bind(42, IERC8217Bindings.Standard.ERC721, address(nft), id);
        bytes32 start = keccak256(abi.encode(ra.AGENT_TAG(), block.chainid, address(agents), uint256(42), address(adapter), adapter.bindingHashOf(42)));
        bytes32 h = keccak256(abi.encode(start, address(nft), id, nft.ownershipEpoch(id), true));
        assertEq(ra.controlOfAgent(42).fingerprint, keccak256(abi.encode(h, alice, bytes32(0), bytes32(0))));
    }

    function test_supportsInterface() public view {
        assertTrue(r.supportsInterface(type(IControlEpoch).interfaceId));
        assertTrue(r.supportsInterface(0x01ffc9a7));
        assertFalse(r.supportsInterface(0xffffffff));
    }
}
