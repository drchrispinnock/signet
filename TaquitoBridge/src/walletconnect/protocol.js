// WalletConnect v2 ("Sign"), wallet side: the parts that are pure functions. Written from the
// protocol; no Reown SDK code (its "WalletConnect Community License" does not suit open-source
// wallets). Vectors in the tests come from @noble/* directly and @walletconnect/relay-auth (MIT).
//
// A session comes about like this: the dApp shows `wc:<topic>@2?symKey=…`; the wallet
// subscribes to that pairing topic and the relay hands it the dApp's `wc_sessionPropose`,
// sealed with the pairing key. To approve, the wallet makes an X25519 key pair; the session key
// is HKDF-SHA256 of the shared secret with the proposer's key, the session topic its SHA-256.
// The answer (our public key) goes on the pairing topic and `wc_sessionSettle` on the session
// topic, both in one `wc_approveSession` relay call; requests then come on the session topic.

import { x25519, ed25519 } from "@noble/curves/ed25519";
import { hkdf } from "@noble/hashes/hkdf.js";
import { sha256 } from "@noble/hashes/sha2.js";
import { chacha20poly1305 } from "@noble/ciphers/chacha.js";
import { bytesToHex, concat, fromBase64, hexToBytes, isHex, toBase58, toBase64, toBase64URL, utf8 } from "./bytes.js";

export const RELAY_URL = "wss://relay.walletconnect.org";
/** Session lifetime a wallet grants: 7 days, as the reference wallets do. */
export const SESSION_LIFETIME = 7 * 24 * 3600;

/** Relay tags and lifetimes (seconds) for what a wallet publishes. */
export const PUBLISH = Object.freeze({
  proposeReject: { tag: 1120, ttl: 300 },
  requestResponse: { tag: 1109, ttl: 900 },
  event: { tag: 1110, ttl: 300 },
  delete: { tag: 1112, ttl: 86400 },
  deleteResponse: { tag: 1113, ttl: 86400 },
  pingResponse: { tag: 1115, ttl: 86400 },
  pairingResponse: { tag: 1001, ttl: 86400 },
  generic: { tag: 0, ttl: 300 },
});

export class WalletConnectError extends Error {
  constructor(code, message) { super(message); this.code = code; }
}

// ---- Pairing URI ------------------------------------------------------------------------------

/**
 * `wc:<topic>@2?relay-protocol=irn&symKey=<hex>[&expiryTimestamp=<s>]`, also `wc://…`, or wrapped
 * in a link's `uri` parameter. Throws a WalletConnectError with code "notAPairingURI",
 * "oldVersion".
 */
export function parsePairingURI(input) {
  let text = String(input ?? "").trim();
  if (!/^wc:/i.test(text)) {
    const match = /[?&]uri=([^&]+)/.exec(text);
    const inner = match ? decodeURIComponent(match[1]) : "";
    if (!/^wc:/i.test(inner)) throw new WalletConnectError("notAPairingURI", "This is not a WalletConnect code.");
    text = inner;
  }
  text = text.slice(3);
  if (text.startsWith("//")) text = text.slice(2);
  const [path, query = ""] = text.split("?", 2);
  const [topic, version] = path.split("@");
  if (version !== "2") throw new WalletConnectError(version ? "oldVersion" : "notAPairingURI", version ? "This WalletConnect code is for version 1, which no longer works." : "This is not a WalletConnect code.");
  const params = {};
  for (const pair of query.split("&")) {
    if (!pair) continue;
    const [k, v = ""] = pair.split("=");
    params[decodeURIComponent(k)] = decodeURIComponent(v);
  }
  if (!/^[0-9a-f]{64}$/i.test(topic ?? "") || !isHex(params.symKey ?? "", 32)) throw new WalletConnectError("notAPairingURI", "This is not a WalletConnect code.");
  const expiry = params.expiryTimestamp && /^\d+$/.test(params.expiryTimestamp) ? Number(params.expiryTimestamp) : undefined;
  return { topic: topic.toLowerCase(), symKey: params.symKey.toLowerCase(), relayProtocol: params["relay-protocol"] || "irn", expiry };
}

// ---- Keys, topics and envelopes ---------------------------------------------------------------

/** A topic is the SHA-256 of its symmetric key, in hex. */
export function topicFor(symKeyHex) { return bytesToHex(sha256(hexToBytes(symKeyHex))); }

export function newKeyPair() {
  const privateKey = x25519.utils.randomPrivateKey ? x25519.utils.randomPrivateKey() : x25519.utils.randomSecretKey();
  return { privateKey: bytesToHex(privateKey), publicKey: bytesToHex(x25519.getPublicKey(privateKey)) };
}

/** HKDF-SHA256 (no salt, no info) of the X25519 secret: the session key both sides compute. */
export function sessionKey(privateKeyHex, peerPublicKeyHex) {
  if (!isHex(peerPublicKeyHex, 32)) throw new WalletConnectError("badKey", "Bad peer key.");
  const shared = x25519.getSharedSecret(hexToBytes(privateKeyHex), hexToBytes(peerPublicKeyHex));
  return bytesToHex(hkdf(sha256, shared, undefined, undefined, 32));
}

function randomBytes(n) { return globalThis.crypto.getRandomValues(new Uint8Array(n)); }

/** A type 0 envelope: `0x00 ‖ iv ‖ ChaCha20-Poly1305(message)`, base64. */
export function seal(message, symKeyHex, ivHex) {
  const iv = ivHex ? hexToBytes(ivHex) : randomBytes(12);
  const sealed = chacha20poly1305(hexToBytes(symKeyHex), iv).encrypt(utf8(message));
  return toBase64(concat(new Uint8Array([0]), iv, sealed));
}

/** Opens a type 0 or type 1 envelope (type 1 carries the sender's key before the iv); returns text. */
export function open(envelope, symKeyHex) {
  const bytes = fromBase64(envelope);
  const start = bytes[0] === 0 ? 1 : bytes[0] === 1 ? 33 : -1;
  if (start < 0 || bytes.length < start + 12 + 16) throw new WalletConnectError("badEnvelope", "Unreadable message.");
  const iv = bytes.subarray(start, start + 12);
  try {
    return new TextDecoder().decode(chacha20poly1305(hexToBytes(symKeyHex), iv).decrypt(bytes.subarray(start + 12)));
  } catch {
    throw new WalletConnectError("cannotDecrypt", "Message did not decrypt.");
  }
}

// ---- Relay login ------------------------------------------------------------------------------

/** `did:key:z…` for an Ed25519 key: multibase base58btc of the multicodec `ed01` ‖ key. */
export function didKey(publicKey) { return "did:key:z" + toBase58(concat(new Uint8Array([0xed, 0x01]), publicKey)); }

/** The relay's login token, an EdDSA JWT. The relay knows a client by this key, so keep it. */
export function relayToken(clientSeedHex, { subject = bytesToHex(randomBytes(32)), audience = RELAY_URL, issuedAt = Math.floor(Date.now() / 1000), lifetime = 86400 } = {}) {
  const seed = hexToBytes(clientSeedHex);
  const header = '{"alg":"EdDSA","typ":"JWT"}';
  const payload = `{"iss":"${didKey(ed25519.getPublicKey(seed))}","sub":"${subject}","aud":"${audience}","iat":${issuedAt},"exp":${issuedAt + lifetime}}`;
  const input = toBase64URL(utf8(header)) + "." + toBase64URL(utf8(payload));
  return input + "." + toBase64URL(ed25519.sign(utf8(input), seed));
}

export function newClientSeed() { return bytesToHex(randomBytes(32)); }

export function relaySocketURL({ projectId, token, userAgent, relayUrl = RELAY_URL }) {
  const q = (k, v) => `${k}=${encodeURIComponent(v)}`;
  return `${relayUrl}?${[q("auth", token), q("ua", userAgent), q("projectId", projectId), q("useOnCloseEvent", "true")].join("&")}`;
}

// ---- JSON-RPC ---------------------------------------------------------------------------------
// WalletConnect ids are milliseconds × 1000 (or × 10⁶ on the relay socket), past what a JS
// number holds exactly, so ids are kept as decimal strings and written back unquoted.

const MAX_MESSAGE = 1024 * 1024;

/** Parses one JSON-RPC message; `id` comes back as a string. Only the top-level `id` is
 * touched: a number called `id` inside the params (typed data, say) keeps its value. */
export function parseRPC(text) {
  if (typeof text !== "string" || text.length > MAX_MESSAGE) throw new WalletConnectError("badMessage", "Message too large.");
  const object = JSON.parse(quoteTopLevelId(text));
  if (!object || typeof object !== "object" || Array.isArray(object) || object.id === undefined) throw new WalletConnectError("badMessage", "Not a JSON-RPC message.");
  object.id = String(object.id);
  if (!/^-?\d+$/.test(object.id)) throw new WalletConnectError("badMessage", "Bad id.");
  return object;
}

/** Puts quotes round the number of the object's own `"id"` key, found by scanning at depth 1. */
function quoteTopLevelId(text) {
  let depth = 0, i = 0;
  while (i < text.length) {
    const c = text[i];
    if (c === '"') {
      let j = i + 1;
      while (j < text.length && text[j] !== '"') j += text[j] === "\\" ? 2 : 1;
      const key = text.slice(i + 1, j);
      i = j + 1;
      if (depth === 1 && key === "id") {
        const m = /^\s*:\s*(-?\d+)/.exec(text.slice(i));
        if (m) {
          const at = i + m[0].length - m[1].length;
          return text.slice(0, at) + '"' + m[1] + '"' + text.slice(at + m[1].length);
        }
      }
      continue;
    }
    if (c === "{" || c === "[") depth++;
    else if (c === "}" || c === "]") depth--;
    i++;
  }
  return text;
}

/** Writes a JSON-RPC message with the decimal-string `id` as a JSON number. */
export function stringifyRPC(message) {
  const { id, ...rest } = message;
  if (!/^-?\d+$/.test(String(id))) throw new Error("Bad id");
  const body = JSON.stringify({ jsonrpc: "2.0", ...rest });
  return `{"id":${id},` + body.slice(1);
}

export const rpcRequest = (id, method, params) => ({ id: String(id), jsonrpc: "2.0", method, params });
export const rpcResult = (id, result) => ({ id: String(id), jsonrpc: "2.0", result });
export const rpcError = (id, code, message) => ({ id: String(id), jsonrpc: "2.0", error: { code, message } });

/** A fresh id as the reference SDK makes them: milliseconds × 1000 plus a random part. */
export function newId(now = Date.now()) {
  return (BigInt(Math.floor(now)) * 1000n + BigInt(Math.floor(Math.random() * 1000))).toString();
}

// ---- Errors a wallet sends --------------------------------------------------------------------

export const ERRORS = Object.freeze({
  userRejected: { code: 5000, message: "User rejected." },
  unsupportedChains: { code: 5100, message: "Unsupported chains." },
  unsupportedNamespace: { code: 5104, message: "Unsupported namespace key." },
  userDisconnected: { code: 6000, message: "User disconnected." },
  methodUnsupported: { code: 10001, message: "Unsupported wc_ method." },
  requestRejected: { code: 4001, message: "User rejected the request." },
  unsupportedMethod: (m) => ({ code: 4200, message: `The wallet does not support ${m}.` }),
  unrecognizedChain: (c) => ({ code: 4902, message: `Unrecognized chain ${c}.` }),
  unauthorized: (a) => ({ code: 4100, message: `This session is for ${a} only.` }),
  invalidParams: (why) => ({ code: -32602, message: why }),
  internal: (why) => ({ code: -32603, message: why }),
});

// ---- Proposals --------------------------------------------------------------------------------

/** What a dApp says about itself: shown to the user, trusted for nothing. */
export function readMetadata(value) {
  const str = (v, n) => (typeof v === "string" ? v.slice(0, n) : "");
  const icons = Array.isArray(value?.icons) ? value.icons.filter((i) => typeof i === "string" && i.startsWith("https://")).slice(0, 4).map((i) => i.slice(0, 500)) : [];
  return { name: str(value?.name, 80) || "Unnamed dApp", description: str(value?.description, 300), url: str(value?.url, 300), icons };
}

function readNamespaces(value) {
  const out = {};
  for (const [key, entry] of Object.entries(value && typeof value === "object" ? value : {})) {
    const list = (k) => (Array.isArray(entry?.[k]) ? entry[k].filter((x) => typeof x === "string") : []);
    const name = key.split(":")[0];
    const merged = out[name] ?? { chains: [], methods: [], events: [] };
    const add = (into, items) => { for (const i of items) if (!into.includes(i)) into.push(i); };
    add(merged.chains, [...list("chains"), ...(key.includes(":") ? [key] : [])]);
    add(merged.methods, list("methods"));
    add(merged.events, list("events"));
    out[name] = merged;
  }
  return out;
}

export function evmChainId(caip2) {
  const m = /^eip155:(\d{1,12})$/.exec(String(caip2));
  return m ? Number(m[1]) : undefined;
}

/** A `wc_sessionPropose` request read into what the wallet needs. */
export function readProposal(id, pairingTopic, params) {
  const key = params?.proposer?.publicKey;
  if (!isHex(key, 32)) throw new WalletConnectError("badMessage", "Proposal without a key.");
  const required = readNamespaces(params.requiredNamespaces);
  const optional = readNamespaces(params.optionalNamespaces);
  const chains = [];
  for (const c of [...(required.eip155?.chains ?? []), ...(optional.eip155?.chains ?? [])]) {
    const n = evmChainId(c);
    if (n !== undefined && !chains.includes(n)) chains.push(n);
  }
  return {
    id: String(id), pairingTopic, proposerPublicKey: key.toLowerCase(), metadata: readMetadata(params.proposer.metadata),
    required, optional, requestedChains: chains,
    requiredChains: (required.eip155?.chains ?? []).map(evmChainId).filter((n) => n !== undefined),
    expiry: Number.isSafeInteger(params.expiryTimestamp) ? params.expiryTimestamp : undefined,
  };
}

/** The methods a wallet of this kind answers on an EVM session, and the events it sends. */
export const EVM_METHODS = ["eth_sendTransaction", "personal_sign", "eth_signTypedData_v4", "eth_accounts", "eth_requestAccounts", "eth_chainId", "wallet_switchEthereumChain"];
export const EVM_EVENTS = ["chainChanged", "accountsChanged"];

/**
 * The eip155 namespace for `account` (lowercase 0x) on the chains offered, or the error to send:
 * a required namespace other than eip155, a required chain not offered, or no chain in common.
 * Required methods and events are listed (else the dApp refuses the session); the ones the
 * wallet cannot do are refused when asked.
 */
export function approveNamespaces(proposal, account, offeredChains) {
  if (Object.keys(proposal.required).some((k) => k !== "eip155")) return { error: ERRORS.unsupportedNamespace };
  if (proposal.requiredChains.some((c) => !offeredChains.includes(c))) return { error: ERRORS.unsupportedChains };
  const chains = proposal.requestedChains.filter((c) => offeredChains.includes(c));
  if (chains.length === 0) return { error: ERRORS.unsupportedChains };
  const methods = [...EVM_METHODS];
  for (const m of proposal.required.eip155?.methods ?? []) if (!methods.includes(m)) methods.push(m);
  const events = [...EVM_EVENTS];
  for (const e of proposal.required.eip155?.events ?? []) if (!events.includes(e)) events.push(e);
  return {
    chains,
    namespaces: { eip155: { chains: chains.map((c) => `eip155:${c}`), accounts: chains.map((c) => `eip155:${c}:${account}`), methods, events } },
  };
}
