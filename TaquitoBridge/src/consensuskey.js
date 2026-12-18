// Proofs for consensus and companion keys.
//
// Until protocol Vienna only a BLS (tz4) consensus or companion key carried a proof: its proof of
// possession over its own public key. From Vienna every key carries one (the node refuses an
// `update_consensus_key` without it, `missing_consensus_key_proof`), and the proof is bound to the
// chain and the delegate (octez `operation_repr.ml`, `check_consensus_key_proof`):
//
//   message = "Tezos consensus key" ‖ chain id (4 bytes) ‖ delegate (account hash: curve tag +
//             20 bytes) ‖ public key (curve tag + raw key)
//
// signed by the new key: a BLS key with its proof-of-possession signature over the message
// (`MinPk.Pop.pop_prove ~msg`), any other key with a plain signature of the message (Blake2b,
// no watermark), which is `octez-client create consensus key proof for <key> and delegate <baker>`.

import { bls12_381 } from "@noble/curves/bls12-381";
import { RpcClient } from "@tezos-x/octez.js-rpc";
import { b58DecodeAndCheckPrefix, b58Encode, bls48PopProve, PrefixV2, POP_DST, verifySignature } from "@tezos-x/octez.js-utils";
import { encodedPublicKey, encodedPublicKeyHash, signatureBytes } from "./rawforge.js";
import { signerFor } from "./signers.js";

const LABEL = "Tezos consensus key";

const hex = (bytes) => Array.from(bytes, (b) => b.toString(16).padStart(2, "0")).join("");
const unhex = (h) => Uint8Array.from(h.match(/../g) ?? [], (b) => parseInt(b, 16));

/** The bytes (hex) a key signs to become `delegate`'s consensus or companion key on `chainId`. */
export function consensusKeyProofMessage(chainId, delegate, publicKey) {
  const [chain] = b58DecodeAndCheckPrefix(chainId, [PrefixV2.ChainID]);
  return hex(new TextEncoder().encode(LABEL)) + hex(chain) + encodedPublicKeyHash(delegate) + encodedPublicKey(publicKey);
}

/** Whether `proof` is `publicKey`'s proof for `delegate` on `chainId`. */
export function checkConsensusKeyProof(chainId, delegate, publicKey, proof) {
  return checkProofOver(consensusKeyProofMessage(chainId, delegate, publicKey), publicKey, proof);
}

/**
 * Whether `proof` is `publicKey`'s proof over `message` (hex), as Vienna checks every key proof
 * (`Operation_repr.verify_proof`): a BLS key's proof-of-possession signature, any other key's
 * plain signature.
 */
export function checkProofOver(message, publicKey, proof) {
  if (publicKey.startsWith("BLpk")) {
    if (typeof proof !== "string" || !proof.startsWith("BLsig")) return false;
    const [pk] = b58DecodeAndCheckPrefix(publicKey, [PrefixV2.BLS12_381PublicKey]);
    const [sig] = b58DecodeAndCheckPrefix(proof, [PrefixV2.BLS12_381Signature]);
    const bls = bls12_381.longSignatures;
    try {
      return bls.verify(bls.Signature.fromBytes(sig), bls.hash(unhex(message), POP_DST), pk);
    } catch {
      return false;
    }
  }
  try {
    return verifySignature(message, publicKey, proof);
  } catch {
    return false;
  }
}

/**
 * Whether a pasted `proof` is `publicKey`'s proof for `delegate` on the chain the node at `rpcUrl`
 * serves (pinned by the caller). A malformed proof is simply not one: the node would refuse to
 * read the whole request rather than say the proof is wrong.
 */
export async function verifyConsensusKeyProof(rpcUrl, delegate, publicKey, proof) {
  const text = typeof proof === "string" ? proof.replace(/\s+/g, "") : ""; // copied text may wrap
  let wellFormed = true;
  try { signatureBytes(text); } catch { wellFormed = false; }
  if (!wellFormed) return { valid: false, wellFormed };
  if (typeof publicKey === "string" && publicKey.startsWith("B8pk")) {
    // A tz7 (BLS48-581) key's proof: octez.js signs with such keys but cannot verify their
    // signatures (no BLS48-581 pairing), so it is checked for its form here and by the node when
    // the operation is simulated.
    return text.startsWith("B8sig") ? { valid: true, wellFormed, checked: false } : { valid: false, wellFormed };
  }
  const chainId = await new RpcClient(rpcUrl).getChainId();
  return { valid: checkConsensusKeyProof(chainId, delegate, publicKey, text), wellFormed };
}

/**
 * Which keys need a proof on the node's protocol: "every" from Vienna (its constants carry
 * `tz7_consensus_key_enable`, which arrived with the rule), else "bls".
 */
export async function consensusKeyProofRule(rpcUrl) {
  const constants = await new RpcClient(rpcUrl).getConstants();
  return { rule: constants && typeof constants === "object" && "tz7_consensus_key_enable" in constants ? "every" : "bls" };
}

/**
 * The proof, made by the key in `signerSpec`, that `delegate` may set it as its consensus or
 * companion key on the chain the node at `rpcUrl` serves (pinned by the caller). Software keys
 * only: a Ledger, AirGap or remote signer would be shown bytes it cannot read, so for them the
 * proof is made where the key lives and pasted. Checked before it is returned.
 */
export async function consensusKeyProof(rpcUrl, signerSpec, delegate) {
  const spec = typeof signerSpec === "string" ? JSON.parse(signerSpec) : signerSpec;
  if (spec?.kind !== "secret") {
    throw new Error("Signet can only make this proof with a key it holds itself. Make it where the key lives (octez-client create consensus key proof for <key> and delegate <baker>) and paste it.");
  }
  const chainId = await new RpcClient(rpcUrl).getChainId();
  return proveConsensusKey(await signerFor(spec), chainId, delegate);
}

/** The proof by an in-memory `signer`'s key for `delegate` on `chainId`, checked. */
export async function proveConsensusKey(signer, chainId, delegate) {
  const publicKey = await signer.publicKey();
  const proof = await proveOver(signer, consensusKeyProofMessage(chainId, delegate, publicKey));
  // A tz7 (BLS48-581) proof cannot be verified here (no pairing): the node checks it.
  if (!publicKey.startsWith("B8pk") && !checkConsensusKeyProof(chainId, delegate, publicKey, proof)) throw new Error("The consensus key proof did not verify.");
  return { proof, publicKey, chainId };
}

/** An in-memory `signer`'s proof over `message` (hex), as `checkProofOver` reads it. */
export async function proveOver(signer, message) {
  const publicKey = await signer.publicKey();
  let proof;
  if (publicKey.startsWith("BLpk")) {
    const [secret] = b58DecodeAndCheckPrefix(await signer.secretKey(), [PrefixV2.BLS12_381SecretKey]);
    const sk = Uint8Array.from(secret).reverse(); // BLS secrets are little-endian on the wire
    const bls = bls12_381.longSignatures;
    const sig = bls.sign(bls.hash(unhex(message), POP_DST), sk).toBytes();
    sk.fill(0);
    proof = b58Encode(sig, PrefixV2.BLS12_381Signature);
  } else if (publicKey.startsWith("B8pk")) {
    // tz7 (BLS48-581): the proof-of-possession signature over the message (`pop_prove ~msg`).
    const [sk] = b58DecodeAndCheckPrefix(await signer.secretKey(), [PrefixV2.BLS48_581SecretKey]);
    proof = b58Encode(bls48PopProve(sk, unhex(message)), PrefixV2.BLS48_581Signature);
  } else {
    proof = (await signer.sign(message)).prefixSig;
  }
  return proof;
}
