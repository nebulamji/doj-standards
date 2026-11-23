// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {ERC721} from "@openzeppelin/contracts/token/ERC721/ERC721.sol";
import {IERC721Receiver} from "@openzeppelin/contracts/token/ERC721/IERC721Receiver.sol";
import {IERC1271} from "@openzeppelin/contracts/interfaces/IERC1271.sol";
import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import {IERC8217Bindings} from "../../src/interfaces/IERC8217Bindings.sol";

/// @dev Stores bindings the way the deployed Adapter does; used only by unit tests.
/// The fork tests run against the real Sepolia Adapter instead.
contract MockAdapter {
    mapping(uint256 => IERC8217Bindings.Binding) internal _bindings;

    error UnknownAgent(uint256 agentId);

    function bind(uint256 agentId, IERC8217Bindings.Standard standard, address boundAddress, uint256 tokenId)
        external
    {
        _bindings[agentId] = IERC8217Bindings.Binding(standard, boundAddress, tokenId);
    }

    function bindingOf(uint256 agentId) external view returns (IERC8217Bindings.Binding memory b) {
        b = _bindings[agentId];
        if (b.boundAddress == address(0)) revert UnknownAgent(agentId);
    }
}

/// @dev An ERC-721 without an ownership epoch, to prove the gate refuses to guess.
contract PlainNFT is ERC721 {
    constructor() ERC721("Plain", "PLN") {}

    function mint(address to, uint256 id) external {
        _mint(to, id);
    }
}

/// @dev Exposes an `ownershipEpoch` that never changes but does not declare IOwnershipEpoch.
/// The gate must not trust an epoch the token never committed to.
contract UndeclaredEpochNFT is ERC721 {
    constructor() ERC721("Undeclared", "UND") {}

    function mint(address to, uint256 id) external {
        _mint(to, id);
    }

    function ownershipEpoch(uint256) external pure returns (uint256) {
        return 1;
    }
}

/// @dev A one-owner contract wallet that holds NFTs and answers ERC-1271 for its owner's key.
contract MockWallet is IERC1271, IERC721Receiver {
    address public owner;

    constructor(address owner_) {
        owner = owner_;
    }

    function setOwner(address next) external {
        require(msg.sender == owner, "not owner");
        owner = next;
    }

    function call(address target, bytes calldata data) external returns (bytes memory) {
        require(msg.sender == owner, "not owner");
        (bool ok, bytes memory ret) = target.call(data);
        require(ok, "call failed");
        return ret;
    }

    function isValidSignature(bytes32 hash, bytes calldata signature) external view returns (bytes4) {
        (address recovered, ECDSA.RecoverError err,) = ECDSA.tryRecover(hash, signature);
        return err == ECDSA.RecoverError.NoError && recovered == owner ? IERC1271.isValidSignature.selector : bytes4(0);
    }

    function onERC721Received(address, address, uint256, bytes calldata) external pure returns (bytes4) {
        return IERC721Receiver.onERC721Received.selector;
    }
}
