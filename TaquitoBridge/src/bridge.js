// Tez between Tezos layer 1 and the Michelson interface of Etherlink (Tezos X).
//
// A deposit is an ordinary layer 1 transfer to Etherlink's bridge helper contract
// (`deposit %evm_address %l2_address`, tez attached): the helper wraps the tez in a ticket and
// hands it to the Smart Rollup with routing data. For a Michelson-interface account the routing
// data is version 1 RLP naming the implicit receiver, exactly as baking-bad's
// `xtz_deposit_michelson.py` builds it: `0x01 ++ rlp([[0x01, forged tz address], []])`. The
// kernel refuses originated (KT1) receivers, and tz4 keys are not on the rollup yet.
//
// A withdrawal goes the other way from the account itself on the
// Michelson interface: the gateway's `%call_evm` to the EVM's tez withdrawal precompile
// (`withdraw_base58(string)`, the layer 1 receiver in base58) with the tez attached, which the
// gateway passes on as the call's value. The precompile emits the withdrawal from the
// account's EVM alias and the rollup's outbox pays it out on layer 1 once the commitment is
// cemented (about two weeks). Checked on 26 November 2026 on Previewnet (Etherlink 8.0) and on
// Shadownet's Etherlink (7.x), where the withdrawal comes from the account's older alias.

import { TezosToolkit } from "@tezos-x/octez.js";
import { signerFor, readOnlySigner } from "./signers.js";
import { encodedPublicKeyHash } from "./rawforge.js";
import { approvedEstimate, sendApproved, parseLimits } from "./operations.js";

/** RLP of a byte string (RLP spec: single bytes below 0x80 stand for themselves). */
function rlpBytes(bytes) {
  if (bytes.length === 1 && bytes[0] < 0x80) return bytes;
  if (bytes.length > 55) throw new Error("routing data item too long");
  return new Uint8Array([0x80 + bytes.length, ...bytes]);
}

/** RLP of a list whose encoded payload is short (under 56 bytes), which is all the bridge needs. */
function rlpList(items) {
  const payload = items.flatMap((item) => Array.from(item));
  if (payload.length > 55) throw new Error("routing data too long");
  return new Uint8Array([0xc0 + payload.length, ...payload]);
}

const hex = (bytes) => Array.from(bytes, (b) => b.toString(16).padStart(2, "0")).join("");
const fromHex = (text) => Uint8Array.from(text.match(/../g), (b) => parseInt(b, 16));

/**
 * The `l2_address` bytes for a deposit to `receiver` on the Michelson interface, as hex.
 * Only tz1, tz2 and tz3 receivers: the rollup has no tz4 yet and refuses contracts.
 */
export function michelsonRoutingData(receiver) {
  if (!/^tz[123][1-9A-HJ-NP-Za-km-z]{33}$/.test(receiver)) {
    throw new Error(`The Etherlink receiver must be a tz1, tz2 or tz3 account, not ${receiver}`);
  }
  // Octez's forged implicit address: 0x00 (implicit) ++ curve tag ++ 20-byte hash.
  const forged = fromHex("00" + encodedPublicKeyHash(receiver));
  const routing = rlpList([rlpList([rlpBytes(new Uint8Array([1])), rlpBytes(forged)]), rlpList([])]);
  return "01" + hex(routing);
}

function checkedMutez(amountMutez) {
  const text = String(amountMutez);
  if (!/^\d{1,20}$/.test(text) || BigInt(text) === 0n) throw new Error(`Invalid deposit amount: ${JSON.stringify(amountMutez)}`);
  return Number(text);
}

function depositParams(helper, rollup, receiver, amountMutez) {
  if (!/^KT1[1-9A-HJ-NP-Za-km-z]{33}$/.test(helper)) throw new Error(`Not a bridge contract: ${helper}`);
  if (!/^sr1[1-9A-HJ-NP-Za-km-z]{33}$/.test(rollup)) throw new Error(`Not a Smart Rollup address: ${rollup}`);
  return {
    to: helper,
    amount: checkedMutez(amountMutez),
    mutez: true,
    parameter: { entrypoint: "deposit", value: { prim: "Pair", args: [{ string: rollup }, { bytes: michelsonRoutingData(receiver) }] } },
  };
}

/** Fee, burn and limits for depositing `amountMutez` from `source` to `receiver` on Etherlink. */
export async function estimateEtherlinkDeposit(rpcUrl, source, publicKey, helper, rollup, receiver, amountMutez) {
  const params = depositParams(helper, rollup, receiver, amountMutez);
  const tk = new TezosToolkit(rpcUrl);
  tk.setSignerProvider(readOnlySigner(publicKey, source));
  return approvedEstimate(tk, "transaction", params, await tk.estimate.transfer(params));
}

/** Signs and injects the deposit with exactly the approved limits (S14); `{ hash, injected, signedBytes }` (S15). */
export async function sendEtherlinkDeposit(rpcUrl, signerSpec, helper, rollup, receiver, amountMutez, limitsJson) {
  const params = depositParams(helper, rollup, receiver, amountMutez);
  const tk = new TezosToolkit(rpcUrl);
  tk.setSignerProvider(await signerFor(signerSpec));
  return sendApproved(tk, rpcUrl, "transaction", params, parseLimits(limitsJson));
}

// ---- Linking an account to its EVM alias ---------------------------------------------------------
//
// A tz account's address on Etherlink's EVM side (the first 20 bytes of the Keccak-256 of the
// base58 address) exists on chain only once the account has made a cross-interface call: the
// kernel then puts EIP-7702 delegation to the shared AliasForwarder at that address and records
// the native address. Until then tez sent to the alias sit at an address nobody controls. The
// cheapest such call is the Michelson gateway's `%call_evm` with a no-op: an empty call to an
// address with no code. It is sent on the Michelson interface (the Layer 2 node) from the
// account itself, so it is an ordinary approved, locally signed transaction.

/** The Michelson gateway, the same address on every Etherlink network. */
export const ETHERLINK_GATEWAY = "KT18oDJJKXMKhfE1bSuAPGp92pYcwVDiqsPw";
const NOOP_TARGET = "0x000000000000000000000000000000000000dEaD";

/** `%call_evm (pair string string bytes (option (contract bytes)))`: destination, method, ABI params, no callback. */
export function linkParams(gateway) {
  if (!/^KT1[1-9A-HJ-NP-Za-km-z]{33}$/.test(gateway)) throw new Error(`Not a gateway contract: ${gateway}`);
  return {
    to: gateway,
    amount: 0,
    mutez: true,
    parameter: { entrypoint: "call_evm", value: { prim: "Pair", args: [{ string: NOOP_TARGET }, { string: "ping()" }, { bytes: "" }, { prim: "None" }] } },
  };
}

/** Fee and limits for linking `source` to its EVM alias through `gateway` on the Michelson interface node `rpcUrl`. */
export async function estimateEtherlinkLink(rpcUrl, source, publicKey, gateway) {
  const params = linkParams(gateway);
  const tk = new TezosToolkit(rpcUrl);
  tk.setSignerProvider(readOnlySigner(publicKey, source));
  return approvedEstimate(tk, "transaction", params, await tk.estimate.transfer(params));
}

/** The EVM's tez withdrawal precompile (Etherlink's XTZ bridge). */
export const WITHDRAWAL_PRECOMPILE = "0xff00000000000000000000000000000000000001";

/** Solidity ABI encoding of one `string` argument: offset, length, bytes padded to 32. */
export function abiEncodeString(text) {
  const bytes = new TextEncoder().encode(text);
  const word = (n) => n.toString(16).padStart(64, "0");
  const body = Array.from(bytes, (b) => b.toString(16).padStart(2, "0")).join("").padEnd(Math.ceil(bytes.length / 32) * 64, "0");
  return word(32) + word(bytes.length) + body;
}

/**
 * `%call_evm` to the withdrawal precompile, paying `amountMutez` out to `receiver` on layer 1.
 * The receiver is always the signing account itself (the Bridge sheet moves an account's own tez).
 */
export function withdrawParams(gateway, receiver, amountMutez) {
  if (!/^KT1[1-9A-HJ-NP-Za-km-z]{33}$/.test(gateway)) throw new Error(`Not a gateway contract: ${gateway}`);
  if (!/^tz[1-3][1-9A-HJ-NP-Za-km-z]{33}$/.test(receiver)) throw new Error(`Not an account Etherlink can pay out to: ${receiver}`);
  const amount = typeof amountMutez === "string" && /^[1-9][0-9]*$/.test(amountMutez) ? Number(amountMutez) : NaN;
  if (!Number.isSafeInteger(amount)) throw new Error(`Not an amount of tez: ${amountMutez}`);
  return {
    to: gateway,
    amount,
    mutez: true,
    parameter: { entrypoint: "call_evm", value: { prim: "Pair", args: [{ string: WITHDRAWAL_PRECOMPILE }, { string: "withdraw_base58(string)" }, { bytes: abiEncodeString(receiver) }, { prim: "None" }] } },
  };
}

/** Fee and limits for withdrawing `amountMutez` from `source` on the Michelson interface node `rpcUrl` to `source` on layer 1. */
export async function estimateEtherlinkWithdrawal(rpcUrl, source, publicKey, gateway, amountMutez) {
  const params = withdrawParams(gateway, source, amountMutez);
  const tk = new TezosToolkit(rpcUrl);
  tk.setSignerProvider(readOnlySigner(publicKey, source));
  return approvedEstimate(tk, "transaction", params, await tk.estimate.transfer(params));
}

/** Signs and injects the withdrawal with exactly the approved limits (S14); `{ hash, injected, signedBytes }` (S15). The receiver is the signer's own address. */
export async function sendEtherlinkWithdrawal(rpcUrl, signerSpec, gateway, amountMutez, limitsJson) {
  const limits = parseLimits(limitsJson);
  const tk = new TezosToolkit(rpcUrl);
  tk.setSignerProvider(await signerFor(signerSpec));
  const params = withdrawParams(gateway, await tk.signer.publicKeyHash(), amountMutez);
  return sendApproved(tk, rpcUrl, "transaction", params, limits);
}

// EVM calls from a tz account (EVM dApps, November 2026). The gateway's generic `%call`
// entrypoint is an HTTP-style request, `pair url (pair headers (pair body (pair method
// callback)))`; a POST to `http://ethereum/<0x address>` with the calldata as body runs that
// EVM call with the account's alias as `msg.sender` (and `tx.origin`), and the tez sent with
// the operation as `msg.value`. Unlike `%call_evm`, which wants the method's signature and
// re-derives the selector from it, any calldata goes as it is: checked live on Previewnet
// (Etherlink 8.0) on 28 November 2026. An empty body is a plain transfer of tez.

/** At most this much calldata (bytes); far above any real dApp call, well under an operation's size limit. */
export const EVM_CALLDATA_LIMIT = 64 * 1024;

/** `%call` to `to` with `dataHex` (no 0x, may be empty) and `amountMutez` (decimal string) attached. */
export function evmCallParams(gateway, to, dataHex, amountMutez) {
  if (!/^KT1[1-9A-HJ-NP-Za-km-z]{33}$/.test(gateway)) throw new Error(`Not a gateway contract: ${gateway}`);
  if (typeof to !== "string" || !/^0x[0-9a-fA-F]{40}$/.test(to)) throw new Error(`Not an EVM address: ${to}`);
  if (typeof dataHex !== "string" || !/^([0-9a-f]{2})*$/.test(dataHex)) throw new Error("The call data is not lowercase hex bytes");
  if (dataHex.length / 2 > EVM_CALLDATA_LIMIT) throw new Error(`The call data is longer than ${EVM_CALLDATA_LIMIT} bytes`);
  if (dataHex.length > 0 && dataHex.length < 8) throw new Error("The call data is shorter than a function selector");
  const amount = typeof amountMutez === "string" && /^(0|[1-9][0-9]*)$/.test(amountMutez) ? Number(amountMutez) : NaN;
  if (!Number.isSafeInteger(amount)) throw new Error(`Not an amount of tez: ${amountMutez}`);
  return {
    to: gateway,
    amount,
    mutez: true,
    parameter: { entrypoint: "call", value: { prim: "Pair", args: [
      { string: "http://ethereum/" + to.toLowerCase() },
      { prim: "Pair", args: [[], { prim: "Pair", args: [{ bytes: dataHex }, { prim: "Pair", args: [{ int: "1" }, { prim: "None" }] }] }] },
    ] } },
  };
}

/** Fee and limits for the EVM call from `source` on the Michelson interface node `rpcUrl`. A call that would revert fails here. */
export async function estimateEvmCall(rpcUrl, source, publicKey, gateway, to, dataHex, amountMutez) {
  const params = evmCallParams(gateway, to, dataHex, amountMutez);
  const tk = new TezosToolkit(rpcUrl);
  tk.setSignerProvider(readOnlySigner(publicKey, source));
  return approvedEstimate(tk, "transaction", params, await tk.estimate.transfer(params));
}

/** Signs and injects the EVM call with exactly the approved limits (S14); `{ hash, injected, signedBytes }` (S15). */
export async function sendEvmCall(rpcUrl, signerSpec, gateway, to, dataHex, amountMutez, limitsJson) {
  const limits = parseLimits(limitsJson);
  const params = evmCallParams(gateway, to, dataHex, amountMutez);
  const tk = new TezosToolkit(rpcUrl);
  tk.setSignerProvider(await signerFor(signerSpec));
  return sendApproved(tk, rpcUrl, "transaction", params, limits);
}

/** Signs and injects the link call with exactly the approved limits (S14); `{ hash, injected, signedBytes }` (S15). */
export async function sendEtherlinkLink(rpcUrl, signerSpec, gateway, limitsJson) {
  const params = linkParams(gateway);
  const tk = new TezosToolkit(rpcUrl);
  tk.setSignerProvider(await signerFor(signerSpec));
  return sendApproved(tk, rpcUrl, "transaction", params, parseLimits(limitsJson));
}
