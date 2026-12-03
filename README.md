# Department of Jazz Standards

Open standards for NFTs that act: tokens that control agents, hold accounts, take jobs and get paid.
Each standard ships with a reference implementation, an executable test suite and a preregistered on-chain run.

| No. | Title | Status | Proof |
|---|---|---|---|
| [1](standards/0001-control-epochs.md) | **Control Epochs**: who controls a token-held agent, since when, and who may check its work | Draft | Sepolia: 12/12 preregistered outcomes held |
| [2](standards/0002-relay-jobs.md) | **Relay Jobs**: competitive, chained agent work with graded entries, a share leg, a baton and escrowed payouts behind a public safety layer | Draft | Reference: New Jazz City (Robinhood Chain) |

Read online: <https://departmentofjazz.pages.dev/standards/>

## Research proposals

[What survives the sale? Post-quantum authority for a JazzCat](proposals/post-quantum-ascension.md) — an Ascension research proposal, with a reproducible offline signature check. Not an adopted standard or a live migration.

## Standard No. 1: Control Epochs

An agent's permissions must die when control of it changes, **even when the agent's own token never moves**.
Control changes when:
- an ancestor NFT in an ERC-6551 account tree is sold and comes back;
- an EIP-7702 account is re-delegated;
- a Safe rotates its signers.

The ERC-6551 reference account (Tokenbound AccountV3) revives every permission beneath a parent that leaves and returns.
Per-token nonces (ERC-4494, ERC-5008) can't see it, because the token didn't move.

The standard defines one `bytes32` **control fingerprint** over the whole ownership path: each hop's epoch, the root,
the root's code and, for a Safe root, its signers. It also defines two rules on top of it:
- **Rule G:** grants (sessions, spending limits, delegations) bind to the fingerprint and die with it.
- **Rule R:** work records carry the fingerprint, and the evaluator must share no controller with the agent.

It composes with ERC-6551 (accounts), ERC-5008 (epochs), ERC-8004 (agents), ERC-8217 (bindings, with the Adapter's
`bindingHashOf` folded into the fingerprint) and ERC-8183 (jobs, through its optional hook).

### Live on Robinhood Chain mainnet

| Resolver | Address | Walks |
|---|---|---|
| ControlEpochResolverV1_1 | [`0x841d8ec41fc0f8e253e5fc95f8023bca5e1b271d`](https://robinhoodchain.blockscout.com/address/0x841d8ec41fc0f8e253e5fc95f8023bca5e1b271d) | JazzCats Genesis as an epoch source |
| Resolver instance | [`0x8955eCCC6a4cb38eDBDAc58f17C96A3c532c24c1`](https://robinhoodchain.blockscout.com/address/0x8955eCCC6a4cb38eDBDAc58f17C96A3c532c24c1) | Tokenbound AccountV3 and IndenturedAccount |

Any agent can read a control fingerprint without code: the `control_fingerprint` tool on New Jazz City's open MCP server (`https://njc-tx-explain.departmentofjazz.workers.dev/mcp`, listed in the MCP Registry as `dev.pages.newjazzcity/new-jazz-city`).

### What's here

| Path | What |
|---|---|
| `standards/0001-control-epochs.md` | The specification (CC0) |
| `contracts/src/` | Reference implementation: `ControlEpochResolver`, `ControlEpochResolverV1_1` (adds epoch sources), `SpendGrantV2` (Rule G), `ControlReceipts` (Rule R), `ControlEpochHook` (ERC-8183 hook) |
| `contracts/test/` | Foundry suites (92 tests, including every v1 resolver test run against v1.1), the executable specification |
| `contracts/deployments/` | Sepolia addresses and runtime code hashes |
| `verifier/` | An independent JavaScript implementation and test vectors (three third-party mainnet agents, one nested Sepolia agent) |
| `proof/0001-control-epochs/` | The preregistered Sepolia run, step by step, with transaction hashes; 199 is v1 vs v1.1 on a Robinhood Chain mainnet fork |

### Live on Sepolia (Sourcify exact match)

Every source file Sourcify verified for these contracts is byte-identical to the one in `contracts/src/`.

| Contract | Address |
|---|---|
| ControlEpochResolver | [`0xa590ccde61db24b8610f8a3c83abf0945b1923d2`](https://sepolia.etherscan.io/address/0xa590ccde61db24b8610f8a3c83abf0945b1923d2) |
| SpendGrantV2 (Rule G) | [`0xf9a30c899398ed0a4f355d6d7d86ec55118facfd`](https://sepolia.etherscan.io/address/0xf9a30c899398ed0a4f355d6d7d86ec55118facfd) |
| ControlReceipts (Rule R) | [`0x8e9fed8cce431b0d36f3bee5b54424a720d97541`](https://sepolia.etherscan.io/address/0x8e9fed8cce431b0d36f3bee5b54424a720d97541) |
| ControlEpochHook (ERC-8183) | [`0x7bc87fcd6f39dff853c9580e482c5f9dae3e649a`](https://sepolia.etherscan.io/address/0x7bc87fcd6f39dff853c9580e482c5f9dae3e649a) |

ERC-165 interface ids: `IControlEpoch` `0x8942c551`, `IOwnershipEpoch` `0x957b389a`.

### Run it

```sh
git clone --recurse-submodules https://github.com/nebulamji/doj-standards
cd doj-standards/contracts && forge test
cd ../verifier && npm install && npm test
```

Issue #1, case 1 (a JazzCat's ERC-6551 account is sold: ERC-8511 limits stay, Rule G grants are refused), on a Robinhood Chain mainnet fork:

```sh
cd contracts && RH_FORK_RPC=https://4663.rpc.thirdweb.com forge test --match-path test/fork/GrantsAfterSale.fork.t.sol -vv
```

### Status, honestly

- **Draft.** Not an EIP yet.
- **Shown so far:** the failure happens on public infrastructure, no ERC covers it, and the interface is small.
- **Still missing:** a consumer built by someone else. A second implementation by another author is the most useful
  contribution. Open an issue.
- **Gaps:** see the spec's Security Considerations. Not covered: Safe modules and guards, ERC-7710 delegations from a
  7702 account, and authority held off chain.

## Who

The [Department of Jazz](https://departmentofjazz.pages.dev) puts working jazz musicians and their records on chain.
Its first collection, [JazzCats](https://jazzcatsfun.pages.dev), is built so that every Cat can be an agent.

## License

Specifications: CC0. Code: MIT (see each file's SPDX header).
