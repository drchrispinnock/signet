// The WalletConnect wallet engine for a Tezos account acting as its Etherlink alias. It pairs,
// keeps sessions, queues what needs the user (proposals, transactions, signatures) and answers
// on the relay. It decides nothing about money: the host shows each proposal and request and
// answers through `approve`, `reject`, `respondTransaction`, `respondSignature` or `respondError`.
// Requests that need no decision (accounts, chain id, switching between approved chains) are
// answered here; other chains, other addresses and other methods are refused.
//
// Host interface:
//   transport  — a RelayClient (or anything with start/stop/subscribe/unsubscribe/publish/approveSession)
//   storage    — { load(): string | null, save(text) }; the state holds symmetric keys, keep it private
//   onEvent    — called with { kind: "proposals" | "requests" | "sessions", … } whenever those change
//   metadata   — the wallet as dApps see it: { name, description, url, icons }

import { approveNamespaces, ERRORS, evmChainId, newClientSeed, newId, newKeyPair, open, parsePairingURI, parseRPC, PUBLISH, readProposal, rpcError, rpcRequest, rpcResult, seal, sessionKey, SESSION_LIFETIME, stringifyRPC, topicFor, WalletConnectError } from "./protocol.js";
import { aliasSignature, evmTransactionHash, readEvmRequest } from "./evm.js";

export const LIMITS = Object.freeze({ proposals: 4, requests: 16, seen: 200 });

export class WalletConnectWallet {
  constructor({ storage, metadata, onEvent = () => {}, now = () => Date.now() }) {
    Object.assign(this, { storage, metadata, onEvent, now });
    this.state = WalletConnectWallet.readState(storage.load());
    this.proposals = [];
    this.requests = [];
    this.seen = [];
    this.transport = null;
    this.started = false;
    this.prune();
    this.save(false);
  }

  static readState(text) {
    try {
      const s = JSON.parse(text);
      if (s?.version === 1 && /^[0-9a-f]{64}$/.test(s.clientSeed) && Array.isArray(s.pairings) && Array.isArray(s.sessions)) return s;
    } catch {}
    return { version: 1, clientSeed: newClientSeed(), pairings: [], sessions: [] };
  }

  get clientSeed() { return this.state.clientSeed; }
  get sessions() { return this.state.sessions.map(({ symKey, ...rest }) => rest); }

  /** Connects (once there is something to listen to) and listens on every topic. */
  attach(transport) { this.transport = transport; }

  start() {
    const topics = [...this.state.pairings.map((p) => p.topic), ...this.state.sessions.map((s) => s.topic)];
    if (!this.transport || this.started || topics.length === 0) return;
    this.started = true;
    this.transport.start(topics);
  }

  stop() { this.started = false; this.transport?.stop(); }

  // ---- pairing ------------------------------------------------------------------------------

  async pair(uri) {
    const parsed = parsePairingURI(uri);
    if (!this.transport) throw new WalletConnectError("noProjectId", "WalletConnect is not set up (no project id).");
    if (parsed.expiry !== undefined && parsed.expiry * 1000 < this.now()) throw new WalletConnectError("expired", "This WalletConnect code has expired. Ask the dApp for a new one.");
    if (!this.state.pairings.some((p) => p.topic === parsed.topic)) {
      this.state.pairings.push({ topic: parsed.topic, symKey: parsed.symKey, expiry: parsed.expiry ?? Math.floor(this.now() / 1000) + 300, peer: null });
      this.save();
    }
    this.started = true;
    await this.transport.subscribe(parsed.topic);
  }

  // ---- proposals ----------------------------------------------------------------------------

  /** Approves for `account` (tz address) acting as `alias` (0x) on `chainId`; records the session first. */
  async approve(proposalId, { account, alias, chainId }) {
    const proposal = this.proposals.find((p) => p.id === String(proposalId));
    const pairing = proposal && this.state.pairings.find((p) => p.topic === proposal.pairingTopic);
    if (!proposal || !pairing) throw new WalletConnectError("unknownProposal", "That connection request is no longer waiting.");
    const approval = approveNamespaces(proposal, String(alias).toLowerCase(), [Number(chainId)]);
    if (approval.error) {
      await this.reject(proposalId, approval.error);
      throw new WalletConnectError(approval.error.code, approval.error.message);
    }
    const keys = newKeyPair();
    const symKey = sessionKey(keys.privateKey, proposal.proposerPublicKey);
    const topic = topicFor(symKey);
    const expiry = Math.floor(this.now() / 1000) + SESSION_LIFETIME;
    const settleId = newId(this.now());
    const response = rpcResult(proposal.id, { relay: { protocol: "irn" }, responderPublicKey: keys.publicKey });
    const settle = rpcRequest(settleId, "wc_sessionSettle", {
      relay: { protocol: "irn" }, namespaces: approval.namespaces,
      controller: { publicKey: keys.publicKey, metadata: this.metadata }, expiry,
    });
    const session = {
      topic, symKey, pairingTopic: proposal.pairingTopic, peer: proposal.metadata, account, alias: String(alias).toLowerCase(),
      chains: approval.chains, chain: approval.chains[0], expiry, acknowledged: false, settleId, created: Math.floor(this.now() / 1000),
    };
    this.state.sessions.push(session);
    pairing.peer = proposal.metadata;
    pairing.expiry = Math.max(pairing.expiry, Math.floor(this.now() / 1000) + 30 * 24 * 3600);
    this.save();
    try {
      await this.transport.approveSession({
        pairingTopic: proposal.pairingTopic, sessionTopic: topic,
        proposalResponse: seal(stringifyRPC(response), pairing.symKey), settlement: seal(stringifyRPC(settle), symKey),
      });
    } catch (e) {
      this.state.sessions = this.state.sessions.filter((s) => s.topic !== topic);
      this.save();
      throw e;
    }
    this.proposals = this.proposals.filter((p) => p.id !== proposal.id);
    this.emit("proposals");
    return this.sessions.find((s) => s.topic === topic);
  }

  async reject(proposalId, error = ERRORS.userRejected) {
    const proposal = this.proposals.find((p) => p.id === String(proposalId));
    if (!proposal) return;
    this.proposals = this.proposals.filter((p) => p.id !== proposal.id);
    this.emit("proposals");
    await this.send(rpcError(proposal.id, error.code, error.message), proposal.pairingTopic, PUBLISH.proposeReject);
  }

  // ---- requests -----------------------------------------------------------------------------

  async respondError(key, error = ERRORS.requestRejected) { await this.finish(key, (id) => rpcError(id, error.code, error.message)); }

  /** Answers a transaction with the EVM hash of the operation that carried it. */
  async respondTransaction(key, operationHash) {
    const hash = evmTransactionHash(operationHash);
    await this.finish(key, (id) => rpcResult(id, hash));
    return hash;
  }

  /** Answers a signature request: the raw 64 bytes, ERC-6492-wrapped while the alias has no code. */
  async respondSignature(key, prefixedSignature, { publicKey, aliasHasCode }) {
    const request = this.requests.find((r) => r.key === key);
    if (!request) throw new WalletConnectError("unknownRequest", "That request is no longer waiting.");
    const signature = aliasSignature(prefixedSignature, { account: request.account, publicKey, aliasHasCode });
    await this.finish(key, (id) => rpcResult(id, signature));
    return signature;
  }

  async finish(key, make) {
    const request = this.requests.find((r) => r.key === key);
    if (!request) return;
    this.requests = this.requests.filter((r) => r.key !== key);
    this.emit("requests");
    await this.send(make(request.id), request.topic, PUBLISH.requestResponse);
  }

  async disconnect(topic) {
    const session = this.state.sessions.find((s) => s.topic === topic);
    if (!session) return;
    await this.send(rpcRequest(newId(this.now()), "wc_sessionDelete", ERRORS.userDisconnected), topic, PUBLISH.delete);
    this.drop(topic);
  }

  snapshot() { return { proposals: this.proposals, requests: this.requests, sessions: this.sessions }; }

  // ---- incoming -----------------------------------------------------------------------------

  async handleDelivery({ topic, message }) {
    const key = topic + message;
    if (this.seen.includes(key)) return;
    this.seen.push(key);
    if (this.seen.length > LIMITS.seen) this.seen.shift();
    const session = this.state.sessions.find((s) => s.topic === topic);
    const pairing = this.state.pairings.find((p) => p.topic === topic);
    if (!session && !pairing) return;
    let rpc;
    try { rpc = parseRPC(open(message, (session ?? pairing).symKey)); } catch { return; }
    if (session) await this.onSession(rpc, session);
    else await this.onPairing(rpc, topic);
  }

  async onPairing(rpc, topic) {
    if (!rpc.method) return;
    switch (rpc.method) {
      case "wc_sessionPropose": {
        let proposal;
        try { proposal = readProposal(rpc.id, topic, rpc.params); } catch {
          return this.send(rpcError(rpc.id, -32602, "Malformed proposal."), topic, PUBLISH.proposeReject);
        }
        if (proposal.expiry !== undefined && proposal.expiry * 1000 < this.now()) return;
        if (this.proposals.some((p) => p.id === proposal.id)) return;
        if (this.proposals.length >= LIMITS.proposals) return this.send(rpcError(rpc.id, 5000, "Too many connection requests are waiting."), topic, PUBLISH.proposeReject);
        this.proposals.push(proposal);
        return this.emit("proposals");
      }
      case "wc_pairingPing":
        return this.send(rpcResult(rpc.id, true), topic, PUBLISH.pairingResponse);
      case "wc_pairingDelete":
        await this.send(rpcResult(rpc.id, true), topic, PUBLISH.pairingResponse);
        this.state.pairings = this.state.pairings.filter((p) => p.topic !== topic);
        this.proposals = this.proposals.filter((p) => p.pairingTopic !== topic);
        this.save();
        this.emit("proposals");
        return this.transport?.unsubscribe(topic);
      case "wc_sessionAuthenticate":
        return; // one-click sign-in; a dApp that asks for it also sends a proposal
      default:
        return this.send(rpcError(rpc.id, ERRORS.methodUnsupported.code, ERRORS.methodUnsupported.message), topic, PUBLISH.generic);
    }
  }

  async onSession(rpc, session) {
    if (!rpc.method) {
      if (rpc.id === session.settleId) {
        if (rpc.error) this.drop(session.topic);
        else { session.acknowledged = true; this.save(); }
      }
      return;
    }
    switch (rpc.method) {
      case "wc_sessionRequest": return this.onRequest(rpc, session);
      case "wc_sessionPing": return this.send(rpcResult(rpc.id, true), session.topic, PUBLISH.pingResponse);
      case "wc_sessionDelete":
        await this.send(rpcResult(rpc.id, true), session.topic, PUBLISH.deleteResponse);
        return this.drop(session.topic);
      default:
        return this.send(rpcError(rpc.id, ERRORS.methodUnsupported.code, ERRORS.methodUnsupported.message), session.topic, PUBLISH.generic);
    }
  }

  async onRequest(rpc, session) {
    const answer = (result, error) => this.send(error ? rpcError(rpc.id, error.code, error.message) : rpcResult(rpc.id, result), session.topic, PUBLISH.requestResponse);
    const method = rpc.params?.request?.method;
    if (typeof method !== "string") return answer(null, ERRORS.invalidParams("No method."));
    const expiry = rpc.params.request.expiryTimestamp;
    if (Number.isSafeInteger(expiry) && expiry * 1000 < this.now()) return;
    const chainText = rpc.params.chainId ?? `eip155:${session.chain}`;
    const chain = evmChainId(chainText);
    if (chain === undefined || !session.chains.includes(chain)) return answer(null, ERRORS.unrecognizedChain(chainText));
    let request;
    try { request = readEvmRequest(method, rpc.params.request.params); } catch (e) {
      return answer(null, { code: typeof e.code === "number" ? e.code : -32602, message: e.message });
    }
    switch (request.kind) {
      case "accounts": return answer([session.alias]);
      case "chainId": return answer("0x" + session.chain.toString(16));
      case "switchChain": {
        if (!session.chains.includes(request.chainId)) return answer(null, ERRORS.unrecognizedChain("0x" + request.chainId.toString(16)));
        if (session.chain !== request.chainId) {
          session.chain = request.chainId;
          this.save();
          await this.send(rpcRequest(newId(this.now()), "wc_sessionEvent", { event: { name: "chainChanged", data: request.chainId }, chainId: `eip155:${request.chainId}` }), session.topic, PUBLISH.event);
        }
        return answer(null);
      }
      case "unsupported": return answer(null, ERRORS.unsupportedMethod(request.method));
      case "sendTransaction":
        if (request.from && request.from !== session.alias) return answer(null, ERRORS.unauthorized(session.alias));
        break;
      case "personalSign":
      case "signTypedData":
        if (request.address !== session.alias) return answer(null, ERRORS.unauthorized(session.alias));
        if (request.kind === "signTypedData" && request.domainChainId !== undefined && request.domainChainId !== chain) {
          return answer(null, ERRORS.invalidParams(`The typed data is for chain ${request.domainChainId}, not this session's chain ${chain}.`));
        }
        break;
    }
    const key = `${session.topic}:${rpc.id}`;
    if (this.requests.some((r) => r.key === key)) return;
    if (this.requests.length >= LIMITS.requests) return answer(null, ERRORS.internal("Too many requests are waiting in the wallet."));
    this.requests.push({ key, id: rpc.id, topic: session.topic, peer: session.peer, account: session.account, alias: session.alias, chain, received: Math.floor(this.now() / 1000), ...request });
    this.emit("requests");
  }

  // ---- plumbing -----------------------------------------------------------------------------

  async send(message, topic, { tag, ttl }) {
    const holder = this.state.sessions.find((s) => s.topic === topic) ?? this.state.pairings.find((p) => p.topic === topic);
    if (!holder || !this.transport) return;
    try { await this.transport.publish(topic, seal(stringifyRPC(message), holder.symKey), { tag, ttl }); }
    catch { /* the dApp will time out; nothing is retried behind the user's back */ }
  }

  drop(topic) {
    this.state.sessions = this.state.sessions.filter((s) => s.topic !== topic);
    this.requests = this.requests.filter((r) => r.topic !== topic);
    this.save();
    this.emit("requests");
    this.transport?.unsubscribe(topic);
  }

  prune() {
    const now = Math.floor(this.now() / 1000);
    this.state.sessions = this.state.sessions.filter((s) => s.expiry > now);
    this.state.pairings = this.state.pairings.filter((p) => p.expiry > now || this.state.sessions.some((s) => s.pairingTopic === p.topic));
  }

  save(notify = true) {
    this.storage.save(JSON.stringify(this.state));
    if (notify) this.emit("sessions");
  }

  emit(kind) {
    const payload = kind === "proposals" ? { proposals: this.proposals } : kind === "requests" ? { requests: this.requests } : { sessions: this.sessions };
    try { this.onEvent({ kind, ...payload }); } catch {}
  }
}
