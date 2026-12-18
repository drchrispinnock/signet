import Foundation
import Observation

/// Owns the Octez Connect session: starts the SDK in the bridge, surfaces incoming dApp
/// requests one at a time for the UI to approve, and sends the responses.
///
/// The bridge only forwards requests it has rebuilt from authenticated peer state and checked
/// against the stored grants (S04, S08); this side checks the grant again right before signing,
/// keeps a bounded queue (S19), and never treats a reply that failed to reach the dApp as done
/// (S17): the signed outcome is kept and only the reply is retried, so nothing is signed or
/// injected twice.
@MainActor
@Observable
final class DAppConnectionManager {
    enum ConnectError: LocalizedError {
        case notOurWallet(Address)
        case noUsableKey(String)
        case unsupportedNetwork(String)
        case layer2Off(type: String, network: String)
        case refusedPayload(String)
        case notGranted(String)
        case previousUnconfirmed(hash: String)

        var errorDescription: String? {
            switch self {
            case .notOurWallet(let address): "The dApp asked for \(address.shortened()), which is not one of your accounts."
            case .noUsableKey(let alias): "Signet cannot sign with “\(alias)” (no key on disk or Ledger)."
            case .unsupportedNetwork(let type): "The dApp wants the “\(type)” network, which Signet does not have."
            case .layer2Off(let type, let network): "The dApp wants “\(type)”, the Layer 2 of \(network), which is turned off. Turn on Enable Layer 2 for \(network) in Networks to use it."
            case .refusedPayload(let why): why
            case .notGranted(let why): why
            case .previousUnconfirmed(let hash): "The account's previous operation, \(hash.prefix(12))…, has not been seen in a block yet. Wait a moment and approve again, or open Send to watch or resend it."
            }
        }
    }

    /// Watches an operation until it is in a block, on the chain service for `network`, and
    /// returns the block level. The watcher is what clears the operation's recovery record (S15).
    typealias Confirmation = @MainActor (_ hash: String, _ network: Network) async throws -> Int

    /// Where a pairing stands: the dApp has to join the relay room before it can ask anything.
    enum PairingState: Equatable, Sendable {
        case idle
        case waiting(name: String)
        case paired(name: String)
        case failed(String)
    }

    /// The most requests that may wait for the user at once; later ones are refused.
    static let maxPending = 16

    private(set) var isStarted = false
    private(set) var pending: [DAppRequest] = []
    private(set) var permissions: [DAppPermission] = []
    private(set) var lastError: String?
    /// Something to show briefly after a request completes, e.g. "Sent ooABC…".
    private(set) var lastOutcome: String?
    private(set) var pairing: PairingState = .idle
    /// The account's previous operation an approval is waiting to see in a block before it
    /// signs the next one; `nil` when nothing is being waited for.
    private(set) var awaitingHash: String?
    /// Requests whose work is done (operation injected, message signed, permission chosen) but
    /// whose reply the dApp has not received yet: id → the reply to resend (S17).
    private(set) var undelivered: [String: UndeliveredReply] = [:]

    struct UndeliveredReply: Equatable, Sendable {
        let responseJSON: String
        /// What was done, for the user: an operation hash, "signed", "connected".
        let summary: String
        var attempts: Int
    }

    private let bridge: TaquitoBridge
    private let storage: any BridgeStorage
    private let walletsProvider: @MainActor () -> [Wallet]
    private let permissionLoader: (@MainActor () async throws -> [DAppPermission])?
    private let signerProvider: @MainActor (Wallet, String?) throws -> SigningKey?
    /// What signs `wallet`'s operations on a network: on layer 1 a stateful account signs by name
    /// with the key chosen for it (a tza account always does). Defaults to `signerProvider`.
    private let operationSignerProvider: (@MainActor (Wallet, String?, Network) throws -> SigningKey?)?
    /// The public key that signs for `wallet` on a network (its own, or for a stateful account
    /// the keyring key that signs): what the permission response announces and what a batch is
    /// priced with. Defaults to the wallet's own key.
    private let accountKeyProvider: @MainActor (Wallet, Network?) -> String?
    private let confirmation: Confirmation?
    private let layer2Provider: @MainActor () -> [Network]
    /// Running watchers by operation hash, so one operation is never watched twice.
    private var watchers: [String: Task<Int, Error>] = [:]
    private var startTask: Task<Void, Never>?
    private var stopTask: Task<Void, Never>?
    private var sessionGeneration = UUID()
    private var invalidated = false
    /// Only when the user turned developer diagnostics on (S11): the SDK logs decrypted traffic.
    let diagnostics: Bool

    var current: DAppRequest? { pending.first }

    init(bridge: TaquitoBridge = TaquitoBridge(requirePublicEndpoints: true),
         storage: any BridgeStorage,
         diagnostics: Bool = false,
         permissionLoader: (@MainActor () async throws -> [DAppPermission])? = nil,
         confirmation: Confirmation? = nil,
         layer2: @escaping @MainActor () -> [Network] = { [] },
         wallets: @escaping @MainActor () -> [Wallet],
         signer: @escaping @MainActor (Wallet, String?) throws -> SigningKey?,
         operationSigner: (@MainActor (Wallet, String?, Network) throws -> SigningKey?)? = nil,
         accountKey: @escaping @MainActor (Wallet, Network?) -> String? = { wallet, _ in wallet.publicKey }) {
        self.bridge = bridge
        self.storage = storage
        self.diagnostics = diagnostics
        self.permissionLoader = permissionLoader
        self.confirmation = confirmation
        self.layer2Provider = layer2
        self.walletsProvider = wallets
        self.signerProvider = signer
        self.operationSignerProvider = operationSigner
        self.accountKeyProvider = accountKey
    }

    // MARK: Lifecycle

    /// Starts the SDK. Concurrent calls share one attempt (S18).
    func start() async {
        if let stopTask { await stopTask.value }
        if isStarted { return }
        if let startTask { await startTask.value; return }
        invalidated = false
        let task = Task { await self.startNow() }
        startTask = task
        await task.value
        startTask = nil
    }

    private func startNow() async {
        bridge.storage = storage
        bridge.eventHandler = { [weak self] json in
            Task { @MainActor in self?.handle(eventJSON: json) }
        }
        do {
            bridge.note("Octez Connect starting")
            _ = try await bridge.call("octezConnectStart", ["Signet", "https://raw.githubusercontent.com/drchrispinnock/signet/main/docs/images/signet-256.png", diagnostics])
            isStarted = true
            lastError = nil
            bridge.note("Octez Connect started")
            await reloadPermissions()
        } catch {
            isStarted = false
            lastError = "Octez Connect failed to start: \(error.localizedDescription)"
            bridge.note("Octez Connect failed to start: \(error.localizedDescription)")
        }
    }

    /// Stops the SDK client and drops every waiting request (each dApp gets an abort). Used when
    /// the wallet directory changes: the next directory gets its own manager and storage (S08).
    func invalidate() {
        invalidated = true
        sessionGeneration = UUID()
        permissions = []
    }

    func stop() async {
        invalidate()
        if let stopTask { await stopTask.value; return }
        let task = Task { await self.stopNow() }
        stopTask = task
        await task.value
        stopTask = nil
    }

    private func stopNow() async {
        if let startTask { await startTask.value }
        for request in pending { await respondError(id: request.id, errorType: "ABORTED_ERROR") }
        pending = []
        undelivered = [:]
        _ = try? await bridge.call("octezConnectStop")
        if bridge.storage === storage { bridge.eventHandler = nil }
        isStarted = false
    }

    /// Stops and restarts the SDK client, e.g. after a failed start.
    func restart() async {
        await stop()
        await start()
    }

    /// Pairs with a dApp from its pairing code. Returns the dApp's name; the pairing completes in
    /// the background and `pairing` reports when the dApp has answered (S18).
    @discardableResult
    func pair(code: String) async throws -> String {
        if !isStarted { await start() }
        guard isStarted else { throw ConnectError.refusedPayload(lastError ?? "Octez Connect is not running.") }
        bridge.note("Pairing with a \(code.count)-character code")
        let result = try await bridge.call("octezConnectPair", [code], timeout: 30)
        let name = result["name"]?.stringValue ?? "dApp"
        pairing = .waiting(name: name)
        return name
    }

    /// Test seam: grants to use instead of the SDK's stored ones (the SDK needs the relay to start).
    var permissionsOverride: [DAppPermission]?

    func reloadPermissions() async {
        if let permissionsOverride { permissions = permissionsOverride; return }
        do { permissions = try await currentPermissions() }
        catch { permissions = []; lastError = error.localizedDescription }
    }

    private func currentPermissions() async throws -> [DAppPermission] {
        if let permissionsOverride { return permissionsOverride }
        if let permissionLoader { return try await permissionLoader() }
        guard let list = try await bridge.call("octezConnectPermissions", timeout: 30).arrayValue else {
            throw ConnectError.notGranted("Current dApp permissions could not be verified.")
        }
        return list.compactMap(Self.permission)
    }

    nonisolated static func permission(_ item: JSONValue) -> DAppPermission? {
        guard let account = item["accountIdentifier"]?.stringValue, let sender = item["senderId"]?.stringValue else { return nil }
        let meta = item["appMetadata"]
        return DAppPermission(
            accountIdentifier: account, senderId: sender,
            address: item["address"]?.stringValue ?? "",
            appName: meta?["name"]?.stringValue ?? "dApp",
            appIcon: meta?["icon"]?.stringValue.flatMap(URL.init(string:)),
            networkType: item["network"]?["type"]?.stringValue ?? "mainnet",
            networkRPCURL: item["network"]?["rpcUrl"]?.stringValue.flatMap(URL.init(string:)),
            scopes: item["scopes"]?.arrayValue?.compactMap(\.stringValue) ?? [],
            connectedAt: item["connectedAt"]?.doubleValue.map { Date(timeIntervalSince1970: $0 / 1000) }
        )
    }

    /// Revokes a grant. Requests that grant covered are refused too, so revocation takes effect
    /// on what is already queued (S08). When it was the dApp's last grant the session ends and
    /// the dApp is sent Octez Connect's disconnect message first, so it stops showing the account
    /// as connected (many wallets never send it).
    func disconnect(_ permission: DAppPermission) async {
        _ = try? await bridge.call("octezConnectDisconnect", [permission.accountIdentifier, permission.senderId], timeout: 30)
        await reloadPermissions()
        await rejectPending { $0.app.senderId == permission.senderId && !$0.isPermission }
    }

    func disconnectAll() async {
        _ = try? await bridge.call("octezConnectRemoveAll", timeout: 30)
        await reloadPermissions()
        await rejectPending { _ in true }
    }

    private func rejectPending(_ matches: (DAppRequest) -> Bool) async {
        let doomed = pending.filter(matches)
        for request in doomed {
            await respondError(id: request.id, errorType: "NOT_GRANTED_ERROR")
            finish(request)
        }
    }

    // MARK: Incoming

    /// Handles one event pushed by the bridge (`request`, `paired`, `refused`, `error`).
    func handle(eventJSON: String) {
        guard eventJSON.utf8.count <= 384 * 1024, let data = eventJSON.data(using: .utf8),
              let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let kind = event["kind"] as? String else { return }
        // Only the shape is logged: request contents are the dApp's business (S11).
        bridge.note("dApp event \(kind) \((event["message"] as? [String: Any])?["type"] as? String ?? "")")
        switch kind {
        case "stopped":
            isStarted = false
            permissions = []
            pending = []
            lastError = event["message"] as? String
        case "error":
            lastError = event["message"] as? String
            if case .waiting = pairing { pairing = .failed(lastError ?? "Pairing failed") }
            return
        case "paired":
            pairing = .paired(name: event["name"] as? String ?? "dApp")
            lastOutcome = "Paired with \(event["name"] as? String ?? "the dApp")"
            return
        case "refused":
            lastError = "Refused a request from a dApp: \(event["reason"] as? String ?? "not allowed")"
            return
        case "request":
            break
        default:
            return
        }
        guard let request = DAppRequest.parse(eventJSON: eventJSON) else { return }
        if case .unsupported(let id, _, let type) = request {
            lastError = "Unsupported dApp request: \(type)"
            Task { await respondError(id: id, errorType: "NOT_GRANTED_ERROR") }
            return
        }
        if let why = request.signRefusal {
            lastError = "Refused a signing request from “\(request.app.name)”: \(why)"
            Task { await respondError(id: request.id, errorType: "SIGNATURE_TYPE_NOT_SUPPORTED") }
            return
        }
        guard pending.count < Self.maxPending else {
            lastError = "Too many dApp requests are waiting; “\(request.app.name)” was refused."
            Task { await respondError(id: request.id, errorType: "ABORTED_ERROR") }
            return
        }
        guard !pending.contains(where: { $0.id == request.id }) else { return }
        pending.append(request)
        Task { await reloadPermissions() }
    }

    private func finish(_ request: DAppRequest) {
        pending.removeAll { $0.id == request.id }
        undelivered[request.id] = nil
    }

    // MARK: Grants (S08)

    /// The grant that covers this request right now, read fresh from the SDK, or why there is none.
    func grant(for request: DAppRequest) async throws -> DAppPermission {
        let generation = sessionGeneration
        guard !invalidated else { throw ConnectError.notGranted("This wallet's dApp session has ended.") }
        let fresh = try await currentPermissions()
        guard !invalidated, generation == sessionGeneration else { throw ConnectError.notGranted("The dApp session changed while checking permissions.") }
        permissions = fresh
        return try Self.grant(for: request, in: fresh)
    }

    nonisolated static func grant(for request: DAppRequest, in permissions: [DAppPermission]) throws -> DAppPermission {
        let source: Address, scope: String
        var network: (type: String, rpcURL: URL?)?
        switch request {
        case .operation(_, _, let networkType, let rpcURL, let address, _):
            source = address; scope = "operation_request"; network = (networkType, rpcURL)
        case .signPayload(_, _, let address, _, _):
            source = address; scope = "sign"
        default:
            throw ConnectError.refusedPayload("not a request that needs a grant")
        }
        guard !request.app.senderId.isEmpty else { throw ConnectError.notGranted("The request carries no authenticated sender.") }
        let candidates = permissions.filter { $0.senderId == request.app.senderId && $0.address == source.value && $0.scopes.contains(scope) }
        guard !candidates.isEmpty else {
            throw ConnectError.notGranted("“\(request.app.name)” has no permission to \(scope == "sign" ? "sign messages" : "request operations") for \(source.shortened()). Connect it again first.")
        }
        if let network {
            guard let match = candidates.first(where: { $0.networkType == network.type && ($0.networkType != "custom" || DAppRequest.sameEndpoint($0.networkRPCURL, network.rpcURL)) }) else {
                throw ConnectError.notGranted("“\(request.app.name)” is connected on \(candidates[0].networkType), not \(network.type).")
            }
            return match
        }
        return candidates[0]
    }

    // MARK: Answers

    func approvePermission(_ request: DAppRequest, with wallet: Wallet) async {
        guard case .permission(let id, _, let networkType, let rpcURL, let scopes) = request else { return }
        if let reply = undelivered[id] { await redeliver(request, reply); return }
        // No grant is made for a Layer 2 that is turned off, whatever the sheet offered.
        if let off = layer2Off(forType: networkType) {
            lastError = ConnectError.layer2Off(type: networkType, network: off.name).localizedDescription
            await respondError(id: id, errorType: "NOT_GRANTED_ERROR")
            finish(request)
            return
        }
        guard let publicKey = accountKeyProvider(wallet, self.network(forType: networkType, rpcURL: rpcURL)) else {
            lastError = "“\(wallet.alias)” has no public key, so it cannot be shared with a dApp."
            await respondError(id: id, errorType: "NOT_GRANTED_ERROR")
            finish(request)
            return
        }
        var network: [String: Any] = ["type": networkType]
        if let rpcURL { network["rpcUrl"] = rpcURL.absoluteString }
        // A tza account signs no messages: it is offered operations only.
        let granted = scopes.filter { ["sign", "operation_request"].contains($0) && ($0 != "sign" || wallet.keyKind.signsMessages) }
        let response: [String: Any] = [
            "type": "permission_response", "id": id,
            "network": network, "scopes": granted,
            "publicKey": publicKey, "address": wallet.address.value,
            "walletType": Self.walletType(of: wallet),
        ]
        await deliver(request, response, summary: "Connected “\(request.app.name)” to \(wallet.alias)")
        await reloadPermissions()
    }

    /// Octez Connect's wallet type of an account: a tza account is a `stateful_account`
    /// (trilitech/octez.connect#108; dApps on the new Octez Connect refuse one announced as
    /// implicit), every tz account `implicit`.
    static func walletType(of wallet: Wallet) -> String {
        wallet.address.isTza ? "stateful_account" : "implicit"
    }

    /// Which of our networks a request names, as things stand now: the Layer 2 networks are
    /// those the user has turned on, read afresh each time.
    func network(forType type: String, rpcURL: URL?) -> Network? {
        DAppRequest.network(forType: type, rpcURL: rpcURL, layer2: layer2Provider())
    }

    /// The network whose Layer 2 the request names while that Layer 2 is off.
    func layer2Off(forType type: String) -> Network? {
        DAppRequest.layer2Off(forType: type, layer2: layer2Provider())
    }

    private func requireNetwork(_ type: String, _ rpcURL: URL?) throws -> Network {
        if let network = network(forType: type, rpcURL: rpcURL) { return network }
        if let off = layer2Off(forType: type) { throw ConnectError.layer2Off(type: type, network: off.name) }
        throw ConnectError.unsupportedNetwork(type)
    }

    /// Simulates the request's batch from its source account so the sheet can show exact fees,
    /// burn, totals and effects. Nothing is signed; a read-only signer stands in for the account.
    func prepare(_ request: DAppRequest) async throws -> DAppPreparedBatch {
        guard case .operation(let id, _, let networkType, let rpcURL, let source, let operationsJSON) = request else { throw ConnectError.refusedPayload("not an operation request") }
        _ = try await grant(for: request)
        guard let wallet = wallet(for: source) else { throw ConnectError.notOurWallet(source) }
        let network = try requireNetwork(networkType, rpcURL)
        guard let publicKey = accountKeyProvider(wallet, network) else { throw ConnectError.noUsableKey(wallet.alias) }
        let r = try await bridge.call("octezConnectPrepare", [network.rpcURL.absoluteString, source.value, publicKey, operationsJSON, network.expectedChainID ?? NSNull()], timeout: 120)
        guard let prepared = r["prepared"]?.stringValue, let list = r["operations"]?.arrayValue else {
            throw TaquitoBridge.BridgeError.javaScript("unexpected prepare payload: \(String(describing: r))")
        }
        return DAppPreparedBatch(
            requestID: id,
            operations: list.map(Self.summary),
            revealFee: Mutez.toTez(r["reveal"]?["feeMutez"]?.stringValue),
            revealBurn: Mutez.toTez(r["reveal"]?["burnMutez"]?.stringValue),
            totalAmount: Mutez.toTez(r["totalAmountMutez"]?.stringValue) ?? 0,
            totalFee: Mutez.toTez(r["totalFeeMutez"]?.stringValue) ?? 0,
            totalBurn: Mutez.toTez(r["totalBurnMutez"]?.stringValue) ?? 0,
            totalDebit: Mutez.toTez(r["totalDebitMutez"]?.stringValue) ?? 0,
            preparedJSON: prepared
        )
    }

    /// Signs and sends the batch exactly as it was prepared and shown (`prepared` must be for this request).
    func approveOperation(_ request: DAppRequest, prepared: DAppPreparedBatch, passphrase: String?) async {
        guard case .operation(let id, _, let networkType, let rpcURL, let source, _) = request else { return }
        if let reply = undelivered[id] { await redeliver(request, reply); return }
        do {
            guard prepared.requestID == id else { throw ConnectError.refusedPayload("The prepared batch is not for this request.") }
            _ = try await grant(for: request)
            let network = try requireNetwork(networkType, rpcURL)
            let (wallet, signer) = try signer(for: source, passphrase: passphrase, on: network)
            try await settlePrevious(from: source, on: network)
            let result = try await bridge.sign("octezConnectExecute", [network.rpcURL.absoluteString, signer.bridgeSpec, prepared.preparedJSON, network.expectedChainID ?? NSNull()])
            guard let hash = result["hash"]?.stringValue, !hash.isEmpty else { throw TaquitoBridge.BridgeError.javaScript("no operation hash") }
            let injected = result["injected"]?.boolValue ?? true
            // Watch it into a block in the background: that clears its recovery record, so the
            // account's next operation (from this dApp or Send) is not held up by it.
            _ = watch(hash, on: network)
            let summary = injected ? "Sent \(hash.prefix(12))… for “\(request.app.name)” from \(wallet.alias)"
                : "Signed \(hash.prefix(12))… for “\(request.app.name)”; the node's answer was lost, so check the explorer before retrying"
            await deliver(request, ["type": "operation_response", "id": id, "transactionHash": hash], summary: summary)
        } catch {
            lastError = Self.friendly(error)
            // Wrong password or Ledger not ready: leave the request up so the user can retry.
            if Self.isRetryable(error) { return }
            await respondError(id: id, errorType: error is ConnectError ? "NOT_GRANTED_ERROR" : "TRANSACTION_INVALID_ERROR")
            finish(request)
        }
    }

    func approveSignature(_ request: DAppRequest, passphrase: String?) async {
        guard case .signPayload(let id, _, let source, let signingType, let payload) = request else { return }
        if let reply = undelivered[id] { await redeliver(request, reply); return }
        do {
            if let why = request.signRefusal { throw ConnectError.refusedPayload(why) }
            _ = try await grant(for: request)
            let (_, signer) = try signer(for: source, passphrase: passphrase)
            let result = try await bridge.sign("octezConnectSign", [signer.bridgeSpec, payload, signingType])
            guard let signature = result["signature"]?.stringValue else { throw TaquitoBridge.BridgeError.javaScript("no signature") }
            await deliver(request, ["type": "sign_payload_response", "id": id, "signingType": signingType, "signature": signature],
                          summary: "Signed a message for “\(request.app.name)”")
        } catch {
            lastError = Self.friendly(error)
            if Self.isRetryable(error) { return }
            await respondError(id: id, errorType: error is ConnectError ? "NOT_GRANTED_ERROR" : "SIGNATURE_TYPE_NOT_SUPPORTED")
            finish(request)
        }
    }

    func reject(_ request: DAppRequest) async {
        if undelivered[request.id] != nil {
            // The work was done; the user gives up on telling the dApp. Nothing is undone.
            finish(request)
            return
        }
        await respondError(id: request.id, errorType: request.isPermission ? "NOT_GRANTED_ERROR" : "ABORTED_ERROR")
        finish(request)
    }

    /// Sends the reply the request's work produced again (S17). Never signs or injects anything.
    func resendReply(_ request: DAppRequest) async {
        guard let reply = undelivered[request.id] else { return }
        await redeliver(request, reply)
    }

    func clearMessages() {
        lastError = nil
        lastOutcome = nil
        if case .paired = pairing { pairing = .idle }
        if case .failed = pairing { pairing = .idle }
    }

    // MARK: Delivery (S17)

    /// Sends a completed request's reply. On failure the reply is kept with the request so it can
    /// be resent; the request stays in the queue, marked undelivered, and is never redone.
    private func deliver(_ request: DAppRequest, _ message: [String: Any], summary: String) async {
        guard let data = try? JSONSerialization.data(withJSONObject: message), let json = String(data: data, encoding: .utf8) else { return }
        let reply = UndeliveredReply(responseJSON: json, summary: summary, attempts: 0)
        await redeliver(request, reply)
    }

    private func redeliver(_ request: DAppRequest, _ reply: UndeliveredReply) async {
        do {
            _ = try await bridge.call("octezConnectRespond", [reply.responseJSON], timeout: 60)
            lastOutcome = reply.summary
            finish(request)
        } catch {
            var kept = reply
            kept.attempts += 1
            undelivered[request.id] = kept
            lastError = "\(reply.summary). The dApp did not get the reply (\(error.localizedDescription)); you can send it again without redoing anything."
            bridge.note("reply to \(request.id) not delivered: \(error.localizedDescription)")
        }
    }

    // MARK: Confirmation (S15)

    /// dApps send operations back to back (an approval, then the swap). The signed bytes of
    /// the last one stay on record until it is seen in a block, and nothing else may be signed
    /// for that account meanwhile, so an approval waits here for that block and then goes on,
    /// instead of failing and sending the user to Send. The wait is the one place that may
    /// take a while; `awaitingHash` tells the sheet what it is waiting for.
    private func settlePrevious(from source: Address, on network: Network) async throws {
        let value = try await bridge.call("pendingOperation", [network.rpcURL.absoluteString, source.value], timeout: 30)
        guard value != .null, let hash = value["hash"]?.stringValue, !hash.isEmpty else { return }
        guard let watcher = watch(hash, on: network) else { throw ConnectError.previousUnconfirmed(hash: hash) }
        awaitingHash = hash
        defer { awaitingHash = nil }
        do { _ = try await watcher.value }
        catch { throw ConnectError.previousUnconfirmed(hash: hash) }
    }

    /// The watcher for `hash`, started if none is running; `nil` without a confirmation service.
    private func watch(_ hash: String, on network: Network) -> Task<Int, Error>? {
        guard let confirmation else { return nil }
        if let running = watchers[hash] { return running }
        let task = Task { [weak self] in
            defer { self?.watchers[hash] = nil }
            return try await confirmation(hash, network)
        }
        watchers[hash] = task
        return task
    }

    // MARK: Helpers

    /// The wallet for `source` and what signs for it.
    private func signer(for source: Address, passphrase: String?, on network: Network? = nil) throws -> (Wallet, SigningKey) {
        guard let wallet = walletsProvider().first(where: { $0.address == source }) else { throw ConnectError.notOurWallet(source) }
        let key = try network.flatMap { network in try operationSignerProvider.map { try $0(wallet, passphrase, network) } } ?? signerProvider(wallet, passphrase)
        guard wallet.keyKind.canSign, let signer = key else { throw ConnectError.noUsableKey(wallet.alias) }
        return (wallet, signer)
    }

    func wallet(for source: Address) -> Wallet? {
        walletsProvider().first { $0.address == source }
    }

    /// What the batch does, without the node (no fees yet). Shown while `prepare` runs.
    func summaries(for operationsJSON: String) async -> [DAppOperationSummary] {
        guard let list = try? await bridge.call("octezConnectDescribe", [operationsJSON], timeout: 30).arrayValue else { return [] }
        return list.map(Self.summary)
    }

    nonisolated static func summary(_ item: JSONValue) -> DAppOperationSummary {
        DAppOperationSummary(
            kind: item["kind"]?.stringValue ?? "?",
            destination: item["destination"]?.stringValue,
            amount: Mutez.toTez(item["amountMutez"]?.stringValue ?? item["balanceMutez"]?.stringValue),
            entrypoint: item["entrypoint"]?.stringValue,
            delegate: item["delegate"]?.stringValue,
            parameters: item["parameters"]?.stringValue,
            effects: item["effects"]?.arrayValue?.compactMap { e in
                e["text"]?.stringValue.map { DAppOperationSummary.Effect(text: $0, warning: e["warning"]?.boolValue ?? false) }
            } ?? [],
            opaque: item["opaque"]?.boolValue ?? false,
            fee: Mutez.toTez(item["feeMutez"]?.stringValue),
            burn: Mutez.toTez(item["burnMutez"]?.stringValue),
            requestedFee: Mutez.toTez(item["requestedFeeMutez"]?.stringValue)
        )
    }

    private func respondError(id: String, errorType: String) async {
        guard let data = try? JSONSerialization.data(withJSONObject: ["type": "error", "id": id, "errorType": errorType]),
              let json = String(data: data, encoding: .utf8) else { return }
        do {
            _ = try await bridge.call("octezConnectRespond", [json], timeout: 60)
        } catch {
            bridge.note("error reply to \(id) not delivered: \(error.localizedDescription)")
        }
    }

    private static func known(_ error: Error) -> ChainError? {
        if let chain = error as? ChainError { return chain }
        if case TaquitoBridge.BridgeError.javaScript(let message) = error { return ChainError.fromBridgeMessage(message) }
        return nil
    }

    /// Errors the user can fix and try again without the dApp hearing about it.
    private static func isRetryable(_ error: Error) -> Bool {
        if case ConnectError.previousUnconfirmed = error { return true }
        switch known(error) {
        case .wrongPassphrase, .ledgerDeclined, .ledgerAppNotOpen, .ledgerLocked, .ledgerNotConnected: return true
        default: return false
        }
    }

    private static func friendly(_ error: Error) -> String {
        known(error)?.localizedDescription ?? error.localizedDescription
    }
}

extension DAppRequest {
    var isPermission: Bool { if case .permission = self { return true } else { return false } }
    var isOperation: Bool { if case .operation = self { return true } else { return false } }
}
