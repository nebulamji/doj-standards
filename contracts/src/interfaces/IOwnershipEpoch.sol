// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

/// @notice A token that counts every change of hands. The counter never decreases and never resets,
/// so a signature bound to one epoch can never become valid again after the token moves.
interface IOwnershipEpoch {
    /// @dev Emitted on every mint and transfer, including a transfer to the current owner.
    event OwnershipEpochAdvanced(uint256 indexed tokenId, uint256 epoch, address indexed from, address indexed to);

    /// @notice Current epoch of `tokenId`. Reverts for a token that does not exist.
    function ownershipEpoch(uint256 tokenId) external view returns (uint256);
}
