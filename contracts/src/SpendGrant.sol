// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {EIP712} from "@openzeppelin/contracts/utils/cryptography/EIP712.sol";
import {SignatureChecker} from "@openzeppelin/contracts/utils/cryptography/SignatureChecker.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {IERC721} from "@openzeppelin/contracts/token/ERC721/IERC721.sol";
import {IERC165} from "@openzeppelin/contracts/utils/introspection/IERC165.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IOwnershipEpoch} from "./interfaces/IOwnershipEpoch.sol";

/// @notice The ERC-6551 account calls SpendGrant makes. Tokenbound AccountV3 lets a caller the token's owner has
/// permissioned (`setPermissions`) execute.
interface ITokenBoundAccount {
    function token() external view returns (uint256 chainId, address tokenContract, uint256 tokenId);
    function execute(address to, uint256 value, bytes calldata data, uint8 operation) external payable returns (bytes memory);
}

/// @title SpendGrant
/// @notice An NFT employee's spending limit. The token's holder signs one grant, pinned to the token's ownership epoch,
/// that lets an operator key pay quotes from the token's own wallet:
/// - each payment needs a quote signed by the named quoter (GetRida), naming the grant, recipient, amount and expiry,
///   and each quote pays once;
/// - a payment above `perPayment` needs the holder's own signature on that quote (the human-in-the-loop rule);
/// - payments the operator makes alone count against a daily ceiling that starts at `dailyBase` and grows by
///   `stepPerSettled` for every payment that settled, up to `dailyMax`;
/// - the grant dies when the token changes hands (its epoch moves on), when it expires, or when the holder or the
///   token's current owner revokes it. A token that leaves and comes back is at a new epoch, so old grants stay dead.
/// @dev Holds no funds, has no owner and no upgrade path. The wallet must have permissioned this contract.
contract SpendGrant is EIP712, ReentrancyGuard {
    struct Grant {
        address nft;
        uint256 tokenId;
        uint256 epoch;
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
        "Grant(address nft,uint256 tokenId,uint256 epoch,address holder,address account,address operator,address quoter,address asset,uint256 perPayment,uint256 dailyBase,uint256 dailyMax,uint256 stepPerSettled,uint256 nonce,uint64 expires)"
    );
    bytes32 public constant QUOTE_TYPEHASH = keccak256(
        "Quote(bytes32 grantHash,bytes32 quoteId,address recipient,uint256 amount,uint64 expires,bytes32 receipt)"
    );
    uint64 public constant MAX_TTL = 90 days;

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
        bytes32 receipt
    );
    event GrantRevoked(bytes32 indexed grantHash, address indexed by);

    error NotOperator();
    error BadGrant();
    error GrantExpired();
    error GrantIsRevoked();
    error NotCurrentHolder();
    error EpochUnsupported();
    error StaleEpoch();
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

    constructor() EIP712("SpendGrant", "1") {}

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

    /// @notice End a grant. The signer or the token's current owner can.
    function revoke(Grant calldata g) external {
        if (msg.sender != g.holder && msg.sender != IERC721(g.nft).ownerOf(g.tokenId)) revert NotHolderOrOwner();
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
        emit Paid(grantHash, q.quoteId, q.recipient, q.amount, holderApproved, q.receipt);
    }

    function _checkGrant(Grant calldata g, bytes calldata holderSig) internal view returns (bytes32 grantHash) {
        grantHash = hashGrant(g);
        if (g.dailyBase > g.dailyMax || g.expires > block.timestamp + MAX_TTL) revert BadGrant();
        if (block.timestamp >= g.expires) revert GrantExpired();
        if (revoked[grantHash]) revert GrantIsRevoked();
        if (g.holder == address(0) || IERC721(g.nft).ownerOf(g.tokenId) != g.holder) revert NotCurrentHolder();
        if (_epochOf(g.nft, g.tokenId) != g.epoch) revert StaleEpoch();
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

    /// @dev The epoch is mandatory: a token that cannot report one cannot carry a spending grant.
    function _epochOf(address nft, uint256 tokenId) internal view returns (uint256 epoch) {
        try IERC165(nft).supportsInterface(type(IOwnershipEpoch).interfaceId) returns (bool ok) {
            if (!ok) revert EpochUnsupported();
        } catch {
            revert EpochUnsupported();
        }
        epoch = IOwnershipEpoch(nft).ownershipEpoch(tokenId);
    }

    function _grantStruct(Grant calldata g) internal pure returns (bytes32) {
        bytes memory head = abi.encode(GRANT_TYPEHASH, g.nft, g.tokenId, g.epoch, g.holder, g.account, g.operator, g.quoter);
        bytes memory tail =
            abi.encode(g.asset, g.perPayment, g.dailyBase, g.dailyMax, g.stepPerSettled, g.nonce, g.expires);
        return keccak256(bytes.concat(head, tail));
    }
}
