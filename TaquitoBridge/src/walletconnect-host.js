// Signet's glue for the WalletConnect wallet library (src/walletconnect, host-independent).
// The host (macOS, Windows, GTK) runs this in a bridge instance of its own, so a read timing out
// on the shared bridge cannot drop a session. It provides:
//   __signet.websocketOpen/Send/Close   the socket (the host opens the WalletConnect relay only)
//   __signet.storageGet/Set("state")    the library's state, a private file (walletconnect.json)
//   __signet.walletConnectEvent(json)   told whenever proposals, requests or sessions change
// and calls the exports below. Nothing here signs: the host estimates, signs and injects with its
// own keys and hands back the operation hash or the signature.

import { NativeWebSocket } from "./polyfills.js";
import { RelayClient, WalletConnectWallet } from "./walletconnect/index.js";

let wallet = null;
let relay = null;
let configured = false;

function emit(event) {
  const send = globalThis.__signet.walletConnectEvent;
  if (typeof send === "function") send(JSON.stringify(event));
}

function snapshot() {
  return wallet ? { configured, ...wallet.snapshot() } : { configured: false, proposals: [], requests: [], sessions: [] };
}

function need() {
  if (!wallet) throw new Error("WalletConnect has not been started.");
  return wallet;
}

/** Loads the state and, with a project id, connects once there is anything to listen to. */
export function wcStart(options = {}) {
  if (wallet) return snapshot();
  const { projectId, metadata, userAgent } = options;
  wallet = new WalletConnectWallet({
    storage: { load: () => globalThis.__signet.storageGet("state"), save: (text) => globalThis.__signet.storageSet("state", text) },
    metadata,
    onEvent: () => emit({ kind: "changed", ...snapshot() }),
  });
  configured = typeof projectId === "string" && projectId.length > 0;
  if (configured) {
    relay = new RelayClient({
      projectId, clientSeed: wallet.clientSeed, userAgent, WebSocketImpl: NativeWebSocket,
      onDelivery: (delivery) => { wallet?.handleDelivery(delivery).catch(() => {}); },
      onStatus: (status) => emit({ kind: "status", status }),
    });
    wallet.attach(relay);
    wallet.start();
  }
  return snapshot();
}

export function wcStop() {
  wallet?.stop();
  wallet = null;
  relay = null;
  return true;
}

export function wcSnapshot() { return snapshot(); }

export async function wcPair(uri) { await need().pair(uri); return snapshot(); }

export async function wcApprove(proposalId, account, alias, chainId) {
  return need().approve(proposalId, { account, alias, chainId: Number(chainId) });
}

export async function wcReject(proposalId, code, message) {
  await need().reject(proposalId, code === undefined ? undefined : { code: Number(code), message: String(message) });
  return true;
}

export async function wcRespondError(key, code, message) {
  await need().respondError(key, code === undefined ? undefined : { code: Number(code), message: String(message) });
  return true;
}

export function wcRespondTransaction(key, operationHash) { return need().respondTransaction(key, operationHash); }

export function wcRespondSignature(key, signature, publicKey, aliasHasCode) {
  return need().respondSignature(key, signature, { publicKey, aliasHasCode: Boolean(aliasHasCode) });
}

export async function wcDisconnect(topic) { await need().disconnect(topic); return true; }
