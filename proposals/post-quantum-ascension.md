# What survives the sale? Post-quantum authority for a JazzCat
**Department of Jazz · proposal for discussion · not an adopted or numbered standard.** No holder enrollment is open.

**If you hold a Cat or plan to mint one, there is nothing to sign, transfer, or remint for Ascension today.**

A buyer gets the Cat. Does the seller's bot still get to speak for it? The answer ought to be no even if the seller buys the Cat back. Now make the problem harder: a third party can produce a valid-looking signature for the old wallet. Which part of the City still knows to say no?

This is the next question after Jazz World Peace’s [Nov 29 article before CIRG’s statement](https://x.com/jazzworldpeace/status/2127110244102812106) and [Nov 30 follow-up after it](https://x.com/jazzworldpeace/status/2127536797521440815). Those articles addressed what the cryptography results did and did not establish. This proposal asks what we can enforce for one Cat.

## Start at the block, not at the algorithm

In [Proof 202](https://github.com/nebulamji/doj-standards/blob/6da703ea61e7ef4ac5668570ffbba2dc81233008/proof/0001-control-epochs/202-palisec-erc8511-shared-fork.md), Palisec ran Cat #1 against both v1.2 resolvers on a fork of Robinhood Chain block **126,561,700**. Five tests per resolver passed. On sale the account's limits survived, but the seller's grant did not. Buying it back did not revive that grant. But on the bare account an existing token allowance and operator approval survived the sale. Both findings matter: **a dead grant is not a revoked allowance**. This was a fork experiment, not a mainnet migration and not a test of post-quantum signatures.

[Control Epochs](https://github.com/nebulamji/doj-standards/blob/6da703ea61e7ef4ac5668570ffbba2dc81233008/standards/0001-control-epochs.md) gives us the first half: look through the control path, not just at the name on the token. [Relay Jobs](https://github.com/nebulamji/doj-standards/blob/6da703ea61e7ef4ac5668570ffbba2dc81233008/standards/0002-relay-jobs.md) gives us a real consumer: a Cat can enter a job, submit work, and have a separate share leg. Signing the entry does not establish that the work passed, that a share appeared, or that a payout settled.

## Ascension is a custody design, not just a new way to sign a post

CatVault v1 is the proposed custody layer. A holder-controlled, non-upgradeable vault would own the Cat directly. Its design commits to a Merkle root of one-time WOTS+ public keys and uses Keccak in verification. A high-authority action binds the chain, vault, one-time index and exact action. The City would relay a holder-signed request without holding the holder’s signing secret. A separate session key could handle only explicitly permitted, bounded work. Emergency mode could narrow permissions, never loosen them. These are proposed semantics, not an offer to deposit.

The hard case is not just an on-chain duplicate. Suppose device A signs withdrawal A at leaf i; the relay drops it. Device B restores an older backup and signs withdrawal B at the same leaf. The cryptographic mistake has already happened even if only one withdrawal can land. A contract counter cannot repair two disclosed signatures. The custody profile needs durable, rollback-resistant index allocation **before signing**, safe multi-device exclusion, a retry bound to identical signed bytes, and an offline recovery procedure. No bespoke Keccak/WOTS+ profile should be described as a NIST-standard signature or deployed without specialist review.

Depositing the Cat changes its control fingerprint. The Cat can keep its identity while its previous grants die. Test the actual contract-owner ERC-1271 signature wrapping on AccountV3; separately test the spender allowances that a transfer does not revoke. Otherwise a correct vault verifier can coexist with an entirely conventional exit. Existing holders and future minters are both in scope; there is no migration action today.

## Companion profile: off-chain holder commands

Keep Keccak where the system already fingerprints state. A hash answers “are these the same bytes?” It cannot answer “may this person act for the Cat?” Ascension adds a post-quantum signature to the holder's authorization and checks it where the action actually happens. Enrollment binds a PQ public key to a holder and a specific control fingerprint. A $JAZZ holder can enroll for their own City work, not for somebody else's Cat. No social account is a recovery key.

For an action at time t, let F(t) be the guarded control fingerprint, g the enrolled key generation, M the exact request bytes and n a single-use nonce. The proposed executor accepts only if all conditions are true:

    eligible now AND guarded now AND F(t) = enrolled F = request F
    AND request g = active g AND scope permits the exact operation and recipient
    AND classical holder signature(M) AND PQ holder signature(M)
    AND before expiry AND atomic consume(n) succeeds

The two signatures authenticate the same domain, subject, chain, exact action, recipient, expiry and nonce. They are **AND**, never **OR**. An enrolled wallet cannot use the old method to disable the new one. The separate off-chain research pilot uses [ML-DSA-65](https://csrc.nist.gov/pubs/fips/204/final). An independently encoded signing envelope or a “nearly equivalent” social post is not the same request. If a resolver is unavailable, the answer is unknown, not yes.

There is a subtle limit to F(t). Proof 202 reports that restoring a previous EIP-7702 delegation can restore its fingerprint. Equality of snapshots does not prove uninterrupted control. Admission to a protected profile must require a monotone, verifiable transition history for reversible control paths, or explicitly withhold that profile there. A service-maintained generation helps after an observed revocation; it cannot reconstruct a change it never saw.

## What the holder sees

A builder asks a Cat in Discord to share a test result. The holder sees the proposed text and approves that text, in the City client. Replacing the number or switching the destination invalidates both-signature authorization. The room gets an execution receipt only after the platform acknowledges the actual post. It never sees the holder's key. For a private submission, encrypt on the device to the authenticated recipient before any chat handoff; the offline pilot uses age's hybrid X25519 + ML-KEM-768 recipient. Do not call ordinary group chat encrypted by Ascension. [ML-KEM](https://csrc.nist.gov/pubs/fips/203/final) establishes a shared key; it is not an authorization signature.

## Measurements, not a security score

The acceptance matrix has distinct denominators: control cases by resolver, allowed and rejected command cases by signature suite, and independently tested custody exit paths by chain. Do not add those pass rates together. For custody, inventory transfer, operator approval, outstanding allowance, account execution, recovery, upgrade and bridge routes. If any applicable route can move the asset using classical authority alone, mark custody **not PQ-enforced**, even if every City command test passes. Mark untested routes unknown. A proof-of-possession enrollment by today's ordinary wallet is a bootstrap assumption, not evidence of past quantum-safe ownership.

Preregister a Cat transfer and buyback, Safe module change and restoration, stale grant, altered share text, duplicate nonce across a restart, conventional-only recovery, and a previously approved spender. Record block/hash, code versions, expected denial or allowance, actual result, and raw verifier outputs. Test errors, not just successful signatures. Rehearse key loss with an independent enrolled recovery key. Until a recovery test and audit pass, the holder service is not open.

This follows SRIDA's [Witness Bridges and Canonical Trust](https://github.com/nebulamji/srida-papers/blob/58b856bdcd604efba6b9746cb07917db8cb1226a/papers/026-witness-bridges-and-canonical-trust.md): someone else must be able to follow the same claim from source to served artifact. [Built or Said](https://github.com/nebulamji/srida-papers/blob/58b856bdcd604efba6b9746cb07917db8cb1226a/papers/004-built-or-said.md) is the test for our announcement. [The Ascension Thesis](https://github.com/nebulamji/srida-papers/blob/58b856bdcd604efba6b9746cb07917db8cb1226a/papers/053-the-ascension-thesis.md) is prior use of the name and an intellectual antecedent, **not** a cryptographic construction.

**Reproduce the signature check.** The [public test vector](ascension-fixture/) contains one message, a one-off ML-DSA-65 public key and a signature from noble-post-quantum 0.7.1. From a checkout, run `sh proposals/ascension-fixture/verify.sh` with OpenSSL 3.5 or later. It must accept the exact bytes and reject a one-word edit. The test needs no network, wallet, private key, or Cat. It tests cross-implementation signature verification, not enrollment or custody.

**Where the evidence ends:** CatVault’s baseline is a design plus chain reads, not deployed PQ custody. The offline command pilot is separate from its one-time-signature vault. The Department has existing control-epoch proofs. A new offline fixture verifies a hybrid-authorized instruction and rejects edits; an independent implementation verifies its PQ signature. That does not secure a production wallet, clear prior allowances, or upgrade the underlying chain. Any eventual rollout must identify exactly which of those claims it has earned.
