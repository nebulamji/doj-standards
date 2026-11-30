<!-- SPDX-License-Identifier: CC0-1.0 -->
# 202: ERC-8511 policy accounts × Standard No. 1 v1.2, a shared mainnet fork run

Contributed by Palisec. CC0-1.0.

A policy-enforced account (ERC-8511, registry v3 `0x4d37D0aD95593b2C65A0c2A98D5676D51DF3FDAB`) whose owner-side authority is
bound to the Standard No. 1 control fingerprint. Limits live on the account and stay through a sale. Grants (the publisher, held-decision
approvals, sessions and keys, holder-mandate rights) are bound to the fingerprint and die with it.

## Setup

- Robinhood Chain mainnet (4663), forked at block **26525569** (2026-11-30 UTC).
- Resolvers: Standard No. 1 v1.2 **A** `0x7b9F2Ef16eAEa276eE9f2884A22A1b33A470c959` (AccountV3) and **B** `0x72f131f6dBF783e8ff002D4a27Db15f6a9133f28`
  (AccountV3 + IndenturedAccount). Every case runs against both.
- JazzCats Genesis `0xB3D33Af2cE8cE0792942B487E2213ac665DD83E2`, Cat #1 and its AccountV3 account `0x1479bE07E26976Fd712db34f7Bc1B8Ac523f806e`.
- Palisec demo Safes (threshold 2, Palisec co-signer `0x628FdA166280b9E2C5E5FBD89fDDDaCe626d8ec7` as an owner): `0x9aEC761B2F0FdA08C683e8388478C9A2F7C9170c`
  and `0x42ed29379374567c3b540cC8f1C01E4FaE422522`.
- Rule G check used in the test: the grant names the fingerprint it was issued under; it is honoured only while `controlOf().guarded`,
  the grantor is the current root and the fingerprint is unchanged.

## Cases and outcomes

| # | Case | Expected | A | B |
|---|---|---|---|---|
| 1 | Cat #1's account is sold | Limits stay (policy hash, version and signer unchanged); the seller's grant is refused (`NotCurrentHolder`) | held | held |
| 2 | Sold and bought back | The old grant stays dead (`ControlChanged`); the buyer's fresh grant under the new fingerprint works | held | held |
| 3 | A Safe root rotates an owner (`swapOwner`) | Fingerprint changes; the pre-rotation grant is refused; the removed owner becomes independent, the new one is a controller; the policy stays | held | held |
| 4 | An EIP-7702 holder is re-delegated | Root's code hash changes, so the fingerprint changes and the earlier grant is refused (`ControlChanged`); restoring the first delegation restores its fingerprint; clearing it changes control again | held | held |
| 5 | Standing authority at a sale | On a bare account, an unlimited allowance and `setApprovalForAll` survive the sale and can still drain it (the gap a co-signer has to close); the Palisec Safes refuse single-owner `execTransaction`; an ERC-8511 stop held by the account blocks receipts | held | held |
| 6 | A module is enabled on a Safe root | v1.2 reports a control change (still guarded); the module stops being independent; the pre-module grant is refused (`ControlChanged`) | held | held |

10/10 runs pass (5 cases with the case 1 round trip as case 2, on two resolvers). Fingerprints at the fork block, the same on A and B:

- Case 1, before and after the sale: `0xf3aa664a7aa62bbe6f5c0d93358c58b785e12888fe68ce160b7e9af4da5eab27` → `0xd5af70f46699eb8e16952ca664d88ae8f3ce12edb829c1bd22baac74e247d5b3`
- Case 3, before and after the rotation: `0x41ab4a9cdd5f6535121771e13ef918740caaf8d5aab32b263e0b70f880c2319f` → `0x6863b0b068ebeba158f820c42bf687034bc056d38941660fc95abc50c0598cd5`

Case 4 writes the EIP-7702 designator (`0xef0100 || implementation`) into the holder with Foundry's `vm.etch`; the resolver sees the same
code hash it would after a real authorization.

## What the co-signer does with it

Palisec's policy schema 1.7 adds `control_binding {resolver, token, token_id, fingerprint}`:

- every decision reads `controlOf` first: another fingerprint or an unguarded path is denied (`PS_CONTROL_001`), an unreadable resolver
  fails closed (`PS_STATE_001`);
- publishing, queueing a change, approving a held operation, creating agent keys, adding members and holder-mandate changes are refused
  until a wallet that controls the current root publishes the policy again with the current fingerprint;
- a change queued in the loosening delay records the fingerprints it was checked against and is cancelled if it comes due in another epoch.

Case 5's gap is closed on the co-signer side for Safes: a call from the account to itself that enables or disables a module, sets a guard,
module guard or fallback handler, or changes owners or the threshold is denied (`PS_SAFE_001`) unless the policy lists that kind, and
`setApprovalForAll(true)` counts as an unlimited approval (`PS_APPROVAL_001`).

## Poisoner feed

The `/guard/blocklist` feed is imported hourly as an extra deny source (`PS_POLICY_003`, checked on the target and every address in the
calldata). An update is kept only if it is for chain 4663, well-formed, adds at most 200 entries and lists no protected contract; otherwise
the last good list stays. Imports only add entries, so a wrong, poisoned or missing feed never loosens a decision.

## Reproduce

`contracts/test/SharedFork.t.sol` in github.com/palisec/palisec:

```
cd contracts && FORK=1 forge test --match-contract SharedFork -vv
```
