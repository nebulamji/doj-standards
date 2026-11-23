// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {IERC721} from "@openzeppelin/contracts/token/ERC721/IERC721.sol";
import {ERC721} from "@openzeppelin/contracts/token/ERC721/ERC721.sol";
import {IERC721Receiver} from "@openzeppelin/contracts/token/ERC721/IERC721Receiver.sol";
import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";

/// @dev The ERC-6551 registry's account derivation and creation, byte for byte: the same init code and CREATE2 salt
/// as the canonical registry, deployed at a test address.
contract Mini6551Registry {
    function account(address impl, bytes32 salt, uint256 chainId, address tokenContract, uint256 tokenId)
        public
        view
        returns (address)
    {
        bytes32 h = keccak256(initCode(impl, salt, chainId, tokenContract, tokenId));
        return address(uint160(uint256(keccak256(abi.encodePacked(bytes1(0xff), address(this), salt, h)))));
    }

    function createAccount(address impl, bytes32 salt, uint256 chainId, address tokenContract, uint256 tokenId)
        external
        returns (address a)
    {
        address predicted = account(impl, salt, chainId, tokenContract, tokenId);
        if (predicted.code.length != 0) return predicted;
        bytes memory code = initCode(impl, salt, chainId, tokenContract, tokenId);
        assembly {
            a := create2(0, add(code, 32), mload(code), salt)
        }
        require(a == predicted, "create2");
    }

    function initCode(address impl, bytes32 salt, uint256 chainId, address tokenContract, uint256 tokenId)
        public
        pure
        returns (bytes memory)
    {
        return abi.encodePacked(
            hex"3d60ad80600a3d3981f3",
            hex"363d3d373d3d3d363d73",
            impl,
            hex"5af43d82803e903d91602b57fd5bf3",
            abi.encode(salt, chainId, tokenContract, tokenId)
        );
    }
}

/// @dev Deploys account-shaped code without the registry: same bytes, an address the registry would not derive.
contract RawAccountDeployer {
    function deploy(bytes memory code) external returns (address a) {
        assembly {
            a := create(0, add(code, 32), mload(code))
        }
        require(a != address(0), "create");
    }
}

/// @dev An account implementation with Tokenbound AccountV3's control rules for this purpose: the direct owner, the
/// root owner of the account tree, or a caller the root owner permissioned may execute and sign; permissions are
/// keyed by the root owner and never cleared.
contract MiniAccount is IERC721Receiver {
    mapping(address root => mapping(address caller => bool)) public permissions;

    receive() external payable {}

    function token() public view returns (uint256 chainId, address tokenContract, uint256 tokenId) {
        bytes memory footer = new bytes(0x60);
        assembly {
            extcodecopy(address(), add(footer, 0x20), 0x4d, 0x60)
        }
        return abi.decode(footer, (uint256, address, uint256));
    }

    function owner() public view returns (address) {
        (uint256 c, address t, uint256 id) = token();
        if (c != block.chainid) return address(0);
        return IERC721(t).ownerOf(id);
    }

    function rootOwner() public view returns (address o) {
        o = owner();
        for (uint256 i; i < 16; ++i) {
            if (o.code.length != 173) return o;
            (bool ok, bytes memory r) = o.staticcall(abi.encodeWithSignature("token()"));
            if (!ok) return o;
            (, address t, uint256 id) = abi.decode(r, (uint256, address, uint256));
            o = IERC721(t).ownerOf(id);
        }
    }

    function setPermissions(address[] calldata callers, bool[] calldata allow) external {
        address r = rootOwner();
        require(msg.sender == r, "NotAuthorized");
        for (uint256 i; i < callers.length; ++i) {
            permissions[r][callers[i]] = allow[i];
        }
    }

    function valid(address who) public view returns (bool) {
        if (who == owner()) return true;
        address r = rootOwner();
        return who == r || permissions[r][who];
    }

    function execute(address to, uint256 value, bytes calldata data, uint8 operation)
        external
        payable
        returns (bytes memory ret)
    {
        require(operation == 0 && valid(msg.sender), "NotAuthorized");
        bool ok;
        (ok, ret) = to.call{value: value}(data);
        if (!ok) {
            assembly {
                revert(add(ret, 32), mload(ret))
            }
        }
    }

    function isValidSignature(bytes32 hash, bytes calldata sig) external view returns (bytes4) {
        (address s, ECDSA.RecoverError e,) = ECDSA.tryRecover(hash, sig);
        return e == ECDSA.RecoverError.NoError && valid(s) ? bytes4(0x1626ba7e) : bytes4(0xffffffff);
    }

    function onERC721Received(address, address, uint256, bytes calldata) external pure returns (bytes4) {
        return IERC721Receiver.onERC721Received.selector;
    }
}

/// @dev ERC-5008 (NFT Nonce): the nonce moves on every transfer.
contract Nonce5008NFT is ERC721 {
    mapping(uint256 => uint256) public nonce;

    constructor() ERC721("Nonce", "NONCE") {}

    function mint(address to, uint256 id) external {
        _mint(to, id);
    }

    function supportsInterface(bytes4 id) public view override returns (bool) {
        return id == 0xce03fdab || super.supportsInterface(id);
    }

    function _update(address to, uint256 tokenId, address auth) internal override returns (address from) {
        from = super._update(to, tokenId, auth);
        ++nonce[tokenId];
    }
}

/// @dev Safe's read surface and its contract-signature rule, reduced: any one owner's ECDSA signature.
contract MiniSafe is IERC721Receiver {
    address[] internal owners_;
    uint256 public threshold = 1;

    constructor(address[] memory o) {
        owners_ = o;
    }

    function getOwners() external view returns (address[] memory) {
        return owners_;
    }

    function getThreshold() external view returns (uint256) {
        return threshold;
    }

    function rotate(address[] memory o) external {
        owners_ = o;
    }

    function isValidSignature(bytes32 hash, bytes calldata sig) external view returns (bytes4) {
        (address s, ECDSA.RecoverError e,) = ECDSA.tryRecover(hash, sig);
        if (e != ECDSA.RecoverError.NoError) return 0xffffffff;
        for (uint256 i; i < owners_.length; ++i) {
            if (owners_[i] == s) return 0x1626ba7e;
        }
        return 0xffffffff;
    }

    function call(address target, bytes calldata data) external returns (bytes memory ret) {
        bool ok;
        (ok, ret) = target.call(data);
        require(ok, "call");
    }

    function onERC721Received(address, address, uint256, bytes calldata) external pure returns (bytes4) {
        return IERC721Receiver.onERC721Received.selector;
    }
}

/// @dev A token that answers ownerOf and returns empty success for anything else (no ERC-165).
contract SilentNFT {
    mapping(uint256 => address) public ownerOf;

    function set(uint256 id, address o) external {
        ownerOf[id] = o;
    }

    fallback() external {}
}

/// @dev A contract holder whose fallback returns empty success.
contract SilentWallet {
    fallback() external {}
}

/// @dev Answers getThreshold like a Safe, and nothing useful for getOwners.
contract HalfSafe {
    function getThreshold() external pure returns (uint256) {
        return 1;
    }

    fallback() external {}
}

/// @dev Answers getOwners like a Safe, but getThreshold returns nothing (falls through to an empty fallback).
contract OwnersOnly {
    function getOwners() external pure returns (address[] memory o) {
        o = new address[](1);
        o[0] = address(0xB0B);
    }

    fallback() external {}
}
