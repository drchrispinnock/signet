// tza accounts (protocol Vienna): accounts that are a keyring from the start, on octez.js
// (vendored, patch 0004).
//
// A tza address is the hash of the native keyring's code hash, the keyring (named keys, without
// proofs) and a salt of at most 32 bytes (`computeTzaAddress`), so it is known before the account
// exists. The account pays for its own creation: it is funded first by a plain transfer, then its
// `init_account`, the first operation of a batch whose source is the tza address, installs the
// keyring, every key with its proof of possession for the tza address on the chain ("Tezos proof
// of possession" ‖ chain ‖ tza ‖ key; made with `keyringProof`, keyring.js). Vienna requires a
// `default` key and an SLH-DSA `rescue_key`, and checks the batch's named-key signature against
// the keyring the `init_account` commits to (octez.js `getOperationSigning`). As octez-client's
// `init tza account … with keys … --salt … --signing-key`. Pure parts are tested offline by
// test/tza.cjs.

import { TezosToolkit } from "@tezos-x/octez.js";
import { RpcClient } from "@tezos-x/octez.js-rpc";
import { computeTzaAddress, initialKeyring, validateKeyring } from "@tezos-x/octez.js-utils";
import { signerFor, readOnlySigner } from "./signers.js";
import { approvedBatchEstimate, sendApprovedBatch, parseBatchLimits } from "./operations.js";
import { checkKeyringProof, keyName } from "./keyring.js";

function parsedKeys(keysJson) {
  const keys = typeof keysJson === "string" ? JSON.parse(keysJson) : keysJson;
  if (!Array.isArray(keys)) throw new Error("Not a list of keys");
  return keys.map((k) => {
    if (!k || typeof k.publicKey !== "string") throw new Error("Not a key of a keyring");
    return { name: keyName(k.name), publicKey: k.publicKey, ...(typeof k.proof === "string" ? { proof: k.proof } : {}) };
  });
}

function saltHex(salt) {
  if (typeof salt !== "string" || !/^([0-9a-f]{2}){0,32}$/.test(salt)) throw new Error("Not a salt: at most 32 bytes in lowercase hexadecimal");
  return salt;
}

/** The tza address `keys` (names and public keys, in order) and `salt` commit to. Pure. */
export function tzaAddress(keysJson, salt) {
  const keys = parsedKeys(keysJson).map(({ name, publicKey }) => ({ name, publicKey }));
  validateKeyring(keys);
  return computeTzaAddress(keys, saltHex(salt));
}

/**
 * The `init_account` creating `tza` with `keys` (each with its proof) and `salt`, checked: the
 * address is the one they commit to, the keyring is one Vienna accepts (`initialKeyring`: a
 * `default`, an SLH-DSA `rescue_key`) and, when `chainId` is given, every proof is its key's
 * for `tza` on that chain. Pure.
 */
export function initTzaParams(tza, keysJson, salt, chainId) {
  const keys = parsedKeys(keysJson);
  if (tzaAddress(keys, salt) !== tza) throw new Error("These keys and salt do not make that tza address");
  initialKeyring(keys);
  if (chainId != null) {
    for (const { name, publicKey, proof } of keys) {
      if (!checkKeyringProof(chainId, tza, publicKey, proof)) throw new Error(`The proof of the key "${name}" is not its proof for this account on this chain`);
    }
  }
  return [{ kind: "init_account", source: tza, keys, salt }];
}

/**
 * Fee and limits for creating `tza`, signed by its key whose public key is `signingPublicKey`
 * (octez.js simulates and prices the named-key signature). The account must hold the fee.
 */
export async function estimateInitTza(rpcUrl, signingPublicKey, tza, keysJson, salt) {
  const chainId = await new RpcClient(rpcUrl).getChainId();
  const params = initTzaParams(tza, keysJson, salt, chainId);
  if (!params[0].keys.some((k) => k.publicKey === signingPublicKey && k.name !== "rescue_key")) throw new Error("The signing key is not a key of this keyring");
  const tk = new TezosToolkit(rpcUrl);
  tk.setSignerProvider(readOnlySigner(signingPublicKey, tza));
  return approvedBatchEstimate(tk, params, await tk.estimate.batch(params));
}

/**
 * Creates `tza`, signed by a key of its keyring held by `signerSpec` (a stateful spec: the key's
 * own spec with `account` the tza and `keyName`), with exactly the approved limits;
 * `{ hash, injected, signedBytes }` (S15). A signing call.
 */
export async function sendInitTza(rpcUrl, signerSpec, tza, keysJson, salt, limitsJson) {
  const spec = typeof signerSpec === "string" ? JSON.parse(signerSpec) : signerSpec;
  if (spec?.account !== tza || typeof spec?.keyName !== "string" || spec.keyName === "rescue_key") throw new Error("The signing key is not a key of this account's keyring");
  const limits = parseBatchLimits(limitsJson);
  const chainId = await new RpcClient(rpcUrl).getChainId();
  const params = initTzaParams(tza, keysJson, salt, chainId);
  const tk = new TezosToolkit(rpcUrl);
  tk.setSignerProvider(await signerFor(spec));
  return sendApprovedBatch(tk, rpcUrl, params, limits);
}
