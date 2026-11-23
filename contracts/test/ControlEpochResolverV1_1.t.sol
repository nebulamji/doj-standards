// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Test} from "forge-std/Test.sol";
import {ERC721} from "@openzeppelin/contracts/token/ERC721/ERC721.sol";
import {ControlEpochResolver} from "../src/ControlEpochResolver.sol";
import {ControlEpochResolverV1_1} from "../src/ControlEpochResolverV1_1.sol";
import {IControlEpoch} from "../src/interfaces/IControlEpoch.sol";
import {TestAgentToken} from "../src/TestAgentToken.sol";
import {Mini6551Registry, MiniAccount} from "./mocks/Mini6551.sol";

/// @dev Shaped like JazzCats Genesis: a public `ownershipEpoch` counter that rises on every mint and transfer, never
/// declared through ERC-165.
contract UndeclaredEpochNFT is ERC721("Undeclared", "U") {
    mapping(uint256 => uint256) public ownershipEpoch;

    function mint(address to, uint256 id) external {
        _mint(to, id);
    }

    function _update(address to, uint256 id, address auth) internal override returns (address from) {
        from = super._update(to, id, auth);
        ownershipEpoch[id]++;
    }
}

contract ControlEpochResolverV1_1Test is Test {
    ControlEpochResolver v1;
    ControlEpochResolverV1_1 v11;
    Mini6551Registry reg;
    MiniAccount impl;
    UndeclaredEpochNFT cats;
    UndeclaredEpochNFT other;
    address alice = makeAddr("alice");
    address bob = makeAddr("bob");

    function setUp() public {
        reg = new Mini6551Registry();
        impl = new MiniAccount();
        cats = new UndeclaredEpochNFT();
        other = new UndeclaredEpochNFT();
        address[] memory impls = new address[](1);
        impls[0] = address(impl);
        address[] memory sources = new address[](1);
        sources[0] = address(cats);
        v1 = new ControlEpochResolver(address(reg), impls, address(0), address(0));
        v11 = new ControlEpochResolverV1_1(address(reg), impls, address(0), address(0), sources);
    }

    function _move(address from, address to, uint256 id) internal {
        vm.prank(from);
        cats.transferFrom(from, to, id);
    }

    function _acct(uint256 id) internal returns (address) {
        return reg.createAccount(address(impl), bytes32(0), block.chainid, address(cats), id);
    }

    function test_undeclaredEpoch_isUnguardedInV1_guardedInV11OnlyWhenNamed() public {
        cats.mint(alice, 1);
        other.mint(alice, 1);
        assertFalse(v1.controlOf(address(cats), 1).guarded, "v1 cannot see an undeclared epoch");
        assertTrue(v11.controlOf(address(cats), 1).guarded, "a named epoch source is guarded");
        assertFalse(v11.controlOf(address(other), 1).guarded, "an unnamed undeclared token stays unguarded");
        assertTrue(v11.epochSource(address(cats)));
        assertFalse(v11.epochSource(address(other)));
    }

    /// The case the standard exists for: sold and bought back. v1 revives the old control for this token shape; v1.1 does not.
    function test_directRoundTrip_v1Revives_v11DoesNot() public {
        cats.mint(alice, 1);
        bytes32 a1 = v1.controlOf(address(cats), 1).fingerprint;
        bytes32 b1 = v11.controlOf(address(cats), 1).fingerprint;
        _move(alice, bob, 1);
        assertTrue(v1.controlOf(address(cats), 1).fingerprint != a1, "a sale changes control in both");
        assertTrue(v11.controlOf(address(cats), 1).fingerprint != b1);
        _move(bob, alice, 1);
        assertEq(v1.controlOf(address(cats), 1).fingerprint, a1, "v1: the old fingerprint is back");
        assertTrue(v11.controlOf(address(cats), 1).fingerprint != b1, "v1.1: a new epoch, so old grants stay dead");
    }

    function test_nestedParentRoundTrip_v1Revives_v11DoesNot() public {
        cats.mint(alice, 1);
        cats.mint(alice, 2);
        _move(alice, _acct(1), 2); // Cat #2 sits in Cat #1's wallet
        bytes32 a = v1.controlOf(address(cats), 2).fingerprint;
        bytes32 b = v11.controlOf(address(cats), 2).fingerprint;
        assertEq(v11.controlOf(address(cats), 2).root, alice);
        _move(alice, bob, 1);
        assertEq(v11.controlOf(address(cats), 2).root, bob, "selling the parent hands over the kitten");
        _move(bob, alice, 1);
        assertEq(cats.ownershipEpoch(2), 2, "the kitten itself never moved after landing in the wallet");
        assertEq(v1.controlOf(address(cats), 2).fingerprint, a, "v1: the parent's round trip revives the kitten's grants");
        assertTrue(v11.controlOf(address(cats), 2).fingerprint != b, "v1.1: they stay dead");
        assertTrue(v11.controlOf(address(cats), 2).guarded);
    }

    function test_declaredTokens_haveTheSameFingerprintInV1AndV11() public {
        TestAgentToken declared = new TestAgentToken();
        vm.prank(alice);
        uint256 id = declared.mint();
        IControlEpoch.Control memory c1 = v1.controlOf(address(declared), id);
        IControlEpoch.Control memory c11 = v11.controlOf(address(declared), id);
        assertTrue(c1.guarded && c11.guarded);
        assertEq(c1.fingerprint, c11.fingerprint);
        other.mint(alice, 7);
        assertEq(v1.controlOf(address(other), 7).fingerprint, v11.controlOf(address(other), 7).fingerprint, "unguarded: unchanged too");
    }

    function test_noEpochSources_behavesAsV1() public {
        address[] memory impls = new address[](1);
        impls[0] = address(impl);
        ControlEpochResolverV1_1 bare = new ControlEpochResolverV1_1(address(reg), impls, address(0), address(0), new address[](0));
        cats.mint(alice, 1);
        assertEq(bare.controlOf(address(cats), 1).fingerprint, v1.controlOf(address(cats), 1).fingerprint);
    }

    function test_supportsInterface() public view {
        assertTrue(v11.supportsInterface(type(IControlEpoch).interfaceId));
        assertTrue(v11.supportsInterface(0x01ffc9a7));
        assertFalse(v11.supportsInterface(0xffffffff));
    }
}
