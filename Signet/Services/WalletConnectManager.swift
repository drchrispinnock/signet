import CryptoKit
import Foundation
import Observation

/// What Signet keeps about WalletConnect: the relay client key, pairings and sessions. It holds
/// symmetric keys, so it is a private file (`walletconnect.json` in the wallet directory, S10),
/// and, like the Octez Connect state, it is not backed up: a lost session is paired again.
struct WalletConnectState: Codable, Sendable, Equatable {
    var version = 1
    /// The Ed25519 seed the relay knows this wallet by, hex.
    var clientKey: String
    var pairings: [Pairing] = []
    var sessions: [Session] = []

    struct Pairing: Codable, Sendable, Equatable {
        let topic: String
        let symKey: String
        var expiry: Date
        var peer: WalletConnect.Metadata?
    }

    /// One approved session: one dApp, one of our tz accounts acting as its Etherlink alias.
    struct Session: Codable, Sendable, Equatable, Identifiable {
        var id: String { topic }
        let topic: String
        let symKey: String
        let pairingTopic: String
        let peer: WalletConnect.Metadata
        /// The tz account (its address) the session acts for.
        let account: String
        /// That account's EVM alias, lowercase.
        let alias: String
        /// EVM chain ids approved, and the one the dApp is on now.
        var chains: [Int]
        var chain: Int
        var expiry: Date
        /// The dApp has accepted our `wc_sessionSettle`.
        var acknowledged: Bool
        /// The id of that settlement, to match the dApp's answer.
        let settleID: Int64
        let created: Date
    }

    static func fresh() -> WalletConnectState {
        WalletConnectState(clientKey: Curve25519.Signing.PrivateKey().rawRepresentation.hexString)
    }
}

/// The Reown project id the relay asks for, from `Info.plist` (`SignetWalletConnectProjectID`);
/// `nil` when the build has none, and then WalletConnect is shown but cannot pair.
enum WalletConnectConfig {
    static var projectID: String? {
        let value = (Bundle.main.object(forInfoDictionaryKey: "SignetWalletConnectProjectID") as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
        return value.isEmpty || value.hasPrefix("$(") ? nil : value
    }

    static var appVersion: String { (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "0" }
}

protocol WalletConnectStore: Sendable {
    func load() -> WalletConnectState?
    func save(_ state: WalletConnectState) throws
}

struct FileWalletConnectStore: WalletConnectStore {
    let url: URL

    init(directory: URL) { url = directory.appendingPathComponent("walletconnect.json") }

    func load() -> WalletConnectState? {
        guard let data = try? PrivateFile.read(url, limit: 4 << 20) else { return nil }
        return try? JSONDecoder.walletConnect.decode(WalletConnectState.self, from: data)
    }

    func save(_ state: WalletConnectState) throws {
        try PrivateFile.write(try JSONEncoder.walletConnect.encode(state), to: url)
    }
}

final class InMemoryWalletConnectStore: WalletConnectStore, @unchecked Sendable {
    private let lock = NSLock()
    private var state: WalletConnectState?
    init(_ state: WalletConnectState? = nil) { self.state = state }
    func load() -> WalletConnectState? { lock.withLock { state } }
    func save(_ state: WalletConnectState) throws { lock.withLock { self.state = state } }
}

extension JSONEncoder {
    static let walletConnect: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .secondsSince1970
        return encoder
    }()
}

extension JSONDecoder {
    static let walletConnect: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }()
}

/// The WalletConnect engine (wallet side): pairs with a dApp's `wc:` code, holds the proposals
/// and requests that wait for the user, and answers them on the relay. It decides nothing about
/// money: `eth_sendTransaction` and the signing methods are queued as `PendingRequest`s for a
/// sheet to show, and the sheet's answer (through `WalletViewModel`) comes back in `respond`.
/// Requests that need no decision (accounts, chain id, switching between approved chains) are
/// answered here.
@MainActor
@Observable
final class WalletConnectManager {
    /// One request waiting for the user.
    struct PendingRequest: Sendable, Equatable, Identifiable {
        let id: Int64
        let sessionTopic: String
        let peer: WalletConnect.Metadata
        let account: String
        let alias: String
        let chain: Int
        let request: EVMRequest
        let received: Date
    }

    /// What waits for the user, proposals first: one sheet at a time.
    enum Item: Identifiable, Equatable {
        case proposal(WalletConnect.Proposal)
        case request(PendingRequest)

        var id: String {
            switch self {
            case .proposal(let proposal): "proposal-\(proposal.id)"
            case .request(let request): "request-\(request.sessionTopic)-\(request.id)"
            }
        }
    }

    var current: Item? { proposals.first.map(Item.proposal) ?? requests.first.map(Item.request) }

    private(set) var sessions: [WalletConnectState.Session] = []
    private(set) var proposals: [WalletConnect.Proposal] = []
    private(set) var requests: [PendingRequest] = []
    /// A proposal or request that arrived and was refused on the spot, worded for the user.
    private(set) var lastRefusal: String?
    private(set) var isPairing = false
    /// No project id in this build: nothing can be paired.
    var isConfigured: Bool { transport != nil }

    /// Signet as the dApp sees it.
    static let metadata = WalletConnect.Metadata(name: "Signet", description: "A Tezos wallet for macOS", url: "https://signetwallet.org",
                                                 icons: ["https://signetwallet.org/img/signet-256.png"])
    static let maxProposals = 4
    static let maxRequests = 16

    private let store: any WalletConnectStore
    private var state: WalletConnectState
    private let transport: (any WalletConnectTransport)?
    private let now: @Sendable () -> Date
    private var listening: Task<Void, Never>?
    private var seen: [String] = []
    private var started = false

    /// - Parameter transport: builds the relay for the client key, `nil` when WalletConnect is
    ///   not configured (no project id).
    init(store: any WalletConnectStore,
         transport: (Curve25519.Signing.PrivateKey) -> (any WalletConnectTransport)?,
         now: @escaping @Sendable () -> Date = Date.init) {
        self.store = store
        self.now = now
        var state = store.load() ?? .fresh()
        if (try? Curve25519.Signing.PrivateKey(rawRepresentation: Data(hex: state.clientKey) ?? Data())) == nil { state = .fresh() }
        self.state = state
        let key = try! Curve25519.Signing.PrivateKey(rawRepresentation: Data(hex: state.clientKey)!)
        self.transport = transport(key)
        prune()
        sessions = self.state.sessions
        try? store.save(self.state)
    }

    /// Connects to the relay and listens on every pairing and session topic. Only once there
    /// is anything to listen for, so a wallet that never pairs never opens the socket.
    func start() async {
        guard let transport, !started else { return }
        let topics = state.pairings.map(\.topic) + state.sessions.map(\.topic)
        guard !topics.isEmpty else { return }
        started = true
        listening = Task { [weak self] in
            for await delivery in transport.deliveries {
                guard let self else { return }
                await self.handle(delivery)
            }
        }
        await transport.start(topics: topics)
    }

    func stop() async {
        listening?.cancel()
        listening = nil
        started = false
        await transport?.stop()
    }

    // MARK: Pairing

    /// Pairs with the dApp's `wc:` code; its proposal then arrives and waits in `proposals`.
    func pair(_ text: String) async throws {
        let uri = try WalletConnect.PairingURI(text)
        guard let transport else { throw WalletConnectRelayError.noProjectID }
        if let expiry = uri.expiry, expiry < now() { throw WalletConnect.Failure.expired }
        isPairing = true
        defer { isPairing = false }
        if !state.pairings.contains(where: { $0.topic == uri.topic }) {
            state.pairings.append(.init(topic: uri.topic, symKey: uri.symKey.hexString, expiry: uri.expiry ?? now().addingTimeInterval(300), peer: nil))
            persist()
        }
        if !started { await start() }
        try await transport.subscribe(uri.topic)
    }

    // MARK: Proposals

    /// Approves `proposal` for `account` (a tz1–tz3 address) on the Etherlink chain `chainID`.
    /// The session is recorded before the relay is asked, so the dApp's answer finds it.
    func approve(_ proposal: WalletConnect.Proposal, account: Address, chainID: Int) async throws {
        guard let transport else { throw WalletConnectRelayError.noProjectID }
        guard let pairing = state.pairings.first(where: { $0.topic == proposal.pairingTopic }), let pairingKey = Data(hex: pairing.symKey) else {
            throw WalletConnect.Failure.badMessage
        }
        let alias = EtherlinkAlias.address(for: account)
        let approval: WalletConnect.Approval
        switch proposal.approval(account: alias, offeredChains: [chainID]) {
        case .success(let value): approval = value
        case .failure(let reply):
            await reject(proposal, reply: reply)
            throw reply
        }
        let privateKey = Curve25519.KeyAgreement.PrivateKey()
        let ourKey = privateKey.publicKey.rawRepresentation.hexString
        let symKey = try WalletConnect.sessionKey(privateKey: privateKey, peerPublicKey: proposal.proposerPublicKey)
        let topic = WalletConnect.topic(for: symKey)
        let response = WalletConnect.RPC.result(id: proposal.id, result: .object([
            "relay": .object(["protocol": .string("irn")]), "responderPublicKey": .string(ourKey),
        ]))
        let expiry = now().addingTimeInterval(WalletConnect.sessionLifetime)
        let settleID = WalletConnect.newID(now: now())
        let settle = WalletConnect.RPC.request(id: settleID, method: "wc_sessionSettle", params: .object([
            "relay": .object(["protocol": .string("irn")]),
            "namespaces": approval.namespaces,
            "controller": .object(["publicKey": .string(ourKey), "metadata": Self.metadata.json]),
            "expiry": .number(expiry.timeIntervalSince1970.rounded(.down)),
        ]))
        let session = WalletConnectState.Session(
            topic: topic, symKey: symKey.hexString, pairingTopic: proposal.pairingTopic, peer: proposal.metadata,
            account: account.value, alias: alias, chains: approval.chains, chain: approval.chains[0], expiry: expiry,
            acknowledged: false, settleID: settleID, created: now())
        state.sessions.append(session)
        if let index = state.pairings.firstIndex(where: { $0.topic == proposal.pairingTopic }) {
            state.pairings[index].peer = proposal.metadata
            state.pairings[index].expiry = max(state.pairings[index].expiry, now().addingTimeInterval(30 * 24 * 3600))
        }
        persist()
        do {
            try await transport.approveSession(pairingTopic: proposal.pairingTopic, sessionTopic: topic,
                                               proposalResponse: try WalletConnect.seal(response.data, symKey: pairingKey),
                                               settlement: try WalletConnect.seal(settle.data, symKey: symKey))
        } catch {
            state.sessions.removeAll { $0.topic == topic }
            persist()
            throw error
        }
        proposals.removeAll { $0.id == proposal.id }
    }

    func reject(_ proposal: WalletConnect.Proposal, reply: WalletConnect.ErrorReply = .userRejected) async {
        proposals.removeAll { $0.id == proposal.id }
        await send(.error(id: proposal.id, code: reply.code, message: reply.message), on: proposal.pairingTopic, as: .proposeReject)
    }

    // MARK: Requests

    /// Answers a waiting request with a result (a hash, a signature) or an error.
    func respond(_ request: PendingRequest, with result: Result<JSONValue, WalletConnect.ErrorReply>) async {
        requests.removeAll { $0.id == request.id && $0.sessionTopic == request.sessionTopic }
        let message: WalletConnect.RPC = switch result {
        case .success(let value): .result(id: request.id, result: value)
        case .failure(let reply): .error(id: request.id, code: reply.code, message: reply.message)
        }
        await send(message, on: request.sessionTopic, as: .requestResponse)
    }

    /// Ends a session: tells the dApp, forgets the keys, refuses what it still had waiting.
    func disconnect(_ session: WalletConnectState.Session) async {
        let reply = WalletConnect.ErrorReply.userDisconnected
        await send(.request(id: WalletConnect.newID(now: now()), method: "wc_sessionDelete", params: .object([
            "code": .number(Double(reply.code)), "message": .string(reply.message),
        ])), on: session.topic, as: .delete)
        drop(session.topic)
    }

    func clearRefusal() { lastRefusal = nil }

    // MARK: Incoming

    func handle(_ delivery: WalletConnectDelivery) async {
        let key = delivery.topic + delivery.message
        if seen.contains(key) { return }
        seen.append(key)
        if seen.count > 200 { seen.removeFirst(seen.count - 200) }

        let symKeyHex = state.sessions.first { $0.topic == delivery.topic }?.symKey ?? state.pairings.first { $0.topic == delivery.topic }?.symKey
        guard let symKeyHex, let symKey = Data(hex: symKeyHex),
              let data = try? WalletConnect.open(delivery.message, symKey: symKey),
              let message = try? WalletConnect.RPC.parse(data)
        else { return }
        if state.sessions.contains(where: { $0.topic == delivery.topic }) {
            await handleSession(message, topic: delivery.topic)
        } else {
            await handlePairing(message, topic: delivery.topic)
        }
    }

    private func handlePairing(_ message: WalletConnect.RPC, topic: String) async {
        guard case .request(let id, let method, let params) = message else { return }
        switch method {
        case "wc_sessionPropose":
            guard let proposal = try? WalletConnect.Proposal(id: id, pairingTopic: topic, params: params) else {
                await send(.error(id: id, code: -32602, message: "Malformed proposal."), on: topic, as: .proposeReject)
                return
            }
            if let expiry = proposal.expiry, expiry < now() { return }
            guard !proposals.contains(where: { $0.id == id }) else { return }
            guard proposals.count < Self.maxProposals else {
                await send(.error(id: id, code: 5000, message: "Too many connection requests are waiting."), on: topic, as: .proposeReject)
                return
            }
            proposals.append(proposal)
        case "wc_pairingPing":
            await send(.result(id: id, result: .bool(true)), on: topic, as: .genericResponse)
        case "wc_pairingDelete":
            await send(.result(id: id, result: .bool(true)), on: topic, as: .genericResponse)
            state.pairings.removeAll { $0.topic == topic }
            proposals.removeAll { $0.pairingTopic == topic }
            persist()
            await transport?.unsubscribe(topic)
        case "wc_sessionAuthenticate":
            // One-click sign-in: a dApp that asks for it also sends a proposal, which we answer.
            return
        default:
            await send(.error(id: id, code: WalletConnect.ErrorReply.methodUnsupported.code, message: WalletConnect.ErrorReply.methodUnsupported.message), on: topic, as: .genericResponse)
        }
    }

    private func handleSession(_ message: WalletConnect.RPC, topic: String) async {
        guard let index = state.sessions.firstIndex(where: { $0.topic == topic }) else { return }
        let session = state.sessions[index]
        switch message {
        case .result(let id, _):
            if id == session.settleID { state.sessions[index].acknowledged = true; persist() }
        case .error(let id, _, _):
            if id == session.settleID { drop(topic) }
        case .request(let id, let method, let params):
            switch method {
            case "wc_sessionRequest":
                await handleRequest(id: id, params: params, session: session)
            case "wc_sessionPing":
                await send(.result(id: id, result: .bool(true)), on: topic, as: .pingResponse)
            case "wc_sessionDelete":
                await send(.result(id: id, result: .bool(true)), on: topic, as: .deleteResponse)
                drop(topic)
            default:
                let reply = WalletConnect.ErrorReply.methodUnsupported
                await send(.error(id: id, code: reply.code, message: reply.message), on: topic, as: .genericResponse)
            }
        }
    }

    private func handleRequest(id: Int64, params: JSONValue, session: WalletConnectState.Session) async {
        func answer(_ result: Result<JSONValue, WalletConnect.ErrorReply>) async {
            let message: WalletConnect.RPC = switch result {
            case .success(let value): .result(id: id, result: value)
            case .failure(let reply): .error(id: id, code: reply.code, message: reply.message)
            }
            await send(message, on: session.topic, as: .requestResponse)
        }
        guard let method = params["request"]?["method"]?.stringValue else { return await answer(.failure(.invalidParams("No method."))) }
        if let expiry = params["request"]?["expiryTimestamp"]?.intValue, Date(timeIntervalSince1970: TimeInterval(expiry)) < now() { return }
        let chainText = params["chainId"]?.stringValue ?? "eip155:\(session.chain)"
        guard let chain = WalletConnect.Proposal.evmChainID(chainText), session.chains.contains(chain) else {
            return await answer(.failure(.unrecognizedChain(chainText)))
        }
        let request: EVMRequest
        do {
            request = try EVMRequest(method: method, params: params["request"]?["params"] ?? .null)
        } catch {
            return await answer(.failure(error))
        }
        let unauthorized = WalletConnect.ErrorReply(code: 4100, message: "This session is for \(session.alias) only.")
        switch request {
        case .accounts:
            await answer(.success(.array([.string(session.alias)])))
        case .chainID:
            await answer(.success(.string("0x" + String(session.chain, radix: 16))))
        case .switchChain(let target):
            guard session.chains.contains(target) else { return await answer(.failure(.unrecognizedChain("0x" + String(target, radix: 16)))) }
            if let index = state.sessions.firstIndex(where: { $0.topic == session.topic }), state.sessions[index].chain != target {
                state.sessions[index].chain = target
                persist()
                await send(.request(id: WalletConnect.newID(now: now()), method: "wc_sessionEvent", params: .object([
                    "event": .object(["name": .string("chainChanged"), "data": .number(Double(target))]),
                    "chainId": .string("eip155:\(target)"),
                ])), on: session.topic, as: .event)
            }
            await answer(.success(.null))
        case .unsupported(let name):
            await answer(.failure(.unsupportedMethod(name)))
        case .sendTransaction(_, let from):
            guard from.isEmpty || from == session.alias else { return await answer(.failure(unauthorized)) }
            await enqueue(id: id, session: session, chain: chain, request: request, answer: answer)
        case .personalSign(_, let address), .signTypedData(_, let address):
            guard address == session.alias else { return await answer(.failure(unauthorized)) }
            await enqueue(id: id, session: session, chain: chain, request: request, answer: answer)
        }
    }

    private func enqueue(id: Int64, session: WalletConnectState.Session, chain: Int, request: EVMRequest,
                         answer: (Result<JSONValue, WalletConnect.ErrorReply>) async -> Void) async {
        guard !requests.contains(where: { $0.id == id && $0.sessionTopic == session.topic }) else { return }
        guard requests.count < Self.maxRequests else { return await answer(.failure(.internalError("Too many requests are waiting in Signet."))) }
        requests.append(PendingRequest(id: id, sessionTopic: session.topic, peer: session.peer, account: session.account,
                                       alias: session.alias, chain: chain, request: request, received: now()))
    }

    // MARK: Plumbing

    private func send(_ message: WalletConnect.RPC, on topic: String, as kind: WalletConnect.Publish) async {
        let symKeyHex = state.sessions.first { $0.topic == topic }?.symKey ?? state.pairings.first { $0.topic == topic }?.symKey
        guard let transport, let symKeyHex, let symKey = Data(hex: symKeyHex),
              let sealed = try? WalletConnect.seal(message.data, symKey: symKey)
        else { return }
        do {
            try await transport.publish(topic: topic, message: sealed, tag: kind.tag, ttl: kind.ttl, prompt: false)
        } catch {
            NSLog("Signet: WalletConnect publish failed: %@", error.localizedDescription)
        }
    }

    private func drop(_ topic: String) {
        state.sessions.removeAll { $0.topic == topic }
        requests.removeAll { $0.sessionTopic == topic }
        persist()
        Task { await transport?.unsubscribe(topic) }
    }

    private func prune() {
        let date = now()
        state.sessions.removeAll { $0.expiry < date }
        state.pairings.removeAll { pairing in pairing.expiry < date && !state.sessions.contains { $0.pairingTopic == pairing.topic } }
    }

    private func persist() {
        sessions = state.sessions
        do {
            try store.save(state)
        } catch {
            NSLog("Signet: could not save WalletConnect state: %@", error.localizedDescription)
        }
    }
}
