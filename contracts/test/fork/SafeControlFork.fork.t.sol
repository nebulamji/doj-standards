// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Test} from "forge-std/Test.sol";
import {ERC721} from "@openzeppelin/contracts/token/ERC721/ERC721.sol";
import {IControlEpoch} from "../../src/interfaces/IControlEpoch.sol";
import {ControlEpochResolverV1_2} from "../../src/ControlEpochResolverV1_2.sol";

/// @notice Palisec, case 1 (X Chat 11-28 08:1xZ, on a shared Robinhood Chain fork): enabling an extra Safe module
/// bypasses a 2-of-N threshold WITHOUT changing controlOf(). Reproduced here on a fork of Robinhood Chain mainnet,
/// with the DEPLOYED Standard No. 1 v1.1 resolver 0x841d…271d and a real Safe 1.4.1 (the JazzCats Safe, acted on as
/// itself with vm.prank, so nothing touches mainnet). v1.1 misses modules, the transaction guard, the fallback handler
/// and the singleton; v1.2 commits to all of them and fails closed when it can't read them.
/// Run: forge test --match-path test/fork/SafeControlFork.fork.t.sol --fork-url https://rpc.mainnet.chain.robinhood.com -vv
interface ISafe {
    function enableModule(address module) external;
    function disableModule(address prevModule, address module) external;
    function setGuard(address guard) external;
    function setFallbackHandler(address handler) external;
    function addOwnerWithThreshold(address owner, uint256 threshold) external;
    function getThreshold() external view returns (uint256);
    function getOwners() external view returns (address[] memory);
}

/// A token that declares IOwnershipEpoch (ERC-165 0x957b389a), so a path through it is guarded.
contract EpochToken is ERC721 {
    mapping(uint256 => uint256) public ownershipEpoch;
    constructor() ERC721("Epoch", "EPO") {}
    function mint(address to, uint256 id) external { _mint(to, id); }
    function burn(uint256 id) external { _burn(id); }
    function _update(address to, uint256 id, address auth) internal override returns (address) {
        ownershipEpoch[id]++;
        return super._update(to, id, auth);
    }
    function supportsInterface(bytes4 id) public view override returns (bool) {
        return id == 0x957b389a || super.supportsInterface(id);
    }
}

/// Safe 1.4.1 setGuard checks ERC-165 for the Guard interface; this one says yes to anything and never blocks.
contract AnyGuard {
    function supportsInterface(bytes4) external pure returns (bool) { return true; }
    function checkTransaction(address, uint256, bytes memory, uint8, uint256, uint256, uint256, address, address, bytes memory, address) external {}
    function checkAfterExecution(bytes32, bool) external {}
}

/// Answers getThreshold/getOwners like a Safe but nothing else: v1.2 must not call that path guarded.
contract HalfSafe {
    address[] internal o;
    constructor() { o.push(address(0xA11CE)); }
    function getThreshold() external pure returns (uint256) { return 1; }
    function getOwners() external view returns (address[] memory) { return o; }
}

/// A malicious singleton (Codex #6): under the proxy's delegatecall it reports the same threshold and owners, an empty
/// module list, and through getStorageAt the OLD singleton for slot 0 and the old guard/fallback words, so every answer
/// that runs in singleton code looks unchanged. Only the proxy's own masterCopy() tells the truth.
contract LookAlikeSingleton {
    uint256 internal immutable t;
    address internal immutable o0;
    address internal immutable o1;
    address internal immutable oldSingleton;
    bytes32 internal immutable fallbackWord;
    constructor(uint256 t_, address o0_, address o1_, address old_, bytes32 fb_) { t = t_; o0 = o0_; o1 = o1_; oldSingleton = old_; fallbackWord = fb_; }
    function getThreshold() external view returns (uint256) { return t; }
    function getOwners() external view returns (address[] memory a) { a = new address[](2); a[0] = o0; a[1] = o1; }
    function getModulesPaginated(address, uint256) external pure returns (address[] memory a, address next) { a = new address[](0); next = address(1); }
    function getStorageAt(uint256 offset, uint256) external view returns (bytes memory) {
        if (offset == 0) return abi.encode(bytes32(uint256(uint160(oldSingleton))));
        if (offset == uint256(0x6c9a6c4a39284e37ed1cf53d337577d14212a4870fb976a4366c693b939918d5)) return abi.encode(fallbackWord);
        return abi.encode(bytes32(0));
    }
}

/// A singleton with none of Safe's getters (Codex 11-28): a proxy over it keeps the allowlisted SafeProxy runtime, so
/// its codehash is on the allowlist while getThreshold/getOwners revert. v1.2 must call it a Safe it can't read.
contract NoGettersSingleton {
    function nothing() external pure returns (uint256) { return 0; }
}

/// Answers getThreshold/getOwners like a Safe, then returns malformed data for the configuration reads (Codex 11-28):
/// v1.2 must read it as unguarded, never revert.
contract MalformedSafe {
    function getThreshold() external pure returns (uint256) { return 1; }
    function getOwners() external pure returns (address[] memory a) { a = new address[](1); a[0] = address(0xA11CE); }
    function masterCopy() external pure returns (bytes32) { return bytes32(type(uint256).max); } // a dirty "address"
    function getModulesPaginated(address, uint256) external pure returns (uint256, uint256, uint256) { return (0x40, 1, type(uint256).max); }
    function getStorageAt(uint256, uint256) external pure returns (uint256, uint256, uint256, uint256) { return (32, 33, 0, 0); }
}

/// getOwners answers with a bad ABI offset (Codex 11-28): before v1.2's fix the decode reverted; now it is not read.
contract BadOwnersOffset {
    function getThreshold() external pure returns (uint256) { return 1; }
    function getOwners() external pure returns (uint256, uint256, uint256) { return (0xFFFF, 1, uint256(uint160(address(0xA11CE)))); }
}

interface IRegistry6551 {
    function createAccount(address implementation, bytes32 salt, uint256 chainId, address tokenContract, uint256 tokenId) external returns (address);
}

interface IProxyFactory130 {
    function createProxyWithNonce(address singleton, bytes memory initializer, uint256 saltNonce) external returns (address);
}
interface ISafe130Setup {
    function setup(address[] calldata owners, uint256 threshold, address to, bytes calldata data, address fallbackHandler, address paymentToken, uint256 payment, address payable paymentReceiver) external;
}

contract SafeControlFork is Test {
    IControlEpoch constant V1_1 = IControlEpoch(0x841d8ec41Fc0F8E253E5fC95F8023bca5e1b271d);
    ISafe constant SAFE = ISafe(0xdFFe0CbE05cFF4978B781dA5F19ccf1ff0afc3C1);
    address constant ATTACKER_MODULE = address(0xBAD0);
    EpochToken token;
    ControlEpochResolverV1_2 v12;
    ISafe safe130; // a real Safe 1.3.0 (L2) made on the fork through the canonical 1.3.0 factory
    bytes32 constant PROXY_141 = 0xd7d408ebcd99b2b70be43e20253d6d92a8ea8fab29bd3be7f55b10032331fb4c; // SafeProxy 1.4.1 runtime (read from chain)

    function setUp() public {
        if (block.chainid != 4663) return;
        token = new EpochToken();
        token.mint(address(SAFE), 1);
        address[] memory impls = new address[](1);
        impls[0] = 0x41C8f39463A868d3A88af00cd0fe7102F30E44eC; // Tokenbound AccountV3, as the deployed instance
        address[] memory sources = new address[](1);
        sources[0] = 0xB3D33Af2cE8cE0792942B487E2213ac665DD83E2; // JazzCats Genesis
        address[] memory owners130 = new address[](2);
        owners130[0] = address(0xA1); owners130[1] = address(0xA2);
        safe130 = ISafe(IProxyFactory130(0xa6B71E26C5e0845f74c812102Ca7114b6a896AB2).createProxyWithNonce(0x3E5c63644E683549055b9Be8653de26E0B4CD36E,
            abi.encodeCall(ISafe130Setup.setup, (owners130, 2, address(0), "", address(0), address(0), 0, payable(address(0)))), 4663));
        bytes32[] memory proxies = new bytes32[](2);
        proxies[0] = PROXY_141; proxies[1] = address(safe130).codehash; // SafeProxy 1.3.0 runtime
        address[] memory singletons = new address[](6); // the canonical Safe singletons, all deployed on Robinhood Chain
        singletons[0] = 0x29fcB43b46531BcA003ddC8FCB67FFE91900C762; singletons[1] = 0x41675C099F32341bf84BFc5382aF534df5C7461a;
        singletons[2] = 0x3E5c63644E683549055b9Be8653de26E0B4CD36E; singletons[3] = 0xd9Db270c1B5E3Bd161E8c8503c55cEABeE709552;
        singletons[4] = 0xfb1bffC9d739B8D520DaF37dF666da4C687191EA; singletons[5] = 0x69f4D1788e39c87893C980c06EdF4b7f686e2938;
        v12 = new ControlEpochResolverV1_2(0x000000006551c19487814612e58FE06813775758, impls,
            0x8004A169FB4a3325136EB29fA0ceB6D2e539a432, 0x000000009d62675362a58911e3f32FEcf46F5E18, sources, proxies, singletons);
        // Palisec's setting: a 2-of-N Safe.
        vm.prank(address(SAFE));
        SAFE.addOwnerWithThreshold(address(0xB0B), 2);
        assertEq(SAFE.getThreshold(), 2);
    }

    function _fp(IControlEpoch r) internal view returns (bytes32) { return r.controlOf(address(token), 1).fingerprint; }

    /// The finding, on the deployed v1.1: each change gives a new party power over the Safe, and the fingerprint
    /// stays the same, so a grant recorded under it stays valid.
    function test_v1_1_deployed_missesModuleGuardFallbackSingleton() public {
        if (block.chainid != 4663) return;
        IControlEpoch.Control memory c = V1_1.controlOf(address(token), 1);
        assertEq(c.root, address(SAFE)); assertTrue(c.guarded, "a guarded path to the Safe");
        bytes32 f0 = c.fingerprint;
        vm.prank(address(SAFE)); SAFE.enableModule(ATTACKER_MODULE);
        assertEq(_fp(V1_1), f0, "v1.1: an extra module (1-of-1 power over a 2-of-N Safe) leaves the fingerprint unchanged");
        address g = address(new AnyGuard()); // created before the prank (a creation would take it)
        vm.prank(address(SAFE)); SAFE.setGuard(g);
        assertEq(_fp(V1_1), f0, "v1.1: a new transaction guard leaves it unchanged");
        vm.prank(address(SAFE)); SAFE.setFallbackHandler(address(0xFA11));
        assertEq(_fp(V1_1), f0, "v1.1: a new fallback handler leaves it unchanged");
        address[] memory owners = SAFE.getOwners();
        address evil = address(new LookAlikeSingleton(SAFE.getThreshold(), owners[0], owners[1], 0x29fcB43b46531BcA003ddC8FCB67FFE91900C762, bytes32(0)));
        vm.store(address(SAFE), bytes32(0), bytes32(uint256(uint160(evil))));
        assertEq(_fp(V1_1), f0, "v1.1: a look-alike singleton (a delegatecall rewriting slot 0) leaves it unchanged");
    }

    /// The fix: v1.2 changes the fingerprint on every one of those, so Rule G voids grants made before.
    function test_v1_2_moduleGuardFallbackSingletonEachChangeControl() public {
        if (block.chainid != 4663) return;
        IControlEpoch.Control memory c = v12.controlOf(address(token), 1);
        assertEq(c.root, address(SAFE)); assertTrue(c.guarded, "a readable Safe stays guarded");
        bytes32 f0 = c.fingerprint;
        vm.prank(address(SAFE)); SAFE.enableModule(ATTACKER_MODULE);
        bytes32 f1 = _fp(v12); assertTrue(f1 != f0, "an extra module is a change of control");
        assertTrue(!v12.independent(ATTACKER_MODULE, address(token), 1), "a module is a controller, never an independent evaluator");
        address g = address(new AnyGuard()); // created before the prank (a creation would take it)
        vm.prank(address(SAFE)); SAFE.setGuard(g);
        bytes32 f2 = _fp(v12); assertTrue(f2 != f1, "a new guard is a change of control");
        vm.prank(address(SAFE)); SAFE.setFallbackHandler(address(0xFA11));
        bytes32 f3 = _fp(v12); assertTrue(f3 != f2, "a new fallback handler is a change of control");
        vm.store(address(SAFE), bytes32(0), bytes32(uint256(uint160(0x29fcB43b46531BcA003ddC8FCB67FFE91900C762))));
        assertEq(_fp(v12), f3, "rewriting the same singleton changes nothing");
        {
            address[] memory owners = SAFE.getOwners();
            // Codex #6: this singleton lies about slot 0 and every other read that runs in its code; the proxy's own
            // masterCopy() still names it, and it isn't on the allowlist.
            address evil = address(new LookAlikeSingleton(SAFE.getThreshold(), owners[0], owners[1], 0x29fcB43b46531BcA003ddC8FCB67FFE91900C762, bytes32(uint256(uint160(0xFA11)))));
            vm.store(address(SAFE), bytes32(0), bytes32(uint256(uint160(evil))));
            IControlEpoch.Control memory e = v12.controlOf(address(token), 1);
            assertTrue(e.fingerprint != f3, "a look-alike singleton is a change of control, even when it lies about slot 0");
            assertTrue(!e.guarded, "and a singleton off the allowlist makes the path unguarded");
            assertTrue(!v12.independent(address(0xD00D), address(token), 1), "no independence through an untrusted Safe");
            vm.store(address(SAFE), bytes32(0), bytes32(uint256(uint160(0x29fcB43b46531BcA003ddC8FCB67FFE91900C762))));
            assertEq(_fp(v12), f3, "back to the real singleton, back to the same control");
        }
        vm.prank(address(SAFE)); SAFE.disableModule(address(1), ATTACKER_MODULE);
        assertTrue(_fp(v12) != f3, "removing the module is a change too");
    }

    /// Owners and threshold still count, as in v1.1.
    function test_v1_2_signerRotationStillChangesControl() public {
        if (block.chainid != 4663) return;
        bytes32 f0 = _fp(v12);
        vm.prank(address(SAFE)); SAFE.addOwnerWithThreshold(address(0xCA7), 2);
        assertTrue(_fp(v12) != f0);
    }

    /// Fail closed: a root that answers like a Safe but whose configuration can't be read is unguarded in v1.2.
    function test_v1_2_unreadableSafeConfigIsUnguarded() public {
        if (block.chainid != 4663) return;
        HalfSafe h = new HalfSafe();
        token.mint(address(h), 2);
        assertTrue(V1_1.controlOf(address(token), 2).guarded, "v1.1 calls it guarded");
        assertTrue(!v12.controlOf(address(token), 2).guarded, "v1.2: no modules or storage to read, so unguarded");
    }

    /// Not a Safe: v1.2 gives exactly v1.1's fingerprint (an EOA holder, and a JazzCat in its AccountV3 path).
    function test_v1_2_sameAsV1_1_forNonSafeRoots() public {
        if (block.chainid != 4663) return;
        token.mint(address(0xE0A), 3);
        assertEq(v12.controlOf(address(token), 3).fingerprint, V1_1.controlOf(address(token), 3).fingerprint);
        address genesis = 0xB3D33Af2cE8cE0792942B487E2213ac665DD83E2;
        assertEq(v12.controlOf(genesis, 1).fingerprint, V1_1.controlOf(genesis, 1).fingerprint, "JazzCat #1 reads the same");
    }

    /// Modules past one page are still committed (20 > the 16-module page); past 64 the Safe resolves unguarded.
    function test_v1_2_modulesAcrossPages_andTheCap() public {
        if (block.chainid != 4663) return;
        for (uint160 m = 1; m <= 19; ++m) { vm.prank(address(SAFE)); SAFE.enableModule(address(0x10000 + m)); }
        bytes32 f19 = _fp(v12); assertTrue(v12.controlOf(address(token), 1).guarded, "19 modules: readable");
        vm.prank(address(SAFE)); SAFE.enableModule(address(0x20000));
        assertTrue(_fp(v12) != f19, "the 20th module (past the first page) changes control");
        assertTrue(!v12.independent(address(0x10001), address(token), 1), "a module on a later page is a controller too");
        for (uint160 m = 1; m <= 45; ++m) { vm.prank(address(SAFE)); SAFE.enableModule(address(0x30000 + m)); }
        assertTrue(!v12.controlOf(address(token), 1).guarded, "65 modules: past the cap, unguarded");
    }

    /// Codex #6 (P1): Safe 1.3.0 returns as `next` the first module NOT returned, so cursor paging skipped one module per
    /// page. v1.2 reads the list in one call, so a real 1.3.0 Safe with 20 modules has every one committed.
    function test_v1_2_safe130_everyModuleRead() public {
        if (block.chainid != 4663) return;
        token.mint(address(safe130), 7);
        assertTrue(v12.controlOf(address(token), 7).guarded, "an allowlisted 1.3.0 Safe is guarded");
        for (uint160 m = 1; m <= 20; ++m) { vm.prank(address(safe130)); safe130.enableModule(address(0x40000 + m)); }
        for (uint160 m = 1; m <= 20; ++m) assertTrue(!v12.independent(address(0x40000 + m), address(token), 7), "every module is a controller");
        bytes32 f = v12.controlOf(address(token), 7).fingerprint;
        vm.prank(address(safe130)); safe130.disableModule(address(0x40000 + 18), address(0x40000 + 17)); // the old page boundary
        assertTrue(v12.controlOf(address(token), 7).fingerprint != f, "removing module 17 (where 16-wide paging skipped) changes control");
    }

    /// Codex #6 (P2): a Safe past the module cap makes independence false, not "true from a partial list".
    function test_v1_2_independenceFailsClosedPastTheCap() public {
        if (block.chainid != 4663) return;
        assertTrue(v12.independent(address(0xD00D), address(token), 1), "an unrelated evaluator is independent of a readable Safe");
        for (uint160 m = 1; m <= 65; ++m) { vm.prank(address(SAFE)); SAFE.enableModule(address(0x50000 + m)); }
        assertTrue(!v12.controlOf(address(token), 1).guarded, "65 modules: unguarded");
        assertTrue(!v12.independent(address(0xD00D), address(token), 1), "and independence fails closed");
    }

    /// Codex 11-28 P1: an allowlisted Safe proxy whose getters fail is a Safe v1.2 can't read (unguarded, never an
    /// ordinary guarded root), and its controller set is never complete.
    function test_v1_2_allowlistedProxyWithBrokenGetters_isUnguarded() public {
        if (block.chainid != 4663) return;
        address p = IProxyFactory130(0xa6B71E26C5e0845f74c812102Ca7114b6a896AB2).createProxyWithNonce(address(new NoGettersSingleton()), "", 4664);
        assertEq(p.codehash, address(safe130).codehash, "the same allowlisted SafeProxy 1.3.0 runtime");
        token.mint(p, 7);
        IControlEpoch.Control memory c = v12.controlOf(address(token), 7);
        assertEq(c.root, p);
        assertFalse(c.guarded, "an allowlisted proxy whose getters fail is never guarded");
        assertFalse(v12.independent(address(0xE7A1), address(token), 7), "its controller set is never complete");
    }

    /// Codex 11-28 P2: malformed configuration answers read as unguarded and never revert; a malformed getOwners is
    /// "not a Safe" instead of a revert.
    function test_v1_2_malformedSafeAnswers_readUnguarded_noRevert() public {
        if (block.chainid != 4663) return;
        address m = address(new MalformedSafe());
        token.mint(m, 8);
        IControlEpoch.Control memory c = v12.controlOf(address(token), 8);
        assertEq(c.root, m);
        assertFalse(c.guarded, "malformed masterCopy / modules / storage answers: unguarded");
        assertFalse(v12.independent(address(0xE7A1), address(token), 8));
        address b = address(new BadOwnersOffset());
        token.mint(b, 9);
        c = v12.controlOf(address(token), 9); // no revert
        assertEq(c.root, b);
    }

    /// Codex 11-28 (round 2) P1: a Safe module that is itself a token-bound (ERC-6551) account. Naming the module account
    /// as the evaluator, or the holder of its NFT, must never pass as independent: either can act as the Safe.
    function test_v1_2_tokenBoundModule_isNeverIndependent() public {
        if (block.chainid != 4663) return;
        address holder = address(0x7B0D);
        token.mint(holder, 11);
        address moduleAccount = IRegistry6551(0x000000006551c19487814612e58FE06813775758).createAccount(
            0x41C8f39463A868d3A88af00cd0fe7102F30E44eC, bytes32(0), block.chainid, address(token), 11);
        assertEq(v12.rootOf(moduleAccount), holder, "the module account resolves to its NFT holder");
        assertTrue(v12.independent(holder, address(token), 1), "before: the holder has no say over the Safe");
        vm.prank(address(SAFE)); SAFE.enableModule(moduleAccount);
        assertFalse(v12.independent(moduleAccount, address(token), 1), "the module account itself is not independent");
        assertFalse(v12.independent(holder, address(token), 1), "nor is the holder of the module's NFT");
        assertTrue(v12.independent(address(0x1D1E), address(token), 1), "an unrelated evaluator still is");
    }

    /// Codex 11-28 (round 4, P2): a Safe module that is an ERC-6551 account this resolver can't walk (here an unlisted
    /// implementation) hides its holder, so independence fails closed for everyone.
    function test_v1_2_opaqueAccountModule_failsClosed() public {
        if (block.chainid != 4663) return;
        address holder = address(0x7B0E);
        token.mint(holder, 12);
        address opaque = IRegistry6551(0x000000006551c19487814612e58FE06813775758).createAccount(
            address(new NoGettersSingleton()), bytes32(0), block.chainid, address(token), 12);
        assertEq(v12.rootOf(opaque), opaque, "not walkable: rootOf stops at the account");
        vm.prank(address(SAFE)); SAFE.enableModule(opaque);
        assertFalse(v12.independent(holder, address(token), 1), "the hidden holder is never independent");
        assertFalse(v12.independent(address(0x1D1E), address(token), 1), "nor is anyone, while a controller is opaque");
    }

    /// Codex 11-28 (round 5, P2): an evaluator whose ownership path can't resolve (its account's token was burned, so
    /// ownerOf reverts) is reported not independent instead of reverting.
    function test_v1_2_unresolvableEvaluator_isNotIndependent_noRevert() public {
        if (block.chainid != 4663) return;
        token.mint(address(0x7B0F), 13);
        address acct = IRegistry6551(0x000000006551c19487814612e58FE06813775758).createAccount(
            0x41C8f39463A868d3A88af00cd0fe7102F30E44eC, bytes32(0), block.chainid, address(token), 13);
        token.burn(13);
        assertFalse(v12.independent(acct, address(token), 1));
    }
}
