import CryptoKit
import Foundation

/// The wallet side of WalletConnect v2 ("Sign" protocol), written from the published protocol
/// rather than Reown's SDK, whose licence does not suit an MIT app (decided 10 December 2026).
/// Everything here is pure: the pairing URI, the keys and topics, the encrypted envelopes, the
/// relay's login token, JSON-RPC messages, and the session-proposal rules. The relay socket is
/// `WalletConnectRelay`, the engine `WalletConnectManager`.
///
/// How a session comes about: the dApp shows `wc:<topic>@2?symKey=…`; we subscribe to that
/// pairing topic and the relay hands us the dApp's `wc_sessionPropose`, sealed with the pairing
/// key. To approve we make an X25519 key pair; the session key is HKDF-SHA256 of the shared
/// secret with the proposer's key, the session topic its SHA-256. We answer the proposal (our
/// public key) on the pairing topic and send `wc_sessionSettle` (accounts, methods, expiry) on
/// the session topic, both in one `wc_approveSession` relay call; requests then arrive on the
/// session topic as `wc_sessionRequest`.
enum WalletConnect {
    static let relayURL = URL(string: "wss://relay.walletconnect.org")!

    /// Session lifetime we grant: 7 days, as the reference wallets do.
    static let sessionLifetime: TimeInterval = 7 * 24 * 3600

    /// Relay tags and lifetimes (seconds) of what a wallet publishes (`wc_session*`).
    enum Publish {
        case proposeReject, settle, requestResponse, event, delete, deleteResponse, pingResponse, extend, update, genericResponse

        var tag: Int {
            switch self {
            case .proposeReject: 1120
            case .settle: 1102
            case .update: 1104
            case .extend: 1106
            case .requestResponse: 1109
            case .event: 1110
            case .delete: 1112
            case .deleteResponse: 1113
            case .pingResponse: 1115
            case .genericResponse: 0
            }
        }

        var ttl: Int {
            switch self {
            case .proposeReject, .settle, .event: 300
            case .requestResponse: 900
            case .delete, .deleteResponse, .pingResponse, .extend, .update: 86_400
            case .genericResponse: 300
            }
        }
    }

    enum Failure: Error, Equatable, LocalizedError {
        case notAPairingURI
        case oldVersion
        case expired
        case badEnvelope
        case cannotDecrypt
        case badMessage
        case badKey

        var errorDescription: String? {
            switch self {
            case .notAPairingURI: "This is not a WalletConnect code. Copy the code that starts with wc: from the dApp's connect window."
            case .oldVersion: "This WalletConnect code is for version 1, which no longer works. Reload the dApp and try again."
            case .expired: "This WalletConnect code has expired. Ask the dApp for a new one."
            case .badEnvelope, .cannotDecrypt, .badMessage, .badKey: "The dApp sent a WalletConnect message Signet could not read."
            }
        }
    }

    // MARK: Pairing URI

    /// `wc:<topic>@2?relay-protocol=irn&symKey=<hex>[&expiryTimestamp=<s>][&methods=…]`, also with
    /// `wc://`, or wrapped in a link (`signet://wc?uri=…`, `https://…?uri=wc%3A…`).
    struct PairingURI: Sendable, Equatable {
        let topic: String
        let symKey: Data
        let relayProtocol: String
        let expiry: Date?

        init(_ text: String) throws(Failure) {
            var string = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !string.lowercased().hasPrefix("wc:"),
               let components = URLComponents(string: string),
               let inner = components.queryItems?.first(where: { $0.name == "uri" })?.value,
               inner.lowercased().hasPrefix("wc:") {
                string = inner
            }
            guard string.lowercased().hasPrefix("wc:") else { throw .notAPairingURI }
            string.removeFirst(3)
            if string.hasPrefix("//") { string.removeFirst(2) }
            let parts = string.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
            let path = parts[0].split(separator: "@")
            guard path.count == 2 else { throw .notAPairingURI }
            guard path[1] == "2" else { throw .oldVersion }
            let topic = path[0].lowercased()
            guard topic.count == 64, topic.allSatisfy(\.isHexDigit) else { throw .notAPairingURI }
            var query: [String: String] = [:]
            if parts.count == 2 {
                for item in URLComponents(string: "x:?" + parts[1])?.queryItems ?? [] { query[item.name] = item.value }
            }
            guard let keyHex = query["symKey"], let key = Data(hex: keyHex), key.count == 32 else { throw .notAPairingURI }
            self.topic = topic
            self.symKey = key
            self.relayProtocol = query["relay-protocol"] ?? "irn"
            self.expiry = query["expiryTimestamp"].flatMap(TimeInterval.init).map(Date.init(timeIntervalSince1970:))
        }

        /// A quick look, for routing scanned or pasted text.
        static func looksLike(_ text: String) -> Bool { (try? PairingURI(text)) != nil }
    }

    // MARK: Keys, topics and envelopes

    /// A topic is the SHA-256 of its symmetric key, in hex.
    static func topic(for symKey: Data) -> String { SHA256.hash(data: symKey).hex }

    /// The session key both sides compute: HKDF-SHA256 (no salt, no info) of the X25519 secret.
    static func sessionKey(privateKey: Curve25519.KeyAgreement.PrivateKey, peerPublicKey hex: String) throws(Failure) -> Data {
        guard let raw = Data(hex: hex), raw.count == 32,
              let peer = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: raw),
              let shared = try? privateKey.sharedSecretFromKeyAgreement(with: peer)
        else { throw .badKey }
        let key = shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data(), sharedInfo: Data(), outputByteCount: 32)
        return key.withUnsafeBytes { Data($0) }
    }

    /// A type 0 envelope: `0x00 ‖ iv ‖ ChaCha20-Poly1305(message)`, base64.
    static func seal(_ message: Data, symKey: Data, iv: Data? = nil) throws(Failure) -> String {
        do {
            let nonce = try ChaChaPoly.Nonce(data: iv ?? Data((0..<12).map { _ in UInt8.random(in: .min ... .max) }))
            let box = try ChaChaPoly.seal(message, using: SymmetricKey(data: symKey), nonce: nonce)
            return (Data([0]) + box.combined).base64EncodedString()
        } catch {
            throw .badEnvelope
        }
    }

    /// Opens a type 0 or type 1 envelope (type 1 carries the sender's public key before the iv).
    static func open(_ envelope: String, symKey: Data) throws(Failure) -> Data {
        var text = envelope.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while text.count % 4 != 0 { text += "=" }
        guard let bytes = Data(base64Encoded: text), let type = bytes.first else { throw .badEnvelope }
        let start: Int
        switch type {
        case 0: start = 1
        case 1: start = 33
        default: throw .badEnvelope
        }
        guard bytes.count >= start + 12 + 16 else { throw .badEnvelope }
        do {
            let box = try ChaChaPoly.SealedBox(combined: bytes.dropFirst(start))
            return try ChaChaPoly.open(box, using: SymmetricKey(data: symKey))
        } catch {
            throw .cannotDecrypt
        }
    }

    // MARK: Relay login

    /// `did:key:z…` for an Ed25519 key: multibase base58btc of the multicodec `ed01` ‖ key.
    static func didKey(publicKey: Data) -> String { "did:key:z" + Base58.encode([0xed, 0x01] + [UInt8](publicKey)) }

    /// The relay's login token, a JWT signed with the client's Ed25519 key. The relay knows a
    /// client by this key, so it is kept from launch to launch.
    static func relayToken(key: Curve25519.Signing.PrivateKey, subject: String, audience: String = relayURL.absoluteString,
                           issuedAt: Int, lifetime: Int = 86_400) -> String {
        let header = #"{"alg":"EdDSA","typ":"JWT"}"#
        let payload = #"{"iss":"\#(didKey(publicKey: key.publicKey.rawRepresentation))","sub":"\#(subject)","aud":"\#(audience)","iat":\#(issuedAt),"exp":\#(issuedAt + lifetime)}"#
        let input = Data(header.utf8).base64URL + "." + Data(payload.utf8).base64URL
        let signature = (try? key.signature(for: Data(input.utf8))) ?? Data()
        return input + "." + signature.base64URL
    }

    /// The relay's WebSocket address with the token, project id and a user-agent string.
    static func relaySocketURL(projectID: String, token: String, version: String) -> URL {
        var components = URLComponents(url: relayURL, resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "auth", value: token),
            URLQueryItem(name: "ua", value: "wc-2/swift-signet-\(version)/macos/signet"),
            URLQueryItem(name: "projectId", value: projectID),
            URLQueryItem(name: "useOnCloseEvent", value: "true"),
        ]
        return components.url!
    }

    // MARK: JSON-RPC

    /// One JSON-RPC message inside an envelope (or on the relay socket). Ids are kept as 64-bit
    /// integers: WalletConnect's are milliseconds × 1000 or × 10⁶, past what a Double holds.
    enum RPC: Sendable, Equatable {
        case request(id: Int64, method: String, params: JSONValue)
        case result(id: Int64, result: JSONValue)
        case error(id: Int64, code: Int, message: String)

        var id: Int64 {
            switch self {
            case .request(let id, _, _), .result(let id, _), .error(let id, _, _): id
            }
        }

        static func parse(_ data: Data) throws(Failure) -> RPC {
            guard JSONBudget.accepts(data, depthLimit: 64, nodeLimit: 50_000, stringLimit: 512 * 1024),
                  let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let id = Self.id(object["id"])
            else { throw .badMessage }
            if let method = object["method"] as? String {
                return .request(id: id, method: method, params: JSONValue(exact: object["params"]))
            }
            if let error = object["error"] as? [String: Any] {
                return .error(id: id, code: (error["code"] as? NSNumber)?.intValue ?? 0, message: (error["message"] as? String) ?? "")
            }
            guard object.keys.contains("result") else { throw .badMessage }
            return .result(id: id, result: JSONValue(exact: object["result"]))
        }

        var data: Data {
            var object: [String: Any] = ["id": NSNumber(value: id), "jsonrpc": "2.0"]
            switch self {
            case .request(_, let method, let params):
                object["method"] = method
                object["params"] = params.foundation
            case .result(_, let result):
                object["result"] = result.foundation
            case .error(_, let code, let message):
                object["error"] = ["code": code, "message": message]
            }
            return (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
        }

        private static func id(_ value: Any?) -> Int64? {
            if let number = value as? NSNumber, !number.isJSONBoolean { return number.int64Value }
            if let text = value as? String { return Int64(text) }
            return nil
        }
    }

    /// A fresh request id, as the reference SDK makes them: milliseconds × 1000 plus a random part.
    static func newID(now: Date = Date()) -> Int64 {
        Int64(now.timeIntervalSince1970 * 1000) * 1000 + Int64.random(in: 0..<1000)
    }

    // MARK: Errors a wallet sends

    struct ErrorReply: Sendable, Equatable, Error {
        let code: Int
        let message: String

        static let userRejected = ErrorReply(code: 5000, message: "User rejected.")
        static let unsupportedChains = ErrorReply(code: 5100, message: "Unsupported chains.")
        static let unsupportedNamespace = ErrorReply(code: 5104, message: "Unsupported namespace key.")
        static let userDisconnected = ErrorReply(code: 6000, message: "User disconnected.")
        static let methodUnsupported = ErrorReply(code: 10001, message: "Unsupported wc_ method.")
        // EIP-1193 provider errors, for session requests.
        static let requestRejected = ErrorReply(code: 4001, message: "User rejected the request.")
        static func unsupportedMethod(_ method: String) -> ErrorReply { ErrorReply(code: 4200, message: "Signet does not support \(method).") }
        static func unrecognizedChain(_ chain: String) -> ErrorReply { ErrorReply(code: 4902, message: "Unrecognized chain \(chain).") }
        static func invalidParams(_ why: String) -> ErrorReply { ErrorReply(code: -32602, message: why) }
        static func internalError(_ why: String) -> ErrorReply { ErrorReply(code: -32603, message: why) }
    }

    // MARK: Session proposals

    /// What a dApp says about itself. Shown to the user, never trusted for anything else: any
    /// dApp can claim any name, URL and icon.
    struct Metadata: Sendable, Equatable, Codable {
        var name: String
        var description: String
        var url: String
        var icons: [String]

        init(name: String, description: String = "", url: String = "", icons: [String] = []) {
            self.name = name
            self.description = description
            self.url = url
            self.icons = icons
        }

        init(_ value: JSONValue?) {
            name = String((value?["name"]?.stringValue ?? "Unnamed dApp").prefix(80))
            description = String((value?["description"]?.stringValue ?? "").prefix(300))
            url = String((value?["url"]?.stringValue ?? "").prefix(300))
            icons = (value?["icons"]?.arrayValue ?? []).compactMap(\.stringValue).filter { $0.hasPrefix("https://") }.prefix(4).map { String($0.prefix(500)) }
        }

        /// The host of `url`, the part worth showing.
        var host: String? { URL(string: url)?.host }

        var json: JSONValue {
            .object(["name": .string(name), "description": .string(description), "url": .string(url), "icons": .array(icons.map(JSONValue.string))])
        }
    }

    /// What one namespace of a proposal asks for. Keys can be `eip155` with `chains`, or a chain
    /// itself (`eip155:42793`) with none.
    struct NamespaceRequest: Sendable, Equatable {
        var chains: [String]
        var methods: [String]
        var events: [String]
    }

    struct Proposal: Sendable, Equatable, Identifiable {
        let id: Int64
        let pairingTopic: String
        let proposerPublicKey: String
        let metadata: Metadata
        let required: [String: NamespaceRequest]
        let optional: [String: NamespaceRequest]
        let expiry: Date?

        init(id: Int64, pairingTopic: String, params: JSONValue) throws(Failure) {
            guard let proposer = params["proposer"], let key = proposer["publicKey"]?.stringValue,
                  let raw = Data(hex: key), raw.count == 32
            else { throw .badMessage }
            self.id = id
            self.pairingTopic = pairingTopic
            self.proposerPublicKey = key.lowercased()
            self.metadata = Metadata(proposer["metadata"])
            self.required = Self.namespaces(params["requiredNamespaces"])
            self.optional = Self.namespaces(params["optionalNamespaces"])
            self.expiry = params["expiryTimestamp"]?.intValue.map { Date(timeIntervalSince1970: TimeInterval($0)) }
        }

        private static func namespaces(_ value: JSONValue?) -> [String: NamespaceRequest] {
            var out: [String: NamespaceRequest] = [:]
            for (key, entry) in value?.objectValue ?? [:] {
                let strings: (String) -> [String] = { (entry[$0]?.arrayValue ?? []).compactMap(\.stringValue) }
                let namespace = key.split(separator: ":").first.map(String.init) ?? key
                var chains = strings("chains")
                if key.contains(":") { chains.append(key) }
                var merged = out[namespace] ?? NamespaceRequest(chains: [], methods: [], events: [])
                merged.chains += chains.filter { !merged.chains.contains($0) }
                merged.methods += strings("methods").filter { !merged.methods.contains($0) }
                merged.events += strings("events").filter { !merged.events.contains($0) }
                out[namespace] = merged
            }
            return out
        }

        /// EVM chain ids the dApp asks for, required first.
        var requestedEVMChains: [Int] {
            let all = (required["eip155"]?.chains ?? []) + (optional["eip155"]?.chains ?? [])
            var seen: [Int] = []
            for chain in all { if let id = Self.evmChainID(chain), !seen.contains(id) { seen.append(id) } }
            return seen
        }

        static func evmChainID(_ caip2: String) -> Int? {
            let parts = caip2.split(separator: ":")
            guard parts.count == 2, parts[0] == "eip155" else { return nil }
            return Int(parts[1])
        }

        /// The namespaces Signet answers with for `account` (a lowercase 0x address) on the
        /// Etherlink chains it offers, or the reason it cannot: a required namespace other than
        /// eip155, a required chain we do not offer, or no chain in common at all.
        func approval(account: String, offeredChains: [Int]) -> Result<Approval, ErrorReply> {
            if required.keys.contains(where: { $0 != "eip155" }) { return .failure(.unsupportedNamespace) }
            let requiredChains = (required["eip155"]?.chains ?? []).compactMap(Self.evmChainID)
            if requiredChains.contains(where: { !offeredChains.contains($0) }) { return .failure(.unsupportedChains) }
            let chains = requestedEVMChains.filter(offeredChains.contains)
            guard !chains.isEmpty else { return .failure(.unsupportedChains) }
            var methods = WalletConnect.evmMethods
            for method in (required["eip155"]?.methods ?? []) + (optional["eip155"]?.methods ?? []) where !methods.contains(method) && WalletConnect.evmMethods.contains(method) {
                methods.append(method)
            }
            // A wallet must list every required method and event, or the dApp refuses the
            // session; the ones Signet cannot do are refused when they are asked for.
            for method in required["eip155"]?.methods ?? [] where !methods.contains(method) { methods.append(method) }
            var events = WalletConnect.evmEvents
            for event in required["eip155"]?.events ?? [] where !events.contains(event) { events.append(event) }
            return .success(Approval(chains: chains, account: account, methods: methods, events: events))
        }
    }

    /// The methods Signet answers on an EVM session, and the events it may send.
    static let evmMethods = ["eth_sendTransaction", "personal_sign", "eth_signTypedData_v4", "eth_accounts", "eth_requestAccounts", "eth_chainId", "wallet_switchEthereumChain"]
    static let evmEvents = ["chainChanged", "accountsChanged"]

    struct Approval: Sendable, Equatable {
        let chains: [Int]
        let account: String
        let methods: [String]
        let events: [String]

        var namespaces: JSONValue {
            .object(["eip155": .object([
                "chains": .array(chains.map { .string("eip155:\($0)") }),
                "accounts": .array(chains.map { .string("eip155:\($0):\(account)") }),
                "methods": .array(methods.map(JSONValue.string)),
                "events": .array(events.map(JSONValue.string)),
            ])])
        }
    }
}

// MARK: - EVM requests

/// One `wc_sessionRequest` on an EVM session, read into what Signet can do with it.
enum EVMRequest: Sendable, Equatable {
    case accounts
    case chainID
    case switchChain(Int)
    case sendTransaction(EVMCall, from: String)
    /// `personal_sign`: the message bytes and the address asked to sign.
    case personalSign(Data, address: String)
    /// `eth_signTypedData_v4`: the typed data as the dApp sent it.
    case signTypedData(String, address: String)
    case unsupported(String)

    /// Reads `method` and `params`; a malformed request is an `invalidParams` reply.
    init(method: String, params: JSONValue) throws(WalletConnect.ErrorReply) {
        let list = params.arrayValue ?? []
        switch method {
        case "eth_accounts", "eth_requestAccounts":
            self = .accounts
        case "eth_chainId":
            self = .chainID
        case "wallet_switchEthereumChain":
            guard let text = list.first?["chainId"]?.stringValue, text.hasPrefix("0x"), let id = Int(text.dropFirst(2), radix: 16) else {
                throw .invalidParams("wallet_switchEthereumChain needs a chainId.")
            }
            self = .switchChain(id)
        case "eth_sendTransaction":
            guard let tx = list.first, let to = tx["to"]?.stringValue else {
                throw .invalidParams("Signet can only send calls to an existing contract or account (no \"to\").")
            }
            do {
                let call = try EVMCall(to: to, data: tx["data"]?.stringValue ?? tx["input"]?.stringValue, value: tx["value"]?.stringValue)
                self = .sendTransaction(call, from: (tx["from"]?.stringValue ?? "").lowercased())
            } catch {
                throw .invalidParams(error.localizedDescription)
            }
        case "personal_sign":
            // [message, address]; a few dApps send them the other way round.
            guard list.count >= 2, let first = list[0].stringValue, let second = list[1].stringValue else {
                throw .invalidParams("personal_sign needs a message and an address.")
            }
            let (message, address) = EVMAddress.looksLike(first) && first.count == 42 && !(EVMAddress.looksLike(second) && second.count == 42) ? (second, first) : (first, second)
            self = .personalSign(EVMRequest.messageBytes(message), address: address.lowercased())
        case "eth_signTypedData_v4", "eth_signTypedData":
            guard list.count >= 2, let address = list[0].stringValue else { throw .invalidParams("eth_signTypedData_v4 needs an address and the typed data.") }
            let typed: String
            if let text = list[1].stringValue {
                typed = text
            } else if let data = try? JSONSerialization.data(withJSONObject: list[1].foundation, options: [.sortedKeys]), let text = String(data: data, encoding: .utf8) {
                typed = text
            } else {
                throw .invalidParams("The typed data is not JSON.")
            }
            self = .signTypedData(typed, address: address.lowercased())
        default:
            self = .unsupported(method)
        }
    }

    /// `personal_sign` messages are hex (`0x…`) or, from some dApps, plain text.
    static func messageBytes(_ text: String) -> Data {
        if text.hasPrefix("0x"), let bytes = Data(hex: String(text.dropFirst(2))) { return bytes }
        return Data(text.utf8)
    }
}

// MARK: - Helpers

extension Data {
    /// Bytes from hex, with or without `0x`; `nil` for anything else.
    init?(hex: String) {
        var text = Substring(hex)
        if text.hasPrefix("0x") || text.hasPrefix("0X") { text = text.dropFirst(2) }
        guard text.count % 2 == 0 else { return nil }
        var bytes = [UInt8]()
        bytes.reserveCapacity(text.count / 2)
        var index = text.startIndex
        while index < text.endIndex {
            let next = text.index(index, offsetBy: 2)
            guard let byte = UInt8(text[index..<next], radix: 16) else { return nil }
            bytes.append(byte)
            index = next
        }
        self.init(bytes)
    }

    var hexString: String { map { String(format: "%02x", $0) }.joined() }

    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}

extension Digest {
    var hex: String { map { String(format: "%02x", $0) }.joined() }
}

extension JSONValue {
    /// From Foundation JSON, keeping whole numbers whole (as `.number`) and booleans apart.
    init(exact value: Any?) { self.init(bridged: value) }

    /// Back to Foundation for `JSONSerialization`: whole numbers become integers.
    var foundation: Any {
        switch self {
        case .null: NSNull()
        case .bool(let value): value
        case .number(let value): value.isFinite && value == value.rounded() && abs(value) < 9_007_199_254_740_992 ? NSNumber(value: Int64(value)) : NSNumber(value: value)
        case .string(let value): value
        case .array(let values): values.map(\.foundation)
        case .object(let values): values.mapValues(\.foundation)
        }
    }
}
