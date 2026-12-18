// Builds a Taquito signer from the JSON "signing key" Swift passes for an operation:
//   { "kind": "secret", "secretKey": "edsk…|edesk…", "passphrase": "…", "address": "tz1…" }  — in-memory signing
//   { "kind": "ledger", "path": "44'/1729'/0'/0'", "derivationType": 0, "address": "tz1…" }
//   { "kind": "airgap", "publicKey": "edpk…", "address": "tz1…" }  — AirGap Vault, by QR codes
//   { "kind": "remote", "locator": "tcp://host:7732/tz1…", "publicKey": "…", "address": "tz1…" }  — octez-signer
//   a secret key's spec plus "account" and "keyName": that key of the stateful account's keyring,
//   signing as the account with a named-key signature (protocol Vienna)
// Secret keys only ever arrive here for the one operation and are not kept.

import { InMemorySigner } from "@tezos-x/octez.js-signer";
import { ledgerSignerFor } from "./ledger.js";
import { airGapSignerFor } from "./airgap.js";
import { remoteSignerFor } from "./remote.js";
import { StatefulAccountSigner } from "@tezos-x/octez.js";

export async function signerFor(spec) {
  const s = typeof spec === "string" ? JSON.parse(spec) : spec;
  if (!s || typeof s !== "object") throw new Error("signerFor: missing signing key");
  // A key of a stateful account's keyring signing as the account: the key's own spec (its address
  // is the key's) inside octez.js's StatefulAccountSigner, whose address is the account's, so
  // octez.js signs by name. Only keys held in the wallet: a Ledger, a remote signer or AirGap
  // Vault would be shown bytes it cannot read.
  if (s.account != null) {
    const { account, keyName, ...key } = s;
    if (key.kind !== "secret") throw new Error("Only a key held in the wallet can sign for a stateful account yet");
    if (typeof account !== "string" || typeof keyName !== "string") throw new Error("signerFor: a keyring key needs its account and name");
    return new StatefulAccountSigner(account, await signerFor(key), { keyName });
  }
  switch (s.kind) {
    case "ledger":
      return ledgerSignerFor(s);
    case "airgap":
      return airGapSignerFor(s);
    case "remote":
      return remoteSignerFor(s);
    case "secret": {
      if (typeof s.address !== "string" || s.address.trim().length === 0) {
        throw new Error("signerFor: missing expected account address");
      }
      const signer = new InMemorySigner(s.secretKey, s.passphrase || undefined);
      // The key was looked up by alias; make sure it is the account the user approved.
      const found = await signer.publicKeyHash();
      if (found !== s.address) {
        throw new Error(`The stored key does not derive the account's address: it is ${found} where ${s.address} was expected. The wallet directory may have changed.`);
      }
      return signer;
    }
    default:
      throw new Error(`signerFor: unknown signing key kind ${s.kind}`);
  }
}

/**
 * A signer that can identify the source but never sign: enough for estimation.
 *
 * Revealing a tz4 (BLS) account carries a proof of possession, a BLS signature over the public
 * key that only the secret key can make, and the node verifies it even when simulating, so
 * Taquito asks the signer for it while it prepares the reveal of an unrevealed tz4 account,
 * even to estimate. `publicKey` may therefore be `{ publicKey, proof }`, the proof made earlier
 * by `provePossession`; without one the estimate fails with "proof of possession required",
 * which Swift turns into `ChainError.proofOfPossessionRequired` and answers by making the proof.
 */
export function readOnlySigner(publicKey, address) {
  let proof;
  if (publicKey && typeof publicKey === "object") ({ publicKey, proof } = publicKey);
  const signer = {
    publicKey: async () => publicKey,
    publicKeyHash: async () => address,
    secretKey: async () => undefined,
    sign: async () => { throw new Error("read-only signer cannot sign"); },
  };
  if (typeof address === "string" && address.startsWith("tz4")) {
    signer.provePossession = async () => {
      if (typeof proof !== "string" || !proof.startsWith("BLsig")) {
        throw new Error("Revealing this tz4 account needs its key's proof of possession (proof of possession required)");
      }
      return { bytes: "", sig: proof, prefixSig: proof };
    };
  }
  return signer;
}

/** True for signers that need the user to act on a device. */
export function isLedgerSpec(spec) {
  const s = typeof spec === "string" ? JSON.parse(spec) : spec;
  return s?.kind === "ledger";
}
