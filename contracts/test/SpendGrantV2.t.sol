// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Test} from "forge-std/Test.sol";
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {IERC721} from "@openzeppelin/contracts/token/ERC721/IERC721.sol";
import {SpendGrantV2} from "../src/SpendGrantV2.sol";
import {ControlEpochResolver} from "../src/ControlEpochResolver.sol";
import {IControlEpoch} from "../src/interfaces/IControlEpoch.sol";
import {TestAgentToken} from "../src/TestAgentToken.sol";
import {PlainNFT} from "./mocks/Mocks.sol";

/// @dev The v1 suite, ported to SpendGrantV2 with the same expectations. Follows Tokenbound AccountV3 for this purpose:
/// the token's owner, or a caller the owner has permissioned, may execute; permissions are keyed by owner address.
contract MockTBAv2 {
    address public immutable nft;
    uint256 public immutable id;
    mapping(address owner => mapping(address caller => bool)) public permissions;

    constructor(address nft_, uint256 id_) {
        nft = nft_;
        id = id_;
    }

    receive() external payable {}

    function token() external view returns (uint256, address, uint256) {
        return (block.chainid, nft, id);
    }

    function setPermissions(address[] calldata callers, bool[] calldata p) external {
        address owner = IERC721(nft).ownerOf(id);
        require(msg.sender == owner, "not owner");
        for (uint256 i; i < callers.length; ++i) {
            permissions[owner][callers[i]] = p[i];
        }
    }

    function execute(address to, uint256 value, bytes calldata data, uint8) external payable returns (bytes memory) {
        address owner = IERC721(nft).ownerOf(id);
        require(msg.sender == owner || permissions[owner][msg.sender], "NotAuthorized");
        (bool ok, bytes memory ret) = to.call{value: value}(data);
        require(ok, "call failed");
        return ret;
    }
}

contract TestUSDv2 is ERC20 {
    constructor() ERC20("Test USD", "TUSD") {}

    function mint(address to, uint256 a) external {
        _mint(to, a);
    }
}

contract FalseTokenV2 {
    function transfer(address, uint256) external pure returns (bool) {
        return false;
    }
}

/// @dev An operator contract that is also the payee and tries to pay a second quote while receiving the first.
contract ReenteringOperatorV2 {
    SpendGrantV2 public sg;
    bytes public inner;
    bool public innerSucceeded;

    function start(SpendGrantV2 s, bytes calldata outer, bytes calldata inner_) external {
        sg = s;
        inner = inner_;
        (bool ok, bytes memory ret) = address(s).call(outer);
        if (!ok) {
            assembly ("memory-safe") {
                revert(add(ret, 32), mload(ret))
            }
        }
    }

    receive() external payable {
        if (inner.length != 0) {
            (bool ok,) = address(sg).call(inner);
            innerSucceeded = ok;
        }
    }
}

contract ReenteringRecipientV2 {
    SpendGrantV2 public sg;
    bytes public payload;

    function arm(SpendGrantV2 s, bytes calldata p) external {
        sg = s;
        payload = p;
    }

    receive() external payable {
        if (address(sg) != address(0) && payload.length != 0) {
            (bool ok,) = address(sg).call(payload);
            ok; // the outer payment must still settle once; the inner call is refused by the reentrancy guard
        }
    }
}

contract SpendGrantV2Test is Test {
    SpendGrantV2 sg;
    ControlEpochResolver resolver;
    TestAgentToken nft;
    MockTBAv2 account;
    uint256 holderPk;
    address holder;
    uint256 quoterPk;
    address quoter;
    address operator = makeAddr("operator");
    address vendor = makeAddr("vendor");
    address buyer = makeAddr("buyer");
    uint256 tokenId;

    function setUp() public {
        vm.warp(1_800_000_000);
        (holder, holderPk) = makeAddrAndKey("holder");
        (quoter, quoterPk) = makeAddrAndKey("getrida-quoter");
        resolver = new ControlEpochResolver(address(0), new address[](0), address(0), address(0));
        sg = new SpendGrantV2(IControlEpoch(address(resolver)));
        nft = new TestAgentToken();
        vm.prank(holder);
        tokenId = nft.mint();
        account = new MockTBAv2(address(nft), tokenId);
        vm.deal(address(account), 10 ether);
        address[] memory c = new address[](1);
        c[0] = address(sg);
        bool[] memory p = new bool[](1);
        p[0] = true;
        vm.prank(holder);
        account.setPermissions(c, p);
    }

    function _grant() internal view returns (SpendGrantV2.Grant memory) {
        return SpendGrantV2.Grant({
            nft: address(nft),
            tokenId: tokenId,
            control: resolver.controlOf(address(nft), tokenId).fingerprint,
            holder: holder,
            account: address(account),
            operator: operator,
            quoter: quoter,
            asset: address(0),
            perPayment: 1 ether,
            dailyBase: 2 ether,
            dailyMax: 5 ether,
            stepPerSettled: 0.5 ether,
            nonce: 1,
            expires: uint64(block.timestamp + 30 days)
        });
    }

    function _sig(uint256 pk, bytes32 h) internal pure returns (bytes memory) {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(pk, h);
        return abi.encodePacked(r, s, v);
    }

    function _quote(SpendGrantV2.Grant memory g, bytes32 id, uint256 amount) internal view returns (SpendGrantV2.Quote memory) {
        return SpendGrantV2.Quote(sg.hashGrant(g), id, vendor, amount, uint64(block.timestamp + 15 minutes), keccak256(abi.encode("receipt", id)));
    }

    function _pay(SpendGrantV2.Grant memory g, SpendGrantV2.Quote memory q) internal {
        bytes memory gs = _sig(holderPk, sg.hashGrant(g));
        bytes memory qs = _sig(quoterPk, sg.hashQuote(q));
        vm.prank(operator);
        sg.pay(g, gs, q, qs);
    }

    function _expectPayRevert(SpendGrantV2.Grant memory g, SpendGrantV2.Quote memory q, bytes4 err) internal {
        bytes memory gs = _sig(holderPk, sg.hashGrant(g));
        bytes memory qs = _sig(quoterPk, sg.hashQuote(q));
        vm.expectRevert(err);
        vm.prank(operator);
        sg.pay(g, gs, q, qs);
    }

    function test_pay_withinLimits() public {
        SpendGrantV2.Grant memory g = _grant();
        _pay(g, _quote(g, "q1", 0.4 ether));
        assertEq(vendor.balance, 0.4 ether);
        assertEq(address(account).balance, 9.6 ether);
        assertEq(sg.settled(sg.hashGrant(g)), 1);
        assertTrue(sg.quoteUsed("q1"));
    }

    function test_pay_erc20() public {
        TestUSDv2 usd = new TestUSDv2();
        usd.mint(address(account), 1000e6);
        SpendGrantV2.Grant memory g = _grant();
        g.asset = address(usd);
        g.perPayment = 100e6;
        g.dailyBase = 300e6;
        g.dailyMax = 500e6;
        g.stepPerSettled = 0;
        _pay(g, _quote(g, "usd1", 90e6));
        assertEq(usd.balanceOf(vendor), 90e6);
    }

    function test_refuses_overPerPayment_unlessHolderApproves() public {
        SpendGrantV2.Grant memory g = _grant();
        SpendGrantV2.Quote memory q = _quote(g, "big", 3 ether);
        _expectPayRevert(g, q, SpendGrantV2.OverPerPayment.selector);

        bytes memory gs = _sig(holderPk, sg.hashGrant(g));
        bytes memory qs = _sig(quoterPk, sg.hashQuote(q));
        (, uint256 otherPk) = makeAddrAndKey("not-holder");
        bytes memory notHolder = _sig(otherPk, sg.hashQuote(q));
        bytes memory approval = _sig(holderPk, sg.hashQuote(q));
        vm.expectRevert(SpendGrantV2.NeedsHolderApproval.selector);
        vm.prank(operator);
        sg.payApproved(g, gs, q, qs, notHolder);

        vm.prank(operator);
        sg.payApproved(g, gs, q, qs, approval);
        assertEq(vendor.balance, 3 ether);
        assertEq(sg.spentOn(sg.hashGrant(g), sg.today()), 0, "a holder-approved payment is outside the daily ceiling");
    }

    function test_dailyCeiling_growsWithSettledPayments() public {
        SpendGrantV2.Grant memory g = _grant();
        bytes32 gh = sg.hashGrant(g);
        assertEq(sg.dailyCap(g), 2 ether);
        _pay(g, _quote(g, "a", 1 ether));
        assertEq(sg.dailyCap(g), 2.5 ether);
        _pay(g, _quote(g, "b", 1 ether));
        assertEq(sg.dailyCap(g), 3 ether);
        assertEq(sg.spentOn(gh, sg.today()), 2 ether);
        _expectPayRevert(g, _quote(g, "c", 1 ether + 1), SpendGrantV2.OverPerPayment.selector);
        _pay(g, _quote(g, "c", 1 ether));
        assertEq(sg.dailyCap(g), 3.5 ether);
        _expectPayRevert(g, _quote(g, "d", 0.6 ether), SpendGrantV2.OverDailyLimit.selector);
        vm.warp(block.timestamp + 1 days);
        _pay(g, _quote(g, "d", 0.6 ether));
    }

    function test_dailyCeiling_neverExceedsMax() public {
        SpendGrantV2.Grant memory g = _grant();
        g.stepPerSettled = 10 ether;
        _pay(g, _quote(g, "a", 0.1 ether));
        assertEq(sg.dailyCap(g), 5 ether);
    }

    function test_saleKillsTheGrant_andARoundTripDoesNotRevive() public {
        SpendGrantV2.Grant memory g = _grant();
        _pay(g, _quote(g, "a", 0.1 ether));
        vm.prank(holder);
        nft.transferFrom(holder, buyer, tokenId);
        _expectPayRevert(g, _quote(g, "b", 0.1 ether), SpendGrantV2.NotCurrentHolder.selector);
        vm.prank(buyer);
        nft.transferFrom(buyer, holder, tokenId);
        _expectPayRevert(g, _quote(g, "c", 0.1 ether), SpendGrantV2.ControlChanged.selector);
    }

    function test_refuses_badQuotes() public {
        SpendGrantV2.Grant memory g = _grant();
        SpendGrantV2.Quote memory q = _quote(g, "q", 0.1 ether);
        bytes memory gs = _sig(holderPk, sg.hashGrant(g));
        (, uint256 otherPk) = makeAddrAndKey("not-quoter");
        bytes memory wrongQuoter = _sig(otherPk, sg.hashQuote(q));
        vm.expectRevert(SpendGrantV2.BadQuote.selector);
        vm.prank(operator);
        sg.pay(g, gs, q, wrongQuoter);

        SpendGrantV2.Quote memory wrongGrant = _quote(g, "q", 0.1 ether);
        wrongGrant.grantHash = keccak256("other grant");
        _expectPayRevert(g, wrongGrant, SpendGrantV2.BadQuote.selector);

        SpendGrantV2.Quote memory late = _quote(g, "late", 0.1 ether);
        late.expires = uint64(block.timestamp - 1);
        _expectPayRevert(g, late, SpendGrantV2.QuoteExpired.selector);

        _pay(g, q);
        _expectPayRevert(g, q, SpendGrantV2.QuoteUsed.selector);
    }

    function test_refuses_wrongCallerSignerAccountAndExpiry() public {
        SpendGrantV2.Grant memory g = _grant();
        SpendGrantV2.Quote memory q = _quote(g, "q", 0.1 ether);
        bytes memory gs = _sig(holderPk, sg.hashGrant(g));
        bytes memory qs = _sig(quoterPk, sg.hashQuote(q));
        vm.expectRevert(SpendGrantV2.NotOperator.selector);
        sg.pay(g, gs, q, qs);

        (, uint256 otherPk) = makeAddrAndKey("not-holder");
        bytes memory wrongHolder = _sig(otherPk, sg.hashGrant(g));
        vm.expectRevert(SpendGrantV2.BadHolderSignature.selector);
        vm.prank(operator);
        sg.pay(g, wrongHolder, q, qs);

        SpendGrantV2.Grant memory g2 = _grant();
        g2.account = address(new MockTBAv2(address(nft), tokenId + 99));
        _expectPayRevert(g2, _quote(g2, "w", 0.1 ether), SpendGrantV2.WrongAccount.selector);

        SpendGrantV2.Grant memory g3 = _grant();
        g3.expires = uint64(block.timestamp + 91 days);
        _expectPayRevert(g3, _quote(g3, "t", 0.1 ether), SpendGrantV2.BadGrant.selector);
        SpendGrantV2.Grant memory g4 = _grant();
        g4.dailyBase = 6 ether;
        _expectPayRevert(g4, _quote(g4, "b", 0.1 ether), SpendGrantV2.BadGrant.selector);

        SpendGrantV2.Grant memory g5 = _grant();
        vm.warp(block.timestamp + 31 days);
        _expectPayRevert(g5, _quote(g5, "e", 0.1 ether), SpendGrantV2.GrantExpired.selector);
    }

    function test_revoke() public {
        SpendGrantV2.Grant memory g = _grant();
        vm.expectRevert(SpendGrantV2.NotHolderOrOwner.selector);
        vm.prank(operator);
        sg.revoke(g);
        vm.prank(holder);
        sg.revoke(g);
        _expectPayRevert(g, _quote(g, "q", 0.1 ether), SpendGrantV2.GrantIsRevoked.selector);
    }

    function test_refuses_unguardedToken() public {
        PlainNFT plain = new PlainNFT();
        plain.mint(holder, 1);
        SpendGrantV2.Grant memory g = _grant();
        g.nft = address(plain);
        g.tokenId = 1;
        g.control = resolver.controlOf(address(plain), 1).fingerprint;
        _expectPayRevert(g, _quote(g, "p", 0.1 ether), SpendGrantV2.Unguarded.selector);
    }

    function test_withoutWalletPermission_nothingMoves() public {
        address[] memory c = new address[](1);
        c[0] = address(sg);
        bool[] memory p = new bool[](1);
        vm.prank(holder);
        account.setPermissions(c, p);
        SpendGrantV2.Grant memory g = _grant();
        SpendGrantV2.Quote memory q = _quote(g, "q", 0.1 ether);
        bytes memory gs = _sig(holderPk, sg.hashGrant(g));
        bytes memory qs = _sig(quoterPk, sg.hashQuote(q));
        vm.expectRevert(bytes("NotAuthorized"));
        vm.prank(operator);
        sg.pay(g, gs, q, qs);
        assertFalse(sg.quoteUsed("q"));
    }

    function test_reentrantRecipient_cannotPayTwice() public {
        ReenteringRecipientV2 r = new ReenteringRecipientV2();
        SpendGrantV2.Grant memory g = _grant();
        SpendGrantV2.Quote memory q = SpendGrantV2.Quote(sg.hashGrant(g), "r1", address(r), 0.2 ether, uint64(block.timestamp + 15 minutes), bytes32(0));
        SpendGrantV2.Quote memory q2 = SpendGrantV2.Quote(sg.hashGrant(g), "r2", address(r), 0.2 ether, uint64(block.timestamp + 15 minutes), bytes32(0));
        bytes memory gs = _sig(holderPk, sg.hashGrant(g));
        r.arm(sg, abi.encodeCall(SpendGrantV2.pay, (g, gs, q2, _sig(quoterPk, sg.hashQuote(q2)))));
        bytes memory qs = _sig(quoterPk, sg.hashQuote(q));
        vm.prank(operator);
        sg.pay(g, gs, q, qs);
        assertEq(address(r).balance, 0.2 ether);
        assertFalse(sg.quoteUsed("r2"));
    }

    function test_payApproved_onlyTheOperator() public {
        SpendGrantV2.Grant memory g = _grant();
        SpendGrantV2.Quote memory q = _quote(g, "big", 3 ether);
        bytes memory gs = _sig(holderPk, sg.hashGrant(g));
        bytes memory qs = _sig(quoterPk, sg.hashQuote(q));
        bytes memory approval = _sig(holderPk, sg.hashQuote(q));
        vm.expectRevert(SpendGrantV2.NotOperator.selector);
        sg.payApproved(g, gs, q, qs, approval);
    }

    function test_refuses_erc20ThatReturnsFalse() public {
        FalseTokenV2 t = new FalseTokenV2();
        SpendGrantV2.Grant memory g = _grant();
        g.asset = address(t);
        _expectPayRevert(g, _quote(g, "f", 0.1 ether), SpendGrantV2.TransferFailed.selector);
    }

    function test_reentrantOperator_cannotPayASecondQuoteInsideTheFirst() public {
        ReenteringOperatorV2 r = new ReenteringOperatorV2();
        SpendGrantV2.Grant memory g = _grant();
        g.operator = address(r);
        bytes32 gh = sg.hashGrant(g);
        bytes memory gs = _sig(holderPk, gh);
        SpendGrantV2.Quote memory q1 = SpendGrantV2.Quote(gh, "o1", address(r), 0.2 ether, uint64(block.timestamp + 15 minutes), bytes32(0));
        SpendGrantV2.Quote memory q2 = SpendGrantV2.Quote(gh, "o2", address(r), 0.2 ether, uint64(block.timestamp + 15 minutes), bytes32(0));
        bytes memory outer = abi.encodeCall(SpendGrantV2.pay, (g, gs, q1, _sig(quoterPk, sg.hashQuote(q1))));
        bytes memory inner = abi.encodeCall(SpendGrantV2.pay, (g, gs, q2, _sig(quoterPk, sg.hashQuote(q2))));
        r.start(sg, outer, inner);
        assertTrue(sg.quoteUsed("o1"));
        assertFalse(r.innerSucceeded(), "the reentrancy guard refuses the inner payment");
        assertFalse(sg.quoteUsed("o2"));
        assertEq(address(r).balance, 0.2 ether);
    }

    function testFuzz_operatorNeverExceedsTheDailyCap(uint96[6] memory amounts) public {
        SpendGrantV2.Grant memory g = _grant();
        bytes32 gh = sg.hashGrant(g);
        for (uint256 i; i < amounts.length; ++i) {
            uint256 a = bound(uint256(amounts[i]), 1, 1 ether);
            SpendGrantV2.Quote memory q = _quote(g, bytes32(i + 1), a);
            bytes memory gs = _sig(holderPk, gh);
            bytes memory qs = _sig(quoterPk, sg.hashQuote(q));
            uint256 capBefore = sg.dailyCap(g);
            uint256 spentBefore = sg.spentOn(gh, sg.today());
            vm.prank(operator);
            try sg.pay(g, gs, q, qs) {
                assertLe(spentBefore + a, capBefore);
            } catch {
                assertGt(spentBefore + a, capBefore);
            }
        }
        assertLe(sg.spentOn(gh, sg.today()), 5 ether);
    }
}
