import CryptoKit
import Foundation

/// One message the relay delivered on a topic we subscribe to: still sealed.
struct WalletConnectDelivery: Sendable, Equatable {
    let topic: String
    let message: String
    let tag: Int
}

/// What `WalletConnectManager` needs from the relay. `WalletConnectRelay` is the WebSocket to
/// Reown's relay; tests use a fake that plays the dApp.
protocol WalletConnectTransport: AnyObject, Sendable {
    /// Every delivery, for as long as the transport lives.
    var deliveries: AsyncStream<WalletConnectDelivery> { get }
    /// Opens the connection (and keeps it open) and subscribes to `topics`.
    func start(topics: [String]) async
    func stop() async
    func subscribe(_ topic: String) async throws
    func unsubscribe(_ topic: String) async
    func publish(topic: String, message: String, tag: Int, ttl: Int, prompt: Bool) async throws
    /// The proposal's answer (on the pairing topic) and the settlement (on the session topic) in
    /// one relay call, which also subscribes us to the session topic.
    func approveSession(pairingTopic: String, sessionTopic: String, proposalResponse: String, settlement: String) async throws
}

enum WalletConnectRelayError: Error, Equatable, LocalizedError {
    case noProjectID
    case notConnected
    case timedOut
    case refused(String)

    var errorDescription: String? {
        switch self {
        case .noProjectID: "WalletConnect is not set up in this build of Signet (no project id)."
        case .notConnected: "Signet cannot reach the WalletConnect relay. Check your internet connection."
        case .timedOut: "The WalletConnect relay did not answer in time."
        case .refused(let why): "The WalletConnect relay refused the request: \(why)"
        }
    }
}

/// The WebSocket to Reown's relay (`wss://relay.walletconnect.org`), speaking its JSON-RPC:
/// `irn_subscribe`, `irn_unsubscribe`, `irn_publish`, `wc_approveSession`, and the
/// `irn_subscription` deliveries, each acknowledged. It reconnects with back-off while
/// started and subscribes again to every topic it was given. Nothing it logs carries a message.
actor WalletConnectRelay: WalletConnectTransport {
    nonisolated let deliveries: AsyncStream<WalletConnectDelivery>
    private let deliveryContinuation: AsyncStream<WalletConnectDelivery>.Continuation
    private let projectID: String
    private let clientKey: Curve25519.Signing.PrivateKey
    private let version: String
    private let session: URLSession

    private var task: URLSessionWebSocketTask?
    private var topics: Set<String> = []
    private var running = false
    private var connection = 0
    private var pending: [Int64: CheckedContinuation<JSONValue, Error>] = [:]
    private var isOpen = false

    /// Replies past this size are refused (a delivery is a few KB; a big calldata, tens).
    static let messageLimit = 1 << 20

    init(projectID: String, clientKey: Curve25519.Signing.PrivateKey, version: String, session: URLSession = .shared) {
        (deliveries, deliveryContinuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(256))
        self.projectID = projectID
        self.clientKey = clientKey
        self.version = version
        self.session = session
    }

    func start(topics: [String]) async {
        self.topics.formUnion(topics)
        guard !running else { return }
        running = true
        connect()
    }

    func stop() async {
        running = false
        connection += 1
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        isOpen = false
        failPending(WalletConnectRelayError.notConnected)
    }

    func subscribe(_ topic: String) async throws {
        topics.insert(topic)
        _ = try await request("irn_subscribe", ["topic": .string(topic)])
    }

    func unsubscribe(_ topic: String) async {
        topics.remove(topic)
        // The relay wants the subscription id; without it, dropping the topic locally is enough:
        // deliveries for a topic we no longer hold a key for are ignored by the manager.
    }

    func publish(topic: String, message: String, tag: Int, ttl: Int, prompt: Bool) async throws {
        var params: [String: JSONValue] = ["topic": .string(topic), "message": .string(message), "ttl": .number(Double(ttl)), "tag": .number(Double(tag))]
        if prompt { params["prompt"] = .bool(true) }
        _ = try await request("irn_publish", params)
    }

    func approveSession(pairingTopic: String, sessionTopic: String, proposalResponse: String, settlement: String) async throws {
        topics.insert(sessionTopic)
        _ = try await request("wc_approveSession", [
            "pairingTopic": .string(pairingTopic),
            "sessionTopic": .string(sessionTopic),
            "sessionProposalResponse": .string(proposalResponse),
            "sessionSettlementRequest": .string(settlement),
            "ttl": .number(300),
        ])
    }

    // MARK: Connection

    private func connect() {
        guard running else { return }
        connection += 1
        let generation = connection
        let token = WalletConnect.relayToken(key: clientKey, subject: Data((0..<32).map { _ in UInt8.random(in: .min ... .max) }).hexString,
                                             issuedAt: Int(Date().timeIntervalSince1970))
        let task = session.webSocketTask(with: WalletConnect.relaySocketURL(projectID: projectID, token: token, version: version))
        task.maximumMessageSize = Self.messageLimit
        self.task = task
        task.resume()
        receive(on: task, generation: generation)
        Task { await self.opened(task, generation: generation) }
        Task { await self.keepAlive(task, generation: generation) }
    }

    /// The socket counts as open once a ping comes back; then every topic is subscribed again.
    private func opened(_ task: URLSessionWebSocketTask, generation: Int) async {
        let ok = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            task.sendPing { continuation.resume(returning: $0 == nil) }
        }
        guard generation == connection else { return }
        guard ok else { return reconnect(after: generation) }
        isOpen = true
        backoff = 1
        if !topics.isEmpty {
            _ = try? await request("irn_batchSubscribe", ["topics": .array(topics.sorted().map(JSONValue.string))])
        }
    }

    private func keepAlive(_ task: URLSessionWebSocketTask, generation: Int) async {
        while generation == connection {
            try? await Task.sleep(for: .seconds(30))
            guard generation == connection else { return }
            task.sendPing { error in
                if error != nil { Task { await self.reconnect(after: generation) } }
            }
        }
    }

    private var backoff: Double = 1

    private func reconnect(after generation: Int) {
        guard generation == connection, running else { return }
        connection += 1
        isOpen = false
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        failPending(WalletConnectRelayError.notConnected)
        let delay = backoff
        backoff = min(backoff * 2, 30)
        Task {
            try? await Task.sleep(for: .seconds(delay))
            await self.connect()
        }
    }

    private nonisolated func receive(on task: URLSessionWebSocketTask, generation: Int) {
        task.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let message):
                let data: Data? = switch message {
                case .string(let text): Data(text.utf8)
                case .data(let data): data
                @unknown default: nil
                }
                Task {
                    if let data { await self.handle(data, generation: generation) }
                    self.receive(on: task, generation: generation)
                }
            case .failure:
                Task { await self.reconnect(after: generation) }
            }
        }
    }

    private func handle(_ data: Data, generation: Int) async {
        guard generation == connection, let message = try? WalletConnect.RPC.parse(data) else { return }
        switch message {
        case .request(let id, let method, let params):
            if method.hasSuffix("_subscription"), let payload = params["data"],
               let topic = payload["topic"]?.stringValue, let sealed = payload["message"]?.stringValue {
                deliveryContinuation.yield(WalletConnectDelivery(topic: topic, message: sealed, tag: payload["tag"]?.intValue ?? 0))
            }
            send(.result(id: id, result: .bool(true)))
        case .result(let id, let result):
            pending.removeValue(forKey: id)?.resume(returning: result)
        case .error(let id, _, let text):
            pending.removeValue(forKey: id)?.resume(throwing: WalletConnectRelayError.refused(text))
        }
    }

    private func request(_ method: String, _ params: [String: JSONValue]) async throws -> JSONValue {
        // Wait up to 15 s for the socket (a poll, so nothing is left waiting if it never opens).
        var waited = 0
        while !isOpen {
            guard running, waited < 150 else { throw WalletConnectRelayError.notConnected }
            try await Task.sleep(for: .milliseconds(100))
            waited += 1
        }
        let id = WalletConnect.newID() * 1000 + Int64.random(in: 0..<1000)
        let generation = connection
        return try await withCheckedThrowingContinuation { continuation in
            pending[id] = continuation
            send(.request(id: id, method: method, params: .object(params)))
            Task {
                try? await Task.sleep(for: .seconds(20))
                await self.timeOut(id, generation: generation)
            }
        }
    }

    private func timeOut(_ id: Int64, generation: Int) {
        pending.removeValue(forKey: id)?.resume(throwing: WalletConnectRelayError.timedOut)
    }

    private func send(_ message: WalletConnect.RPC) {
        guard let task, let text = String(data: message.data, encoding: .utf8) else { return }
        let generation = connection
        task.send(.string(text)) { error in
            if error != nil { Task { await self.reconnect(after: generation) } }
        }
    }

    private func failPending(_ error: Error) {
        let waiting = pending
        pending = [:]
        for continuation in waiting.values { continuation.resume(throwing: error) }
    }
}
