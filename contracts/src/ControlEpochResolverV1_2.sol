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
/// answers, and the singleton (slot 0) is the code it runs. v1.2's `safeSet` commits to all of them, and to the Safe 1.5
/// module guard; when a root answers like a Safe but any of them can't be read, the result is unguarded (fail closed).
/// Modules also join the root's controller set, so a module is never an independent evaluator of its own Safe.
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
    bytes32 internal constant SINGLETON_SLOT = bytes32(0);
    bytes32 internal constant GUARD_SLOT = 0x4a204f620c8c5ccdca3fd54d003badd85ba500436a431f0cbda4f558c93c34c8; // keccak256("guard_manager.guard.address")
    bytes32 internal constant FALLBACK_SLOT = 0x6c9a6c4a39284e37ed1cf53d337577d14212a4870fb976a4366c693b939918d5; // keccak256("fallback_manager.handler.address")
    bytes32 internal constant MODULE_GUARD_SLOT = 0xb104e0b93118902c651344349b610029d694cfdec91c589c91ebafbcd0289947; // keccak256("module_manager.module_guard.address"), Safe 1.5
    address internal constant SENTINEL = address(0x1);
    uint256 internal constant MODULE_PAGE = 16;
    uint256 internal constant MAX_MODULE_PAGES = 4; // 64 modules; a Safe with more resolves unguarded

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
        address[] memory epochSources
    ) {
        accountRegistry = IERC6551AccountRegistry(accountRegistry_);
        for (uint256 i; i < implementations.length; ++i) {
            walkable[implementations[i]] = true;
        }
        for (uint256 i; i < epochSources.length; ++i) {
            epochSource[epochSources[i]] = true;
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
        address[] memory a = _controllers(controlOf(token, tokenId).root);
        address[] memory b = _controllers(rootOf(evaluator));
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

    /// @dev When the root answers Safe's `getThreshold()` and `getOwners()`: a commitment to the threshold, the owners,
    /// every enabled module, the singleton, the transaction guard, the fallback handler and the module guard. Then
    /// `readable` is false when any of those could not be read (the caller makes the result unguarded). Otherwise zero,
    /// and readable (not a Safe: v1.1's encoding).
    function _safeSet(address root) internal view returns (bytes32 set, bool readable) {
        (bool ok, uint256 threshold, address[] memory owners) = _safe(root);
        if (!ok) return (bytes32(0), true);
        (bool okModules, address[] memory modules) = _modules(root);
        (bool okSlots, bytes32[4] memory slots) = _slots(root);
        readable = okModules && okSlots;
        set = keccak256(abi.encode(threshold, owners, okModules, modules, okSlots, slots));
    }

    /// @dev Every enabled module, through getModulesPaginated(SENTINEL, …), up to MAX_MODULE_PAGES pages.
    function _modules(address root) internal view returns (bool ok, address[] memory all) {
        address start = SENTINEL;
        all = new address[](0);
        for (uint256 p; p < MAX_MODULE_PAGES; ++p) {
            (bool okCall, bytes memory r) =
                root.staticcall{gas: 200_000}(abi.encodeWithSelector(0xcc2f8452, start, MODULE_PAGE));
            if (!okCall || r.length < 96) return (false, all); // offset, next, length: 96 bytes for an empty page
            (address[] memory page, address next) = abi.decode(r, (address[], address));
            if (page.length > MODULE_PAGE) return (false, all);
            address[] memory grown = new address[](all.length + page.length);
            for (uint256 i; i < all.length; ++i) grown[i] = all[i];
            for (uint256 i; i < page.length; ++i) grown[all.length + i] = page[i];
            all = grown;
            if (next == SENTINEL || next == address(0) || page.length == 0) return (true, all);
            start = next;
        }
        return (false, all); // more modules than this resolver commits to
    }

    /// @dev The singleton, guard, fallback handler and module guard words, through getStorageAt(slot, 1).
    function _slots(address root) internal view returns (bool ok, bytes32[4] memory words) {
        bytes32[4] memory at = [SINGLETON_SLOT, GUARD_SLOT, FALLBACK_SLOT, MODULE_GUARD_SLOT];
        for (uint256 i; i < 4; ++i) {
            (bool okCall, bytes memory r) =
                root.staticcall{gas: 50_000}(abi.encodeWithSelector(0x5624b25b, uint256(at[i]), uint256(1)));
            if (!okCall || r.length < 96) return (false, words);
            bytes memory word = abi.decode(r, (bytes));
            if (word.length != 32) return (false, words);
            words[i] = abi.decode(word, (bytes32));
        }
        return (true, words);
    }

    /// @dev The root, its Safe owners and its enabled modules (a module acts as the Safe without signatures).
    function _controllers(address root) internal view returns (address[] memory set) {
        (bool ok,, address[] memory owners) = _safe(root);
        address[] memory modules;
        if (ok) (, modules) = _modules(root);
        set = new address[](1 + owners.length + modules.length);
        set[0] = root;
        for (uint256 i; i < owners.length; ++i) set[1 + i] = owners[i];
        for (uint256 i; i < modules.length; ++i) set[1 + owners.length + i] = modules[i];
    }

    function _safe(address root) internal view returns (bool ok, uint256 threshold, address[] memory owners) {
        if (root.code.length == 0) return (false, 0, owners);
        (bool ok1, bytes memory r1) = root.staticcall{gas: 50_000}(abi.encodeWithSelector(0xe75235b8));
        if (!ok1 || r1.length != 32) return (false, 0, owners);
        (bool ok2, bytes memory r2) = root.staticcall{gas: 200_000}(abi.encodeWithSelector(0xa0e67e2b));
        if (!ok2 || r2.length < 64) return (false, 0, owners);
        threshold = abi.decode(r1, (uint256));
        owners = abi.decode(r2, (address[]));
        ok = owners.length != 0;
    }
}
