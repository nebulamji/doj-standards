---
title: Control Epochs for Token-Controlled Agents
description: Who controls an NFT-held agent through nested ERC-6551 accounts, since when, and who may check its work
author: Department of Jazz
discussions-to: https://github.com/nebulamji/doj-standards/issues
status: Draft
type: Standards Track
category: ERC
created: 2026-11-09
requires: 165, 721, 1271, 6551, 8004, 8217
---

# Department of Jazz Standard No. 1: Control Epochs

## Abstract

An ERC-721 token that controls an agent is often held by another token's ERC-6551 account, which may be held by yet
another. The party really in control is the **root** of that ownership path, and control changes whenever **any token
on the path** changes hands, even when the agent's own token never moves.

This standard defines the **control fingerprint**, one `bytes32` that commits to:
- the whole path;
- each token's ownership epoch (ERC-5008 or `IOwnershipEpoch`);
- the root;
- the root's code;
- when the root is a Safe, its signers, threshold, enabled modules, singleton, guards and fallback handler (v1.2).

It also defines two rules built on the fingerprint:
- **Grants** (sessions, spending limits, delegations) bind to the fingerprint and die with it.
- **Work records** carry the fingerprint, so history can be attributed to the control under which it was made. They
  refuse an evaluator that shares any controller with the agent.

## Motivation

The failure exists today on public infrastructure, between parties who don't share code.

1. **Permissions revive across an ancestor's round trip.** Tokenbound AccountV3, the reference ERC-6551
   account implementation, keys every permission by the root owner of the account tree and never clears it
   (`Permissioned.sol`; `AccountV3._isValidSigner` and `_isValidExecutor`). When a parent token is sold and later
   returns, every permission anywhere beneath it comes back.
   - Any check of the form "the current owner signed", including ERC-1271 through the parent's account, revives the
     same way.
   - On Sepolia, a spending grant on a child employee was refused while the parent was sold, then paid again after the
     parent returned. That grant was bound to the child's own ERC-5008-style epoch (SpendGrant v1, `0x6ab5…28cf`). The
     child's epoch never moved (proof 187–190).
   - Per-token nonces (ERC-4494, ERC-5008) cannot see this, because the token didn't move.
2. **Control changes without any token moving.** We sampled 150 agent ids at random from one range (30000–56000) of
   the Ethereum mainnet identity registry. 92 were bound through the official ERC-8217 Adapter, and 60 of those were
   one collection. **24 of the 92 were held by EIP-7702-delegated EOAs**, 17 of them through the same delegate. This
   isn't a census of all bound agents, but it shows the case is already live. A re-delegation changes
   what code speaks for the holder. A Safe signer rotation does the same for a Safe holder.
3. **Reputation is sold with the token.** ERC-8004 feedback is keyed to the agent id. A buyer inherits every review
   earned under the seller's operation, and no reader can tell the two apart. This is called "reputation laundering"
   in industry writing. The only fix on offer is a paid off-chain score.
4. **Independence is checked by address.** ERC-8004 lets the requester name any validator, and ERC-8183 allows the
   client to evaluate. A validator that is a sibling agent, held in the same owner's account tree, passes every
   address check: it is neither the agent nor the agent's owner. On Sepolia, the reference implementation refused
   exactly that evaluator (proof 192).

Nested holdings are rare today (0 of 92 in our mainnet sample). They are the normal case for NFT swarms, where agents hold
agents. They are also the case every per-token mechanism gets wrong.

## Specification

The key words "MUST", "MUST NOT", "SHOULD" and "MAY" are to be interpreted as in RFC 2119 and RFC 8174.

### The resolver interface

```solidity
interface IControlEpoch {
    struct Control { address root; bytes32 fingerprint; uint8 depth; bool guarded; }
    function controlOf(address token, uint256 tokenId) external view returns (Control memory);
    function controlOfAgent(uint256 agentId) external view returns (Control memory);
    function rootOf(address account) external view returns (address);
    function independent(address evaluator, address token, uint256 tokenId) external view returns (bool);
}
```

The ERC-165 interface id is `0x8942c551`. A resolver MUST NOT be able to change its configuration after deployment.

### Walking the path

Starting from `owner = ownerOf(token, tokenId)`, a resolver repeats the following while `owner` is a **walkable
account**:
- record the hop;
- set `(token, tokenId)` to the account's token;
- set `owner = ownerOf(token, tokenId)`.

A walkable account is an address whose code is exactly the 173-byte ERC-6551 account layout (ERC-1167 header,
implementation, ERC-1167 footer, salt, chainId, tokenContract, tokenId). In addition:
- its implementation MUST be on the resolver's fixed allowlist;
- its chainId MUST equal the current chain;
- the ERC-6551 registry MUST derive exactly this address for those values.

The first owner that is not walkable is the **root**. A resolver MUST revert after 8 hops (this also catches cycles).

### Epochs

A token's epoch is, in order of preference:
- `ownershipEpoch(tokenId)` when it declares `IOwnershipEpoch` (ERC-165 id `0x957b389a`), or when the resolver names
  it as an **epoch source** (v1.1, below);
- `nonce(tokenId)` when it declares ERC-5008 (`0xce03fdab`);
- otherwise `0`, with that hop **unguarded**.

**Epoch sources (v1.1).**
- **What they are.** A resolver MAY name, at construction and forever, token contracts that keep the `IOwnershipEpoch` guarantee without declaring it through ERC-165: an `ownershipEpoch(uint256)` that rises on every change of hands and never decreases.
- **Why.** Immutable collections deployed before this standard can then be guarded without being redeployed.
- **The rule for naming one.**
  - The resolver MUST expose `epochSource(token)`.
  - It MUST NOT add or remove a source after construction.
  - Naming a token is a claim about that token's code, so a reader SHOULD check each named source before relying on the resolver.
  - **Only the counter property is required.** A named source need not emit `OwnershipEpochAdvanced`, and it may return `0` for a token that does not exist (`ownerOf` reverts for one anyway). Indexers MUST NOT rely on the event for named sources.
- **Compatibility.**
  - For every token that is not named, v1.1 returns exactly what v1 returns.
  - A named token's fingerprint differs from v1's, because v1 records it as epoch `0`, unguarded.

`guarded` is true only when every hop is guarded and the root is not account-shaped. A non-walkable account (unknown
implementation, another chain, not derived by the registry) controls from somewhere the resolver cannot see.

### The fingerprint (normative encoding)

```
start  = keccak256(abi.encode(keccak256("DoJ.ControlEpoch.v1"), chainId))
h      = keccak256(abi.encode(start, token, tokenId, epoch, guarded))
for each hop (account, token', tokenId', epoch', guarded'):
h      = keccak256(abi.encode(h, account, token', tokenId', epoch', guarded'))
fingerprint = keccak256(abi.encode(h, root, rootCode, safeSet))
```

- `rootCode` is `bytes32(0)` when the root has no code (so balance and nonce never matter), and otherwise its code
  hash (so an EIP-7702 re-delegation changes it).
- `safeSet`, when the root is a Safe, is
  `keccak256(abi.encode(threshold, owners, trusted, singleton, modulesRead, modules, slotsRead, [guard, fallbackHandler, moduleGuard]))`
  (v1.2), and otherwise `bytes32(0)`. A root is a Safe when it answers `getThreshold()` and `getOwners()` with a
  non-empty owner list, **or** when its code hash is on the allowlist of Safe proxy codes, even if those getters fail.
  An allowlisted proxy whose owners can't be read is a Safe that can't be read (unguarded), never an ordinary root; its
  `threshold` and `owners` encode as `0` and the empty list.
  - `singleton` is what the proxy's own `masterCopy()` returns. A SafeProxy answers that call itself; every other call
    runs in the singleton's code, so a replaced singleton could misreport the rest (including slot 0).
  - `trusted` is true when the root's code hash is on the resolver's allowlist of Safe proxy codes and `singleton` is
    on its allowlist of Safe singletons. Both lists are fixed at construction, like the walkable implementations.
  - `modules` is every enabled module, in list order, from one `getModulesPaginated(0x…01, 65)` call. It is complete
    only with at most 64 modules and `next == 0x…01`. Safe 1.3.0 and 1.4.x return different paging cursors, so v1.2
    never pages.
  - the three words are `getStorageAt(slot, 1)` at `keccak256("guard_manager.guard.address")`,
    `keccak256("fallback_manager.handler.address")` and `keccak256("module_manager.module_guard.address")` (Safe 1.5).
  - The result is **unguarded** (fail closed, so Rule G refuses grants on that path) unless the owners were read and
    `trusted`, `modulesRead` and `slotsRead` all hold. A read fails when a call fails or answers anything but the
    exact ABI shape (offsets, lengths, clean address words). A v1.2 resolver reads such an answer as failed; it never
    reverts on it.
  - v1 and v1.1 committed to `keccak256(abi.encode(threshold, owners))` only. For a root that is not a Safe all three
    versions give the same fingerprint; for a Safe root, v1.2's differs from v1.1's.

**Safe roots under v1.1 count as unguarded.** A v1 or v1.1 resolver cannot see a Safe's modules, guards, fallback
handler or singleton, so its fingerprint for a Safe root does not change when any of them does. Until a v1.2 resolver is
deployed on a chain, a reader relying on a v1 or v1.1 resolver there MUST treat a path whose root is a Safe as
unguarded (Rule G: no grants on it), whatever `guarded` says.

For an ERC-8004 agent held by the configured ERC-8217 binder, with an ERC-721 binding, `start` becomes:

```
keccak256(abi.encode(keccak256("DoJ.ControlEpoch.Agent.v1"), chainId, agentRegistry, agentId, binder, bindingHashOf(agentId)))
```

The walk then begins at the bound token. Any other agent resolves as the token `(agentRegistry, agentId)`.

### Rule G: grants

A contract that honours authority granted by a token's controller (a spending limit, a session, a delegation) MUST:
- record the fingerprint at the time of the grant;
- refuse the grant whenever the current fingerprint differs from it;
- refuse to accept a grant on an unguarded path;
- verify the grantor's signature against the current root.

### Rule R: records

A work record (receipt, validation, review) about a token-controlled agent MUST:
- carry the fingerprint current when the work was recorded;
- refuse a record that names a fingerprint other than the current one;
- refuse an evaluator for which `independent(evaluator, token, tokenId)` is false. Independence compares the
  controller sets on both sides: each set is the resolved root, plus the root's Safe owners and enabled modules if any.
  Under v1.2, `independent` is false whenever either side is a Safe whose controller set can't be read in full or
  isn't trusted (see `safeSet`).
  Under v1.2, both sides are compared at the same control level: every controller and the evaluator itself count as
  their own address and as the root each resolves to through walkable ERC-6551 accounts, so a Safe owner or module that
  is a token-bound account is caught whether the evaluator names the account or its holder. A path that can't be
  resolved, including one that ends at an ERC-6551 account the resolver can't walk, is never called independent.
- record a given work digest at most once per agent.

Readers SHOULD report the record earned under the current fingerprint separately from the record inherited from
earlier ones.

## Rationale

- **Hash the path instead of counting moves.** A path-wide counter would need every token to cooperate. A fingerprint
  is computed from public state that already exists: `ownerOf`, epochs, code and Safe owners. Any token that declares
  an epoch is protected at once, wherever it sits in the tree.
- **Why not ERC-6551 `state()`.** An account's `state()` changes whenever the account itself acts, so a buyer can
  detect a drained account. It doesn't change when an ancestor changes hands, or when the account's own token is sold
  without the account acting. It answers "did this account act", not "who controls it now".
- **Why unguarded instead of refusing.** Most deployed collections declare no epoch (0 of 92 in our mainnet sample).
  Refusing to resolve them would hide the root. Reporting it with `guarded = false` serves detection, while Rule G
  refuses authority on such paths.
- **Why the root's code and the Safe's whole configuration.** These are the common ways control changes with no token
  moving. A Safe's owners and threshold are not all of its control: an enabled module executes as the Safe with no
  signatures, so one extra module bypasses an N-of-M threshold; a guard or fallback handler changes what the Safe
  executes and answers; and the singleton is the code the proxy runs, so a delegatecall that rewrites slot 0 can swap in
  a look-alike that reports the same owners. v1.2 commits to all of them (reported by Palisec, 2026-11-28, on a
  Robinhood Chain fork with a 2-of-N Safe). ERC-7710 delegations issued by a 7702 account are still not covered.
- **Composes with, does not replace:**
  - ERC-5008 and IOwnershipEpoch supply the epochs.
  - ERC-6551 supplies the accounts.
  - ERC-8217 supplies the binding.
  - ERC-8323's live `isSourceNFTOwnershipValid` answers "does the holder still own the source", and this answers
    "has control changed since".
  - ERC-8004 validation responses can apply Rule R unchanged.
  - ERC-8183 jobs get both rules through ERC-8183's own optional hook (`IACPHook`), with no change to the job
    contract. A job binds to the provider agent's fingerprint when funded. `submit` and `complete` are refused after a
    change of control, and `complete` is refused for a non-independent evaluator. Reject and refund are never
    blocked.
  - ERC-8294 validator networks can use `independent` as their missing definition of "distinct operator".

## Backwards Compatibility

The standard is read-only and works on any ERC-721. Tokens that declare no epoch resolve, but stay unguarded. Upgrading
such a collection means adding `IOwnershipEpoch` (one counter per token, incremented on every transfer). A collection
that already keeps such a counter without declaring it can instead be named as an epoch source in a v1.1 resolver.

## Reference Implementation

All three contracts are on Ethereum Sepolia with a Sourcify exact match. Their sources are in `contracts/src/` of this
repository, byte-identical to the verified ones:
- `ControlEpochResolver` `0xa590ccde61db24b8610f8a3c83abf0945b1923d2`;
- `SpendGrantV2` (Rule G) `0xf9a30c899398ed0a4f355d6d7d86ec55118facfd`;
- `ControlReceipts` (Rule R) `0x8e9fed8cce431b0d36f3bee5b54424a720d97541`.

Two consumers built on them, also live on Sepolia with a Sourcify exact match:
- `ControlEpochHook`, an ERC-8183 hook (`0x7bc87fcd6f39dff853c9580e482c5f9dae3e649a`). 9/9 preregistered outcomes
  held on a minimal ERC-8183 kernel.
- `RidaPayroll` and `CommunityPool`, which pay checked work only under the current control
  (`0x1498c912b957bb3ddecfb285f7928f34c5aba108`, `0xdbf3f8b0884be4be16573b65a019562f74f03216`). 10/10 held.

v1.1 (epoch sources) is `contracts/src/ControlEpochResolverV1_1.sol`. Every v1 resolver test also runs against it
(`ControlEpochResolverV1_1AsV1.t.sol`), plus six of its own. Proof 199 deploys v1 and v1.1 on a Robinhood Chain mainnet
fork and walks a real JazzCats Genesis Cat through a sale and a buyback. The Genesis contract counts epochs but declares
none. Under v1 the bought-back fingerprint equals the original; under v1.1 it does not. The JavaScript verifier takes
`epochSources` in its config and reproduces both fork fingerprints exactly.

A second implementation, in JavaScript by the same author, is `verifier/src/control-epoch.mjs` in this repository. It never calls the
resolver. An implementation by someone else is still wanted.
Given `safeProxies` and `safeSingletons` in its config it computes v1.2's `safeSet` with the same raw calls, gas caps and
shape checks as the contract (`verifier/test/safe-v12.test.mjs` checks its encoding against Foundry's). Without them it
computes v1 / v1.1's, and reports a Safe root as unguarded per "Safe roots under v1.1 count as unguarded", keeping
the resolver's own answer as `resolverGuarded`.

At depth 1, `controlOf` costs about 31k gas, excluding the 21k transaction base.

v1.2 (a Safe root's whole configuration) is `contracts/src/ControlEpochResolverV1_2.sol`. Its fork suite
(`SafeControlFork`) reproduces the v1.1 gap on Robinhood Chain mainnet and covers v1.2's commitment, its fail-closed
reads and module paging. Not deployed yet.

## Test Cases

The preregistered Sepolia run behind every claim above is in `proof/0001-control-epochs/`, one file per step
(178–198), each with its transaction hashes.


`verifier/test/vectors/control-epoch.json` holds six vectors:
- three third-party mainnet agents, at Ethereum block 26379823;
- one nested Sepolia employee, before and after each of two parent round trips.

Each vector reseals offline with `sealPath()`. The Solidity suites (`ControlEpochResolver.t.sol`,
`ControlEpochNested.t.sol`, `ControlReceipts.t.sol`, and `SpendGrantV2.t.sol`, which ports the full v1 suite) and the
fork suites (Sepolia: real AccountV3, registry and Adapter; mainnet: third-party agents) are the executable
specification.

## Security Considerations

- **Independence is necessary, not sufficient.** `independent` sees control relations on chain. It cannot see two
  keys held by one person.
- **Implementations on the allowlist are trusted to follow the ERC-6551 owner.** An upgradeable account implementation
  can change what "owner" means without changing the fingerprint. Allowlist only implementations whose control rule
  is fixed.
- **Not covered:** ERC-7710 delegations issued by a 7702 account; authority held off chain; and, before v1.2, Safe
  modules, guards, the fallback handler and the singleton. Each can act for the root without changing the fingerprint.
  A v1.1 resolver is still deployed: a reader whose roots may be Safes MUST use v1.2, or treat any Safe root under
  v1.1 as unguarded (see "Safe roots under v1.1 count as unguarded").
- **What a module can still do under v1.2.** v1.2 makes enabling or removing a module a change of control; it cannot
  limit what an already-enabled module does. A grant made while a module is enabled is a grant to everyone that module
  answers to. Readers SHOULD show a Safe root's modules next to its owners.
- **Cross-chain accounts are opaque.** An account whose token lives on another chain resolves as an unguarded root.
- **Liveness.** Under v1 and v1.1 a root can make resolution revert (for example, a `getOwners` that returns malformed
  data). That only blocks grants and records about its own tokens. v1.2 checks the shape of every Safe answer and reads
  a malformed one as failed (unguarded, or not a Safe), so a Safe-shaped root can no longer make it revert.
- **Restoring a configuration restores its fingerprint.** The Safe commitment covers the current configuration only.
  If a module is enabled and later removed, with everything else back as it was, the earlier fingerprint returns, and
  a grant checked only under Rule G is accepted again. The same holds for the guard, the fallback handler and the
  owners. (A token's ownership epoch prevents this for transfers, since it only grows.) A consumer that needs a grant
  to stay dead after any change MUST record that it saw a different fingerprint, or revoke the grant explicitly. Rule G
  alone does not make a revocation permanent.
- **Reorgs.** A fingerprint is a statement about one block. Records SHOULD keep the block they were made at.

## Copyright

Copyright and related rights waived via CC0.
