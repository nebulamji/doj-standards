// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

/// @title IControlEpoch (Department of Jazz Standard No. 1, reference interface)
/// @notice Who really controls a token, and since when. A token can be held by an ERC-6551 account that is itself
/// owned by another token, so the party in control is the root of an ownership path, not the direct owner. A
/// control fingerprint commits to that whole path: every token on it, each token's ownership epoch (ERC-5008 or
/// IOwnershipEpoch), the root, the root's code (an EIP-7702 delegation) and, when the root is a Safe, its owners and
/// threshold. Any change of control anywhere on the path, including an ancestor that leaves and comes back, gives a
/// new fingerprint, so anything bound to the old one (a grant, a session, a receipt) stays dead.
interface IControlEpoch {
    struct Control {
        /// The party in control: the first owner on the path that is not a walkable ERC-6551 account.
        address root;
        /// Commitment to the full control path (see the standard for the exact encoding).
        bytes32 fingerprint;
        /// Number of ERC-6551 account hops between the token and the root.
        uint8 depth;
        /// True only when every token on the path reports an ownership epoch. An unguarded path can return to an
        /// earlier fingerprint after a round trip, so consumers binding authority to it SHOULD refuse it.
        bool guarded;
    }

    /// @notice The control of `tokenId` of ERC-721 `token` on this chain.
    function controlOf(address token, uint256 tokenId) external view returns (Control memory);

    /// @notice The control of an ERC-8004 agent, following an ERC-8217 binding when the agent is bound to a token.
    function controlOfAgent(uint256 agentId) external view returns (Control memory);

    /// @notice The root controller of an address: itself, unless it is a walkable ERC-6551 account.
    function rootOf(address account) external view returns (address);

    /// @notice True when `evaluator` shares no controller with the token: neither root is the other's, and neither is
    /// an owner of the other's Safe. Necessary for independent evaluation, not sufficient (it cannot see sybils).
    function independent(address evaluator, address token, uint256 tokenId) external view returns (bool);
}
