import CryptoKit
import Foundation
import Testing
@testable import Signet

/// The pure WalletConnect layer. Crypto vectors were made with @noble/curves, @noble/hashes and
/// @noble/ciphers directly (not WalletConnect code); the did:key and JWT with
/// @walletconnect/relay-auth 1.1.0 (MIT).
struct WalletConnectProtocolTests {
    @Test func readsAPairingURI() throws {
        let uri = try WalletConnect.PairingURI("wc:7f6e504bfad60b485450578e05678ed3e8e8c4751d3c6160be17160d63ec90f9@2?relay-protocol=irn&symKey=587d5484ce2a2a6ee3ba1962fdd7e8588e06200c46823bd18fbd67def96ad303&expiryTimestamp=1765360300")
        #expect(uri.topic == "7f6e504bfad60b485450578e05678ed3e8e8c4751d3c6160be17160d63ec90f9")
        #expect(uri.symKey.hexString == "587d5484ce2a2a6ee3ba1962fdd7e8588e06200c46823bd18fbd67def96ad303")
        #expect(uri.relayProtocol == "irn")
        #expect(uri.expiry == Date(timeIntervalSince1970: 1765360300))

        // Wrapped in a link, and with the Android-style prefix.
        let wrapped = try WalletConnect.PairingURI("https://example.org/wc?uri=wc%3A7f6e504bfad60b485450578e05678ed3e8e8c4751d3c6160be17160d63ec90f9%402%3FsymKey%3D587d5484ce2a2a6ee3ba1962fdd7e8588e06200c46823bd18fbd67def96ad303")
        #expect(wrapped.topic == uri.topic)
        #expect(try WalletConnect.PairingURI("wc://7f6e504bfad60b485450578e05678ed3e8e8c4751d3c6160be17160d63ec90f9@2?symKey=587d5484ce2a2a6ee3ba1962fdd7e8588e06200c46823bd18fbd67def96ad303").symKey == uri.symKey)
    }

    @Test func refusesWhatIsNotAPairingURI() {
        #expect(throws: WalletConnect.Failure.oldVersion) { try WalletConnect.PairingURI("wc:8a5e5bdc-a0e4-4702-ba63-8f1a5655744f@1?bridge=https%3A%2F%2Fbridge.walletconnect.org&key=41791102999c339c844880b23950704cc43aa840f3739e365323cda4dfa89e7a") }
        #expect(throws: WalletConnect.Failure.notAPairingURI) { try WalletConnect.PairingURI("wc:7f6e504bfad60b485450578e05678ed3e8e8c4751d3c6160be17160d63ec90f9@2?relay-protocol=irn") }
        #expect(throws: WalletConnect.Failure.notAPairingURI) { try WalletConnect.PairingURI("tz1VSUr8wwNhLAzempoch5d6hLRiTh8Cjcjb") }
        #expect(!WalletConnect.PairingURI.looksLike("signet://?type=tzip10&data=abc"))
    }

    @Test func scanQRCodeKnowsAWalletConnectCode() {
        let uri = "wc:7f6e504bfad60b485450578e05678ed3e8e8c4751d3c6160be17160d63ec90f9@2?relay-protocol=irn&symKey=587d5484ce2a2a6ee3ba1962fdd7e8588e06200c46823bd18fbd67def96ad303"
        #expect(QRPayload.classify(uri) == .walletConnect(uri))
        #expect(QRPayload.classify("tz1VSUr8wwNhLAzempoch5d6hLRiTh8Cjcjb") == .address(Address("tz1VSUr8wwNhLAzempoch5d6hLRiTh8Cjcjb")))
    }

    @Test func derivesTheSessionKeyAndTopicAsNobleDoes() throws {
        let a = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: Data(repeating: 0x11, count: 32))
        let b = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: Data(repeating: 0x22, count: 32))
        #expect(a.publicKey.rawRepresentation.hexString == "7b4e909bbe7ffe44c465a220037d608ee35897d31ef972f07f74892cb0f73f13")
        #expect(b.publicKey.rawRepresentation.hexString == "0faa684ed28867b97f4a6a2dee5df8ce974e76b7018e3f22a1c4cf2678570f20")
        let key = try WalletConnect.sessionKey(privateKey: a, peerPublicKey: b.publicKey.rawRepresentation.hexString)
        #expect(key.hexString == "dc5774cb6f12055709d3faed4fbe6b36f192c9a610a9fa0ad748c9f89975083f")
        #expect(try WalletConnect.sessionKey(privateKey: b, peerPublicKey: a.publicKey.rawRepresentation.hexString) == key)
        #expect(WalletConnect.topic(for: key) == "b2bfbfd11c76cffd30bfd6c29163d24eeb5612ad7280ef7fea544d406a81f084")
    }

    @Test func sealsAndOpensEnvelopes() throws {
        let key = try #require(Data(hex: "dc5774cb6f12055709d3faed4fbe6b36f192c9a610a9fa0ad748c9f89975083f"))
        let message = Data(#"{"id":1,"jsonrpc":"2.0","result":true}"#.utf8)
        let sealed = try WalletConnect.seal(message, symKey: key, iv: Data(hex: "000102030405060708090a0b"))
        #expect(sealed == "AAABAgMEBQYHCAkKC/zfm7WIw5iWzJ6IIJ1DVul16tV/66Aor95Yf+REOQbyvNRgUczGZ+rNbUBti7kDU4g6Veb2Fw==")
        #expect(try WalletConnect.open(sealed, symKey: key) == message)
        #expect(try WalletConnect.open(try WalletConnect.seal(message, symKey: key), symKey: key) == message)
        #expect(throws: WalletConnect.Failure.cannotDecrypt) { try WalletConnect.open(sealed, symKey: Data(repeating: 1, count: 32)) }
        #expect(throws: WalletConnect.Failure.badEnvelope) { try WalletConnect.open("AAEC", symKey: key) }
    }

    @Test func signsTheRelayTokenAsRelayAuthDoes() throws {
        let key = try Curve25519.Signing.PrivateKey(rawRepresentation: Data(repeating: 0x33, count: 32))
        #expect(WalletConnect.didKey(publicKey: key.publicKey.rawRepresentation) == "did:key:z6Mkg49NtQR2LyYRDCQFK4w1VVHqhypZSSRo7HsyuN7SV7v5")
        let token = WalletConnect.relayToken(key: key, subject: String(repeating: "ab", count: 32), issuedAt: 1765360000)
        let reference = "eyJhbGciOiJFZERTQSIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJkaWQ6a2V5Ono2TWtnNDlOdFFSMkx5WVJEQ1FGSzR3MVZWSHFoeXBaU1NSbzdIc3l1TjdTVjd2NSIsInN1YiI6ImFiYWJhYmFiYWJhYmFiYWJhYmFiYWJhYmFiYWJhYmFiYWJhYmFiYWJhYmFiYWJhYmFiYWJhYmFiYWJhYmFiYWIiLCJhdWQiOiJ3c3M6Ly9yZWxheS53YWxsZXRjb25uZWN0Lm9yZyIsImlhdCI6MTc2NTM2MDAwMCwiZXhwIjoxNzY1NDQ2NDAwfQ.HG6IePmCnFEdPrUl3GRrVhCR2EOeO6ERdVBHvCmsx5kh3poVZXVF4nVy3KChggEefeiCF2xy8YUvneebPgWCAQ"
        let parts = token.split(separator: ".")
        let referenceParts = reference.split(separator: ".")
        #expect(parts[0] == referenceParts[0] && parts[1] == referenceParts[1])
        // CryptoKit's Ed25519 signatures are randomised, so check ours verifies, and that the
        // reference's (deterministic) one verifies against the same input.
        let input = Data((parts[0] + "." + parts[1]).utf8)
        #expect(key.publicKey.isValidSignature(try #require(Self.base64URL(String(parts[2]))), for: input))
        #expect(key.publicKey.isValidSignature(try #require(Self.base64URL(String(referenceParts[2]))), for: input))
    }

    @Test func keepsLargeRPCIdsExact() throws {
        let data = Data(#"{"id":1765360000123456789,"jsonrpc":"2.0","method":"irn_subscription","params":{"id":"abc","data":{"topic":"t","message":"m","tag":1100}}}"#.utf8)
        let message = try WalletConnect.RPC.parse(data)
        #expect(message.id == 1765360000123456789)
        guard case .request(_, let method, let params) = message else { Issue.record("not a request"); return }
        #expect(method == "irn_subscription")
        #expect(params["data"]?["tag"]?.intValue == 1100)
        let reply = WalletConnect.RPC.result(id: message.id, result: .bool(true))
        #expect(String(decoding: reply.data, as: UTF8.self) == #"{"id":1765360000123456789,"jsonrpc":"2.0","result":true}"#)
        #expect(try WalletConnect.RPC.parse(reply.data) == reply)
        let error = WalletConnect.RPC.error(id: 7, code: 5000, message: "User rejected.")
        #expect(try WalletConnect.RPC.parse(error.data) == error)
    }

    static func base64URL(_ text: String) -> Data? {
        var base64 = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while base64.count % 4 != 0 { base64 += "=" }
        return Data(base64Encoded: base64)
    }
}

struct WalletConnectProposalTests {
    static func proposal(required: String = "{}", optional: String) throws -> WalletConnect.Proposal {
        let json = #"{"proposer":{"publicKey":"0faa684ed28867b97f4a6a2dee5df8ce974e76b7018e3f22a1c4cf2678570f20","metadata":{"name":"Swap","description":"A swap","url":"https://swap.example","icons":["https://swap.example/i.png","http://insecure/i.png"]}},"requiredNamespaces":\#(required),"optionalNamespaces":\#(optional),"relays":[{"protocol":"irn"}],"expiryTimestamp":1765360300}"#
        let params = JSONValue(exact: try JSONSerialization.jsonObject(with: Data(json.utf8)))
        return try WalletConnect.Proposal(id: 42, pairingTopic: "p", params: params)
    }

    let alias = "0x2028d180aaaaaaaaaaaaaaaaaaaaaaaaaaaae271"

    @Test func approvesTheEtherlinkChainsADAppOffers() throws {
        let proposal = try Self.proposal(optional: #"{"eip155":{"chains":["eip155:1","eip155:42793","eip155:8453"],"methods":["eth_sendTransaction","personal_sign","wallet_addEthereumChain"],"events":["chainChanged","accountsChanged"]}}"#)
        #expect(proposal.metadata.name == "Swap")
        #expect(proposal.metadata.icons == ["https://swap.example/i.png"])
        #expect(proposal.metadata.host == "swap.example")
        #expect(proposal.requestedEVMChains == [1, 42793, 8453])
        let approval = try proposal.approval(account: alias, offeredChains: [42793]).get()
        #expect(approval.chains == [42793])
        #expect(approval.namespaces["eip155"]?["accounts"] == .array([.string("eip155:42793:\(alias)")]))
        #expect(approval.methods.contains("eth_sendTransaction"))
        #expect(!approval.methods.contains("wallet_addEthereumChain"))
    }

    @Test func readsChainKeyedNamespacesAndListsRequiredMethods() throws {
        let proposal = try Self.proposal(required: #"{"eip155:42793":{"methods":["eth_signTransaction"],"events":["message"]}}"#, optional: "{}")
        let approval = try proposal.approval(account: alias, offeredChains: [42793]).get()
        #expect(approval.chains == [42793])
        #expect(approval.methods.contains("eth_signTransaction"))
        #expect(approval.events.contains("message"))
    }

    @Test func refusesChainsAndNamespacesItCannotServe() throws {
        let mainnetOnly = try Self.proposal(required: #"{"eip155":{"chains":["eip155:1"],"methods":[],"events":[]}}"#, optional: #"{"eip155":{"chains":["eip155:42793"]}}"#)
        #expect(mainnetOnly.approval(account: alias, offeredChains: [42793]) == .failure(.unsupportedChains))
        let noEtherlink = try Self.proposal(optional: #"{"eip155":{"chains":["eip155:1"]}}"#)
        #expect(noEtherlink.approval(account: alias, offeredChains: [42793]) == .failure(.unsupportedChains))
        let solana = try Self.proposal(required: #"{"solana":{"chains":["solana:5eykt4UsFv8P8NJdTREpY1vzqKqZKvdp"]}}"#, optional: "{}")
        #expect(solana.approval(account: alias, offeredChains: [42793]) == .failure(.unsupportedNamespace))
    }

    @Test func readsEVMRequests() throws {
        let send = try EVMRequest(method: "eth_sendTransaction", params: .array([.object([
            "from": .string("0xAA3A2D247BE465AF15F8E08BEB9C20DCF0166FE2"), "to": .string("0xd3f1a2b4c5d6e7f8091a2b3c4d5e6f7081928374"),
            "data": .string("0xa9059cbb"), "value": .string("0xde0b6b3a7640000"),
        ])]))
        guard case .sendTransaction(let call, let from) = send else { Issue.record("not a send"); return }
        #expect(call.mutez == 1_000_000)
        #expect(call.selector == "0xa9059cbb")
        #expect(from == "0xaa3a2d247be465af15f8e08beb9c20dcf0166fe2")

        #expect(try EVMRequest(method: "personal_sign", params: .array([.string("0x48656c6c6f"), .string("0xAB")])) == .personalSign(Data("Hello".utf8), address: "0xab"))
        let swapped = try EVMRequest(method: "personal_sign", params: .array([.string(alias), .string("Hello")]))
        #expect(swapped == .personalSign(Data("Hello".utf8), address: alias))
        #expect(try EVMRequest(method: "wallet_switchEthereumChain", params: .array([.object(["chainId": .string("0xa729")])])) == .switchChain(42793))
        #expect(try EVMRequest(method: "eth_sign", params: .array([])) == .unsupported("eth_sign"))
        #expect(throws: WalletConnect.ErrorReply.self) { try EVMRequest(method: "eth_sendTransaction", params: .array([.object(["data": .string("0x6080")])])) }
        #expect(throws: WalletConnect.ErrorReply.self) {
            try EVMRequest(method: "eth_sendTransaction", params: .array([.object(["to": .string(alias), "value": .string("0x1")])]))
        }
    }
}

/// A relay that records what the wallet publishes; the test plays the dApp.
final class FakeWalletConnectTransport: WalletConnectTransport, @unchecked Sendable {
    struct Published: Equatable { let topic: String; let message: String; let tag: Int }
    struct Approval: Equatable { let pairingTopic: String; let sessionTopic: String; let proposalResponse: String; let settlement: String }

    let deliveries: AsyncStream<WalletConnectDelivery>
    private let continuation: AsyncStream<WalletConnectDelivery>.Continuation
    private let lock = NSLock()
    private var _published: [Published] = []
    private var _subscribed: [String] = []
    private var _approvals: [Approval] = []
    var published: [Published] { lock.withLock { _published } }
    var subscribed: [String] { lock.withLock { _subscribed } }
    var approvals: [Approval] { lock.withLock { _approvals } }

    init() { (deliveries, continuation) = AsyncStream.makeStream() }

    func start(topics: [String]) async { lock.withLock { _subscribed += topics } }
    func stop() async {}
    func subscribe(_ topic: String) async throws { lock.withLock { _subscribed.append(topic) } }
    func unsubscribe(_ topic: String) async {}
    func publish(topic: String, message: String, tag: Int, ttl: Int, prompt: Bool) async throws {
        lock.withLock { _published.append(Published(topic: topic, message: message, tag: tag)) }
    }
    func approveSession(pairingTopic: String, sessionTopic: String, proposalResponse: String, settlement: String) async throws {
        lock.withLock { _approvals.append(Approval(pairingTopic: pairingTopic, sessionTopic: sessionTopic, proposalResponse: proposalResponse, settlement: settlement)) }
    }
}

@MainActor
struct WalletConnectManagerTests {
    let pairingKey = Data(repeating: 0x5a, count: 32)
    let dAppKey = Curve25519.KeyAgreement.PrivateKey()
    let account = Address("tz1VSUr8wwNhLAzempoch5d6hLRiTh8Cjcjb")

    var pairingTopic: String { WalletConnect.topic(for: pairingKey) }
    var uri: String { "wc:\(pairingTopic)@2?relay-protocol=irn&symKey=\(pairingKey.hexString)" }

    func deliver(_ manager: WalletConnectManager, _ message: WalletConnect.RPC, topic: String, key: Data) async throws {
        await manager.handle(WalletConnectDelivery(topic: topic, message: try WalletConnect.seal(message.data, symKey: key), tag: 0))
    }

    func proposal(id: Int64 = 1001, chains: [String] = ["eip155:42793", "eip155:1"]) -> WalletConnect.RPC {
        .request(id: id, method: "wc_sessionPropose", params: .object([
            "proposer": .object(["publicKey": .string(dAppKey.publicKey.rawRepresentation.hexString),
                                 "metadata": .object(["name": .string("Swap"), "url": .string("https://swap.example")])]),
            "requiredNamespaces": .object([:]),
            "optionalNamespaces": .object(["eip155": .object(["chains": .array(chains.map(JSONValue.string)), "methods": .array([.string("eth_sendTransaction")])])]),
            "relays": .array([.object(["protocol": .string("irn")])]),
        ]))
    }

    /// Pairs, receives the proposal, approves it; returns the session key the dApp derives.
    func connect(_ manager: WalletConnectManager, _ transport: FakeWalletConnectTransport) async throws -> (topic: String, key: Data) {
        try await manager.pair(uri)
        #expect(transport.subscribed.contains(pairingTopic))
        try await deliver(manager, proposal(), topic: pairingTopic, key: pairingKey)
        let waiting = try #require(manager.proposals.first)
        #expect(waiting.metadata.name == "Swap")
        try await manager.approve(waiting, account: account, chainID: 42793)
        #expect(manager.proposals.isEmpty)

        let approval = try #require(transport.approvals.first)
        #expect(approval.pairingTopic == pairingTopic)
        let response = try WalletConnect.RPC.parse(try WalletConnect.open(approval.proposalResponse, symKey: pairingKey))
        guard case .result(1001, let result) = response, let walletKey = result["responderPublicKey"]?.stringValue else {
            Issue.record("bad proposal response \(response)")
            throw WalletConnect.Failure.badMessage
        }
        let sessionKey = try WalletConnect.sessionKey(privateKey: dAppKey, peerPublicKey: walletKey)
        #expect(WalletConnect.topic(for: sessionKey) == approval.sessionTopic)
        let settle = try WalletConnect.RPC.parse(try WalletConnect.open(approval.settlement, symKey: sessionKey))
        guard case .request(let settleID, "wc_sessionSettle", let params) = settle else { Issue.record("no settlement"); throw WalletConnect.Failure.badMessage }
        let alias = EtherlinkAlias.address(for: account)
        #expect(params["namespaces"]?["eip155"]?["accounts"] == .array([.string("eip155:42793:\(alias)")]))
        #expect(params["controller"]?["metadata"]?["name"]?.stringValue == "Signet")
        #expect(manager.sessions.first?.acknowledged == false)
        try await deliver(manager, .result(id: settleID, result: .bool(true)), topic: approval.sessionTopic, key: sessionKey)
        #expect(manager.sessions.first?.acknowledged == true)
        return (approval.sessionTopic, sessionKey)
    }

    func reply(_ transport: FakeWalletConnectTransport, topic: String, key: Data) throws -> WalletConnect.RPC {
        let last = try #require(transport.published.last { $0.topic == topic })
        return try WalletConnect.RPC.parse(try WalletConnect.open(last.message, symKey: key))
    }

    func sessionRequest(_ id: Int64, _ method: String, _ params: JSONValue, chain: String = "eip155:42793") -> WalletConnect.RPC {
        .request(id: id, method: "wc_sessionRequest", params: .object(["request": .object(["method": .string(method), "params": params]), "chainId": .string(chain)]))
    }

    @Test func pairsApprovesAndAnswersRequests() async throws {
        let transport = FakeWalletConnectTransport()
        let store = InMemoryWalletConnectStore()
        let manager = WalletConnectManager(store: store, transport: { _ in transport })
        let (topic, key) = try await connect(manager, transport)
        let alias = EtherlinkAlias.address(for: account)

        try await deliver(manager, sessionRequest(1, "eth_chainId", .array([])), topic: topic, key: key)
        #expect(try reply(transport, topic: topic, key: key) == .result(id: 1, result: .string("0xa729")))
        try await deliver(manager, sessionRequest(2, "eth_accounts", .array([])), topic: topic, key: key)
        #expect(try reply(transport, topic: topic, key: key) == .result(id: 2, result: .array([.string(alias)])))
        #expect(transport.published.last?.tag == 1109)

        // A chain outside the session, another account, an unknown method.
        try await deliver(manager, sessionRequest(3, "eth_chainId", .array([]), chain: "eip155:1"), topic: topic, key: key)
        guard case .error(3, 4902, _) = try reply(transport, topic: topic, key: key) else { Issue.record("chain not refused"); return }
        try await deliver(manager, sessionRequest(4, "personal_sign", .array([.string("0x01"), .string("0x" + String(repeating: "1", count: 40))])), topic: topic, key: key)
        guard case .error(4, 4100, _) = try reply(transport, topic: topic, key: key) else { Issue.record("other account not refused"); return }
        try await deliver(manager, sessionRequest(5, "eth_sign", .array([])), topic: topic, key: key)
        guard case .error(5, 4200, _) = try reply(transport, topic: topic, key: key) else { Issue.record("eth_sign not refused"); return }
        #expect(manager.requests.isEmpty)

        // A transaction waits for the user, and the answer goes back with its id.
        try await deliver(manager, sessionRequest(6, "eth_sendTransaction", .array([.object([
            "from": .string(alias), "to": .string("0x" + String(repeating: "2", count: 40)), "value": .string("0xde0b6b3a7640000"),
        ])])), topic: topic, key: key)
        let waiting = try #require(manager.requests.first)
        guard case .sendTransaction(let call, _) = waiting.request else { Issue.record("not a send"); return }
        #expect(call.mutez == 1_000_000)
        #expect(waiting.peer.name == "Swap")
        await manager.respond(waiting, with: .success(.string("0xabc")))
        #expect(manager.requests.isEmpty)
        #expect(try reply(transport, topic: topic, key: key) == .result(id: 6, result: .string("0xabc")))

        // The same delivery twice is handled once.
        let duplicate = WalletConnectDelivery(topic: topic, message: try WalletConnect.seal(sessionRequest(7, "eth_sendTransaction", .array([.object([
            "to": .string("0x" + String(repeating: "2", count: 40)),
        ])])).data, symKey: key), tag: 1108)
        await manager.handle(duplicate)
        await manager.handle(duplicate)
        #expect(manager.requests.count == 1)

        // Saved, and read back by a new manager.
        let reloaded = WalletConnectManager(store: store, transport: { _ in transport })
        #expect(reloaded.sessions.map(\.topic) == [topic])
        #expect(store.load()?.sessions.first?.alias == alias)

        // The dApp disconnects.
        try await deliver(manager, .request(id: 8, method: "wc_sessionDelete", params: .object(["code": .number(6000), "message": .string("bye")])), topic: topic, key: key)
        #expect(manager.sessions.isEmpty)
        #expect(manager.requests.isEmpty)
    }

    @Test func refusesProposalsItCannotServeAndDisconnects() async throws {
        let transport = FakeWalletConnectTransport()
        let manager = WalletConnectManager(store: InMemoryWalletConnectStore(), transport: { _ in transport })
        try await manager.pair(uri)
        try await deliver(manager, proposal(id: 2002, chains: ["eip155:1"]), topic: pairingTopic, key: pairingKey)
        let proposal = try #require(manager.proposals.first)
        await #expect(throws: WalletConnect.ErrorReply.unsupportedChains) { try await manager.approve(proposal, account: account, chainID: 42793) }
        #expect(manager.proposals.isEmpty)
        #expect(try reply(transport, topic: pairingTopic, key: pairingKey) == .error(id: 2002, code: 5100, message: "Unsupported chains."))
        #expect(transport.published.last?.tag == 1120)

        try await deliver(manager, self.proposal(id: 2003), topic: pairingTopic, key: pairingKey)
        let second = try #require(manager.proposals.first)
        await manager.reject(second)
        #expect(try reply(transport, topic: pairingTopic, key: pairingKey) == .error(id: 2003, code: 5000, message: "User rejected."))

        try await deliver(manager, self.proposal(id: 2004), topic: pairingTopic, key: pairingKey)
        try await manager.approve(try #require(manager.proposals.first), account: account, chainID: 42793)
        let session = try #require(manager.sessions.first)
        await manager.disconnect(session)
        #expect(manager.sessions.isEmpty)
        let deleted = try WalletConnect.RPC.parse(try WalletConnect.open(try #require(transport.published.last).message, symKey: try #require(Data(hex: session.symKey))))
        guard case .request(_, "wc_sessionDelete", let params) = deleted else { Issue.record("no delete"); return }
        #expect(params["code"]?.intValue == 6000)
    }

    @Test func refusesAnExpiredCodeAndWorksWithoutAProjectID() async throws {
        let manager = WalletConnectManager(store: InMemoryWalletConnectStore(), transport: { _ in nil })
        #expect(!manager.isConfigured)
        await #expect(throws: WalletConnectRelayError.noProjectID) { try await manager.pair(uri) }
        let configured = WalletConnectManager(store: InMemoryWalletConnectStore(), transport: { _ in FakeWalletConnectTransport() })
        await #expect(throws: WalletConnect.Failure.expired) { try await configured.pair(uri + "&expiryTimestamp=1000") }
    }
}

/// The model's side: carrying out what a session asks for, on the mock chain.
@MainActor
struct WalletConnectModelTests {
    let pairingKey = Data(repeating: 0x6b, count: 32)
    let dAppKey = Curve25519.KeyAgreement.PrivateKey()
    let account = Wallet(alias: "Alice", address: Address("tz1VSUr8wwNhLAzempoch5d6hLRiTh8Cjcjb"), publicKey: "edpkuBknW28nW72KG6RoHtYW7p12T6GKc7nAbwYX5m8Wd9sDVC9yav", keyKind: .unencrypted)

    func model(_ transport: FakeWalletConnectTransport, materialized: Bool) -> WalletViewModel {
        let store = InMemoryWalletStore()
        try? store.add(account, locator: "unencrypted:edsk3gUfUPyBSfrS9CCgmCiQsTCHGkviBDusMxDJstFtojtc1zcpsh")
        let model = WalletViewModel(chain: MockChainService(), walletStore: store,
                                    walletConnectFactory: { _ in WalletConnectManager(store: InMemoryWalletConnectStore(), transport: { _ in transport }) })
        model.evmCodeReader = { _, _ in materialized ? "0xef0100ff00000000000000000000000000000000ffff08" : "0x" }
        return model
    }

    /// Pairs and approves on Etherlink mainnet; returns the session topic and key as the dApp has them.
    func session(_ model: WalletViewModel, _ transport: FakeWalletConnectTransport) async throws -> (String, Data) {
        let topic = WalletConnect.topic(for: pairingKey)
        try await model.walletConnect.pair("wc:\(topic)@2?relay-protocol=irn&symKey=\(pairingKey.hexString)")
        let proposal = WalletConnect.RPC.request(id: 77, method: "wc_sessionPropose", params: .object([
            "proposer": .object(["publicKey": .string(dAppKey.publicKey.rawRepresentation.hexString), "metadata": .object(["name": .string("Lend")])]),
            "optionalNamespaces": .object(["eip155": .object(["chains": .array([.string("eip155:42793")])])]),
        ]))
        await model.walletConnect.handle(WalletConnectDelivery(topic: topic, message: try WalletConnect.seal(proposal.data, symKey: pairingKey), tag: 1100))
        #expect(model.walletConnectChains.contains { $0.chainID == 42793 })
        #expect(model.walletConnectAccounts.map(\.alias) == ["Alice"])
        guard case .proposal(let waiting) = try #require(model.walletConnect.current) else { Issue.record("no proposal"); throw WalletConnect.Failure.badMessage }
        try await model.walletConnect.approve(waiting, account: account.address, chainID: 42793)
        let approval = try #require(transport.approvals.last)
        let response = try WalletConnect.RPC.parse(try WalletConnect.open(approval.proposalResponse, symKey: pairingKey))
        guard case .result(_, let result) = response, let key = result["responderPublicKey"]?.stringValue else { throw WalletConnect.Failure.badMessage }
        return (approval.sessionTopic, try WalletConnect.sessionKey(privateKey: dAppKey, peerPublicKey: key))
    }

    func ask(_ model: WalletViewModel, topic: String, key: Data, id: Int64, method: String, params: JSONValue) async throws -> WalletConnectManager.PendingRequest {
        let message = WalletConnect.RPC.request(id: id, method: "wc_sessionRequest", params: .object([
            "request": .object(["method": .string(method), "params": params]), "chainId": .string("eip155:42793"),
        ]))
        await model.walletConnect.handle(WalletConnectDelivery(topic: topic, message: try WalletConnect.seal(message.data, symKey: key), tag: 1108))
        guard case .request(let request) = try #require(model.walletConnect.current) else { Issue.record("no request"); throw WalletConnect.Failure.badMessage }
        return request
    }

    func answer(_ transport: FakeWalletConnectTransport, topic: String, key: Data) throws -> WalletConnect.RPC {
        try WalletConnect.RPC.parse(try WalletConnect.open(try #require(transport.published.last { $0.topic == topic }).message, symKey: key))
    }

    @Test func sendsADAppTransactionAndAnswersTheEVMHash() async throws {
        let transport = FakeWalletConnectTransport()
        let model = model(transport, materialized: true)
        let (topic, key) = try await session(model, transport)
        let alias = EtherlinkAlias.address(for: account.address)
        let request = try await ask(model, topic: topic, key: key, id: 1, method: "eth_sendTransaction", params: .array([.object([
            "from": .string(alias), "to": .string("0x" + String(repeating: "3", count: 40)), "data": .string("0xa9059cbb" + String(repeating: "0", count: 128)), "value": .string("0x0"),
        ])]))
        let estimate = try await model.estimateWalletConnect(request)
        #expect(estimate.fee == Decimal(string: "0.0013"))
        let hash = try await model.approveWalletConnect(request, estimate: estimate, passphrase: nil)
        #expect(hash == EVMCall.transactionHash(forOperation: MockChainService.mockEVMCallHash))
        #expect(try answer(transport, topic: topic, key: key) == .result(id: 1, result: .string(hash)))
        #expect(model.walletConnect.current == nil)
    }

    @Test func signsPersonalMessagesForTheAliasVerifier() async throws {
        let transport = FakeWalletConnectTransport()
        let model = model(transport, materialized: true)
        let (topic, key) = try await session(model, transport)
        let alias = EtherlinkAlias.address(for: account.address)
        let request = try await ask(model, topic: topic, key: key, id: 2, method: "personal_sign", params: .array([.string("0x68656c6c6f20776f726c64"), .string(alias)]))
        #expect(try model.walletConnectDigest(request).hexString == "d9eba16ed0ecae432b71fe008c98cc872bb4cc214d3220a36f365326cf807d68")
        let signature = try await model.signWalletConnect(request, passphrase: nil)
        // The mock signs a digest as the digest twice: 64 raw bytes, no wrapping once materialized.
        #expect(signature == "0x" + String(repeating: "d9eba16ed0ecae432b71fe008c98cc872bb4cc214d3220a36f365326cf807d68", count: 2))
        #expect(try answer(transport, topic: topic, key: key) == .result(id: 2, result: .string(signature)))
    }

    @Test func wrapsSignaturesUntilTheAliasExistsAndChecksTypedDataChains() async throws {
        let transport = FakeWalletConnectTransport()
        let model = model(transport, materialized: false)
        let (topic, key) = try await session(model, transport)
        let alias = EtherlinkAlias.address(for: account.address)
        let request = try await ask(model, topic: topic, key: key, id: 3, method: "personal_sign", params: .array([.string("0x01"), .string(alias)]))
        let signature = try await model.signWalletConnect(request, passphrase: nil)
        #expect(signature.hasSuffix(String(repeating: "6492", count: 16)))
        #expect(signature.contains(Data("tz1VSUr8wwNhLAzempoch5d6hLRiTh8Cjcjb".utf8).hexString))

        let typed = #"{"types":{"EIP712Domain":[{"name":"chainId","type":"uint256"}],"M":[{"name":"x","type":"uint256"}]},"primaryType":"M","domain":{"chainId":1},"message":{"x":1}}"#
        let wrongChain = try await ask(model, topic: topic, key: key, id: 4, method: "eth_signTypedData_v4", params: .array([.string(alias), .string(typed)]))
        #expect(throws: WalletConnectError.wrongChain(1, expected: 42793)) { try model.walletConnectDigest(wrongChain) }
        await model.rejectWalletConnect(wrongChain)
        guard case .error(4, 4001, _) = try answer(transport, topic: topic, key: key) else { Issue.record("not rejected"); return }
    }
}
