// Department of Jazz Standard No. 1: the control fingerprint, computed from chain reads alone.
//
// An independent implementation of ControlEpochResolver.controlOf / controlOfAgent: it never calls the resolver.
// Given any viem public client, it walks a token's ownership path through ERC-6551 accounts and returns the same
// { root, fingerprint, depth, guarded } the contract returns, so a verifier can check a grant or receipt without
// trusting the resolver deployment.

import { encodeAbiParameters, getAddress, keccak256, parseAbi, stringToHex, zeroHash } from 'viem';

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

async function safeOf(client, root, blockNumber) {
  const code = await client.getCode({ address: root, blockNumber });
  if (!code || code === '0x') return null;
  try {
    const threshold = await client.readContract({ address: root, abi, functionName: 'getThreshold', blockNumber });
    const owners = await client.readContract({ address: root, abi, functionName: 'getOwners', blockNumber });
    return owners.length ? { threshold, owners } : null;
  } catch {
    return null;
  }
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
  const safe = await safeOf(client, owner, blockNumber);
  const safeSet = safe ? keccak256(enc(['uint256', 'address[]'], [safe.threshold, safe.owners])) : zeroHash;
  const fingerprint = keccak256(enc(['bytes32', 'address', 'bytes32', 'bytes32'], [h, owner, rootCode, safeSet]));
  return { root: getAddress(owner), fingerprint, depth, guarded: guarded && !shaped, start, path, rootCode, safeSet };
}

/** cfg: { accountRegistry, implementations: [address], agentRegistry?, binder? } */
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
