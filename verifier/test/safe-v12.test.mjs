import { test } from 'node:test';
import assert from 'node:assert/strict';
import { encodeAbiParameters, keccak256, zeroHash } from 'viem';
import { readFileSync } from 'node:fs';
import { callGas, controlOf, safeSetV12, FALLBACK_SLOT, GUARD_SLOT, MODULE_GUARD_SLOT } from '../src/control-epoch.mjs';

// A mock viem client for one Safe-shaped root. `answers` maps a call selector to returned hex (or 'revert').
const PROXY_CODE = '0x608060405273ffffffffffffffffffffffffffffffffffffffff600054167fa619486e';
const SINGLETON = '0x29fcB43b46531BcA003ddC8FCB67FFE91900C762';
const word = (v) => BigInt(v).toString(16).padStart(64, '0');
const goodAnswers = () => ({
  '0xe75235b8': word(2),
  '0xa0e67e2b': word(32) + word(2) + word(0xa1) + word(0xa2),
  '0xa619486e': word(SINGLETON),
  '0xcc2f8452': word(64) + word(1) + word(0),
  [`0x5624b25b${GUARD_SLOT.slice(2)}`]: word(32) + word(32) + word(0),
  [`0x5624b25b${FALLBACK_SLOT.slice(2)}`]: word(32) + word(32) + word(0xfa11),
  [`0x5624b25b${MODULE_GUARD_SLOT.slice(2)}`]: word(32) + word(32) + word(0),
});
function client(answers, code = PROXY_CODE) {
  return {
    getCode: async () => code,
    call: async ({ data }) => {
      const key = data.startsWith('0x5624b25b') ? `0x5624b25b${data.slice(10, 74)}` : data.slice(0, 10);
      const a = answers[key.toLowerCase()] ?? answers[key];
      if (a === undefined || a === 'revert') throw new Error('execution reverted');
      return { data: `0x${a}` };
    },
  };
}
const cfg = { safeProxies: [keccak256(PROXY_CODE)], safeSingletons: [SINGLETON] };
// keccak256(abi.encode(2, [0xA1, 0xA2], true, SafeL2 1.4.1, true, [], true, [0, 0xfa11, 0])), computed with Foundry's
// `cast abi-encode` + `cast keccak`, an encoder independent of this file.
const CAST_REFERENCE = '0x6ef776558cd9fbab0c8eb99a011a53bde18e5cd5cd6baa254695dc57d081700a';

test('v1.2 safeSet matches the Solidity encoding (cast reference) and reads as readable', async () => {
  const r = await safeSetV12(client(goodAnswers()), cfg, '0x00000000000000000000000000000000000000fe');
  assert.equal(r.safeSet, CAST_REFERENCE);
  assert.equal(r.readable, true);
});

test('v1.2: an allowlisted proxy whose getters fail is a Safe that cannot be read (unguarded)', async () => {
  const a = goodAnswers();
  a['0xe75235b8'] = 'revert';
  const r = await safeSetV12(client(a), cfg, '0x00000000000000000000000000000000000000fe');
  assert.equal(r.safe, true);
  assert.equal(r.readable, false);
  assert.notEqual(r.safeSet, zeroHash);
});

test('v1.2: malformed answers read as unreadable, never throw', async () => {
  for (const [sel, bad] of [['0xa619486e', 'ff'.repeat(32)], ['0xcc2f8452', word(64) + word(1) + word(2n ** 255n)], [`0x5624b25b${GUARD_SLOT.slice(2)}`, word(32) + word(33) + word(0)], ['0xa0e67e2b', word(0xffff) + word(1) + word(0xa1)]]) {
    const a = goodAnswers();
    a[sel] = bad;
    const r = await safeSetV12(client(a), cfg, '0x00000000000000000000000000000000000000fe');
    assert.equal(r.readable, false, sel);
  }
});

test('v1.2: a root that is neither Safe-shaped nor an allowlisted proxy is v1.1\'s zero', async () => {
  const r = await safeSetV12(client({}, '0x6000'), cfg, '0x00000000000000000000000000000000000000fe');
  assert.deepEqual(r, { safeSet: zeroHash, readable: true, safe: false });
});

test('v1 / v1.1 (no safeProxies): a Safe root is reported unguarded, with the resolver\'s own answer kept', async () => {
  const TOKEN = '0x00000000000000000000000000000000000000e0';
  const SAFE = '0x00000000000000000000000000000000000000fe';
  const c = {
    getChainId: async () => 4663,
    getCode: async ({ address }) => (address.toLowerCase() === SAFE.toLowerCase() ? PROXY_CODE : '0x6000'),
    readContract: async ({ functionName }) => {
      if (functionName === 'supportsInterface') return true; // the token declares IOwnershipEpoch
      if (functionName === 'ownershipEpoch') return 1n;
      if (functionName === 'ownerOf') return SAFE;
      if (functionName === 'getThreshold') return 2n;
      if (functionName === 'getOwners') return ['0x00000000000000000000000000000000000000A1', '0x00000000000000000000000000000000000000A2'];
      throw new Error('unexpected ' + functionName);
    },
  };
  const r = await controlOf(c, { accountRegistry: '0x000000006551c19487814612e58FE06813775758', implementations: [] }, TOKEN, 1n);
  assert.equal(r.version, '1.1');
  assert.equal(r.resolverGuarded, true, 'what a v1.1 resolver returns');
  assert.equal(r.guarded, false, 'the Standard: Safe roots under v1.1 count as unguarded');
  assert.equal(r.safeSet, keccak256(encodeAbiParameters([{ type: 'uint256' }, { type: 'address[]' }], [2n, ['0x00000000000000000000000000000000000000A1', '0x00000000000000000000000000000000000000A2']])));
});

// The live SafeProxy 1.4.1 runtime (the JazzCats Safe's code, read 11-28; keccak 0xd7d408eb…fb4c).
const PROXY_141 = readFileSync(new URL('./vectors/safe-proxy-1.4.1.hex', import.meta.url), 'utf8').trim();
const legacyClient = (code, getters) => ({
  getChainId: async () => 4663,
  getCode: async ({ address }) => (address.toLowerCase() === '0x00000000000000000000000000000000000000fe' ? code : '0x6000'),
  readContract: async ({ functionName }) => {
    if (functionName === 'supportsInterface') return true;
    if (functionName === 'ownershipEpoch') return 1n;
    if (functionName === 'ownerOf') return '0x00000000000000000000000000000000000000fe';
    return getters(functionName);
  },
});
const legacyCfg = { accountRegistry: '0x000000006551c19487814612e58FE06813775758', implementations: [] };

test('v1 / v1.1: a known SafeProxy whose getters revert is still a Safe root: unguarded, safeSet zero (as the contract)', async () => {
  const c = legacyClient(PROXY_141, () => { throw new Error('execution reverted'); });
  const r = await controlOf(c, legacyCfg, '0x00000000000000000000000000000000000000e0', 1n);
  assert.equal(r.resolverGuarded, true, 'the v1.1 contract treats it as an ordinary root');
  assert.equal(r.guarded, false, 'the Standard: a Safe root under v1.1 is unguarded');
  assert.equal(r.safeSet, zeroHash);
});

test('a transport failure is re-thrown, never read as "not a Safe" or "unreadable"', async () => {
  const down = () => { throw Object.assign(new Error('fetch failed: 429 Too Many Requests'), { name: 'HttpRequestError' }); };
  await assert.rejects(controlOf(legacyClient('0x6000', down), legacyCfg, '0x00000000000000000000000000000000000000e0', 1n), /429/);
  const c = client(goodAnswers());
  c.call = async () => down();
  await assert.rejects(safeSetV12(c, cfg, '0x00000000000000000000000000000000000000fe'), /429/);
});

test('v1.2 calls get the resolver\'s execution budget: cap + 21,000 + calldata gas', async () => {
  const seen = {};
  const c = client(goodAnswers());
  const inner = c.call;
  c.call = async (q) => { seen[q.data.slice(0, 10)] = q.gas; return inner(q); };
  await safeSetV12(c, cfg, '0x00000000000000000000000000000000000000fe');
  assert.equal(seen['0xa0e67e2b'], 200_000n + 21_000n + 4n * 16n, 'getOwners: 200,000 execution gas');
  assert.equal(seen['0xe75235b8'], 50_000n + 21_000n + 64n);
  assert.equal(callGas(30_000n, '0xa619486e'), 30_000n + 21_000n + 64n);
});
