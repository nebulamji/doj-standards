// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {ERC721} from "@openzeppelin/contracts/token/ERC721/ERC721.sol";
import {Base64} from "@openzeppelin/contracts/utils/Base64.sol";
import {Strings} from "@openzeppelin/contracts/utils/Strings.sol";
import {IOwnershipEpoch} from "./interfaces/IOwnershipEpoch.sol";

/// @title TestAgentToken
/// @notice A free, no-value testnet ERC-721 whose only purpose is to own an ERC-8004 agent identity
/// and to count changes of hands. No price, no sale, no burn, no owner, no upgrade path.
/// @dev Every mint and every transfer advances the token's ownership epoch, including a transfer
/// to the address that already holds it. Burning is disabled so a token id can never be re-minted
/// with a reset counter.
contract TestAgentToken is ERC721, IOwnershipEpoch {
    uint256 public constant MAX_MINTS_PER_ADDRESS = 3;

    uint256 public totalMinted;
    mapping(address account => uint256) public mintedBy;
    mapping(uint256 tokenId => uint256) private _epochs;

    error MintLimitReached();
    error BurnDisabled();

    constructor() ERC721("NFT Agent Test Token (Sepolia, no value)", "NATT") {}

    /// @notice Mint the next token to the caller. Free; at most three per address.
    function mint() external returns (uint256 tokenId) {
        if (mintedBy[msg.sender] >= MAX_MINTS_PER_ADDRESS) revert MintLimitReached();
        unchecked {
            ++mintedBy[msg.sender];
            tokenId = ++totalMinted;
        }
        _mint(msg.sender, tokenId);
    }

    /// @inheritdoc IOwnershipEpoch
    function ownershipEpoch(uint256 tokenId) external view returns (uint256) {
        _requireOwned(tokenId);
        return _epochs[tokenId];
    }

    function supportsInterface(bytes4 interfaceId) public view override returns (bool) {
        return interfaceId == type(IOwnershipEpoch).interfaceId || super.supportsInterface(interfaceId);
    }

    function tokenURI(uint256 tokenId) public view override returns (string memory) {
        _requireOwned(tokenId);
        string memory id = Strings.toString(tokenId);
        string memory epoch = Strings.toString(_epochs[tokenId]);
        string memory svg = string.concat(
            "<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 320 320'>",
            "<rect width='320' height='320' fill='#0b0d10'/>",
            "<text x='24' y='56' fill='#e8e6e1' font-family='monospace' font-size='22'>TEST AGENT #",
            id,
            "</text><text x='24' y='96' fill='#9aa4ad' font-family='monospace' font-size='14'>ownership epoch ",
            epoch,
            "</text><text x='24' y='292' fill='#d4a017' font-family='monospace' font-size='13'>SEPOLIA TESTNET - NO VALUE</text></svg>"
        );
        bytes memory json = abi.encodePacked(
            '{"name":"Test Agent #',
            id,
            '","description":"Free testnet token that owns an ERC-8004 agent identity. No value, no sale.",',
            '"attributes":[{"trait_type":"ownership epoch","value":',
            epoch,
            '}],"image":"data:image/svg+xml;base64,',
            Base64.encode(bytes(svg)),
            '"}'
        );
        return string.concat("data:application/json;base64,", Base64.encode(json));
    }

    function _update(address to, uint256 tokenId, address auth) internal override returns (address from) {
        if (to == address(0)) revert BurnDisabled();
        from = super._update(to, tokenId, auth);
        uint256 epoch;
        unchecked {
            epoch = ++_epochs[tokenId];
        }
        emit OwnershipEpochAdvanced(tokenId, epoch, from, to);
    }
}
