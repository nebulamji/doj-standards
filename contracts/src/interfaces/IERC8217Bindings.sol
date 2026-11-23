// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

/// @notice The read surface of an ERC-8217 binding contract, matching the deployed Unruggable
/// Adapter v0.0.17 (`unruggable-labs/adapter` src/interfaces/IERC8217.sol at 0247e98).
/// Enum order is load-bearing: it must match the deployed contract's ABI encoding.
interface IERC8217Bindings {
    enum Standard {
        ERC721,
        ERC1155,
        ERC6909,
        ERC1155F,
        ERC6909F,
        ACCOUNT,
        CONTRACT_OWNABLE,
        CONTRACT_ADMIN
    }

    struct Binding {
        Standard standard;
        address boundAddress;
        uint256 tokenId;
    }

    /// @dev Reverts with UnknownAgent for an agent this adapter never bound.
    function bindingOf(uint256 agentId) external view returns (Binding memory);

    function bindingHashOf(uint256 agentId) external view returns (bytes32);

    function isController(uint256 agentId, address account) external view returns (bool);

    function register(Standard standard, address boundAddress, uint256 tokenId, string calldata agentURI)
        external
        returns (uint256 agentId);
}
