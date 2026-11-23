// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Test} from "forge-std/Test.sol";
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ControlEpochResolver} from "../src/ControlEpochResolver.sol";
import {ControlEpochHook, IACPHook, IACPJobs} from "../src/ControlEpochHook.sol";
import {MiniAgenticCommerce} from "../src/MiniAgenticCommerce.sol";
import {TestAgentToken} from "../src/TestAgentToken.sol";
import {PlainNFT} from "./mocks/Mocks.sol";
import {Mini6551Registry, MiniAccount} from "./mocks/Mini6551.sol";

contract JobUSD is ERC20 {
    constructor() ERC20("Job USD", "JUSD") {}

    function mint(address to, uint256 a) external {
        _mint(to, a);
    }
}

/// @notice The standard's rules as an ERC-8183 hook: a job is bound to the provider agent's control when funded,
/// refuses submit/complete after any change of control, and refuses an evaluator inside the provider's ownership tree.
contract ControlEpochHookTest is Test {
    Mini6551Registry reg;
    MiniAccount impl;
    ControlEpochResolver resolver;
    ControlEpochHook hook;
    MiniAgenticCommerce acp;
    JobUSD usd;
    TestAgentToken nft;
    address alice = makeAddr("alice");
    address bob = makeAddr("bob");
    address carol = makeAddr("carol");
    address eve = makeAddr("eve");
    uint256 parent;
    uint256 agent;
    uint256 sibling;
    address acctP;
    MiniAccount provider;
    MiniAccount siblingAcct;
    uint256 minters;

    function setUp() public {
        vm.warp(1_800_000_000);
        reg = new Mini6551Registry();
        impl = new MiniAccount();
        address[] memory impls = new address[](1);
        impls[0] = address(impl);
        resolver = new ControlEpochResolver(address(reg), impls, address(0), address(0));
        hook = new ControlEpochHook(resolver);
        usd = new JobUSD();
        acp = new MiniAgenticCommerce(IERC20(address(usd)));
        nft = new TestAgentToken();
        parent = _mint(alice);
        agent = _mint(alice);
        sibling = _mint(alice);
        acctP = _acct(parent);
        _move(alice, acctP, agent);
        _move(alice, acctP, sibling);
        provider = MiniAccount(payable(_acct(agent)));
        siblingAcct = MiniAccount(payable(_acct(sibling)));
        usd.mint(carol, 1_000 ether);
        vm.prank(carol);
        usd.approve(address(acp), type(uint256).max);
    }

    function _mint(address to) internal returns (uint256 id) {
        address m = address(uint160(0xACE000 + ++minters));
        vm.prank(m);
        id = nft.mint();
        vm.prank(m);
        nft.transferFrom(m, to, id);
    }

    function _acct(uint256 id) internal returns (address) {
        return reg.createAccount(address(impl), bytes32(0), block.chainid, address(nft), id);
    }

    function _move(address from, address to, uint256 id) internal {
        vm.prank(from);
        nft.transferFrom(from, to, id);
    }

    function _agentRef() internal view returns (bytes memory) {
        return abi.encode(address(nft), agent, address(impl));
    }

    function _job(address evaluator, uint256 budget) internal returns (uint256 id) {
        vm.prank(carol);
        id = acp.createJob(address(provider), evaluator, block.timestamp + 1 days, "write the campaign", address(hook));
        if (budget > 0) {
            vm.prank(carol);
            acp.setBudget(id, budget, "");
        }
    }

    function _fund(uint256 id) internal {
        vm.prank(carol);
        acp.fund(id, _agentRef());
    }

    /// @dev The provider is the agent's own wallet, so it submits through its account (the root signs for it).
    function _submit(uint256 id, bytes memory opt) internal returns (bool ok, bytes4 err) {
        vm.prank(alice);
        try provider.execute(address(acp), 0, abi.encodeCall(acp.submit, (id, "deliverable", opt)), 0) {
            ok = true;
        } catch (bytes memory e) {
            err = bytes4(e);
        }
    }

    function _complete(uint256 id, address evaluator) internal returns (bool ok, bytes4 err) {
        vm.prank(evaluator);
        try acp.complete(id, "good", "") {
            ok = true;
        } catch (bytes memory e) {
            err = bytes4(e);
        }
    }

    function test_bindsAtFunding_paysTheAgent_andRecordsTheControl() public {
        uint256 id = _job(eve, 100 ether);
        _fund(id);
        ControlEpochHook.Binding memory b = hook.bindingOf(address(acp), id);
        assertEq(b.token, address(nft));
        assertEq(b.tokenId, agent);
        assertEq(b.control, resolver.controlOf(address(nft), agent).fingerprint);
        (bool ok,) = _submit(id, "");
        assertTrue(ok);
        vm.expectEmit(address(hook));
        emit ControlEpochHook.JobCompletedUnder(address(acp), id, address(nft), agent, b.control, eve);
        (ok,) = _complete(id, eve);
        assertTrue(ok);
        assertEq(usd.balanceOf(address(provider)), 100 ether);
    }

    function test_refusesAFundingThatNamesSomeoneElsesAgent() public {
        uint256 id = _job(eve, 100 ether);
        vm.prank(carol);
        vm.expectRevert(ControlEpochHook.NotTheProvidersAgent.selector);
        acp.fund(id, abi.encode(address(nft), sibling, address(impl)));
        MiniAccount other = new MiniAccount();
        vm.prank(carol);
        vm.expectRevert(ControlEpochHook.NotTheProvidersAgent.selector);
        acp.fund(id, abi.encode(address(nft), agent, address(other)));
        vm.prank(carol);
        vm.expectRevert();
        acp.fund(id, "");
    }

    function test_refusesAProviderWalletOnAnUnlistedImplementation() public {
        MiniAccount other = new MiniAccount();
        address wallet = reg.createAccount(address(other), bytes32(0), block.chainid, address(nft), agent);
        vm.prank(carol);
        uint256 id = acp.createJob(wallet, eve, block.timestamp + 1 days, "x", address(hook));
        vm.prank(carol);
        vm.expectRevert(ControlEpochHook.NotTheProvidersAgent.selector);
        acp.fund(id, abi.encode(address(nft), agent, address(other)));
    }

    function test_refusesAnUnguardedAgent() public {
        PlainNFT plain = new PlainNFT();
        plain.mint(alice, 3);
        address acct = reg.createAccount(address(impl), bytes32(0), block.chainid, address(plain), 3);
        vm.prank(carol);
        uint256 id = acp.createJob(acct, eve, block.timestamp + 1 days, "x", address(hook));
        vm.prank(carol);
        vm.expectRevert(ControlEpochHook.Unguarded.selector);
        acp.fund(id, abi.encode(address(plain), uint256(3), address(impl)));
    }

    function test_anAncestorsRoundTripMidJob_haltsTheJob_andTheClientGetsItsMoneyBack() public {
        uint256 id = _job(eve, 100 ether);
        _fund(id);
        _move(alice, bob, parent);
        _move(bob, alice, parent);
        (bool ok, bytes4 err) = _submit(id, "");
        assertFalse(ok);
        assertEq(err, ControlEpochHook.ControlChanged.selector);
        vm.prank(eve);
        acp.reject(id, "control changed", "");
        assertEq(usd.balanceOf(carol), 1_000 ether);
    }

    function test_aSaleAfterSubmission_blocksCompletion() public {
        uint256 id = _job(eve, 100 ether);
        _fund(id);
        (bool ok,) = _submit(id, "");
        assertTrue(ok);
        _move(alice, bob, parent);
        bytes4 err;
        (ok, err) = _complete(id, eve);
        assertFalse(ok);
        assertEq(err, ControlEpochHook.ControlChanged.selector);
    }

    function test_refusesEvaluatorsInsideTheProvidersTree() public {
        uint256 id = _job(address(siblingAcct), 100 ether);
        _fund(id);
        (bool ok,) = _submit(id, "");
        assertTrue(ok);
        vm.prank(alice);
        vm.expectRevert(ControlEpochHook.SelfEvaluation.selector);
        siblingAcct.execute(address(acp), 0, abi.encodeCall(acp.complete, (id, "self", "")), 0);
        uint256 id2 = _job(alice, 100 ether);
        _fund(id2);
        _submit(id2, "");
        bytes4 err;
        (ok, err) = _complete(id2, alice);
        assertEq(err, ControlEpochHook.SelfEvaluation.selector, "the root itself");
    }

    function test_zeroBudgetJob_bindsAtSubmit() public {
        uint256 id = _job(eve, 0);
        (bool ok,) = _submit(id, "");
        assertFalse(ok, "unbound and no agent named: refused");
        (ok,) = _submit(id, _agentRef());
        assertTrue(ok);
        assertEq(hook.bindingOf(address(acp), id).tokenId, agent);
        (ok,) = _complete(id, eve);
        assertTrue(ok);
    }

    function test_refundAfterExpiry_isNeverBlocked() public {
        uint256 id = _job(eve, 100 ether);
        _fund(id);
        _move(alice, bob, parent);
        vm.warp(block.timestamp + 2 days);
        acp.claimRefund(id);
        assertEq(usd.balanceOf(carol), 1_000 ether);
    }

    function test_bindingsArePerJobContract() public {
        uint256 id = _job(eve, 100 ether);
        _fund(id);
        bytes32 bound = hook.bindingOf(address(acp), id).control;
        // anyone can call the hook, but only writes under its own address
        bytes4 fundSel = hook.FUND();
        bytes4 completeSel = hook.COMPLETE();
        bytes memory ref = _agentRef();
        vm.prank(bob);
        vm.expectRevert();
        hook.beforeAction(id, fundSel, ref);
        assertEq(hook.bindingOf(address(acp), id).control, bound);
        vm.prank(address(acp));
        vm.expectRevert(ControlEpochHook.NotBound.selector);
        hook.beforeAction(id + 1, completeSel, abi.encode(bytes32(0), bytes("")));
    }

    function test_theSpecsFundSignature_bindsToo() public {
        uint256 id = _job(eve, 100 ether);
        bytes4 sel = hook.FUND_WITH_BUDGET();
        bytes memory ref = _agentRef();
        vm.prank(address(acp));
        hook.beforeAction(id, sel, ref);
        assertEq(hook.bindingOf(address(acp), id).tokenId, agent);
    }

    function test_selectorsMatchTheKernel_andERC165() public view {
        assertEq(hook.FUND(), acp.fund.selector);
        assertEq(hook.SUBMIT(), acp.submit.selector);
        assertEq(hook.COMPLETE(), acp.complete.selector);
        assertTrue(hook.supportsInterface(type(IACPHook).interfaceId));
        assertTrue(hook.supportsInterface(0x01ffc9a7));
        assertFalse(hook.supportsInterface(0xdeadbeef));
    }
}
