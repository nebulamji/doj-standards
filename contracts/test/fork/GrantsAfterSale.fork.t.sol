// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Test, console2} from "forge-std/Test.sol";
import {IERC721} from "@openzeppelin/contracts/token/ERC721/IERC721.sol";
import {SpendGrantV2} from "../../src/SpendGrantV2.sol";
import {IControlEpoch} from "../../src/interfaces/IControlEpoch.sol";
// Verbatim from github.com/palisec/policy-enforced-accounts @ 4a98004546c01cea7f1e1c3d7898420e09c3371c (CC0).
import {IPolicyEnforcedAccount} from "./erc8511/IPolicyEnforcedAccount.sol";

/// @dev The write side of the ERC-8511 reference registry v3 (PolicyEnforcedRegistry), as deployed on Robinhood Chain.
interface IPolicyEnforcedRegistryV3 is IPolicyEnforcedAccount {
    function declare(address policySigner, address publisher, address receiptSigner, uint32 minDelay, uint8 signerType)
        external;
    function activate(address account, bytes32 policyHash, uint64 version, string calldata policyURI, string calldata schemaURI)
        external;
    function setPending(
        address account,
        bytes32 policyHash,
        uint64 version,
        uint64 effectiveAt,
        string calldata policyURI,
        string calldata schemaURI
    ) external;
    function cancelPending(address account, string calldata reason) external;
}

/// @dev Tokenbound AccountV3, the ERC-6551 implementation every JazzCat wallet uses.
interface IAccountV3 {
    function execute(address to, uint256 value, bytes calldata data, uint8 operation) external payable returns (bytes memory);
    function setPermissions(address[] calldata callers, bool[] calldata permissions) external;
    function token() external view returns (uint256 chainId, address tokenContract, uint256 tokenId);
}

interface IERC6551Registry {
    function account(address implementation, bytes32 salt, uint256 chainId, address tokenContract, uint256 tokenId)
        external
        view
        returns (address);
}

/// @title Issue #1, case 1: a JazzCat's ERC-6551 account is sold. Limits stay, grants are refused.
/// @notice Runs on a fork of Robinhood Chain mainnet (4663) against the live contracts: JazzCats Genesis, the Cat's
/// Tokenbound AccountV3 wallet, the ERC-8511 registry v3 and the Standard No. 1 resolver v1.1. Only SpendGrantV2 (the
/// Rule G grant, from `src/`) is deployed on the fork. All keys are throwaway `makeAddrAndKey` keys.
///
/// Preregistered outcome, case 1:
///  1. Before the sale the seller's grant pays from the Cat's wallet.
///  2. After the sale the same grant reverts with `NotCurrentHolder`, and the control fingerprint is new.
///  3. The ERC-8511 limits declared through the Cat's wallet (signer set and policy commitment) are unchanged.
///  4. The buyer signs a fresh grant under the new fingerprint, and it pays.
///
/// `test_gap_*` records what ERC-8511 v3 alone does with the seller's publisher after the sale. It asserts the
/// observed behaviour. It is not a refusal.
///
/// Run (public RPCs keep only recent state, so this forks the head and prints the block):
///   RH_FORK_RPC=https://4663.rpc.thirdweb.com forge test --match-path test/fork/GrantsAfterSale.fork.t.sol -vv
/// Without RH_FORK_RPC the suite is skipped, so CI stays offline. RH_FORK_BLOCK pins a block on an archive RPC.
contract GrantsAfterSaleForkTest is Test {
    IERC721 constant GENESIS = IERC721(0xB3D33Af2cE8cE0792942B487E2213ac665DD83E2);
    uint256 constant CAT = 1;
    IERC6551Registry constant REG6551 = IERC6551Registry(0x000000006551c19487814612e58FE06813775758);
    address constant ACCOUNT_V3 = 0x41C8f39463A868d3A88af00cd0fe7102F30E44eC;
    address constant TBA = 0x1479bE07E26976Fd712db34f7Bc1B8Ac523f806e; // Cat #1's wallet
    IPolicyEnforcedRegistryV3 constant REG8511 = IPolicyEnforcedRegistryV3(0x4d37D0aD95593b2C65A0c2A98D5676D51DF3FDAB);
    IControlEpoch constant RESOLVER = IControlEpoch(0x841d8ec41Fc0F8E253E5fC95F8023bca5e1b271d);

    /// The limit document, RFC 8785 canonical JSON (sorted keys, no whitespace). Its hash is what ERC-8511 commits.
    string constant POLICY = '{"dailyCapWei":"200000000000000000","perTxWei":"50000000000000000"}';
    bytes32 constant POLICY_HASH = keccak256(bytes(POLICY));

    SpendGrantV2 sg;
    address seller;
    uint256 sellerPk;
    address buyer;
    uint256 buyerPk;
    address quoter;
    uint256 quoterPk;
    address operator = makeAddr("agent-operator");
    address vendor = makeAddr("vendor");
    address policySigner = makeAddr("policy-signer");
    address publisher = makeAddr("seller-publisher");

    function setUp() public {
        string memory rpc = vm.envOr("RH_FORK_RPC", string(""));
        if (bytes(rpc).length == 0) {
            vm.skip(true, "set RH_FORK_RPC to run the Robinhood Chain fork case");
            return;
        }
        // Fork at an explicit Robinhood Chain block (the head unless pinned). Inside the fork `block.number` reads the
        // parent chain's block, as on any Arbitrum chain, so the block is logged from here.
        uint256 forkBlock = vm.envOr("RH_FORK_BLOCK", uint256(0));
        if (forkBlock == 0) {
            bytes memory head = vm.rpc(rpc, "eth_blockNumber", "[]");
            forkBlock = uint256(bytes32(head)) >> (256 - 8 * head.length);
        }
        vm.createSelectFork(rpc, forkBlock);
        assertEq(block.chainid, 4663, "not Robinhood Chain mainnet");
        assertEq(REG6551.account(ACCOUNT_V3, bytes32(0), 4663, address(GENESIS), CAT), TBA, "Cat #1 wallet derivation");

        (seller, sellerPk) = makeAddrAndKey("seller");
        (buyer, buyerPk) = makeAddrAndKey("buyer");
        (quoter, quoterPk) = makeAddrAndKey("quoter");
        sg = new SpendGrantV2(RESOLVER);

        // Hold: on the fork only, Cat #1 moves from its holder to a throwaway seller key.
        address holderNow = GENESIS.ownerOf(CAT);
        vm.prank(holderNow);
        GENESIS.transferFrom(holderNow, seller, CAT);
        vm.deal(TBA, TBA.balance + 1 ether);

        console2.log("Robinhood Chain fork block", forkBlock);
        console2.log("Cat #1 holder at fork", holderNow);
        console2.log("Cat #1 wallet (AccountV3)", TBA);
        console2.log("seller", seller);
        console2.log("buyer", buyer);
    }

    function test_case1_catSold_limitsStay_grantsRefused() public {
        (SpendGrantV2.Grant memory g, bytes memory gs, bytes32 fpBefore) = _holdLimitGrant();

        // 1. Before the sale the seller's grant pays.
        _pay(g, gs, "before-sale", 0.01 ether);
        assertEq(vendor.balance, 0.01 ether);
        console2.log("1. seller's grant paid before the sale (wei)", vendor.balance);

        // Sale.
        vm.prank(seller);
        GENESIS.transferFrom(seller, buyer, CAT);
        IControlEpoch.Control memory c1 = RESOLVER.controlOf(address(GENESIS), CAT);
        assertEq(c1.root, buyer);
        assertTrue(c1.guarded);
        assertTrue(c1.fingerprint != fpBefore, "fingerprint must change at the sale");
        console2.log("fingerprint after sale");
        console2.logBytes32(c1.fingerprint);

        // 2. The same grant is refused.
        SpendGrantV2.Quote memory q = _quote(g, "after-sale", 0.01 ether);
        bytes memory qs = _sig(quoterPk, sg.hashQuote(q));
        vm.expectRevert(SpendGrantV2.NotCurrentHolder.selector);
        vm.prank(operator);
        sg.pay(g, gs, q, qs);
        console2.log("2. seller's grant after the sale: reverted NotCurrentHolder()");

        // 3. The limits stay with the Cat's wallet.
        IPolicyEnforcedAccount.PolicyCommitment memory pc = REG8511.policyOf(TBA);
        IPolicyEnforcedAccount.Signers memory s = REG8511.policySigner(TBA);
        assertEq(pc.policyHash, POLICY_HASH);
        assertEq(pc.version, 1);
        assertEq(s.policySigner, policySigner);
        assertEq(s.publisher, publisher);
        assertFalse(REG8511.isStopped(TBA));
        console2.log("3. ERC-8511 policy after the sale, version", pc.version);
        console2.logBytes32(pc.policyHash);

        // 4. The buyer's fresh grant, under the new fingerprint, pays.
        vm.prank(buyer);
        IAccountV3(TBA).setPermissions(_one(address(sg)), _yes());
        SpendGrantV2.Grant memory g2 = _grantFor(buyer, c1.fingerprint, 2);
        _pay(g2, _sig(buyerPk, sg.hashGrant(g2)), "buyer-1", 0.02 ether);
        assertEq(vendor.balance, 0.03 ether);
        console2.log("4. buyer's fresh grant paid (wei)", uint256(0.02 ether));
    }

    /// ERC-8511 v3 alone: after the sale, the publisher the seller named can still queue a policy for the Cat's
    /// wallet. The buyer, through the wallet, can cancel it within `minDelay`. The profile in issue #1 would bind the
    /// publisher to the control fingerprint so that this call is refused.
    function test_gap_8511Alone_sellerPublisherStillQueuesAfterSale() public {
        _holdLimitGrant();
        vm.prank(seller);
        GENESIS.transferFrom(seller, buyer, CAT);

        vm.prank(publisher);
        REG8511.setPending(TBA, keccak256("seller-v2"), 2, uint64(block.timestamp + 1 days), "", "");
        (bool exists,) = REG8511.pendingPolicyOf(TBA);
        assertTrue(exists, "observed: the seller's publisher still queues a policy after the sale");
        console2.log("gap: seller's publisher queued policy v2 after the sale");

        vm.prank(buyer);
        IAccountV3(TBA).execute(address(REG8511), 0, abi.encodeCall(REG8511.cancelPending, (TBA, "sold")), 0);
        (exists,) = REG8511.pendingPolicyOf(TBA);
        assertFalse(exists);
        console2.log("gap: buyer cancelled it through the Cat's wallet");
    }

    /// Seller, through the Cat's wallet: declare ERC-8511 signers, activate the limit policy, permission SpendGrantV2,
    /// and sign a Rule G grant pinned to the current fingerprint.
    function _holdLimitGrant() internal returns (SpendGrantV2.Grant memory g, bytes memory gs, bytes32 fp) {
        IControlEpoch.Control memory c0 = RESOLVER.controlOf(address(GENESIS), CAT);
        assertEq(c0.root, seller);
        assertTrue(c0.guarded);
        fp = c0.fingerprint;
        console2.log("fingerprint while the seller holds");
        console2.logBytes32(fp);

        vm.startPrank(seller);
        IAccountV3(TBA).execute(
            address(REG8511), 0, abi.encodeCall(REG8511.declare, (policySigner, publisher, policySigner, 1 days, 1)), 0
        );
        IAccountV3(TBA).execute(address(REG8511), 0, abi.encodeCall(REG8511.activate, (TBA, POLICY_HASH, 1, "", "")), 0);
        IAccountV3(TBA).setPermissions(_one(address(sg)), _yes());
        vm.stopPrank();

        g = _grantFor(seller, fp, 1);
        gs = _sig(sellerPk, sg.hashGrant(g));
    }

    function _grantFor(address holder, bytes32 fp, uint256 nonce) internal view returns (SpendGrantV2.Grant memory) {
        return SpendGrantV2.Grant({
            nft: address(GENESIS),
            tokenId: CAT,
            control: fp,
            holder: holder,
            account: TBA,
            operator: operator,
            quoter: quoter,
            asset: address(0),
            perPayment: 0.05 ether,
            dailyBase: 0.1 ether,
            dailyMax: 0.2 ether,
            stepPerSettled: 0,
            nonce: nonce,
            expires: uint64(block.timestamp + 30 days)
        });
    }

    function _quote(SpendGrantV2.Grant memory g, bytes32 id, uint256 amount) internal view returns (SpendGrantV2.Quote memory) {
        return SpendGrantV2.Quote(sg.hashGrant(g), id, vendor, amount, uint64(block.timestamp + 15 minutes), id);
    }

    function _pay(SpendGrantV2.Grant memory g, bytes memory gs, bytes32 id, uint256 amount) internal {
        SpendGrantV2.Quote memory q = _quote(g, id, amount);
        bytes memory qs = _sig(quoterPk, sg.hashQuote(q));
        vm.prank(operator);
        sg.pay(g, gs, q, qs);
    }

    function _sig(uint256 pk, bytes32 h) internal pure returns (bytes memory) {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(pk, h);
        return abi.encodePacked(r, s, v);
    }

    function _one(address a) internal pure returns (address[] memory arr) {
        arr = new address[](1);
        arr[0] = a;
    }

    function _yes() internal pure returns (bool[] memory arr) {
        arr = new bool[](1);
        arr[0] = true;
    }
}
