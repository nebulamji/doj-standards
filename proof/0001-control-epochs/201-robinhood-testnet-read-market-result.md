# 201: Result. The JazzCats read market on Robinhood Chain testnet, under resolver v1.1

The preregistration is `200-robinhood-testnet-read-market-prereg.md`, sha256 `d8d4d7cd…f70d`, anchored at tx `0x7313d941…b45e`, before anything was deployed. The full JSON lines are in `201-robinhood-testnet-read-market-evidence.jsonl`.

## The collection

The testnet collection `0xd76e…9601` and mainnet Genesis `0xb3d3…83e2` have runtime bytecode of the same length, 24,278 bytes. They differ in three places:
- 17 runs of 20 or 32 bytes. These are constructor-set values: the catalog address, the policy hash and one other address.
- One 2-byte value, at offset 18779.
- The compiler metadata hash.

So the sources are not proven byte-identical. What the run relies on was checked directly on both chains: no epoch interface is declared, and `ownershipEpoch` rises on every transfer. Proof 199 covers mainnet behaviour on a fork.

## Deployed on 46630

- resolver v1 (comparison): `0x94ae1962aa3350708aec733a342125872260e59c` (tx `0xfcf4f4c42241e02a903c4bd2ac9f528c992d76489fda089ef8e81d2fb80d06a2`)
- resolver v1.1, epoch source = Genesis testnet: `0x3c006da30398860496fa4dbf7c29381549370316` (tx `0x8a0f73951155581214d24c1f3f0ce2c67ed9238599c0ca0d4d7588bdd12d0461`)
- SpendGrantV2 on v1.1: `0x545974bf4a6e08de8ad8144394910d58215a8e16` (tx `0x1ed0f16c75a80e172a243ea571d4473bf7223066f05e71af50568941224c4b59`)
- test $JAZZ (UsageToken): `0xbfa410fc211babc025d935af270dae72ce841018` (tx `0x234c034665f859881593336ee18cd89d22f72ec313731ff516323a7dac48fcf3`)

## Outcomes (6 of 6 held)

1. **Guard.** v1.1 reports Cat #1 guarded at depth 0 and Cat #2 guarded at depth 1, both with root = holder. v1 reports both unguarded: False / False.
2. **Licences settle.**
   - q1 under L1 settles, tx `0x0fd5255ee0f3fce5a1bcd7584438e864ed3a02a1e9b7ff89017d9c6520e8985b`: the author receives 5 tJAZZ from Cat #1's wallet.
   - q2 under L2 settles, tx `0xe4879d898d4ffcfeddc3f7e1b4c6c17d8531a554a53a59f1bcf4b2cdeb254e3c`: the author receives 5 tJAZZ from Cat #2's wallet.
3. **Sale.** Cat #1 goes to the buyer, tx `0xd9b77b7b1c9a73806882452fa1b8729ab87df1d01c5531518fa6bfc3bd27b813`. Both later reads are refused:
   - q3: `NotCurrentHolder`;
   - q4: `NotCurrentHolder`. The kitten went with its parent.
4. **Buyback.** Cat #1 returns to the holder, tx `0xdbc0dcecd00d1fd66626ecbb43d8712e7b16d0c6902724165d38a74992ea01bd`. The old licences stay dead:
   - q5: `ControlChanged`;
   - q6: `ControlChanged`.
5. **The bug v1.1 closes.** After the buyback:
   - v1's fingerprints for Cats #1 and #2 are back to their pre-sale values: True / True.
   - v1.1's are not, so both stayed dead: True / True.
   - Cat #1's epoch went 1 → 3. Cat #2's stayed at 2: it never moved.
6. **Fresh licence.** The holder signs L3 for Cat #1, and q7 settles, tx `0xa77404f6b62ef5bfb8125bca31523ce7d598fc25859fd591852d6e8b6431ae40`.

Each settled read emits SpendGrantV2 `Paid`, which carries the read's receipt hash and the control fingerprint it was paid under. That event is the read's row in the register.
