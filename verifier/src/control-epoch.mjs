// Department of Jazz Standard No. 1: the control fingerprint, computed from chain reads alone.
//
// An independent implementation of ControlEpochResolver.controlOf / controlOfAgent: it never calls the resolver.
// Given any viem public client, it walks a token's ownership path through ERC-6551 accounts and returns the same
// { root, fingerprint, depth, guarded } the contract returns, so a verifier can check a grant or receipt without
// trusting the resolver deployment.

import { AbiDecodingDataSizeTooSmallError, AbiDecodingZeroDataError, ContractFunctionRevertedError, ContractFunctionZeroDataError, ExecutionRevertedError, encodeAbiParameters, getAddress, keccak256, parseAbi, stringToHex, zeroHash } from 'viem';

export const TAG = keccak256(stringToHex('DoJ.ControlEpoch.v1'));
export const AGENT_TAG = keccak256(stringToHex('DoJ.ControlEpoch.Agent.v1'));
export const IOWNERSHIP_EPOCH_ID = '0x957b389a';
export const ERC5008_ID = '0xce03fdab';
export const MAX_DEPTH = 8;

const HEADER = '363d3d373d3d3d363d73';
const FOOTER = '5af43d82803e903d91602b57fd5bf3';

const abi = parseAbi([
  'function supportsInterface(bytes4) view returns (bool)',
  'function ownershipEpoch(uint256) view returns (uint256)',
  'function nonce(uint256) view returns (uint256)',
  'function ownerOf(uint256) view returns (address)',
  'function account(address implementation, bytes32 salt, uint256 chainId, address tokenContract, uint256 tokenId) view returns (address)',
  'function getThreshold() view returns (uint256)',
  'function getOwners() view returns (address[])',
  'function bindingOf(uint256) view returns ((uint8 standard, address boundAddress, uint256 tokenId))',
  'function bindingHashOf(uint256) view returns (bytes32)',
]);

const enc = (types, values) => encodeAbiParameters(types.map((type) => ({ type })), values);

/** The ERC-6551 account layout, or null: header, implementation, footer, salt, chainId, tokenContract, tokenId. */
export function readAccountCode(code) {
  const hex = (code ?? '0x').slice(2).toLowerCase();
  if (hex.length !== 173 * 2 || hex.slice(0, 20) !== HEADER || hex.slice(60, 90) !== FOOTER) return null;
  const word = (at) => hex.slice(at * 2, at * 2 + 64);
  const tokenWord = word(109);
  if (!/^0{24}/.test(tokenWord)) return null;
  return {
    implementation: getAddress(`0x${hex.slice(20, 60)}`),
    salt: `0x${word(45)}`,
    chainId: BigInt(`0x${word(77)}`),
    tokenContract: getAddress(`0x${tokenWord.slice(24)}`),
    tokenId: BigInt(`0x${word(141)}`),
  };
}

async function supports(client, target, id, blockNumber) {
  const code = await client.getCode({ address: target, blockNumber });
  if (!code || code === '0x') return false;
  try {
    return await client.readContract({ address: target, abi, functionName: 'supportsInterface', args: [id], blockNumber, gas: 30_000n });
  } catch {
    return false;
  }
}

// v1.1: `cfg.epochSources` names tokens whose undeclared ownershipEpoch(uint256) counts as declared.
async function epochOf(client, token, tokenId, blockNumber, cfg) {
  const named = (cfg?.epochSources || []).some((x) => getAddress(x) === getAddress(token));
  if (named || await supports(client, token, IOWNERSHIP_EPOCH_ID, blockNumber)) {
    return [await client.readContract({ address: token, abi, functionName: 'ownershipEpoch', args: [tokenId], blockNumber }), true];
  }
  if (await supports(client, token, ERC5008_ID, blockNumber)) {
    return [await client.readContract({ address: token, abi, functionName: 'nonce', args: [tokenId], blockNumber }), true];
  }
  return [0n, false];
}

async function walkableAccount(client, address, cfg, chainId, blockNumber) {
  const code = await client.getCode({ address, blockNumber });
  const a = readAccountCode(code);
  if (!a) return { shaped: false };
  const listed = cfg.implementations.some((x) => getAddress(x) === a.implementation);
  if (!listed || a.chainId !== chainId) return { shaped: true };
  const derived = await client.readContract({ address: cfg.accountRegistry, abi, functionName: 'account', args: [a.implementation, a.salt, a.chainId, a.tokenContract, a.tokenId], blockNumber });
  if (getAddress(derived) !== getAddress(address)) return { shaped: true };
  return { shaped: true, walk: a };
}

// The SafeProxy runtimes on Robinhood Chain (1.4.1, and 1.3.0 from both canonical factories): a root with this code is a
// Safe even when its getters fail (Codex 11-28).
export const KNOWN_SAFE_PROXIES = [
  '0xd7d408ebcd99b2b70be43e20253d6d92a8ea8fab29bd3be7f55b10032331fb4c',
  '0xb89c1b3bdf2cf8827818646bce9a8f6e372885f8c55e5c07acbd307cb133b000',
];

/** True when `e` is the contract's own answer (a revert, out of gas, no data, undecodable data); false for a failure to
 *  reach the node (transport, rate limit, pruned state), which callers re-throw: it is not evidence about the root. */
export function isContractFailure(e) {
  for (let x = e; x; x = x.cause) {
    if (x instanceof ContractFunctionRevertedError || x instanceof ExecutionRevertedError || x instanceof ContractFunctionZeroDataError
        || x instanceof AbiDecodingZeroDataError || x instanceof AbiDecodingDataSizeTooSmallError) return true;
    if (/execution reverted|out of gas|invalid opcode|revert/i.test(String(x.shortMessage || x.details || x.message || ''))) return true;
  }
  return false;
}

// v1 / v1.1: threshold and owners. `known` marks a root whose code is a known SafeProxy, Safe or not readable.
async function safeOf(client, root, blockNumber, extraProxies = []) {
  const code = await client.getCode({ address: root, blockNumber });
  if (!code || code === '0x') return null;
  const known = [...KNOWN_SAFE_PROXIES, ...extraProxies.map((x) => x.toLowerCase())].includes(keccak256(code).toLowerCase());
  try {
    const threshold = await client.readContract({ address: root, abi, functionName: 'getThreshold', blockNumber });
    const owners = await client.readContract({ address: root, abi, functionName: 'getOwners', blockNumber });
    if (owners.length) return { threshold, owners, known };
  } catch (e) {
    if (!isContractFailure(e)) throw e;
  }
  return known ? { threshold: null, owners: null, known } : null;
}

// ---- v1.2: a Safe root's whole configuration, read exactly as ControlEpochResolverV1_2 reads it (raw calls, the same
// gas caps, exact ABI shapes; a malformed or failed answer is "not read", never an error). ----
export const SENTINEL = '0x0000000000000000000000000000000000000001';
export const MAX_MODULES = 64n;
export const GUARD_SLOT = '0x4a204f620c8c5ccdca3fd54d003badd85ba500436a431f0cbda4f558c93c34c8';
export const FALLBACK_SLOT = '0x6c9a6c4a39284e37ed1cf53d337577d14212a4870fb976a4366c693b939918d5';
export const MODULE_GUARD_SLOT = '0xb104e0b93118902c651344349b610029d694cfdec91c589c91ebafbcd0289947';
const U160 = 1n << 160n;

// The resolver forwards `gas` as execution gas (staticcall{gas: ...}); an eth_call's gas also pays the intrinsic 21,000
// and the calldata, so add both to give the call the same execution budget (Codex 11-28).
export function callGas(cap, data) {
  let g = 21_000n + cap;
  for (let i = 2; i < data.length; i += 2) g += data.slice(i, i + 2) === '00' ? 4n : 16n;
  return g;
}

async function rawCall(client, to, data, cap, blockNumber) {
  try {
    const r = await client.call({ to, data, gas: callGas(cap, data), blockNumber });
    return { ok: true, hex: (r?.data ?? '0x').slice(2) };
  } catch (e) {
    if (!isContractFailure(e)) throw e; // the node failed, not the root: don't call it unreadable
    return { ok: false, hex: '' };
  }
}
const words = (hex) => hex.length / 64;
const w = (hex, i) => BigInt(`0x${hex.slice(i * 64, i * 64 + 64)}`);
const addr = (v) => getAddress(`0x${v.toString(16).padStart(40, '0')}`);

async function safeV12Owners(client, root, blockNumber) {
  const r1 = await rawCall(client, root, '0xe75235b8', 50_000n, blockNumber);
  if (!r1.ok || r1.hex.length !== 64) return { ok: false, threshold: 0n, owners: [] };
  const r2 = await rawCall(client, root, '0xa0e67e2b', 200_000n, blockNumber);
  if (!r2.ok || r2.hex.length % 64 !== 0 || words(r2.hex) < 2 || w(r2.hex, 0) !== 32n) return { ok: false, threshold: 0n, owners: [] };
  const n = w(r2.hex, 1);
  if (n === 0n || BigInt(words(r2.hex)) !== 2n + n) return { ok: false, threshold: 0n, owners: [] };
  const owners = [];
  for (let i = 0; i < Number(n); i++) {
    const a = w(r2.hex, 2 + i);
    if (a >= U160) return { ok: false, threshold: 0n, owners: [] };
    owners.push(addr(a));
  }
  return { ok: true, threshold: w(r1.hex, 0), owners };
}

/** v1.2's safeSet and readability for `root`, given cfg.safeProxies (runtime code hashes) and cfg.safeSingletons. */
export async function safeSetV12(client, cfg, root, blockNumber) {
  const code = await client.getCode({ address: root, blockNumber });
  const hasCode = !!code && code !== '0x';
  const proxies = (cfg.safeProxies || []).map((x) => x.toLowerCase());
  const singletons = (cfg.safeSingletons || []).map((x) => getAddress(x));
  const knownProxy = hasCode && proxies.includes(keccak256(code).toLowerCase());
  const s = hasCode ? await safeV12Owners(client, root, blockNumber) : { ok: false, threshold: 0n, owners: [] };
  if (!s.ok && !knownProxy) return { safeSet: zeroHash, readable: true, safe: false };
  // the singleton from the proxy's own masterCopy()
  let trusted = false;
  let singleton = '0x0000000000000000000000000000000000000000';
  const mc = await rawCall(client, root, '0xa619486e', 30_000n, blockNumber);
  if (mc.ok && mc.hex.length === 64 && w(mc.hex, 0) < U160) {
    singleton = addr(w(mc.hex, 0));
    trusted = knownProxy && singletons.includes(singleton);
  }
  // every module in one getModulesPaginated(SENTINEL, MAX_MODULES + 1) call
  let okModules = false;
  let modules = [];
  const mdata = '0xcc2f8452' + enc(['address', 'uint256'], [SENTINEL, MAX_MODULES + 1n]).slice(2);
  const m = await rawCall(client, root, mdata, 400_000n, blockNumber);
  if (m.ok && m.hex.length % 64 === 0 && words(m.hex) >= 3 && w(m.hex, 0) === 64n && w(m.hex, 1) < U160) {
    const n = w(m.hex, 2);
    if (n <= MAX_MODULES + 1n && BigInt(words(m.hex)) === 3n + n) {
      const list = [];
      let clean = true;
      for (let i = 0; i < Number(n); i++) {
        const a = w(m.hex, 3 + i);
        if (a >= U160) { clean = false; break; }
        list.push(addr(a));
      }
      if (clean) {
        modules = list;
        okModules = n <= MAX_MODULES && addr(w(m.hex, 1)) === getAddress(SENTINEL);
      }
    }
  }
  // the guard, fallback handler and module guard words, through getStorageAt(slot, 1)
  let okSlots = true;
  const slots = [zeroHash, zeroHash, zeroHash];
  for (const [i, slot] of [GUARD_SLOT, FALLBACK_SLOT, MODULE_GUARD_SLOT].entries()) {
    const r = await rawCall(client, root, '0x5624b25b' + enc(['uint256', 'uint256'], [BigInt(slot), 1n]).slice(2), 50_000n, blockNumber);
    if (!r.ok || r.hex.length !== 192 || w(r.hex, 0) !== 32n || w(r.hex, 1) !== 32n) { okSlots = false; break; }
    slots[i] = `0x${r.hex.slice(128, 192)}`;
  }
  const safeSet = keccak256(enc(['uint256', 'address[]', 'bool', 'address', 'bool', 'address[]', 'bool', 'bytes32[3]'],
    [s.threshold, s.owners, trusted, singleton, okModules, modules, okSlots, slots]));
  return { safeSet, readable: s.ok && trusted && okModules && okSlots, safe: true };
}

async function control(client, cfg, start, token, tokenId, blockNumber) {
  const chainId = BigInt(await client.getChainId());
  let [epoch, guarded] = await epochOf(client, token, tokenId, blockNumber, cfg);
  let h = keccak256(enc(['bytes32', 'address', 'uint256', 'uint256', 'bool'], [start, token, tokenId, epoch, guarded]));
  const path = [{ token: getAddress(token), tokenId: tokenId.toString(), epoch: epoch.toString(), guarded }];
  let owner = await client.readContract({ address: token, abi, functionName: 'ownerOf', args: [tokenId], blockNumber });
  let depth = 0;
  let shaped = false;
  for (;;) {
    const acct = await walkableAccount(client, owner, cfg, chainId, blockNumber);
    shaped = acct.shaped;
    if (!acct.walk) break;
    if (++depth > MAX_DEPTH) throw new Error('TooDeep');
    const [e, g] = await epochOf(client, acct.walk.tokenContract, acct.walk.tokenId, blockNumber, cfg);
    h = keccak256(enc(['bytes32', 'address', 'address', 'uint256', 'uint256', 'bool'], [h, owner, acct.walk.tokenContract, acct.walk.tokenId, e, g]));
    guarded = guarded && g;
    path.push({ account: getAddress(owner), token: acct.walk.tokenContract, tokenId: acct.walk.tokenId.toString(), epoch: e.toString(), guarded: g });
    owner = await client.readContract({ address: acct.walk.tokenContract, abi, functionName: 'ownerOf', args: [acct.walk.tokenId], blockNumber });
  }
  const code = await client.getCode({ address: owner, blockNumber });
  const rootCode = !code || code === '0x' ? zeroHash : keccak256(code);
  // cfg.safeProxies set → v1.2 (the whole Safe configuration); otherwise v1 / v1.1 (threshold and owners only).
  if (cfg.safeProxies) {
    const v12 = await safeSetV12(client, cfg, owner, blockNumber);
    const fingerprint = keccak256(enc(['bytes32', 'address', 'bytes32', 'bytes32'], [h, owner, rootCode, v12.safeSet]));
    return { root: getAddress(owner), fingerprint, depth, guarded: guarded && !shaped && v12.readable, start, path, rootCode, safeSet: v12.safeSet, version: '1.2' };
  }
  const safe = await safeOf(client, owner, blockNumber, cfg.knownSafeProxies || []);
  // the v1.1 contract commits to threshold and owners only when it read them; a known proxy it couldn't read is zero
  const safeSet = safe?.owners ? keccak256(enc(['uint256', 'address[]'], [safe.threshold, safe.owners])) : zeroHash;
  const fingerprint = keccak256(enc(['bytes32', 'address', 'bytes32', 'bytes32'], [h, owner, rootCode, safeSet]));
  // The Standard: Safe roots under v1 / v1.1 count as unguarded (MUST), whatever the resolver says, including a known
  // SafeProxy whose getters fail. `resolverGuarded` is what a v1.1 resolver itself returns.
  const resolverGuarded = guarded && !shaped;
  return { root: getAddress(owner), fingerprint, depth, guarded: resolverGuarded && !safe, resolverGuarded, start, path, rootCode, safeSet, version: '1.1' };
}

/** cfg: { accountRegistry, implementations: [address], epochSources?, agentRegistry?, binder?,
 *        safeProxies?: [codehash], safeSingletons?: [address] }  (safeProxies set = v1.2) */
export async function controlOf(client, cfg, token, tokenId, { blockNumber } = {}) {
  const chainId = BigInt(await client.getChainId());
  return control(client, cfg, keccak256(enc(['bytes32', 'uint256'], [TAG, chainId])), getAddress(token), BigInt(tokenId), blockNumber);
}

export async function controlOfAgent(client, cfg, agentId, { blockNumber } = {}) {
  const chainId = BigInt(await client.getChainId());
  const id = BigInt(agentId);
  const holder = await client.readContract({ address: cfg.agentRegistry, abi, functionName: 'ownerOf', args: [id], blockNumber });
  if (cfg.binder && getAddress(holder) === getAddress(cfg.binder)) {
    const b = await client.readContract({ address: cfg.binder, abi, functionName: 'bindingOf', args: [id], blockNumber });
    if (Number(b.standard) !== 0) throw new Error('UnsupportedBinding');
    const bh = await client.readContract({ address: cfg.binder, abi, functionName: 'bindingHashOf', args: [id], blockNumber });
    const start = keccak256(enc(['bytes32', 'uint256', 'address', 'uint256', 'address', 'bytes32'], [AGENT_TAG, chainId, cfg.agentRegistry, id, cfg.binder, bh]));
    return control(client, cfg, start, getAddress(b.boundAddress), BigInt(b.tokenId), blockNumber);
  }
  return controlOf(client, cfg, cfg.agentRegistry, id, { blockNumber });
}

/** Recompute a fingerprint offline from a resolved path (the `path`, `root`, `rootCode` and `safeSet` that
 *  controlOf returns), so a published test vector can be checked without an RPC. `start` is TAG-derived for a token,
 *  AGENT_TAG-derived for an agent. */
export function sealPath({ start, path, root, rootCode, safeSet }) {
  let h = keccak256(enc(['bytes32', 'address', 'uint256', 'uint256', 'bool'], [start, path[0].token, BigInt(path[0].tokenId), BigInt(path[0].epoch), path[0].guarded]));
  for (const hop of path.slice(1)) {
    h = keccak256(enc(['bytes32', 'address', 'address', 'uint256', 'uint256', 'bool'], [h, hop.account, hop.token, BigInt(hop.tokenId), BigInt(hop.epoch), hop.guarded]));
  }
  return keccak256(enc(['bytes32', 'address', 'bytes32', 'bytes32'], [h, root, rootCode, safeSet]));
}

export const tokenStart = (chainId) => keccak256(enc(['bytes32', 'uint256'], [TAG, BigInt(chainId)]));
export const agentStart = (chainId, agentRegistry, agentId, binder, bindingHash) =>
  keccak256(enc(['bytes32', 'uint256', 'address', 'uint256', 'address', 'bytes32'], [AGENT_TAG, BigInt(chainId), agentRegistry, BigInt(agentId), binder, bindingHash]));
