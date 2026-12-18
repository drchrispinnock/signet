// The keyring of a stateful account (protocol Vienna; octez `script_native.ml`,
// `Keyring_contract`), on octez.js (vendored, patch 0003).
//
// An upgraded account has a keyring: named keys at its own address, `default` (its own key at the
// upgrade) and `rescue_key` (which never signs operations). It changes by calls of the account to
// itself: `%add_key (Pair name (Pair key proof))`, `%remove_key name` and `%set_keys` (a list of
// such entries, replacing the keyring). Every key entering it carries a proof of possession bound
// to the account and the chain ("Tezos proof of possession" ‖ chain ‖ account ‖ key), made by
// that key, and any batch that changes keys must carry a named-key (For_auth) signature.
// octez.js makes the named-key signature (`signOperation`, which `signAndInject` calls for a
// `StatefulAccountSigner`). This module says what is called and goes through the approved-limits
// path (S14/S15). Pure parts are tested offline by test/keyring.cjs.

import { TezosToolkit } from "@tezos-x/octez.js";
import { RpcClient } from "@tezos-x/octez.js-rpc";
import { addKeyParameter, removeKeyParameter, setKeysParameter, validateKeyName, validateAddress, ValidationResult, keyProofOfPossessionMessage } from "@tezos-x/octez.js-utils";
import { signerFor, readOnlySigner } from "./signers.js";
import { approvedEstimate, sendApproved, parseLimits } from "./operations.js";
import { checkProofOver, proveOver } from "./consensuskey.js";

/** A key name the keyring accepts (ASCII letters, digits, `_` and `-`, at most 31 bytes). */
export function keyName(value) {
  if (typeof value !== "string") throw new Error("Not a key name");
  validateKeyName(value);
  return value;
}

function provenKey(entry) {
  if (!entry || typeof entry.publicKey !== "string") throw new Error("Not a key of a keyring");
  if (typeof entry.proof !== "string") throw new Error(`The key "${entry.name}" enters the keyring without its proof of possession`);
  return { name: keyName(entry.name), publicKey: entry.publicKey, proof: entry.proof };
}

/**
 * What a named key is asked to sign, as Swift describes it: a keyring change (always a call to
 * the account itself, every entering key with its proof) or a plain transfer of mutez. The
 * transfer parameters octez.js takes. Pure.
 */
export function namedCallParams(source, call) {
  const c = typeof call === "string" ? JSON.parse(call) : call;
  if (c?.kind === "transfer") {
    if (typeof c.to !== "string" || validateAddress(c.to) !== ValidationResult.VALID) throw new Error("Not an address to send to");
    if (typeof c.amountMutez !== "string" || !/^[1-9]\d{0,15}$/.test(c.amountMutez)) throw new Error("Not an amount in mutez");
    return { to: c.to, amount: Number(c.amountMutez), mutez: true };
  }
  let parameter;
  if (c?.kind === "add") parameter = addKeyParameter(provenKey(c));
  else if (c?.kind === "remove") parameter = removeKeyParameter(keyName(c.name));
  else if (c?.kind === "set") {
    if (!Array.isArray(c.keys)) throw new Error("Not a list of keys");
    parameter = setKeysParameter(c.keys.map(provenKey));
  } else throw new Error("Not a keyring change");
  return { to: source, amount: 0, mutez: true, parameter: { entrypoint: parameter.entrypoint, value: parameter.value } };
}

/** The message (hex) `publicKey` signs to enter `account`'s keyring on `chainId`. */
export function keyringProofMessage(chainId, account, publicKey) {
  return keyProofOfPossessionMessage({ chainId, account, publicKey });
}

/** Whether `proof` is `publicKey`'s proof for `account`'s keyring on `chainId`. Pure. */
export function checkKeyringProof(chainId, account, publicKey, proof) {
  return checkProofOver(keyringProofMessage(chainId, account, publicKey), publicKey, proof);
}

/**
 * The proof, made by the key in `signerSpec` (one Signet holds: a Ledger, AirGap or remote signer
 * would be shown bytes it cannot read), that it may enter `account`'s keyring on the chain the
 * node at `rpcUrl` serves (pinned by the caller). Checked before it is returned. A signing call.
 */
export async function keyringProof(rpcUrl, signerSpec, account) {
  const spec = typeof signerSpec === "string" ? JSON.parse(signerSpec) : signerSpec;
  if (spec?.kind !== "secret" || spec.account != null) throw new Error("Signet can only make a keyring proof with a key it holds itself");
  const chainId = await new RpcClient(rpcUrl).getChainId();
  const signer = await signerFor(spec);
  const publicKey = await signer.publicKey();
  const proof = await proveOver(signer, keyringProofMessage(chainId, account, publicKey));
  if (!checkKeyringProof(chainId, account, publicKey, proof)) throw new Error("The keyring proof did not verify.");
  return { proof, publicKey, chainId };
}

/**
 * Fee and limits for `call` from the stateful account `source`, signed by its key `name`, whose
 * public key is `signingPublicKey` (octez.js simulates and prices the named-key signature).
 */
export async function estimateNamedTransaction(rpcUrl, source, signingPublicKey, name, callJson) {
  const tk = new TezosToolkit(rpcUrl);
  tk.setSignerProvider(readOnlySigner(signingPublicKey, source));
  const params = { ...namedCallParams(source, callJson), keyName: keyName(name) };
  return approvedEstimate(tk, "transaction", params, await tk.estimate.transfer(params));
}

/**
 * Signs `call` as the stateful account `source` with its key `name`, held by `signerSpec` (a
 * stateful spec: the key's own spec with `account` and `keyName`), with exactly the approved
 * limits; `{ hash, injected, signedBytes }` (S15). A signing call.
 */
export async function sendNamedTransaction(rpcUrl, signerSpec, source, name, callJson, limitsJson) {
  const spec = typeof signerSpec === "string" ? JSON.parse(signerSpec) : signerSpec;
  if (spec?.account !== source || spec?.keyName !== name) throw new Error("The signing key is not the account's key of that name");
  const limits = parseLimits(limitsJson);
  const tk = new TezosToolkit(rpcUrl);
  tk.setSignerProvider(await signerFor(spec));
  const params = { ...namedCallParams(source, callJson), keyName: keyName(name) };
  return sendApproved(tk, rpcUrl, "transaction", params, limits);
}
