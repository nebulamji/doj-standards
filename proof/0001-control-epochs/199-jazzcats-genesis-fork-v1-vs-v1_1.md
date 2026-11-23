# 199: JazzCats Genesis on a Robinhood Chain mainnet fork: v1 vs v1.1

Fork of Robinhood Chain mainnet (4663) at block 112234300 (local anvil). JazzCats Genesis `0xb3d33af2ce8ce0792942b487e2213ac665dd83e2`, Cat #1.
Both resolvers deployed on the fork with the mainnet config:
- ERC-6551 registry `0x000000006551c19487814612e58FE06813775758`
- AccountV3 `0x41C8f39463A868d3A88af00cd0fe7102F30E44eC`
- ERC-8004 registry `0x8004A169FB4a3325136EB29fA0ceB6D2e539a432`
- Adapter `0x000000009d62675362a58911e3f32FEcf46F5E18`

v1.1 additionally names Genesis as an epoch source.
Genesis keeps a public `ownershipEpoch` that rises on every transfer, but declares neither IOwnershipEpoch (`0x957b389a`) nor ERC-5008 (`0xce03fdab`) through ERC-165 (checked on mainnet and testnet: both false).

| Step | v1 fingerprint (guarded = false) | v1.1 fingerprint (guarded = true) |
|---|---|---|
| before (treasury, epoch 1) | `0x2704854ccfa36f3276dde3b508a0c38a259efda95677d63798f42bad121e0182` | `0xa242c6501480357e8681e2b4ad104b5fce656a43701998a3dd95ca91ef8b5491` |
| sold (to 0x2222…2222, epoch 2) | `0x23b956767222a3d22a94d06afe61bfb9fae1d6c16257b363411fc62a3c2e75d8` | `0x9523b096d8550e20593eaf29fbeaea835d4ded3eb3116ba94beac95176a9aa97` |
| bought back (treasury, epoch 3) | `0x2704854ccfa36f3276dde3b508a0c38a259efda95677d63798f42bad121e0182` | `0xd6099662e5187f0e878bfd75bb5418f16c99eceb9c25d8e977674f50d2250430` |

**Result:**
- **v1:** the bought-back fingerprint equals the original, so a grant signed before the sale would be valid again.
- **v1.1:** every step has a new fingerprint, so it stays dead.

This is the round-trip bug Standard No. 1 exists to stop, shown on the real mainnet collection's code. Both resolvers report the treasury as root at depth 0.
