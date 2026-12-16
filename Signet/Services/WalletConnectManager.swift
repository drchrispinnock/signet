import Foundation
import Observation

/// The WalletConnect library's state for one wallet directory: `walletconnect.json`, a private
/// file (S10) holding the relay client key and the session keys. Like the Octez Connect state it
/// is not backed up: a lost session is paired again. The library keeps everything under one key,
/// `state`; nothing else is written.
final class WalletConnectStorage: BridgeStorage, @unchecked Sendable {
    static let key = "state"
    private let url: URL?
    private let lock = NSLock()
    private var memory: [String: String] = [:]

    /// - Parameter directory: the wallet directory; `nil` keeps the state in memory (tests).
    init(directory: URL?) { url = directory?.appendingPathComponent("walletconnect.json") }

    func get(_ key: String) -> String? {
        lock.withLock {
            guard key == Self.key, let url else { return memory[key] }
            return (try? PrivateFile.read(url, limit: 4 << 20)).map { String(decoding: $0, as: UTF8.self) }
        }
    }

    func set(_ key: String, _ value: String) {
        lock.withLock {
            guard key == Self.key, let url else { memory[key] = value; return }
            try? PrivateFile.write(Data(value.utf8), to: url)
        }
    }

    func delete(_ key: String) {
        lock.withLock {
            guard key == Self.key, let url else { memory[key] = nil; return }
            try? FileManager.default.removeItem(at: url)
        }
    }
}

/// Drives the WalletConnect library (`TaquitoBridge/src/walletconnect`) in a bridge instance of
/// its own, so a read timing out on the shared bridge cannot drop a session, and mirrors what it
/// holds for the sheets: proposals and requests waiting for the user, and sessions. It decides
/// nothing about money: `WalletViewModel` estimates, signs and sends, then hands the operation
/// hash or signature back through `respondTransaction` / `respondSignature`.
@MainActor
@Observable
final class WalletConnectManager {
    typealias PendingRequest = WalletConnect.Request

    /// What waits for the user, proposals first: one sheet at a time.
    enum Item: Identifiable, Equatable {
        case proposal(WalletConnect.Proposal)
        case request(PendingRequest)

        var id: String {
            switch self {
            case .proposal(let proposal): "proposal-\(proposal.id)"
            case .request(let request): "request-\(request.key)"
            }
        }
    }

    var current: Item? { proposals.first.map(Item.proposal) ?? requests.first.map(Item.request) }

    private(set) var sessions: [WalletConnect.Session] = []
    private(set) var proposals: [WalletConnect.Proposal] = []
    private(set) var requests: [PendingRequest] = []
    private(set) var isPairing = false
    /// The relay socket is up.
    private(set) var isConnected = false
    /// No project id in this build: nothing can be paired.
    let isConfigured: Bool

    private let bridge: TaquitoBridge
    private let projectID: String?
    private var starting: Task<Void, Error>?

    /// - Parameters:
    ///   - storage: where the library keeps its state (`WalletConnectStorage`).
    ///   - projectID: the relay's project id; `nil` loads sessions but opens no socket.
    ///   - webSocketFactory: the sockets the bridge may open (`WalletConnectSocketPolicy.factory`).
    init(storage: any BridgeStorage, projectID: String?, webSocketFactory: BridgeWebSocketFactory?, bridge: TaquitoBridge = TaquitoBridge()) {
        self.bridge = bridge
        self.projectID = projectID
        isConfigured = projectID != nil
        bridge.storage = storage
        bridge.webSocketFactory = webSocketFactory
        bridge.configureLog(at: TaquitoBridge.shared.configuredLogURL)
        bridge.eventHandler = { [weak self] json in
            Task { @MainActor in self?.handle(json) }
        }
    }

    /// Loads the sessions and, with a project id, listens on the relay (only once there is
    /// anything to listen for, so a wallet that never pairs never opens the socket).
    func start() async throws {
        if let starting { return try await starting.value }
        let task = Task { [bridge, projectID] in
            var options: [String: any Sendable] = [
                "metadata": WalletConnect.metadata,
                "userAgent": "wc-2/js-signet-\(WalletConnect.appVersion)/macos/signet",
            ]
            if let projectID { options["projectId"] = projectID }
            #if !canImport(AppKit)
            options["userAgent"] = "wc-2/js-signet-\(WalletConnect.appVersion)/\(WalletConnect.platform)/signet"
            #endif
            let snapshot = try await bridge.call("wcStart", [options])
            self.apply(snapshot)
        }
        starting = task
        do { try await task.value } catch { starting = nil; throw error }
    }

    func stop() async {
        starting = nil
        _ = try? await bridge.call("wcStop")
        bridge.eventHandler = nil
        bridge.webSocketFactory = nil
    }

    /// Pairs with the dApp's `wc:` code; its proposal then arrives and waits in `proposals`.
    func pair(_ text: String) async throws {
        try await start()
        isPairing = true
        defer { isPairing = false }
        apply(try await bridge.call("wcPair", [text.trimmingCharacters(in: .whitespacesAndNewlines)]))
    }

    /// Approves `proposal` for `account` (a tz1–tz3 address), acting as its Etherlink alias, on
    /// the EVM chain `chainID`.
    func approve(_ proposal: WalletConnect.Proposal, account: Address, chainID: Int) async throws {
        _ = try await bridge.call("wcApprove", [proposal.id, account.value, EtherlinkAlias.address(for: account), chainID])
        await refresh()
    }

    func reject(_ proposal: WalletConnect.Proposal, reply: WalletConnect.ErrorReply = .userRejected) async {
        _ = try? await bridge.call("wcReject", [proposal.id, reply.code, reply.message])
        await refresh()
    }

    func respondError(_ request: PendingRequest, _ reply: WalletConnect.ErrorReply = .requestRejected) async {
        _ = try? await bridge.call("wcRespondError", [request.key, reply.code, reply.message])
        await refresh()
    }

    /// Answers a transaction with the EVM hash of the operation that carried it; returns that hash.
    @discardableResult
    func respondTransaction(_ request: PendingRequest, operationHash: String) async throws -> String {
        defer { Task { await refresh() } }
        guard let hash = try await bridge.call("wcRespondTransaction", [request.key, operationHash]).stringValue else { throw WalletConnectError.badSignature }
        return hash
    }

    /// Answers a signature request; the library sends the raw 64 bytes, ERC-6492-wrapped while
    /// the alias has no code. Returns what was sent.
    @discardableResult
    func respondSignature(_ request: PendingRequest, signature: String, publicKey: String, aliasHasCode: Bool) async throws -> String {
        defer { Task { await refresh() } }
        guard let answer = try await bridge.call("wcRespondSignature", [request.key, signature, publicKey, aliasHasCode]).stringValue else { throw WalletConnectError.badSignature }
        return answer
    }

    func disconnect(_ session: WalletConnect.Session) async {
        _ = try? await bridge.call("wcDisconnect", [session.topic])
        await refresh()
    }

    func refresh() async {
        if let snapshot = try? await bridge.call("wcSnapshot") { apply(snapshot) }
    }

    // MARK: Events

    func handle(_ json: String) {
        guard let value = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any], let kind = value["kind"] as? String else { return }
        switch kind {
        case "changed":
            apply(JSONValue(bridged: value))
        case "status":
            isConnected = value["status"] as? String == "connected"
        case "stopped":
            // The bridge discarded its context (a read timed out): the state is on disk, so
            // start again; what was waiting in memory is gone, and the dApps time out.
            starting = nil
            isConnected = false
            proposals = []
            requests = []
            Task { try? await start() }
        default:
            break
        }
    }

    private func apply(_ value: JSONValue) {
        guard let data = try? JSONSerialization.data(withJSONObject: value.foundationObject),
              let snapshot = try? JSONDecoder().decode(WalletConnect.Snapshot.self, from: data) else { return }
        if sessions != snapshot.sessions { sessions = snapshot.sessions }
        if proposals != snapshot.proposals { proposals = snapshot.proposals }
        if requests != snapshot.requests { requests = snapshot.requests }
    }
}
