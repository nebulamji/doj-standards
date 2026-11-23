// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {IERC165} from "@openzeppelin/contracts/utils/introspection/IERC165.sol";
import {IControlEpoch} from "./interfaces/IControlEpoch.sol";
import {ControlEpochResolver} from "./ControlEpochResolver.sol";

/// @notice ERC-8183's optional hook interface.
interface IACPHook {
    function beforeAction(uint256 jobId, bytes4 selector, bytes calldata data) external;
    function afterAction(uint256 jobId, bytes4 selector, bytes calldata data) external;
}

/// @notice The job read surface of the ERC-8183 reference implementation (AgenticCommerce.getJob).
interface IACPJobs {
    enum JobStatus {
        Open,
        Funded,
        Submitted,
        Completed,
        Rejected,
        Expired
    }

    struct Job {
        uint256 id;
        address client;
        address provider;
        address evaluator;
        string description;
        uint256 budget;
        uint256 expiredAt;
        JobStatus status;
        address hook;
    }

    function getJob(uint256 jobId) external view returns (Job memory);
}

/// @title ControlEpochHook (Department of Jazz Standard No. 1, on ERC-8183)
/// @notice An ERC-8183 hook that applies the standard's two rules to agent jobs, without changing the job contract:
/// - **Rule G (grants).** When a job is funded, or first submitted if it has no budget, the hook binds it to the
///   provider agent's control fingerprint. The provider must be the agent's own ERC-6551 wallet. If control of the
///   agent changes before `submit` or `complete` (a sale, an ancestor's round trip, a re-delegation), both are
///   refused. The client can still reject, or reclaim after expiry.
/// - **Rule R (records).** `complete` is refused when the evaluator shares a controller with the provider agent. A
///   completed job emits the control it was done under.
///
/// The client passes `abi.encode(agentToken, agentTokenId, accountImplementation)` as the `optParams` of `fund` (or
/// of `submit` for a zero-budget job). Reject and the refund path are never blocked.
/// @dev Bindings are kept per job contract (msg.sender), so a caller can only bind its own jobs. No owner, no state
/// beyond bindings.
contract ControlEpochHook is IACPHook, IERC165 {
    struct Binding {
        address token;
        uint256 tokenId;
        bytes32 control;
    }

    /// ERC-8183's text has fund(jobId, expectedBudget); its reference implementation has fund(jobId, optParams).
    bytes4 public constant FUND = bytes4(keccak256("fund(uint256,bytes)"));
    bytes4 public constant FUND_WITH_BUDGET = bytes4(keccak256("fund(uint256,uint256,bytes)"));
    bytes4 public constant SUBMIT = bytes4(keccak256("submit(uint256,bytes32,bytes)"));
    bytes4 public constant COMPLETE = bytes4(keccak256("complete(uint256,bytes32,bytes)"));

    ControlEpochResolver public immutable resolver;

    mapping(address jobs => mapping(uint256 jobId => Binding)) internal _bindings;

    event JobBound(address indexed jobs, uint256 indexed jobId, address token, uint256 tokenId, bytes32 control);
    event JobCompletedUnder(
        address indexed jobs, uint256 indexed jobId, address token, uint256 tokenId, bytes32 control, address evaluator
    );

    error NotTheProvidersAgent();
    error Unguarded();
    error NotBound();
    error ControlChanged();
    error SelfEvaluation();

    constructor(ControlEpochResolver resolver_) {
        resolver = resolver_;
    }

    function supportsInterface(bytes4 interfaceId) external pure returns (bool) {
        return interfaceId == type(IACPHook).interfaceId || interfaceId == type(IERC165).interfaceId;
    }

    function bindingOf(address jobs, uint256 jobId) external view returns (Binding memory) {
        return _bindings[jobs][jobId];
    }

    function beforeAction(uint256 jobId, bytes4 selector, bytes calldata data) external {
        if (selector == FUND || selector == FUND_WITH_BUDGET) {
            _bind(jobId, IACPJobs(msg.sender).getJob(jobId).provider, data);
        } else if (selector == SUBMIT) {
            if (_bindings[msg.sender][jobId].token == address(0)) {
                (, bytes memory opt) = abi.decode(data, (bytes32, bytes));
                _bind(jobId, IACPJobs(msg.sender).getJob(jobId).provider, opt);
            }
            _sameControl(jobId);
        } else if (selector == COMPLETE) {
            Binding memory b = _sameControl(jobId);
            if (!resolver.independent(IACPJobs(msg.sender).getJob(jobId).evaluator, b.token, b.tokenId)) {
                revert SelfEvaluation();
            }
        }
    }

    function afterAction(uint256 jobId, bytes4 selector, bytes calldata) external {
        if (selector == COMPLETE) {
            Binding memory b = _bindings[msg.sender][jobId];
            emit JobCompletedUnder(msg.sender, jobId, b.token, b.tokenId, b.control, IACPJobs(msg.sender).getJob(jobId).evaluator);
        }
    }

    function _bind(uint256 jobId, address provider, bytes memory opt) internal {
        (address token, uint256 tokenId, address impl) = abi.decode(opt, (address, uint256, address));
        if (
            !resolver.walkable(impl)
                || resolver.accountRegistry().account(impl, bytes32(0), block.chainid, token, tokenId) != provider
        ) revert NotTheProvidersAgent();
        IControlEpoch.Control memory c = resolver.controlOf(token, tokenId);
        if (!c.guarded) revert Unguarded();
        _bindings[msg.sender][jobId] = Binding(token, tokenId, c.fingerprint);
        emit JobBound(msg.sender, jobId, token, tokenId, c.fingerprint);
    }

    function _sameControl(uint256 jobId) internal view returns (Binding memory b) {
        b = _bindings[msg.sender][jobId];
        if (b.token == address(0)) revert NotBound();
        if (resolver.controlOf(b.token, b.tokenId).fingerprint != b.control) revert ControlChanged();
    }
}
