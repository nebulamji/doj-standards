import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { encodeAbiParameters, getAddress, keccak256, zeroHash } from 'viem';
import { readAccountCode, sealPath, tokenStart } from '../src/control-epoch.mjs';

const { vectors } = JSON.parse(readFileSync(new URL('./vectors/control-epoch.json', import.meta.url), 'utf8'));

test('every published vector reseals offline to its fingerprint', () => {
  assert.ok(vectors.length >= 6);
  for (const v of vectors) {
    assert.equal(sealPath(v.result), v.result.fingerprint, v.name);
    if (v.kind === 'token') assert.equal(v.result.start, tokenStart(v.chainId), v.name);
  }
});

test('a parent round trip changes the fingerprint while the child\'s own epoch does not move', () => {
  const nested = vectors.filter((v) => v.kind === 'token');
  const child = new Set(nested.map((v) => v.result.path[0].epoch));
  assert.equal(child.size, 1, 'the child never moved');
  assert.equal(new Set(nested.map((v) => v.result.root)).size, 1, 'same root throughout');
  assert.equal(new Set(nested.map((v) => v.result.fingerprint)).size, nested.length, 'every round trip is a new control');
});

test('any change to an epoch, the root code or the signer set changes the seal', () => {
  const v = vectors.find((x) => x.kind === 'token').result;
  const bump = structuredClone(v);
  bump.path[1].epoch = String(BigInt(bump.path[1].epoch) + 1n);
  assert.notEqual(sealPath(bump), v.fingerprint);
  assert.notEqual(sealPath({ ...v, rootCode: keccak256('0xef0100' + '11'.repeat(20)) }), v.fingerprint);
  assert.notEqual(sealPath({ ...v, safeSet: keccak256('0x01') }), v.fingerprint);
});

test('third-party mainnet agents are reported unguarded', () => {
  for (const v of vectors.filter((x) => x.chainId === 1)) {
    assert.equal(v.result.guarded, false, v.name);
    assert.equal(v.result.depth, 0);
  }
});

const layout = ({ header = '363d3d373d3d3d363d73', footer = '5af43d82803e903d91602b57fd5bf3', tokenWord } = {}) => {
  const impl = '41c8f39463a868d3a88af00cd0fe7102f30e44ec';
  const tail = encodeAbiParameters([{ type: 'bytes32' }, { type: 'uint256' }], [zeroHash, 11155111n]).slice(2);
  const tw = tokenWord ?? '000000000000000000000000' + '5151ba2f20446ab7bb93dbde8d165b4c54f3c6fa';
  const id = encodeAbiParameters([{ type: 'uint256' }], [4n]).slice(2);
  return `0x${header}${impl}${footer}${tail}${tw}${id}`;
};

test('the ERC-6551 account layout is read exactly, and near-misses are refused', () => {
  const a = readAccountCode(layout());
  assert.equal(a.implementation, getAddress('0x41c8f39463a868d3a88af00cd0fe7102f30e44ec'));
  assert.equal(a.chainId, 11155111n);
  assert.equal(a.tokenContract, getAddress('0x5151ba2f20446ab7bb93dbde8d165b4c54f3c6fa'));
  assert.equal(a.tokenId, 4n);
  assert.equal(readAccountCode(layout({ header: '00'.repeat(10) })), null);
  assert.equal(readAccountCode(layout({ footer: '00'.repeat(15) })), null);
  assert.equal(readAccountCode(layout({ tokenWord: '01' + '00'.repeat(11) + '5151ba2f20446ab7bb93dbde8d165b4c54f3c6fa' })), null);
  assert.equal(readAccountCode(layout() + '00'), null);
  assert.equal(readAccountCode('0x'), null);
});

// v1.1 epoch sources, checked against the chain: proof/0001-control-epochs/199 deployed v1 and v1.1 on a Robinhood
// Chain mainnet fork and read JazzCats Genesis Cat #1 (owner: the treasury, an EOA; epoch 1). Genesis keeps an
// ownershipEpoch counter but declares neither epoch interface. This stub serves exactly that state.
test('v1.1: a named epoch source is guarded, and both fingerprints match the mainnet-fork resolvers', async () => {
  const { controlOf } = await import('../src/control-epoch.mjs');
  const GENESIS = '0xB3D33Af2cE8cE0792942B487E2213ac665DD83E2', TREASURY = '0x0C0B48Beba6c89CE591b0092B1F5EA83481D2906';
  const client = {
    getChainId: async () => 4663,
    getCode: async ({ address }) => (address.toLowerCase() === GENESIS.toLowerCase() ? '0x6080' : '0x'),
    readContract: async ({ functionName }) => {
      if (functionName === 'supportsInterface') return false;
      if (functionName === 'ownershipEpoch') return 1n;
      if (functionName === 'ownerOf') return TREASURY;
      throw new Error(`unexpected ${functionName}`);
    },
  };
  const cfg = { accountRegistry: '0x000000006551c19487814612e58FE06813775758', implementations: ['0x41C8f39463A868d3A88af00cd0fe7102F30E44eC'] };
  const v1 = await controlOf(client, cfg, GENESIS, 1);
  const v11 = await controlOf(client, { ...cfg, epochSources: [GENESIS] }, GENESIS, 1);
  assert.equal(v1.guarded, false);
  assert.equal(v11.guarded, true);
  assert.equal(v1.fingerprint, '0x2704854ccfa36f3276dde3b508a0c38a259efda95677d63798f42bad121e0182');
  assert.equal(v11.fingerprint, '0xa242c6501480357e8681e2b4ad104b5fce656a43701998a3dd95ca91ef8b5491');
});
