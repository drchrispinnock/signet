// Upgrading an implicit account (tz1 to tz4) to a stateful account (protocol Vienna).
//
// The account sends 0 tez to the native upgrader contract, entrypoint `upgrade`, with
// `Pair rescue_key (Pair rescue_proof acknowledgment)`:
// - the rescue key is an SLH-DSA-SHA2-128s key (SLpk…), which the keyring then holds as
//   `rescue_key` beside the account's own key as `default`;
// - the rescue proof is the rescue key's signature of "Tezos proof of possession" ‖ chain ‖
//   account ‖ key, as every key entering a keyring proves itself;
// - the acknowledgment is the account key's signature of the PACK of the upgrader's statement,
//   which names the account, the chain and the rescue key.
// octez.js (vendored, with Vienna's formats) builds all three and checks them; this module
// makes the two signatures in one signing call, then estimates and sends the call through the
// approved-limits path like every other call (S14/S15). Checked live on Viennanet,
// 18 December 2026 (opCkrGAA5i2M1Phh7nnXKftJHqKQ4jvJRRbgUAkWWah4gKVvHCT).

import { TezosToolkit } from "@tezos-x/octez.js";
import {
  UPGRADER_ADDRESS, packUpgradeConsent, rescueKeyProofMessage, upgradeConsentStatement, upgradeParameter,
  verifyRescueKeyProof, verifyUpgradeConsent,
} from "@tezos-x/octez.js-utils";
import { signerFor, readOnlySigner } from "./signers.js";
import { approvedEstimate, sendApproved, parseLimits } from "./operations.js";

/** The upgrader: a native contract at the same address on every chain that has one. */
export const UPGRADER = UPGRADER_ADDRESS;

const TZ1_TO_TZ4 = /^tz[1-4][1-9A-HJ-NP-Za-km-z]{33}$/;

async function getJSON(base, path) {
  const r = await fetch(`${base}${path}`);
  if (r.status === 404) return { missing: true };
  if (!r.ok) throw new Error(`The node answered ${r.status} for ${path}`);
  return { value: await r.json() };
}

/**
 * Where `address` stands: whether the node's protocol has stateful accounts (it answers the
 * upgrader's address; a protocol without them has no such path), its chain, and the account's
 * keyring hash and keys (`null` for an account that is not stateful).
 */
export async function accountUpgradeState(rpcUrl, address) {
  const base = String(rpcUrl).replace(/\/+$/, "") + "/chains/main";
  const [upgrader, chain] = await Promise.all([getJSON(base, "/blocks/head/context/upgrader/contract_hash"), getJSON(base, "/chain_id")]);
  if (chain.missing || typeof chain.value !== "string") throw new Error("The node did not say which chain it serves");
  if (upgrader.missing) return { upgrader: null, chainId: chain.value, authenticatorHash: null, keyring: null };
  if (upgrader.value !== UPGRADER) throw new Error(`The node names ${upgrader.value} as the upgrader, not ${UPGRADER}`);
  const [hash, keys] = await Promise.all([
    getJSON(base, `/blocks/head/context/contracts/${address}/authenticator_hash`),
    getJSON(base, `/blocks/head/context/contracts/${address}/authenticator_keys`),
  ]);
  const authenticatorHash = hash.missing ? null : hash.value;
  if (authenticatorHash !== null && !(typeof authenticatorHash === "string" && /^[0-9a-f]{64}$/.test(authenticatorHash))) {
    throw new Error("The node's authenticator hash is not 32 bytes");
  }
  const keyring = keys.missing || keys.value === null ? null : keys.value.map(({ name, public_key }) => ({ name: String(name), publicKey: String(public_key) }));
  return { upgrader: UPGRADER, chainId: chain.value, authenticatorHash, keyring };
}

/** The upgrader call: 0 tez, entrypoint `upgrade` (octez.js checks the key and signature kinds). */
export function upgradeParams(rescuePublicKey, rescueProof, consent) {
  const { entrypoint, value } = upgradeParameter({ rescuePublicKey, rescueProof, consent });
  return { to: UPGRADER, amount: 0, mutez: true, parameter: { entrypoint, value } };
}

/** Both signatures, checked for `account` on `chainId`; throws if either does not verify. */
function checkUpgrade(chainId, account, publicKey, rescuePublicKey, rescueProof, consent) {
  if (!verifyRescueKeyProof({ chainId, account, rescuePublicKey, proof: rescueProof })) {
    throw new Error("The rescue key's proof of possession does not verify for this account and chain");
  }
  if (!verifyUpgradeConsent({ account, chainId, rescuePublicKey, publicKey, signature: consent })) {
    throw new Error("The account's acknowledgment of the upgrade does not verify for this account and chain");
  }
}

/**
 * The statement the account acknowledges, for the sheet to show before anything is signed
 * (public data: the account, the node's chain and the rescue key).
 */
export async function upgradeStatement(rpcUrl, account, rescuePublicKey) {
  const chainId = await new TezosToolkit(rpcUrl).rpc.getChainId();
  return { chainId, statement: upgradeConsentStatement({ account, chainId, rescuePublicKey }) };
}

/**
 * Signs the upgrade: the rescue key (an SLsk/SLesk key, `rescueSpec`) proves possession for the
 * account on the node's chain, and the account (`accountSpec`) signs the PACK of the statement,
 * with no watermark. A signing call: both specs carry secrets or device sessions.
 */
export async function signAccountUpgrade(rpcUrl, accountSpec, rescueSpec) {
  const account = await signerFor(accountSpec);
  const rescue = await signerFor(rescueSpec);
  const [address, publicKey, rescuePublicKey] = await Promise.all([account.publicKeyHash(), account.publicKey(), rescue.publicKey()]);
  if (!TZ1_TO_TZ4.test(address)) throw new Error("Only tz1 to tz4 accounts can be upgraded");
  if (!rescuePublicKey.startsWith("SLpk")) throw new Error("The rescue key must be an SLH-DSA key");
  const chainId = await new TezosToolkit(rpcUrl).rpc.getChainId();
  const rescueProof = (await rescue.sign(rescueKeyProofMessage({ chainId, account: address, rescuePublicKey }))).prefixSig;
  const consent = (await account.sign(packUpgradeConsent({ account: address, chainId, rescuePublicKey }))).prefixSig;
  checkUpgrade(chainId, address, publicKey, rescuePublicKey, rescueProof, consent);
  return { chainId, account: address, rescuePublicKey, rescueProof, consent, statement: upgradeConsentStatement({ account: address, chainId, rescuePublicKey }) };
}

/** Fee and limits for the upgrade of `source` (the node simulates the upgrader, which checks both signatures). */
export async function estimateAccountUpgrade(rpcUrl, source, publicKey, rescuePublicKey, rescueProof, consent) {
  const params = upgradeParams(rescuePublicKey, rescueProof, consent);
  const tk = new TezosToolkit(rpcUrl);
  tk.setSignerProvider(readOnlySigner(publicKey, source));
  checkUpgrade(await tk.rpc.getChainId(), source, typeof publicKey === "object" ? publicKey.publicKey : publicKey, rescuePublicKey, rescueProof, consent);
  return approvedEstimate(tk, "transaction", params, await tk.estimate.transfer(params));
}

/** Signs and injects the upgrade with exactly the approved limits (S14); `{ hash, injected, signedBytes }` (S15). */
export async function sendAccountUpgrade(rpcUrl, signerSpec, rescuePublicKey, rescueProof, consent, limitsJson) {
  const limits = parseLimits(limitsJson);
  const params = upgradeParams(rescuePublicKey, rescueProof, consent);
  const tk = new TezosToolkit(rpcUrl);
  const signer = await signerFor(signerSpec);
  tk.setSignerProvider(signer);
  checkUpgrade(await tk.rpc.getChainId(), await signer.publicKeyHash(), await signer.publicKey(), rescuePublicKey, rescueProof, consent);
  return sendApproved(tk, rpcUrl, "transaction", params, limits);
}
