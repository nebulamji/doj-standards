// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {IACPHook, IACPJobs} from "./ControlEpochHook.sol";

/// @title MiniAgenticCommerce
/// @notice A minimal ERC-8183 job escrow: the reference implementation's state machine, roles, function signatures
/// and hook calls (with the spec's `data` encodings), without its upgrade proxy, admin roles, fees or hook whitelist.
/// It exists so ERC-8183 hooks can be tested on a kernel we can deploy; it is not Virtuals' or the ERC authors'
/// deployment. One payment token per contract. `claimRefund` is not hookable, per the spec.
contract MiniAgenticCommerce is ReentrancyGuard {
    using SafeERC20 for IERC20;

    IERC20 public immutable paymentToken;
    uint256 public jobCounter;
    mapping(uint256 => IACPJobs.Job) internal _jobs;

    event JobCreated(uint256 indexed jobId, address indexed client, address indexed provider, address evaluator, uint256 expiredAt, address hook);
    event BudgetSet(uint256 indexed jobId, uint256 amount);
    event JobFunded(uint256 indexed jobId, address indexed client, uint256 amount);
    event JobSubmitted(uint256 indexed jobId, address indexed provider, bytes32 deliverable);
    event JobCompleted(uint256 indexed jobId, address indexed evaluator, bytes32 reason);
    event JobRejected(uint256 indexed jobId, address indexed rejector, bytes32 reason);
    event JobExpired(uint256 indexed jobId);
    event PaymentReleased(uint256 indexed jobId, address indexed provider, uint256 amount);
    event Refunded(uint256 indexed jobId, address indexed client, uint256 amount);

    error InvalidJob();
    error WrongStatus();
    error Unauthorized();
    error ZeroAddress();
    error ExpiryTooShort();

    constructor(IERC20 paymentToken_) {
        paymentToken = paymentToken_;
    }

    function getJob(uint256 jobId) external view returns (IACPJobs.Job memory) {
        return _jobs[jobId];
    }

    function createJob(address provider, address evaluator, uint256 expiredAt, string calldata description, address hook)
        external
        returns (uint256 jobId)
    {
        if (provider == address(0) || evaluator == address(0)) revert ZeroAddress();
        if (expiredAt <= block.timestamp + 5 minutes) revert ExpiryTooShort();
        jobId = ++jobCounter;
        _jobs[jobId] = IACPJobs.Job(jobId, msg.sender, provider, evaluator, description, 0, expiredAt, IACPJobs.JobStatus.Open, hook);
        emit JobCreated(jobId, msg.sender, provider, evaluator, expiredAt, hook);
    }

    function setBudget(uint256 jobId, uint256 amount, bytes calldata optParams) external nonReentrant {
        IACPJobs.Job storage job = _job(jobId);
        if (job.status != IACPJobs.JobStatus.Open) revert WrongStatus();
        if (msg.sender != job.client && msg.sender != job.provider) revert Unauthorized();
        bytes memory data = abi.encode(amount, optParams);
        _before(job.hook, jobId, data);
        job.budget = amount;
        emit BudgetSet(jobId, amount);
        _after(job.hook, jobId, data);
    }

    function fund(uint256 jobId, bytes calldata optParams) external nonReentrant {
        IACPJobs.Job storage job = _job(jobId);
        if (job.status != IACPJobs.JobStatus.Open || block.timestamp >= job.expiredAt) revert WrongStatus();
        if (msg.sender != job.client) revert Unauthorized();
        _before(job.hook, jobId, optParams);
        job.status = IACPJobs.JobStatus.Funded;
        if (job.budget > 0) paymentToken.safeTransferFrom(job.client, address(this), job.budget);
        emit JobFunded(jobId, job.client, job.budget);
        _after(job.hook, jobId, optParams);
    }

    function submit(uint256 jobId, bytes32 deliverable, bytes calldata optParams) external nonReentrant {
        IACPJobs.Job storage job = _job(jobId);
        if (job.status != IACPJobs.JobStatus.Funded && (job.status != IACPJobs.JobStatus.Open || job.budget > 0)) {
            revert WrongStatus();
        }
        if (msg.sender != job.provider) revert Unauthorized();
        bytes memory data = abi.encode(deliverable, optParams);
        _before(job.hook, jobId, data);
        job.status = IACPJobs.JobStatus.Submitted;
        emit JobSubmitted(jobId, job.provider, deliverable);
        _after(job.hook, jobId, data);
    }

    function complete(uint256 jobId, bytes32 reason, bytes calldata optParams) external nonReentrant {
        IACPJobs.Job storage job = _job(jobId);
        if (job.status != IACPJobs.JobStatus.Submitted) revert WrongStatus();
        if (msg.sender != job.evaluator) revert Unauthorized();
        bytes memory data = abi.encode(reason, optParams);
        _before(job.hook, jobId, data);
        job.status = IACPJobs.JobStatus.Completed;
        if (job.budget > 0) paymentToken.safeTransfer(job.provider, job.budget);
        emit JobCompleted(jobId, job.evaluator, reason);
        emit PaymentReleased(jobId, job.provider, job.budget);
        _after(job.hook, jobId, data);
    }

    function reject(uint256 jobId, bytes32 reason, bytes calldata optParams) external nonReentrant {
        IACPJobs.Job storage job = _job(jobId);
        IACPJobs.JobStatus s = job.status;
        if (s == IACPJobs.JobStatus.Open) {
            if (msg.sender != job.client) revert Unauthorized();
        } else if (s == IACPJobs.JobStatus.Funded || s == IACPJobs.JobStatus.Submitted) {
            if (msg.sender != job.evaluator) revert Unauthorized();
        } else {
            revert WrongStatus();
        }
        bytes memory data = abi.encode(reason, optParams);
        _before(job.hook, jobId, data);
        job.status = IACPJobs.JobStatus.Rejected;
        if (s != IACPJobs.JobStatus.Open && job.budget > 0) paymentToken.safeTransfer(job.client, job.budget);
        emit JobRejected(jobId, msg.sender, reason);
        _after(job.hook, jobId, data);
    }

    function claimRefund(uint256 jobId) external nonReentrant {
        IACPJobs.Job storage job = _job(jobId);
        if (job.status != IACPJobs.JobStatus.Funded && job.status != IACPJobs.JobStatus.Submitted) revert WrongStatus();
        if (block.timestamp < job.expiredAt) revert WrongStatus();
        job.status = IACPJobs.JobStatus.Expired;
        if (job.budget > 0) paymentToken.safeTransfer(job.client, job.budget);
        emit JobExpired(jobId);
        emit Refunded(jobId, job.client, job.budget);
    }

    function _job(uint256 jobId) internal view returns (IACPJobs.Job storage job) {
        job = _jobs[jobId];
        if (job.id == 0) revert InvalidJob();
    }

    function _before(address hook, uint256 jobId, bytes memory data) internal {
        if (hook != address(0)) IACPHook(hook).beforeAction(jobId, msg.sig, data);
    }

    function _after(address hook, uint256 jobId, bytes memory data) internal {
        if (hook != address(0)) IACPHook(hook).afterAction(jobId, msg.sig, data);
    }
}
