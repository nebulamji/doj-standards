// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {IERC721} from "@openzeppelin/contracts/token/ERC721/IERC721.sol";
import {IERC165} from "@openzeppelin/contracts/utils/introspection/IERC165.sol";
import {IControlEpoch} from "./interfaces/IControlEpoch.sol";
import {IOwnershipEpoch} from "./interfaces/IOwnershipEpoch.sol";
import {IERC8217Bindings} from "./interfaces/IERC8217Bindings.sol";

/// @notice The ERC-6551 registry's address derivation.
interface IERC6551AccountRegistry {
    function account(address implementation, bytes32 salt, uint256 chainId, address tokenContract, uint256 tokenId)
        external
        view
        returns (address);
}

/// @notice ERC-5008 (NFT Nonce): a per-token nonce that changes on every transfer. ERC-165 id 0xce03fdab.
interface IERC5008 {
    function nonce(uint256 tokenId) external view returns (uint256);
}

/// @title ControlEpochResolverV1_2 (Department of Jazz Standard No. 1, reference implementation, v1.2)
/// @notice Resolves who controls a token through any depth of ERC-6551 accounts, and commits to that whole control
/// path in one fingerprint. See IControlEpoch.
/// @dev v1.1 adds epoch sources: token contracts, fixed at construction, whose `ownershipEpoch(uint256)` keeps the
/// IOwnershipEpoch guarantee (counts every change of hands, never decreases) without declaring it through ERC-165.
/// Immutable collections deployed before the standard can then be guarded without being redeployed. Everything else
/// is v1 unchanged: for a token that declares its epoch, or for one that has none, v1 and v1.1 give the same fingerprint.
/// @dev v1.2 (Palisec, case 1, 11-28): when the root is a Safe, its control is more than its owners and threshold. An
/// enabled module acts as the Safe with no signatures, a guard or fallback handler changes what the Safe executes and
/// answers, and the singleton is the code it runs. v1.2's `safeSet` commits to all of them, and to the Safe 1.5 module
/// guard. Everything a Safe reports runs in its singleton's code, so the singleton is read through the proxy's own
/// `masterCopy()` (answered by the proxy, never delegated), and a Safe root is guarded only when its proxy code and its
/// singleton are on this resolver's allowlist (fixed at construction, like the walkable implementations) and every part
/// of its configuration was read. Modules also join the root's controller set; `independent()` refuses (false) whenever
/// a Safe's controller set can't be read in full or isn't from an allowlisted Safe.
/// For a root that is not a Safe, v1.2 gives exactly v1.1's fingerprint.
/// @dev Stateless after construction, no owner, no upgrade path. It walks only through accounts that the configured
/// ERC-6551 registry derives for an implementation on the constructor's allowlist, on this chain; any other contract
/// is treated as an opaque root. An opaque account-shaped root makes the result unguarded, because its control lives
/// somewhere this resolver cannot see.
contract ControlEpochResolverV1_2 is IControlEpoch, IERC165 {
    bytes32 public constant TAG = keccak256("DoJ.ControlEpoch.v1");
    bytes32 public constant AGENT_TAG = keccak256("DoJ.ControlEpoch.Agent.v1");
    bytes4 public constant ERC5008_ID = 0xce03fdab;
    uint256 public constant MAX_DEPTH = 8;
    /// Safe storage slots read through StorageAccessible.getStorageAt (Safe >= 1.1).
    bytes32 internal constant GUARD_SLOT = 0x4a204f620c8c5ccdca3fd54d003badd85ba500436a431f0cbda4f558c93c34c8; // keccak256("guard_manager.guard.address")
    bytes32 internal constant FALLBACK_SLOT = 0x6c9a6c4a39284e37ed1cf53d337577d14212a4870fb976a4366c693b939918d5; // keccak256("fallback_manager.handler.address")
    bytes32 internal constant MODULE_GUARD_SLOT = 0xb104e0b93118902c651344349b610029d694cfdec91c589c91ebafbcd0289947; // keccak256("module_manager.module_guard.address"), Safe 1.5
    address internal constant SENTINEL = address(0x1);
    uint256 public constant MAX_MODULES = 64; // a Safe with more resolves unguarded
    bytes4 internal constant MASTER_COPY = 0xa619486e; // SafeProxy answers masterCopy() itself (proxy code, not delegated)

    /// ERC-6551 account runtime code: ERC-1167 header, implementation, ERC-1167 footer, then salt, chainId,
    /// tokenContract and tokenId as 32-byte words. 173 bytes.
    uint256 internal constant ACCOUNT_CODE_LENGTH = 173;
    bytes10 internal constant PROXY_HEADER = 0x363d3d373d3d3d363d73;
    bytes15 internal constant PROXY_FOOTER = 0x5af43d82803e903d91602b57fd5bf3;

    IERC6551AccountRegistry public immutable accountRegistry;
    address public immutable agentRegistry;
    address public immutable binder;
    mapping(address implementation => bool) public walkable;
    mapping(address token => bool) public epochSource;
    /// Safe proxy runtime code hashes and Safe singletons whose answers this resolver trusts. Fixed forever.
    mapping(bytes32 codehash => bool) public safeProxy;
    mapping(address singleton => bool) public safeSingleton;

    error TooDeep();
    error UnsupportedBinding();

    /// @param accountRegistry_ The ERC-6551 registry (canonical: 0x000000006551c19487814612e58FE06813775758).
    /// @param implementations Account implementations whose control follows the ERC-6551 owner (for example
    /// Tokenbound AccountV3). Fixed forever.
    /// @param agentRegistry_ The ERC-8004 identity registry, or zero.
    /// @param binder_ The ERC-8217 binding contract (the Adapter) agents are parked in, or zero.
    /// @param epochSources Token contracts whose undeclared `ownershipEpoch(uint256)` counts every change of hands and
    /// never decreases. Fixed forever. A reader checks each one's source before trusting this resolver.
    constructor(
        address accountRegistry_,
        address[] memory implementations,
        address agentRegistry_,
        address binder_,
        address[] memory epochSources,
        bytes32[] memory safeProxyCodehashes,
        address[] memory safeSingletons
    ) {
        accountRegistry = IERC6551AccountRegistry(accountRegistry_);
        for (uint256 i; i < implementations.length; ++i) {
            walkable[implementations[i]] = true;
        }
        for (uint256 i; i < epochSources.length; ++i) {
            epochSource[epochSources[i]] = true;
        }
        for (uint256 i; i < safeProxyCodehashes.length; ++i) {
            safeProxy[safeProxyCodehashes[i]] = true;
        }
        for (uint256 i; i < safeSingletons.length; ++i) {
            safeSingleton[safeSingletons[i]] = true;
        }
        agentRegistry = agentRegistry_;
        binder = binder_;
    }

    function supportsInterface(bytes4 interfaceId) external pure returns (bool) {
        return interfaceId == type(IControlEpoch).interfaceId || interfaceId == type(IERC165).interfaceId;
    }

    /// @inheritdoc IControlEpoch
    function controlOf(address token, uint256 tokenId) public view returns (Control memory) {
        return _control(keccak256(abi.encode(TAG, block.chainid)), token, tokenId);
    }

    /// @inheritdoc IControlEpoch
    function controlOfAgent(uint256 agentId) external view returns (Control memory) {
        if (binder != address(0) && IERC721(agentRegistry).ownerOf(agentId) == binder) {
            IERC8217Bindings.Binding memory b = IERC8217Bindings(binder).bindingOf(agentId);
            if (b.standard != IERC8217Bindings.Standard.ERC721) revert UnsupportedBinding();
            bytes32 start = keccak256(
                abi.encode(
                    AGENT_TAG, block.chainid, agentRegistry, agentId, binder, IERC8217Bindings(binder).bindingHashOf(agentId)
                )
            );
            return _control(start, b.boundAddress, b.tokenId);
        }
        return controlOf(agentRegistry, agentId);
    }

    /// @inheritdoc IControlEpoch
    function rootOf(address account) public view returns (address root) {
        root = account;
        for (uint256 depth;;) {
            (bool ok, address t, uint256 id) = _accountToken(root);
            if (!ok) return root;
            if (++depth > MAX_DEPTH) revert TooDeep();
            root = IERC721(t).ownerOf(id);
        }
    }

    /// @inheritdoc IControlEpoch
    function independent(address evaluator, address token, uint256 tokenId) external view returns (bool) {
        (address[] memory a, bool fullA) = _controllers(controlOf(token, tokenId).root);
        (bool okE, address rootE) = _tryRoot(evaluator); // an evaluator path that can't resolve is never independent
        if (!okE) return false;
        (address[] memory b, bool fullB) = _controllers(rootE);
        if (!fullA || !fullB) return false; // a controller set that can't be read in full is never called independent
        // Both sides at the same control level (Codex 11-28): every controller, and the evaluator itself, counts as
        // its own address AND as the root it resolves to through walkable ERC-6551 accounts. A Safe owner or module
        // that is a token-bound account is then caught whether the evaluator names the account or its holder.
        address[] memory b0 = new address[](b.length + 1);
        for (uint256 i; i < b.length; ++i) b0[i] = b[i];
        b0[b.length] = evaluator;
        (a, fullA) = _withRoots(a);
        (b, fullB) = _withRoots(b0);
        if (!fullA || !fullB) return false;
        for (uint256 i; i < a.length; ++i) {
            for (uint256 j; j < b.length; ++j) {
                if (a[i] == b[j]) return false;
            }
        }
        return true;
    }

    function _control(bytes32 h, address token, uint256 tokenId) internal view returns (Control memory c) {
        (uint256 epoch, bool guarded) = _epochOf(token, tokenId);
        h = keccak256(abi.encode(h, token, tokenId, epoch, guarded));
        address owner = IERC721(token).ownerOf(tokenId);
        uint8 depth;
        while (true) {
            (bool ok, address t, uint256 id) = _accountToken(owner);
            if (!ok) break;
            if (++depth > MAX_DEPTH) revert TooDeep();
            (uint256 e, bool g) = _epochOf(t, id);
            h = keccak256(abi.encode(h, owner, t, id, e, g));
            guarded = guarded && g;
            owner = IERC721(t).ownerOf(id);
        }
        c.root = owner;
        c.depth = depth;
        (bytes32 safeSet, bool readable) = _safeSet(owner);
        c.guarded = guarded && !_accountShaped(owner) && readable;
        c.fingerprint = keccak256(abi.encode(h, owner, _codeOf(owner), safeSet));
    }

    /// @dev A token's ownership epoch: IOwnershipEpoch (declared, or a named epoch source), then ERC-5008. Neither
    /// means unguarded.
    function _epochOf(address token, uint256 tokenId) internal view returns (uint256, bool) {
        if (epochSource[token] || _supports(token, type(IOwnershipEpoch).interfaceId)) {
            return (IOwnershipEpoch(token).ownershipEpoch(tokenId), true);
        }
        if (_supports(token, ERC5008_ID)) return (IERC5008(token).nonce(tokenId), true);
        return (0, false);
    }

    function _supports(address target, bytes4 id) internal view returns (bool) {
        if (target.code.length == 0) return false;
        (bool ok, bytes memory ret) =
            target.staticcall{gas: 30_000}(abi.encodeCall(IERC165.supportsInterface, (id)));
        return ok && ret.length >= 32 && abi.decode(ret, (bool));
    }

    /// @dev The token behind `a` when `a` is a walkable ERC-6551 account on this chain: its code is the ERC-6551
    /// layout, its implementation is allowlisted, and the registry derives exactly this address for it.
    function _accountToken(address a) internal view returns (bool ok, address tokenContract, uint256 tokenId) {
        (bool shaped, address impl, bytes32 salt, uint256 chainId, address t, uint256 id) = _readAccount(a);
        if (!shaped || !walkable[impl] || chainId != block.chainid) return (false, address(0), 0);
        if (accountRegistry.account(impl, salt, chainId, t, id) != a) return (false, address(0), 0);
        return (true, t, id);
    }

    function _accountShaped(address a) internal view returns (bool shaped) {
        (shaped,,,,,) = _readAccount(a);
    }

    function _readAccount(address a)
        internal
        view
        returns (bool shaped, address impl, bytes32 salt, uint256 chainId, address t, uint256 id)
    {
        if (a.code.length != ACCOUNT_CODE_LENGTH) return (false, address(0), 0, 0, address(0), 0);
        bytes memory code = new bytes(ACCOUNT_CODE_LENGTH);
        bytes32 w0;
        bytes32 w30;
        uint256 tokenWord;
        assembly {
            extcodecopy(a, add(code, 32), 0, ACCOUNT_CODE_LENGTH)
            w0 := mload(add(code, 32))
            impl := shr(96, mload(add(code, 42)))
            w30 := mload(add(code, 62))
            salt := mload(add(code, 77))
            chainId := mload(add(code, 109))
            tokenWord := mload(add(code, 141))
            id := mload(add(code, 173))
        }
        if (bytes10(w0) != PROXY_HEADER || bytes15(w30) != PROXY_FOOTER || tokenWord >> 160 != 0) {
            return (false, address(0), 0, 0, address(0), 0);
        }
        return (true, impl, salt, chainId, address(uint160(tokenWord)), id);
    }

    /// @dev The root's code commitment: zero for an address without code (so balance and nonce never matter),
    /// otherwise its code hash, which changes with an EIP-7702 re-delegation.
    function _codeOf(address root) internal view returns (bytes32) {
        return root.code.length == 0 ? bytes32(0) : root.codehash;
    }

    /// @dev A Safe root's commitment: the threshold, the owners, the singleton (from the proxy's own masterCopy()),
    /// every enabled module, the transaction guard, the fallback handler and the module guard. A root is a Safe when it
    /// answers Safe's `getThreshold()` and `getOwners()`, OR when its code is an allowlisted Safe proxy (Codex 11-28: an
    /// allowlisted proxy whose getters fail is still a Safe, never an ordinary root). `readable` is false unless the owners
    /// were read, the proxy code and the singleton are allowlisted, and every other part was read with the exact ABI
    /// shape; the caller then makes the result unguarded. A malformed answer reads as unreadable, never as a revert.
    /// Not a Safe: zero and readable (v1.1's encoding).
    function _safeSet(address root) internal view returns (bytes32 set, bool readable) {
        (bool ok, uint256 threshold, address[] memory owners) = _safe(root);
        if (!ok && !_knownProxy(root)) return (bytes32(0), true);
        (bool trusted, address singleton) = _trustedSafe(root);
        (bool okModules, address[] memory modules) = _modules(root);
        (bool okSlots, bytes32[3] memory slots) = _slots(root);
        readable = ok && trusted && okModules && okSlots;
        set = keccak256(abi.encode(threshold, owners, trusted, singleton, okModules, modules, okSlots, slots));
    }

    /// @dev True when the root's code is an allowlisted Safe proxy runtime.
    function _knownProxy(address root) internal view returns (bool) {
        return root.code.length != 0 && safeProxy[root.codehash];
    }

    /// @dev The singleton as the proxy itself reports it (SafeProxy answers masterCopy() without delegating), and
    /// whether both the proxy code and that singleton are on the allowlist.
    function _trustedSafe(address root) internal view returns (bool trusted, address singleton) {
        (bool ok, bytes memory r) = root.staticcall{gas: 30_000}(abi.encodeWithSelector(MASTER_COPY));
        if (!ok || r.length != 32 || _w(r, 0) >> 160 != 0) return (false, address(0));
        singleton = address(uint160(_w(r, 0)));
        trusted = safeProxy[root.codehash] && safeSingleton[singleton];
    }

    /// @dev Every enabled module in one getModulesPaginated(SENTINEL, MAX_MODULES + 1) call. With at most MAX_MODULES
    /// enabled, Safe 1.3.0 and 1.4.x both return all of them with `next == SENTINEL`, so no version's cursor rule
    /// matters (1.3.0's `next` is the first module not returned, 1.4.x's the last one returned); more is incomplete.
    /// The answer must be exactly (address[] offset 64, next, length, elements), every address clean.
    function _modules(address root) internal view returns (bool ok, address[] memory modules) {
        (bool okCall, bytes memory r) =
            root.staticcall{gas: 400_000}(abi.encodeWithSelector(0xcc2f8452, SENTINEL, MAX_MODULES + 1));
        if (!okCall || r.length < 96 || _w(r, 0) != 64 || _w(r, 1) >> 160 != 0) return (false, modules);
        uint256 n = _w(r, 2);
        if (n > MAX_MODULES + 1 || r.length != 96 + 32 * n) return (false, modules);
        modules = new address[](n);
        for (uint256 i; i < n; ++i) {
            uint256 m = _w(r, 3 + i);
            if (m >> 160 != 0) return (false, new address[](0));
            modules[i] = address(uint160(m));
        }
        ok = n <= MAX_MODULES && address(uint160(_w(r, 1))) == SENTINEL;
    }

    /// @dev The guard, fallback handler and module guard words, through getStorageAt(slot, 1). Trusted only with an
    /// allowlisted singleton (it answers the call). Each answer must be exactly bytes(32): offset 32, length 32, one word.
    function _slots(address root) internal view returns (bool ok, bytes32[3] memory words) {
        bytes32[3] memory at = [GUARD_SLOT, FALLBACK_SLOT, MODULE_GUARD_SLOT];
        for (uint256 i; i < 3; ++i) {
            (bool okCall, bytes memory r) =
                root.staticcall{gas: 50_000}(abi.encodeWithSelector(0x5624b25b, uint256(at[i]), uint256(1)));
            if (!okCall || r.length != 96 || _w(r, 0) != 32 || _w(r, 1) != 32) return (false, words);
            words[i] = bytes32(_w(r, 2));
        }
        return (true, words);
    }

    /// @dev The root, its Safe owners and its enabled modules (a module acts as the Safe without signatures). `full` is
    /// false for a Safe whose owners or modules can't be read in full, or that isn't an allowlisted Safe (its lists can't
    /// be trusted); an allowlisted proxy whose getters fail is a Safe here too.
    function _controllers(address root) internal view returns (address[] memory set, bool full) {
        (bool ok,, address[] memory owners) = _safe(root);
        address[] memory modules;
        full = true;
        if (ok || _knownProxy(root)) {
            bool okModules;
            (okModules, modules) = _modules(root);
            (bool trusted,) = _trustedSafe(root);
            full = ok && okModules && trusted;
        }
        set = new address[](1 + owners.length + modules.length);
        set[0] = root;
        for (uint256 i; i < owners.length; ++i) set[1 + i] = owners[i];
        for (uint256 i; i < modules.length; ++i) set[1 + owners.length + i] = modules[i];
    }

    /// @dev Safe's getThreshold() (one word) and getOwners() (exactly: offset 32, length, clean addresses). Anything else
    /// is "not read" (ok false), never a revert.
    function _safe(address root) internal view returns (bool ok, uint256 threshold, address[] memory owners) {
        if (root.code.length == 0) return (false, 0, owners);
        (bool ok1, bytes memory r1) = root.staticcall{gas: 50_000}(abi.encodeWithSelector(0xe75235b8));
        if (!ok1 || r1.length != 32) return (false, 0, owners);
        (bool ok2, bytes memory r2) = root.staticcall{gas: 200_000}(abi.encodeWithSelector(0xa0e67e2b));
        if (!ok2 || r2.length < 64 || _w(r2, 0) != 32) return (false, 0, owners);
        uint256 n = _w(r2, 1);
        if (n == 0 || n > (r2.length - 64) / 32 || r2.length != 64 + 32 * n) return (false, 0, owners);
        address[] memory list = new address[](n);
        for (uint256 i; i < n; ++i) {
            uint256 a = _w(r2, 2 + i);
            if (a >> 160 != 0) return (false, 0, owners);
            list[i] = address(uint160(a));
        }
        return (true, _w(r1, 0), list);
    }

    /// @dev Each address, then the root each resolves to through walkable ERC-6551 accounts. `ok` is false when a path
    /// can't be resolved (too deep, or a token that won't name its owner): then nothing is called independent.
    function _withRoots(address[] memory list) internal view returns (address[] memory out, bool ok) {
        out = new address[](list.length * 2);
        for (uint256 i; i < list.length; ++i) {
            (bool okRoot, address r) = _tryRoot(list[i]);
            if (!okRoot) return (out, false);
            out[2 * i] = list[i];
            out[2 * i + 1] = r;
        }
        return (out, true);
    }

    /// @dev rootOf without reverting: false when the walk is too deep, a token's ownerOf fails, or the path ends at an
    /// ERC-6551-shaped account that can't be walked.
    function _tryRoot(address account) internal view returns (bool ok, address root) {
        root = account;
        for (uint256 depth;;) {
            (bool isAccount, address t, uint256 id) = _accountToken(root);
            // an ERC-6551-shaped account this resolver can't walk (another chain, an unlisted implementation) hides
            // its holder: never treat it as a resolved root (Codex 11-28, round 4)
            if (!isAccount) return (!_accountShaped(root), root);
            if (++depth > MAX_DEPTH) return (false, address(0));
            try IERC721(t).ownerOf(id) returns (address o) {
                root = o;
            } catch {
                return (false, address(0));
            }
        }
    }

    /// @dev Word `i` of returned data; the caller has checked the length.
    function _w(bytes memory r, uint256 i) private pure returns (uint256 v) {
        assembly ("memory-safe") {
            v := mload(add(add(r, 32), mul(i, 32)))
        }
    }
}
