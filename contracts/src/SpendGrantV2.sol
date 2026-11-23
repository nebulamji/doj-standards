// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {EIP712} from "@openzeppelin/contracts/utils/cryptography/EIP712.sol";
import {SignatureChecker} from "@openzeppelin/contracts/utils/cryptography/SignatureChecker.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IControlEpoch} from "./interfaces/IControlEpoch.sol";
import {ITokenBoundAccount} from "./SpendGrant.sol";

/// @title SpendGrantV2
/// @notice An NFT employee's spending limit, bound to who controls the employee rather than to the token alone
/// (Department of Jazz Standard No. 1, the grant rule). The party in control (the root of the token's ownership path,
/// through any ERC-6551 accounts) signs one grant pinned to the path's control fingerprint, which lets an operator key
/// pay quotes from the token's own wallet:
/// - each payment needs a quote signed by the named quoter (GetRida), naming the grant, recipient, amount and expiry,
///   and each quote pays once;
/// - a payment above `perPayment` needs the holder's own signature on that quote (the human-in-the-loop rule);
/// - payments the operator makes alone count against a daily ceiling that starts at `dailyBase` and grows by
///   `stepPerSettled` for every payment that settled, up to `dailyMax`;
/// - the grant dies when control changes anywhere on the path: the token or any ancestor changes hands (even if it
///   comes back), the root re-delegates its code (EIP-7702), or a Safe root rotates signers. It also dies when it
///   expires, or when the signer or the current root revokes it. An unguarded path (a token without an ownership
///   epoch) cannot carry a grant.
/// @dev Holds no funds, has no owner and no upgrade path. The wallet must have permissioned this contract. Version 1
/// (SpendGrant) bound the grant to the token's own epoch, which a nested token's ancestors can round-trip around.
contract SpendGrantV2 is EIP712, ReentrancyGuard {
    struct Grant {
        address nft;
        uint256 tokenId;
        bytes32 control;
        address holder;
        address account;
        address operator;
        address quoter;
        address asset; // address(0) = ETH, otherwise an ERC-20
        uint256 perPayment;
        uint256 dailyBase;
        uint256 dailyMax;
        uint256 stepPerSettled;
        uint256 nonce;
        uint64 expires;
    }

    struct Quote {
        bytes32 grantHash;
        bytes32 quoteId;
        address recipient;
        uint256 amount;
        uint64 expires;
        bytes32 receipt;
    }

    bytes32 public constant GRANT_TYPEHASH = keccak256(
        "Grant(address nft,uint256 tokenId,bytes32 control,address holder,address account,address operator,address quoter,address asset,uint256 perPayment,uint256 dailyBase,uint256 dailyMax,uint256 stepPerSettled,uint256 nonce,uint64 expires)"
    );
    bytes32 public constant QUOTE_TYPEHASH = keccak256(
        "Quote(bytes32 grantHash,bytes32 quoteId,address recipient,uint256 amount,uint64 expires,bytes32 receipt)"
    );
    uint64 public constant MAX_TTL = 90 days;

    IControlEpoch public immutable resolver;

    mapping(bytes32 grantHash => bool) public revoked;
    mapping(bytes32 grantHash => uint256) public settled;
    mapping(bytes32 grantHash => mapping(uint256 day => uint256)) public spentOn;
    mapping(bytes32 quoteId => bool) public quoteUsed;

    event Paid(
        bytes32 indexed grantHash,
        bytes32 indexed quoteId,
        address indexed recipient,
        uint256 amount,
        bool holderApproved,
        bytes32 receipt,
        bytes32 control
    );
    event GrantRevoked(bytes32 indexed grantHash, address indexed by);

    error NotOperator();
    error BadGrant();
    error GrantExpired();
    error GrantIsRevoked();
    error NotCurrentHolder();
    error Unguarded();
    error ControlChanged();
    error WrongAccount();
    error BadHolderSignature();
    error BadQuote();
    error QuoteExpired();
    error QuoteUsed();
    error OverPerPayment();
    error OverDailyLimit();
    error NeedsHolderApproval();
    error TransferFailed();
    error NotHolderOrOwner();

    constructor(IControlEpoch resolver_) EIP712("SpendGrant", "2") {
        resolver = resolver_;
    }

    function hashGrant(Grant calldata g) public view returns (bytes32) {
        return _hashTypedDataV4(_grantStruct(g));
    }

    function hashQuote(Quote calldata q) public view returns (bytes32) {
        return _hashTypedDataV4(
            keccak256(abi.encode(QUOTE_TYPEHASH, q.grantHash, q.quoteId, q.recipient, q.amount, q.expires, q.receipt))
        );
    }

    /// @notice Today's ceiling for payments the operator makes alone.
    function dailyCap(Grant calldata g) public view returns (uint256) {
        uint256 grown = g.dailyBase + g.stepPerSettled * settled[hashGrant(g)];
        return grown > g.dailyMax ? g.dailyMax : grown;
    }

    function today() public view returns (uint256) {
        return block.timestamp / 1 days;
    }

    /// @notice Pay a quote within the grant's limits. Only the grant's operator can.
    function pay(Grant calldata g, bytes calldata holderSig, Quote calldata q, bytes calldata quoterSig)
        external
        nonReentrant
        returns (bytes32 grantHash)
    {
        if (msg.sender != g.operator) revert NotOperator();
        grantHash = _checkGrant(g, holderSig);
        _checkQuote(grantHash, g, q, quoterSig);
        if (q.amount > g.perPayment) revert OverPerPayment();
        uint256 day = today();
        uint256 spent = spentOn[grantHash][day] + q.amount;
        if (spent > dailyCap(g)) revert OverDailyLimit();
        spentOn[grantHash][day] = spent;
        _settle(grantHash, g, q, false);
    }

    /// @notice Pay a quote the holder approved personally: any amount, outside the daily ceiling. Only the operator can
    /// submit it, and the holder's signature is on this exact quote.
    function payApproved(
        Grant calldata g,
        bytes calldata holderSig,
        Quote calldata q,
        bytes calldata quoterSig,
        bytes calldata holderQuoteSig
    ) external nonReentrant returns (bytes32 grantHash) {
        if (msg.sender != g.operator) revert NotOperator();
        grantHash = _checkGrant(g, holderSig);
        _checkQuote(grantHash, g, q, quoterSig);
        if (!SignatureChecker.isValidSignatureNow(g.holder, hashQuote(q), holderQuoteSig)) revert NeedsHolderApproval();
        _settle(grantHash, g, q, true);
    }

    /// @notice End a grant. The signer or the party now in control can.
    function revoke(Grant calldata g) external {
        if (msg.sender != g.holder && msg.sender != resolver.controlOf(g.nft, g.tokenId).root) revert NotHolderOrOwner();
        bytes32 grantHash = hashGrant(g);
        revoked[grantHash] = true;
        emit GrantRevoked(grantHash, msg.sender);
    }

    function _settle(bytes32 grantHash, Grant calldata g, Quote calldata q, bool holderApproved) internal {
        quoteUsed[q.quoteId] = true;
        unchecked {
            ++settled[grantHash];
        }
        ITokenBoundAccount account = ITokenBoundAccount(g.account);
        if (g.asset == address(0)) {
            account.execute(q.recipient, q.amount, "", 0);
        } else {
            // `execute` returns the call's raw return data; a token that returns nothing is accepted, one that returns
            // false is refused.
            bytes memory ret =
                account.execute(g.asset, 0, abi.encodeCall(IERC20.transfer, (q.recipient, q.amount)), 0);
            if (ret.length != 0 && !abi.decode(ret, (bool))) revert TransferFailed();
        }
        emit Paid(grantHash, q.quoteId, q.recipient, q.amount, holderApproved, q.receipt, g.control);
    }

    function _checkGrant(Grant calldata g, bytes calldata holderSig) internal view returns (bytes32 grantHash) {
        grantHash = hashGrant(g);
        if (g.dailyBase > g.dailyMax || g.expires > block.timestamp + MAX_TTL) revert BadGrant();
        if (block.timestamp >= g.expires) revert GrantExpired();
        if (revoked[grantHash]) revert GrantIsRevoked();
        IControlEpoch.Control memory c = resolver.controlOf(g.nft, g.tokenId);
        if (!c.guarded) revert Unguarded();
        if (g.holder == address(0) || c.root != g.holder) revert NotCurrentHolder();
        if (c.fingerprint != g.control) revert ControlChanged();
        (uint256 chainId, address tokenContract, uint256 tokenId) = ITokenBoundAccount(g.account).token();
        if (chainId != block.chainid || tokenContract != g.nft || tokenId != g.tokenId) revert WrongAccount();
        if (!SignatureChecker.isValidSignatureNow(g.holder, grantHash, holderSig)) revert BadHolderSignature();
    }

    function _checkQuote(bytes32 grantHash, Grant calldata g, Quote calldata q, bytes calldata quoterSig) internal view {
        if (q.grantHash != grantHash || q.recipient == address(0) || q.amount == 0) revert BadQuote();
        if (block.timestamp > q.expires) revert QuoteExpired();
        if (quoteUsed[q.quoteId]) revert QuoteUsed();
        if (!SignatureChecker.isValidSignatureNow(g.quoter, hashQuote(q), quoterSig)) revert BadQuote();
    }

    function _grantStruct(Grant calldata g) internal pure returns (bytes32) {
        bytes memory head = abi.encode(GRANT_TYPEHASH, g.nft, g.tokenId, g.control, g.holder, g.account, g.operator, g.quoter);
        bytes memory tail =
            abi.encode(g.asset, g.perPayment, g.dailyBase, g.dailyMax, g.stepPerSettled, g.nonce, g.expires);
        return keccak256(bytes.concat(head, tail));
    }
}
