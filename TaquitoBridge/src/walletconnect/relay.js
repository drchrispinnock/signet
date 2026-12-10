// The WalletConnect relay (wss://relay.walletconnect.org) over any standard WebSocket
// (browser, Node's, or a host's own: pass `WebSocketImpl`). Speaks the relay's JSON-RPC:
// `irn_subscribe`, `irn_batchSubscribe`, `irn_publish`, `wc_approveSession`, and acknowledges
// every `irn_subscription` delivery. Reconnects with back-off while started and subscribes again
// to every topic it holds. It never logs a message.

import { newId, parseRPC, relaySocketURL, relayToken, rpcRequest, rpcResult, stringifyRPC } from "./protocol.js";

export class RelayError extends Error {
  constructor(code, message) { super(message); this.code = code; }
}

export class RelayClient {
  constructor({ projectId, clientSeed, userAgent, WebSocketImpl = globalThis.WebSocket, relayUrl, onDelivery = () => {}, onStatus = () => {}, requestTimeout = 20000 }) {
    if (!projectId) throw new RelayError("noProjectId", "WalletConnect needs a project id.");
    Object.assign(this, { projectId, clientSeed, userAgent, WebSocketImpl, relayUrl, onDelivery, onStatus, requestTimeout });
    this.topics = new Set();
    this.pending = new Map();
    this.running = false;
    this.socket = null;
    this.isOpen = false;
    this.generation = 0;
    this.backoff = 1000;
  }

  start(topics = []) {
    for (const t of topics) this.topics.add(t);
    if (this.running) return;
    this.running = true;
    this.connect();
  }

  stop() {
    this.running = false;
    this.generation++;
    this.isOpen = false;
    try { this.socket?.close(1000); } catch {}
    this.socket = null;
    this.failPending(new RelayError("notConnected", "Not connected to the WalletConnect relay."));
  }

  async subscribe(topic) {
    this.topics.add(topic);
    if (!this.running) this.start();
    return this.request("irn_subscribe", { topic });
  }

  unsubscribe(topic) { this.topics.delete(topic); }

  publish(topic, message, { tag, ttl, prompt = false }) {
    return this.request("irn_publish", { topic, message, ttl, tag, ...(prompt ? { prompt: true } : {}) });
  }

  /** The proposal's answer and the session settlement in one call; also subscribes the session topic. */
  approveSession({ pairingTopic, sessionTopic, proposalResponse, settlement }) {
    this.topics.add(sessionTopic);
    return this.request("wc_approveSession", { pairingTopic, sessionTopic, sessionProposalResponse: proposalResponse, sessionSettlementRequest: settlement, ttl: 300 });
  }

  // ---- connection ---------------------------------------------------------------------------

  connect() {
    if (!this.running) return;
    const generation = ++this.generation;
    const url = relaySocketURL({ projectId: this.projectId, token: relayToken(this.clientSeed), userAgent: this.userAgent, relayUrl: this.relayUrl });
    let socket;
    try { socket = new this.WebSocketImpl(url); } catch { return this.reconnect(generation); }
    this.socket = socket;
    socket.onopen = () => {
      if (generation !== this.generation) return;
      this.isOpen = true;
      this.backoff = 1000;
      this.onStatus("connected");
      if (this.topics.size) this.request("irn_batchSubscribe", { topics: [...this.topics] }).catch(() => {});
    };
    socket.onmessage = (event) => { if (generation === this.generation) this.handle(typeof event.data === "string" ? event.data : ""); };
    socket.onclose = () => this.reconnect(generation);
    socket.onerror = () => this.reconnect(generation);
  }

  reconnect(generation) {
    if (generation !== this.generation || !this.running) return;
    this.generation++;
    this.isOpen = false;
    try { this.socket?.close(); } catch {}
    this.socket = null;
    this.onStatus("disconnected");
    this.failPending(new RelayError("notConnected", "Not connected to the WalletConnect relay."));
    const delay = this.backoff;
    this.backoff = Math.min(this.backoff * 2, 30000);
    setTimeout(() => this.connect(), delay);
  }

  handle(text) {
    let message;
    try { message = parseRPC(text); } catch { return; }
    if (message.method) {
      const data = message.params?.data;
      if (message.method.endsWith("_subscription") && typeof data?.topic === "string" && typeof data?.message === "string") {
        this.send(rpcResult(message.id, true));
        if (this.topics.has(data.topic)) this.onDelivery({ topic: data.topic, message: data.message, tag: Number(data.tag) || 0 });
      } else {
        this.send(rpcResult(message.id, true));
      }
      return;
    }
    const waiter = this.pending.get(message.id);
    if (!waiter) return;
    this.pending.delete(message.id);
    clearTimeout(waiter.timer);
    if (message.error) waiter.reject(new RelayError("refused", `The WalletConnect relay refused the request: ${message.error.message ?? message.error.code}`));
    else waiter.resolve(message.result);
  }

  async request(method, params) {
    for (let waited = 0; !this.isOpen; waited += 100) {
      if (!this.running || waited >= 15000) throw new RelayError("notConnected", "Cannot reach the WalletConnect relay. Check the internet connection.");
      await new Promise((r) => setTimeout(r, 100));
    }
    const id = newId() + String(Math.floor(Math.random() * 1000)).padStart(3, "0");
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => {
        if (this.pending.delete(id)) reject(new RelayError("timedOut", "The WalletConnect relay did not answer in time."));
      }, this.requestTimeout);
      this.pending.set(id, { resolve, reject, timer });
      this.send(rpcRequest(id, method, params));
    });
  }

  send(message) {
    try { this.socket?.send(stringifyRPC(message)); } catch { this.reconnect(this.generation); }
  }

  failPending(error) {
    for (const waiter of this.pending.values()) { clearTimeout(waiter.timer); waiter.reject(error); }
    this.pending.clear();
  }
}
