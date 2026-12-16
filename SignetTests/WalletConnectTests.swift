#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation
import Testing
@testable import Signet

/// WalletConnect as the host runs it. The protocol itself is the bridge's library and is tested
/// offline by `TaquitoBridge/test/walletconnect.cjs`; here the real bridge runs it, behind a fake
/// relay socket, and a dApp is played with CryptoKit, so keys and envelopes are checked by an
/// implementation other than the library's.
struct WalletConnectHostTests {
    static let uri = "wc:7f6e504bfad60b485450578e05678ed3e8e8c4751d3c6160be17160d63ec90f9@2?relay-protocol=irn&symKey=587d5484ce2a2a6ee3ba1962fdd7e8588e06200c46823bd18fbd67def96ad303"

    @Test func knowsAPairingCode() {
        #expect(WalletConnect.looksLike(Self.uri))
        #expect(WalletConnect.looksLike("https://example.org/wc?uri=" + Self.uri.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!))
        #expect(!WalletConnect.looksLike("signet://?type=tzip10&data=abc"))
        #expect(!WalletConnect.looksLike("wc:8a5e5bdc-a0e4-4702-ba63-8f1a5655744f@1?bridge=x&key=41"))
        #expect(QRPayload.classify(Self.uri) == .walletConnect(Self.uri))
        #expect(QRPayload.classify("tz1VSUr8wwNhLAzempoch5d6hLRiTh8Cjcjb") == .address(Address("tz1VSUr8wwNhLAzempoch5d6hLRiTh8Cjcjb")))
    }

    @Test func opensSocketsToTheRelayOnly() {
        #expect(WalletConnectSocketPolicy.allows(URL(string: "wss://relay.walletconnect.org?auth=x&projectId=y")!))
        #expect(!WalletConnectSocketPolicy.allows(URL(string: "ws://relay.walletconnect.org")!))
        #expect(!WalletConnectSocketPolicy.allows(URL(string: "wss://relay.walletconnect.org:8443")!))
        #expect(!WalletConnectSocketPolicy.allows(URL(string: "wss://relay.walletconnect.org.evil.example")!))
        #expect(!WalletConnectSocketPolicy.allows(URL(string: "wss://example.org")!))
    }

    @Test func keepsTheStateInAPrivateFile() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let storage = WalletConnectStorage(directory: directory)
        #expect(storage.get("state") == nil)
        storage.set("state", #"{"version":1}"#)
        #expect(WalletConnectStorage(directory: directory).get("state") == #"{"version":1}"#)
        let mode = try FileManager.default.attributesOfItem(atPath: directory.appendingPathComponent("walletconnect.json").path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        storage.set("other", "kept in memory")
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["walletconnect.json"])
    }
}

// MARK: - A dApp and a relay, for the bridge to talk to

/// The dApp's half of the protocol, in CryptoKit.
enum DAppSide {
    static func topic(_ key: Data) -> String { SHA256.hash(data: key).map { String(format: "%02x", $0) }.joined() }

    static func sessionKey(_ privateKey: Curve25519.KeyAgreement.PrivateKey, peer: String) throws -> Data {
        let secret = try privateKey.sharedSecretFromKeyAgreement(with: .init(rawRepresentation: try #require(Data(hex: peer))))
        return secret.hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data(), sharedInfo: Data(), outputByteCount: 32).withUnsafeBytes { Data($0) }
    }

    static func seal(_ json: String, key: Data) throws -> String {
        let box = try ChaChaPoly.seal(Data(json.utf8), using: SymmetricKey(data: key))
        return (Data([0]) + box.nonce + box.ciphertext + box.tag).base64EncodedString()
    }

    static func open(_ envelope: String, key: Data) throws -> [String: Any] {
        let bytes = try #require(Data(base64Encoded: envelope))
        #expect(bytes.first == 0)
        let box = try ChaChaPoly.SealedBox(combined: bytes.dropFirst())
        let plain = try ChaChaPoly.open(box, using: SymmetricKey(data: key))
        return try #require(try JSONSerialization.jsonObject(with: plain) as? [String: Any])
    }
}

/// Stands in for wss://relay.walletconnect.org: acknowledges every request, records what is
/// published, and delivers what a test puts on a topic.
final class FakeRelay: @unchecked Sendable {
    struct Published { let topic: String; let message: String; let tag: Int }

    private let lock = NSLock()
    private var socket: Socket?
    private(set) var urls: [URL] = []
    private var _published: [Published] = []
    private var _approvals: [[String: Any]] = []
    private var _subscribed: [String] = []
    private var deliveryID = 1

    var published: [Published] { lock.withLock { _published } }
    var approvals: [[String: Any]] { lock.withLock { _approvals } }
    var subscribed: [String] { lock.withLock { _subscribed } }

    final class Socket: BridgeWebSocket, @unchecked Sendable {
        let relay: FakeRelay
        let events: @Sendable (BridgeWebSocketEvent) -> Void
        init(relay: FakeRelay, events: @escaping @Sendable (BridgeWebSocketEvent) -> Void) { self.relay = relay; self.events = events }
        func send(_ text: String) { relay.received(text) }
        func close() {}
    }

    var factory: BridgeWebSocketFactory {
        { [self] url, events in
            let socket = Socket(relay: self, events: events)
            lock.withLock { self.socket = socket; urls.append(url) }
            DispatchQueue.global().async { events(.open) }
            return socket
        }
    }

    func received(_ text: String) {
        guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any], let method = object["method"] as? String,
              let id = text.range(of: #"(?<="id":)\d+"#, options: .regularExpression).map({ String(text[$0]) }) else { return }
        let params = object["params"] as? [String: Any] ?? [:]
        lock.withLock {
            switch method {
            case "irn_publish": _published.append(Published(topic: params["topic"] as? String ?? "", message: params["message"] as? String ?? "", tag: params["tag"] as? Int ?? 0))
            case "wc_approveSession": _approvals.append(params)
            case "irn_subscribe": _subscribed.append(params["topic"] as? String ?? "")
            case "irn_batchSubscribe": _subscribed += params["topics"] as? [String] ?? []
            default: break
            }
        }
        reply(#"{"id":\#(id),"jsonrpc":"2.0","result":true}"#)
    }

    func deliver(topic: String, message: String, tag: Int = 1100) {
        let id = lock.withLock { () -> Int in deliveryID += 1; return deliveryID }
        reply(#"{"id":\#(id),"jsonrpc":"2.0","method":"irn_subscription","params":{"id":"s","data":{"topic":"\#(topic)","message":"\#(message)","tag":\#(tag)}}}"#)
    }

    private func reply(_ text: String) {
        let socket = lock.withLock { self.socket }
        socket?.events(.message(text))
    }
}

@MainActor
func eventually(_ what: String, timeout: Double = 10, _ condition: () -> Bool) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() {
        if Date() > deadline { Issue.record("timed out waiting for \(what)"); throw CancellationError() }
        try await Task.sleep(for: .milliseconds(20))
    }
}

// MARK: - The whole path

/// Pairing, a proposal, the session and its requests, through the real bridge and the model.
@MainActor
struct WalletConnectSessionTests {
    let pairingKey = Data(repeating: 0x6b, count: 32)
    let dAppKey = Curve25519.KeyAgreement.PrivateKey()
    let account = Wallet(alias: "Alice", address: Address("tz1VSUr8wwNhLAzempoch5d6hLRiTh8Cjcjb"), publicKey: "edpkuBknW28nW72KG6RoHtYW7p12T6GKc7nAbwYX5m8Wd9sDVC9yav", keyKind: .unencrypted)
    var alias: String { EtherlinkAlias.address(for: account.address) }

    func model(_ relay: FakeRelay, materialized: Bool = true) -> WalletViewModel {
        let store = InMemoryWalletStore()
        try? store.add(account, locator: "unencrypted:edsk3gUfUPyBSfrS9CCgmCiQsTCHGkviBDusMxDJstFtojtc1zcpsh")
        let model = WalletViewModel(chain: MockChainService(), walletStore: store, walletConnectFactory: { _ in
            WalletConnectManager(storage: WalletConnectStorage(directory: nil), projectID: "test-project", webSocketFactory: relay.factory)
        })
        model.evmCodeReader = { _, _ in materialized ? "0xef0100ff00000000000000000000000000000000ffff08" : "0x" }
        return model
    }

    /// Pairs, proposes on Etherlink mainnet and approves; returns the session topic and key as the dApp has them.
    func session(_ model: WalletViewModel, _ relay: FakeRelay, chains: [String] = ["eip155:42793"]) async throws -> (String, Data) {
        let pairingTopic = DAppSide.topic(pairingKey)
        try await model.walletConnect.pair("wc:\(pairingTopic)@2?relay-protocol=irn&symKey=\(pairingKey.hexString)")
        #expect(relay.subscribed.contains(pairingTopic))
        #expect(relay.urls.allSatisfy(WalletConnectSocketPolicy.allows))
        let chainList = chains.map { "\"\($0)\"" }.joined(separator: ",")
        relay.deliver(topic: pairingTopic, message: try DAppSide.seal(#"{"id":77,"jsonrpc":"2.0","method":"wc_sessionPropose","params":{"proposer":{"publicKey":"\#(dAppKey.publicKey.rawRepresentation.hexString)","metadata":{"name":"Lend","url":"https://lend.example","icons":[]}},"optionalNamespaces":{"eip155":{"chains":[\#(chainList)],"methods":["eth_sendTransaction"],"events":[]}}}}"#, key: pairingKey))
        try await eventually("the proposal") { model.walletConnect.proposals.count == 1 }
        guard case .proposal(let proposal) = try #require(model.walletConnect.current) else { throw CancellationError() }
        #expect(proposal.metadata.name == "Lend")
        #expect(proposal.metadata.host == "lend.example")
        #expect(model.walletConnectChains.contains { $0.chainID == 42793 })
        #expect(model.walletConnectAccounts.map(\.alias) == ["Alice"])
        try await model.walletConnect.approve(proposal, account: account.address, chainID: 42793)
        let approval = try #require(relay.approvals.last)
        let answer = try DAppSide.open(try #require(approval["sessionProposalResponse"] as? String), key: pairingKey)
        let ours = try #require((answer["result"] as? [String: Any])?["responderPublicKey"] as? String)
        let key = try DAppSide.sessionKey(dAppKey, peer: ours)
        let topic = try #require(approval["sessionTopic"] as? String)
        #expect(topic == DAppSide.topic(key))
        let settle = try DAppSide.open(try #require(approval["sessionSettlementRequest"] as? String), key: key)
        let namespace = try #require(((settle["params"] as? [String: Any])?["namespaces"] as? [String: Any])?["eip155"] as? [String: Any])
        #expect(namespace["accounts"] as? [String] == ["eip155:42793:\(alias)"])
        try await eventually("the session") { model.walletConnect.sessions.count == 1 && model.walletConnect.proposals.isEmpty }
        return (topic, key)
    }

    func ask(_ model: WalletViewModel, _ relay: FakeRelay, topic: String, key: Data, id: Int, method: String, params: String) async throws {
        relay.deliver(topic: topic, message: try DAppSide.seal(#"{"id":\#(id),"jsonrpc":"2.0","method":"wc_sessionRequest","params":{"request":{"method":"\#(method)","params":\#(params)},"chainId":"eip155:42793"}}"#, key: key), tag: 1108)
    }

    func answer(_ relay: FakeRelay, topic: String, key: Data, id: Int) async throws -> [String: Any] {
        var found: [String: Any]?
        try await eventually("the answer to \(id)") {
            found = relay.published.filter { $0.topic == topic }.compactMap { try? DAppSide.open($0.message, key: key) }.last { $0["id"] as? Int == id }
            return found != nil
        }
        return found ?? [:]
    }

    func waiting(_ model: WalletViewModel) async throws -> WalletConnectManager.PendingRequest {
        try await eventually("a request") { model.walletConnect.requests.count == 1 }
        guard case .request(let request) = try #require(model.walletConnect.current) else { throw CancellationError() }
        return request
    }

    @Test func pairsAndAnswersWhatNeedsNoDecision() async throws {
        let relay = FakeRelay()
        let model = model(relay)
        let (topic, key) = try await session(model, relay)
        try await ask(model, relay, topic: topic, key: key, id: 1, method: "eth_accounts", params: "[]")
        #expect(try await answer(relay, topic: topic, key: key, id: 1)["result"] as? [String] == [alias])
        try await ask(model, relay, topic: topic, key: key, id: 2, method: "eth_sign", params: #"["\#(alias)","0x00"]"#)
        #expect((try await answer(relay, topic: topic, key: key, id: 2)["error"] as? [String: Any])?["code"] as? Int == 4200)
        try await ask(model, relay, topic: topic, key: key, id: 3, method: "personal_sign", params: #"["0x00","0x\#(String(repeating: "2", count: 40))"]"#)
        #expect((try await answer(relay, topic: topic, key: key, id: 3)["error"] as? [String: Any])?["code"] as? Int == 4100)
        #expect(model.walletConnect.requests.isEmpty)

        let session = try #require(model.walletConnect.sessions.first)
        await model.walletConnect.disconnect(session)
        #expect(model.walletConnect.sessions.isEmpty)
        let delete = try DAppSide.open(try #require(relay.published.last).message, key: key)
        #expect(delete["method"] as? String == "wc_sessionDelete")
    }

    @Test func refusesAProposalForAnotherChain() async throws {
        let relay = FakeRelay()
        let model = model(relay)
        let pairingTopic = DAppSide.topic(pairingKey)
        try await model.walletConnect.pair("wc:\(pairingTopic)@2?relay-protocol=irn&symKey=\(pairingKey.hexString)")
        relay.deliver(topic: pairingTopic, message: try DAppSide.seal(#"{"id":78,"jsonrpc":"2.0","method":"wc_sessionPropose","params":{"proposer":{"publicKey":"\#(dAppKey.publicKey.rawRepresentation.hexString)","metadata":{"name":"Other"}},"requiredNamespaces":{"eip155":{"chains":["eip155:1"],"methods":[],"events":[]}}}}"#, key: pairingKey))
        try await eventually("the proposal") { model.walletConnect.proposals.count == 1 }
        let proposal = try #require(model.walletConnect.proposals.first)
        await #expect(throws: (any Error).self) { try await model.walletConnect.approve(proposal, account: account.address, chainID: 42793) }
        let refusal = try DAppSide.open(try #require(relay.published.last { $0.topic == pairingTopic }).message, key: pairingKey)
        #expect((refusal["error"] as? [String: Any])?["code"] as? Int == 5100)
        #expect(relay.published.last?.tag == 1120)
        try await eventually("the proposal to go") { model.walletConnect.proposals.isEmpty }
    }

    @Test func sendsADAppTransactionAndAnswersTheEVMHash() async throws {
        let relay = FakeRelay()
        let model = model(relay)
        let (topic, key) = try await session(model, relay)
        try await ask(model, relay, topic: topic, key: key, id: 4, method: "eth_sendTransaction",
                      params: #"[{"from":"\#(alias)","to":"0x\#(String(repeating: "3", count: 40))","data":"0xa9059cbb\#(String(repeating: "0", count: 128))","value":"0xe8d4a51000"}]"#)
        let request = try await waiting(model)
        #expect(request.call?.mutez == 1)
        #expect(request.call?.selector == "0xa9059cbb")
        let estimate = try await model.estimateWalletConnect(request)
        let hash = try await model.approveWalletConnect(request, estimate: estimate, passphrase: nil)
        #expect(hash == EVMCall.transactionHash(forOperation: MockChainService.mockEVMCallHash))
        #expect(try await answer(relay, topic: topic, key: key, id: 4)["result"] as? String == hash)
        try await eventually("the request to go") { model.walletConnect.current == nil }
    }

    @Test func signsPersonalMessagesForTheAliasVerifier() async throws {
        let relay = FakeRelay()
        let model = model(relay)
        let (topic, key) = try await session(model, relay)
        try await ask(model, relay, topic: topic, key: key, id: 5, method: "personal_sign", params: #"["0x68656c6c6f20776f726c64","\#(alias)"]"#)
        let request = try await waiting(model)
        #expect(request.messageBytes == Data("hello world".utf8))
        #expect(try model.walletConnectDigest(request).hexString == "d9eba16ed0ecae432b71fe008c98cc872bb4cc214d3220a36f365326cf807d68")
        let signature = try await model.signWalletConnect(request, passphrase: nil)
        // The mock signs a digest as the digest twice: 64 raw bytes, not wrapped once the alias has code.
        #expect(signature == "0x" + String(repeating: "d9eba16ed0ecae432b71fe008c98cc872bb4cc214d3220a36f365326cf807d68", count: 2))
        #expect(try await answer(relay, topic: topic, key: key, id: 5)["result"] as? String == signature)
    }

    @Test func wrapsSignaturesUntilTheAliasExistsAndRefusesTypedDataForAnotherChain() async throws {
        let relay = FakeRelay()
        let model = model(relay, materialized: false)
        let (topic, key) = try await session(model, relay)
        try await ask(model, relay, topic: topic, key: key, id: 6, method: "personal_sign", params: #"["0x01","\#(alias)"]"#)
        let signature = try await model.signWalletConnect(try await waiting(model), passphrase: nil)
        #expect(signature.hasSuffix(String(repeating: "6492", count: 16)))
        #expect(signature.contains(Data("tz1VSUr8wwNhLAzempoch5d6hLRiTh8Cjcjb".utf8).hexString))

        // The library refuses typed data for another chain before it reaches the user.
        let typed = #"{\"types\":{\"EIP712Domain\":[{\"name\":\"chainId\",\"type\":\"uint256\"}],\"M\":[{\"name\":\"x\",\"type\":\"uint256\"}]},\"primaryType\":\"M\",\"domain\":{\"chainId\":1},\"message\":{\"x\":1}}"#
        try await ask(model, relay, topic: topic, key: key, id: 7, method: "eth_signTypedData_v4", params: #"["\#(alias)","\#(typed)"]"#)
        #expect((try await answer(relay, topic: topic, key: key, id: 7)["error"] as? [String: Any])?["code"] as? Int == -32602)

        let good = typed.replacingOccurrences(of: #"\"chainId\":1}"#, with: #"\"chainId\":42793}"#)
        try await ask(model, relay, topic: topic, key: key, id: 8, method: "eth_signTypedData_v4", params: #"["\#(alias)","\#(good)"]"#)
        let request = try await waiting(model)
        #expect(request.kind == .signTypedData && request.primaryType == "M" && request.domainChainId == 42793)
        await model.rejectWalletConnect(request)
        #expect((try await answer(relay, topic: topic, key: key, id: 8)["error"] as? [String: Any])?["code"] as? Int == 4001)
    }
}

/// The connection sheet's check of the account's alias, and its link, for an account and an
/// Etherlink that need not be the selected ones.
@MainActor
struct WalletConnectAliasTests {
    @Test func checksAndLinksTheChosenAccountOnTheChosenEtherlink() async throws {
        let other = Wallet(alias: "Bob", address: Address("tz1KqTpEZ7Yob7QbPE4Hy4Wo8fHG8LhKxZSx"), publicKey: nil, keyKind: .unencrypted)
        let selected = Wallet(alias: "Alice", address: Address("tz1VSUr8wwNhLAzempoch5d6hLRiTh8Cjcjb"), publicKey: nil, keyKind: .unencrypted)
        let store = InMemoryWalletStore()
        try store.add(selected, locator: "unencrypted:edsk3gUfUPyBSfrS9CCgmCiQsTCHGkviBDusMxDJstFtojtc1zcpsh")
        try store.add(other, locator: "unencrypted:edsk3gUfUPyBSfrS9CCgmCiQsTCHGkviBDusMxDJstFtojtc1zcpsh")
        MockChainService.linkedAliases.remove(other.address)
        let model = WalletViewModel(chain: MockChainService(), walletStore: store)
        let chain = try #require(model.walletConnectChains.first { $0.chainID == 42793 })
        let bob = try #require(model.walletConnectAccounts.first { $0.alias == "Bob" })

        #expect(try await model.walletConnectAliasStatus(for: bob, on: chain) == .unlinked(evmAddress: EtherlinkAlias.address(for: other.address)))
        let estimate = try await model.estimateWalletConnectLink(for: bob, on: chain)
        #expect(estimate.fee == Decimal(string: "0.001291"))
        try await model.linkForWalletConnect(bob, on: chain, estimate: estimate, passphrase: nil)
        #expect(try await model.walletConnectAliasStatus(for: bob, on: chain).isLinked)
    }
}
