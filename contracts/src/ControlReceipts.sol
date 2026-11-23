// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {EIP712} from "@openzeppelin/contracts/utils/cryptography/EIP712.sol";
import {SignatureChecker} from "@openzeppelin/contracts/utils/cryptography/SignatureChecker.sol";
import {IControlEpoch} from "./interfaces/IControlEpoch.sol";

/// @title ControlReceipts (Department of Jazz Standard No. 1, the record rule)
/// @notice A book of checked work receipts for NFT agents, each attributed to the control under which the work was
/// done. Three rules:
/// - **Attribution.** A receipt names the agent's control fingerprint, and is only accepted while that is still the
///   current one, so work can't be backfilled into a period the producer no longer controls. Counts are kept per
///   fingerprint, so a reader can tell the record earned under the current control from the record it inherited.
/// - **Independence.** The evaluator must share no controller with the agent: not its root, not anything inside the
///   same ownership tree, not an owner of the same Safe. An address check alone passes a sub-agent the producer owns.
/// - **One receipt per piece of work.** A work digest is recorded once per agent, whatever the verdict.
/// @dev Holds no funds, has no owner and no upgrade path.
contract ControlReceipts is EIP712 {
    struct Claim {
        address token;
        uint256 tokenId;
        bytes32 control;
        bytes32 workDigest;
        bytes32 jobRef;
        uint64 expires;
    }

    struct Verdict {
        bytes32 claimHash;
        address evaluator;
        uint8 verdict; // 1 = accepted, 2 = rejected
        bytes32 evidence;
    }

    uint8 public constant ACCEPTED = 1;
    uint8 public constant REJECTED = 2;

    bytes32 public constant CLAIM_TYPEHASH = keccak256(
        "Claim(address token,uint256 tokenId,bytes32 control,bytes32 workDigest,bytes32 jobRef,uint64 expires)"
    );
    bytes32 public constant VERDICT_TYPEHASH =
        keccak256("Verdict(bytes32 claimHash,address evaluator,uint8 verdict,bytes32 evidence)");

    IControlEpoch public immutable resolver;

    mapping(address token => mapping(uint256 tokenId => mapping(bytes32 workDigest => bool))) public recorded;
    mapping(bytes32 control => uint256) public acceptedUnder;
    mapping(bytes32 control => uint256) public rejectedUnder;

    event Receipt(
        bytes32 indexed claimHash,
        address indexed token,
        uint256 indexed tokenId,
        bytes32 control,
        bool guarded,
        address producer,
        address evaluator,
        uint8 verdict,
        bytes32 workDigest,
        bytes32 jobRef,
        bytes32 evidence
    );

    error ClaimExpired();
    error BadVerdict();
    error ControlChanged();
    error BadProducerSignature();
    error SelfValidation();
    error BadEvaluatorSignature();
    error DuplicateWork();

    constructor(IControlEpoch resolver_) EIP712("ControlReceipts", "1") {
        resolver = resolver_;
    }

    function hashClaim(Claim calldata c) public view returns (bytes32) {
        return _hashTypedDataV4(
            keccak256(abi.encode(CLAIM_TYPEHASH, c.token, c.tokenId, c.control, c.workDigest, c.jobRef, c.expires))
        );
    }

    function hashVerdict(Verdict calldata v) public view returns (bytes32) {
        return _hashTypedDataV4(keccak256(abi.encode(VERDICT_TYPEHASH, v.claimHash, v.evaluator, v.verdict, v.evidence)));
    }

    /// @notice Record one checked piece of work. Anyone may submit it; both signatures are on it.
    /// @param producerSig The current root's signature on the claim.
    /// @param evaluatorSig The evaluator's signature on the verdict.
    function record(Claim calldata c, bytes calldata producerSig, Verdict calldata v, bytes calldata evaluatorSig)
        external
        returns (bytes32 claimHash)
    {
        if (block.timestamp > c.expires) revert ClaimExpired();
        claimHash = hashClaim(c);
        if (v.claimHash != claimHash || (v.verdict != ACCEPTED && v.verdict != REJECTED)) revert BadVerdict();
        IControlEpoch.Control memory ctl = resolver.controlOf(c.token, c.tokenId);
        if (ctl.fingerprint != c.control) revert ControlChanged();
        if (!SignatureChecker.isValidSignatureNow(ctl.root, claimHash, producerSig)) revert BadProducerSignature();
        if (!resolver.independent(v.evaluator, c.token, c.tokenId)) revert SelfValidation();
        if (!SignatureChecker.isValidSignatureNow(v.evaluator, hashVerdict(v), evaluatorSig)) {
            revert BadEvaluatorSignature();
        }
        if (recorded[c.token][c.tokenId][c.workDigest]) revert DuplicateWork();
        recorded[c.token][c.tokenId][c.workDigest] = true;
        if (v.verdict == ACCEPTED) ++acceptedUnder[c.control];
        else ++rejectedUnder[c.control];
        _emitReceipt(claimHash, c, v, ctl);
    }

    function _emitReceipt(bytes32 claimHash, Claim calldata c, Verdict calldata v, IControlEpoch.Control memory ctl)
        internal
    {
        emit Receipt(
            claimHash, c.token, c.tokenId, c.control, ctl.guarded, ctl.root, v.evaluator, v.verdict, c.workDigest, c.jobRef, v.evidence
        );
    }
}
