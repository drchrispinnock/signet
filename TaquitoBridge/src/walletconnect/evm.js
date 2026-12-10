// EVM requests on a session where the account is a Tezos account's Etherlink alias.
//
// Transactions go through Etherlink's gateway as a Tezos operation (the host does that); this
// module reads the request into `{ to, data, mutez }`, refusing anything that is not a whole
// number of mutez. Message signatures are for the alias's ERC-1271 `isValidSignature`, which on
// Etherlink (the kernel's AliasForwarder) checks a Tezos signature over `blake2b_256(hash)`:
// what a Tezos signer produces when it signs the 32 hash bytes with no watermark; the signature
// is the raw 64 bytes. The wallet works out the hash itself (EIP-191 or EIP-712), so the key
// only ever signs 32 bytes, never an operation. Before the alias has code, the signature is
// wrapped in ERC-6492 with the gateway's `materializeAlias` as the "factory" (checked on
// Etherlink mainnet with viem, thirdweb and Privy: github.com/trilitech/privy-1271-test-dapp).

import { keccak_256 } from "@noble/hashes/sha3.js";
import { sha256 } from "@noble/hashes/sha2.js";
import { bytesToHex, concat, fromBase58, hexToBytes, isHex, utf8 } from "./bytes.js";
import { ERRORS, WalletConnectError } from "./protocol.js";

export const keccak = (bytes) => keccak_256(bytes);
const fail = (e) => { throw new WalletConnectError(e.code, e.message); };

/** The runtime gateway precompile; anyone may call its `materializeAlias(string,string,string)`. */
export const GATEWAY_PRECOMPILE = "ff00000000000000000000000000000000000007";
export const ERC6492_MAGIC = "6492".repeat(16);
export const CALLDATA_LIMIT = 64 * 1024;
const MAX_MUTEZ = 2n ** 53n;

/** Wei (hex quantity or decimal) to mutez, exactly; anything finer than a mutez is refused. */
export function weiToMutez(value) {
  if (value === undefined || value === null) return 0;
  const text = String(value).trim().toLowerCase();
  let wei;
  if (/^0x[0-9a-f]{1,64}$/.test(text)) wei = BigInt(text);
  else if (/^\d{1,78}$/.test(text)) wei = BigInt(text);
  else fail(ERRORS.invalidParams("The amount is not a whole number of wei."));
  if (wei % 1_000_000_000_000n !== 0n) fail(ERRORS.invalidParams("The amount is finer than a mutez (0.000001 tez), which Tezos cannot send."));
  const mutez = wei / 1_000_000_000_000n;
  if (mutez > MAX_MUTEZ) fail(ERRORS.invalidParams("The amount is larger than any tez balance."));
  return Number(mutez);
}

const isAddress = (a) => typeof a === "string" && /^0x[0-9a-fA-F]{40}$/.test(a);

/**
 * One `wc_sessionRequest` read into what the wallet does with it:
 * `{ kind: "accounts" | "chainId" | "switchChain" | "sendTransaction" | "personalSign" | "signTypedData" | "unsupported", … }`.
 * Malformed requests throw a WalletConnectError carrying the JSON-RPC error.
 */
export function readEvmRequest(method, params) {
  const list = Array.isArray(params) ? params : [];
  switch (method) {
    case "eth_accounts":
    case "eth_requestAccounts":
      return { kind: "accounts" };
    case "eth_chainId":
      return { kind: "chainId" };
    case "wallet_switchEthereumChain": {
      const id = list[0]?.chainId;
      if (typeof id !== "string" || !/^0x[0-9a-f]{1,12}$/i.test(id)) fail(ERRORS.invalidParams("wallet_switchEthereumChain needs a chainId."));
      return { kind: "switchChain", chainId: parseInt(id, 16) };
    }
    case "eth_sendTransaction": {
      const tx = list[0];
      if (!tx || !isAddress(tx.to)) fail(ERRORS.invalidParams("Only calls to an existing account or contract can be sent (no \"to\")."));
      let data = String(tx.data ?? tx.input ?? "").toLowerCase();
      if (data.startsWith("0x")) data = data.slice(2);
      if (!/^([0-9a-f]{2})*$/.test(data) || (data.length > 0 && data.length < 8)) fail(ERRORS.invalidParams("The call data is not hex bytes starting with a function selector."));
      if (data.length / 2 > CALLDATA_LIMIT) fail(ERRORS.invalidParams("The call data is too long."));
      return { kind: "sendTransaction", from: String(tx.from ?? "").toLowerCase(), to: tx.to.toLowerCase(), data, mutez: weiToMutez(tx.value) };
    }
    case "personal_sign": {
      // [message, address]; a few dApps send them the other way round.
      if (list.length < 2 || typeof list[0] !== "string" || typeof list[1] !== "string") fail(ERRORS.invalidParams("personal_sign needs a message and an address."));
      const [message, address] = isAddress(list[0]) && !isAddress(list[1]) ? [list[1], list[0]] : [list[0], list[1]];
      const bytes = message.startsWith("0x") && isHex(message) ? hexToBytes(message) : utf8(message);
      return { kind: "personalSign", address: address.toLowerCase(), message: bytesToHex(bytes), digest: bytesToHex(personalMessageHash(bytes)) };
    }
    case "eth_signTypedData_v4":
    case "eth_signTypedData": {
      if (list.length < 2 || typeof list[0] !== "string") fail(ERRORS.invalidParams("eth_signTypedData_v4 needs an address and the typed data."));
      const json = typeof list[1] === "string" ? list[1] : JSON.stringify(list[1]);
      let typed;
      try { typed = readTypedData(json); } catch (e) { fail(ERRORS.invalidParams(e.message)); }
      return {
        kind: "signTypedData", address: list[0].toLowerCase(), typedData: json, digest: bytesToHex(typedDataHash(typed)),
        domainName: typeof typed.domain.name === "string" ? typed.domain.name : undefined,
        domainChainId: typed.domain.chainId !== undefined ? Number(integerWord(typed.domain.chainId, 256, false, "chainId").reduce((n, b) => n * 256n + BigInt(b), 0n)) : undefined,
        verifyingContract: typeof typed.domain.verifyingContract === "string" ? typed.domain.verifyingContract.toLowerCase() : undefined,
        primaryType: typed.primaryType,
      };
    }
    default:
      return { kind: "unsupported", method };
  }
}

/** EIP-191 version 0x45, what `personal_sign` signs. */
export function personalMessageHash(message) {
  return keccak(concat(utf8(`\x19Ethereum Signed Message:\n${message.length}`), message));
}

// ---- EIP-712 ----------------------------------------------------------------------------------

export function readTypedData(json) {
  if (typeof json !== "string" || json.length > 256 * 1024) throw new Error("The typed data is too large.");
  const value = JSON.parse(json);
  if (!value || typeof value.types !== "object" || typeof value.primaryType !== "string" || typeof value.domain !== "object" || value.domain === null || value.message === undefined) {
    throw new Error("The dApp's data is not EIP-712 typed data.");
  }
  const types = {};
  for (const [name, fields] of Object.entries(value.types)) {
    if (!Array.isArray(fields) || fields.some((f) => typeof f?.name !== "string" || typeof f?.type !== "string")) throw new Error("The dApp's data is not EIP-712 typed data.");
    types[name] = fields.map((f) => ({ name: f.name, type: f.type }));
  }
  // A dApp may leave the domain's type out; it is then the domain's own fields, standard order.
  if (!types.EIP712Domain) {
    types.EIP712Domain = [["name", "string"], ["version", "string"], ["chainId", "uint256"], ["verifyingContract", "address"], ["salt", "bytes32"]]
      .filter(([n]) => value.domain[n] !== undefined).map(([name, type]) => ({ name, type }));
  }
  if (!types[value.primaryType]) throw new Error(`The typed data uses a type the wallet does not know: ${value.primaryType}.`);
  return { types, primaryType: value.primaryType, domain: value.domain, message: value.message };
}

export function typedDataHash(typed) {
  const domain = hashStruct(typed, "EIP712Domain", typed.domain);
  if (typed.primaryType === "EIP712Domain") return keccak(concat(new Uint8Array([0x19, 0x01]), domain));
  return keccak(concat(new Uint8Array([0x19, 0x01]), domain, hashStruct(typed, typed.primaryType, typed.message)));
}

const baseType = (t) => (t.includes("[") ? t.slice(0, t.indexOf("[")) : t);

export function encodeType(typed, type) {
  const found = new Set();
  const walk = (t) => {
    const b = baseType(t);
    if (!typed.types[b] || found.has(b)) return;
    found.add(b);
    for (const f of typed.types[b]) walk(f.type);
  };
  walk(type);
  found.delete(type);
  return [type, ...[...found].sort()].map((n) => `${n}(${typed.types[n].map((f) => `${f.type} ${f.name}`).join(",")})`).join("");
}

export function hashStruct(typed, type, value) {
  const fields = typed.types[type];
  if (!fields || !value || typeof value !== "object") throw new Error(`The typed data has a value the wallet cannot read in ${type}.`);
  const parts = [keccak(utf8(encodeType(typed, type)))];
  for (const f of fields) parts.push(encodeValue(typed, f.type, value[f.name], f.name));
  return keccak(concat(...parts));
}

function encodeValue(typed, type, value, field) {
  const bad = () => { throw new Error(`The typed data has a value the wallet cannot read in ${field}.`); };
  if (type.endsWith("]")) {
    const open = type.lastIndexOf("[");
    const size = type.slice(open + 1, -1);
    if (!Array.isArray(value) || (size !== "" && Number(size) !== value.length)) bad();
    return keccak(concat(...value.map((item) => encodeValue(typed, type.slice(0, open), item, field))));
  }
  if (typed.types[type]) return hashStruct(typed, type, value);
  if (type === "string") return typeof value === "string" ? keccak(utf8(value)) : bad();
  if (type === "bytes") return isHex(value) ? keccak(hexToBytes(value)) : bad();
  if (type === "address") return isAddress(value) ? concat(new Uint8Array(12), hexToBytes(value)) : bad();
  if (type === "bool") {
    const flag = value === true || value === "true" || value === 1 ? 1 : value === false || value === "false" || value === 0 ? 0 : bad();
    const out = new Uint8Array(32); out[31] = flag; return out;
  }
  let m = /^bytes(\d{1,2})$/.exec(type);
  if (m) {
    const size = Number(m[1]);
    if (size < 1 || size > 32 || !isHex(value, size)) bad();
    return concat(hexToBytes(value), new Uint8Array(32 - size));
  }
  m = /^(u?)int(\d*)$/.exec(type);
  if (m) {
    const bits = m[2] === "" ? 256 : Number(m[2]);
    if (bits % 8 !== 0 || bits < 8 || bits > 256) throw new Error(`The typed data uses a type the wallet does not know: ${type}.`);
    return integerWord(value, bits, m[1] !== "u", field);
  }
  throw new Error(`The typed data uses a type the wallet does not know: ${type}.`);
}

/** A number (JSON number, decimal or hex string) as a 32-byte word, checked to fit `bits`. */
export function integerWord(value, bits, signed, field) {
  const bad = () => { throw new Error(`The typed data has a value the wallet cannot read in ${field}.`); };
  let n;
  if (typeof value === "number") { if (!Number.isSafeInteger(value)) bad(); n = BigInt(value); }
  else if (typeof value === "string" && /^-?(0x[0-9a-fA-F]+|\d+)$/.test(value.trim())) {
    const t = value.trim();
    n = t.startsWith("-") ? -BigInt(t.slice(1)) : BigInt(t);
  } else bad();
  const limit = 2n ** BigInt(signed ? bits - 1 : bits);
  if (signed ? n < -limit || n >= limit : n < 0n || n >= limit) bad();
  if (n < 0n) n += 2n ** 256n;
  return hexToBytes(n.toString(16).padStart(64, "0"));
}

// ---- Signatures for the alias -----------------------------------------------------------------

const SIG_PREFIXES = [["edsig", 5], ["spsig1", 5], ["p2sig", 4], ["sig", 3]];

/** The raw 64 bytes inside a Tezos `edsig…`, `spsig1…`, `p2sig…` or generic `sig…`, checksum checked. */
export function rawTezosSignature(prefixed) {
  const entry = SIG_PREFIXES.find(([p]) => String(prefixed).startsWith(p));
  if (!entry) throw new Error("Not a Tezos signature.");
  const bytes = fromBase58(prefixed);
  const body = bytes.subarray(0, bytes.length - 4);
  const check = sha256(sha256(body)).subarray(0, 4);
  if (bytes.length !== entry[1] + 64 + 4 || bytesToHex(check) !== bytesToHex(bytes.subarray(bytes.length - 4))) throw new Error("Not a Tezos signature.");
  return body.subarray(entry[1]);
}

const word = (n) => hexToBytes(BigInt(n).toString(16).padStart(64, "0"));
const dynamic = (bytes) => concat(word(bytes.length), bytes, new Uint8Array((32 - (bytes.length % 32)) % 32));

/** Solidity ABI encoding of a tuple of `address`, `bytes` and `string` values (`{ address }`, `{ bytes }`, `{ string }`). */
export function abiEncode(values) {
  const head = [], tail = [];
  let tailSize = 0;
  for (const v of values) {
    if (v.address !== undefined) { head.push(concat(new Uint8Array(12), hexToBytes(v.address))); continue; }
    const bytes = v.bytes !== undefined ? v.bytes : utf8(v.string);
    head.push(word(32 * values.length + tailSize));
    const encoded = dynamic(bytes);
    tail.push(encoded);
    tailSize += encoded.length;
  }
  return concat(...head, ...tail);
}

/** `abi.encode(gateway, materializeAlias("tezos", account, publicKey), signature) ‖ magic`. */
export function wrapForUnmaterializedAlias(signature, account, publicKey) {
  const call = concat(keccak(utf8("materializeAlias(string,string,string)")).subarray(0, 4), abiEncode([{ string: "tezos" }, { string: account }, { string: publicKey }]));
  return concat(abiEncode([{ address: GATEWAY_PRECOMPILE }, { bytes: call }, { bytes: signature }]), hexToBytes(ERC6492_MAGIC));
}

/** What to send the dApp for a signature: the raw 64 bytes, ERC-6492-wrapped while the alias has no code. */
export function aliasSignature(prefixedSignature, { account, publicKey, aliasHasCode }) {
  const raw = rawTezosSignature(prefixedSignature);
  return "0x" + bytesToHex(aliasHasCode ? raw : wrapForUnmaterializedAlias(raw, account, publicKey));
}

/** The hash under which Etherlink's EVM side lists a gateway call: Keccak-256 of "evm" ‖ the operation hash's 32 bytes. */
export function evmTransactionHash(operationHash) {
  const bytes = fromBase58(operationHash);
  if (bytes.length !== 38 || bytes[0] !== 5 || bytes[1] !== 116) throw new Error("Not an operation hash.");
  return "0x" + bytesToHex(keccak(concat(utf8("evm"), bytes.subarray(2, 34))));
}
