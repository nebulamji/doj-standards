# 200: Preregistration. The JazzCats read market on Robinhood Chain testnet, under resolver v1.1

**Chain:** Robinhood Chain testnet (46630).
**Collection:** JazzCats Genesis testnet deployment `0xd76e48beef4be0c27b2b9b6b5e4da825c2189601`. Same contract code as mainnet: it counts `ownershipEpoch` but declares no epoch interface.
**Cats:** #1 and #2, held by the holder `0x03561c2E830f2f638AeF4D875d20a840C6B68ff8`.
**Script:** `scripts/read-market-testnet.mjs` in `nebulamji/jazzcats`.

**Deployed:**
- resolver v1, read-only for comparison;
- resolver v1.1, with Genesis as an epoch source;
- SpendGrantV2 on v1.1;
- test $JAZZ (UsageToken).

**The read licence:** a SpendGrantV2 grant the holder signs for one Cat, bound to that Cat's v1.1 fingerprint. It pays 5 test $JAZZ per read from that Cat's own ERC-6551 wallet to the author. The Paid event carries the read's receipt hash and the fingerprint.

**Setup:**
- Cat #2 sits inside Cat #1's wallet (a kitten).
- Both wallets hold test $JAZZ and permit SpendGrantV2.

## Expected outcomes, in order
1. **Guard.** v1.1 reports Cats #1 and #2 guarded, with root = holder (#2 at depth 1). v1 reports both unguarded.
2. **Licences.** The holder signs licence L1 (Cat #1) and L2 (Cat #2).
   - Read q1 under L1 settles: the author receives 5 tJAZZ.
   - Read q2 under L2 settles the same way.
3. **Sale.** Cat #1 is sold to the buyer `0x45D70637d41fd61749aE353862E8fd8793A30A72`.
   - q3 under L1 is refused with `NotCurrentHolder`.
   - q4 under L2 is refused with `NotCurrentHolder`: the kitten went with its parent.
4. **Buyback.** The buyer sells Cat #1 back to the holder, so the root is the holder again.
   - q5 under L1 is refused with `ControlChanged`.
   - q6 under L2 is refused with `ControlChanged`.
5. **The bug v1.1 closes.** After the buyback, v1's fingerprints for Cats #1 and #2 equal their values at outcome 1. v1.1's fingerprints differ.
6. **Fresh licence.** The holder signs a fresh licence L3 for Cat #1. Read q7 settles.

**Refuted if:** any refused read settles, any expected settlement is refused, or outcome 5 does not hold.
