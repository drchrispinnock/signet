import Foundation

/// WalletConnect v2 as Signet's host sees it. The protocol (pairing, keys, envelopes, relay,
/// sessions, EIP-191/EIP-712 hashing, the alias's ERC-1271 signature format) is the bridge's
/// host-independent library, `TaquitoBridge/src/walletconnect` (MIT, no Reown SDK code), shared
/// with the Windows and GTK ports. These are the values its snapshots carry.
enum WalletConnect {
    /// Whether text is a WalletConnect pairing code (`wc:…@2?…symKey=…`), bare or inside a link's
    /// `uri` parameter. Only a shape check: the library parses it for real.
    static func looksLike(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidate: String
        if trimmed.lowercased().hasPrefix("wc:") {
            candidate = trimmed
        } else if let components = URLComponents(string: trimmed), let inner = components.queryItems?.first(where: { $0.name == "uri" })?.value {
            candidate = inner
        } else {
            return false
        }
        return candidate.lowercased().hasPrefix("wc:") && candidate.contains("@2") && candidate.contains("symKey=")
    }

    /// What a dApp says about itself: shown, trusted for nothing (the library has cut it to size
    /// and kept only https icons).
    struct Metadata: Codable, Sendable, Equatable {
        let name: String
        let description: String
        let url: String
        let icons: [String]

        var host: String? { URL(string: url)?.host }
    }

    struct Proposal: Decodable, Sendable, Equatable, Identifiable {
        let id: String
        let pairingTopic: String
        let metadata: Metadata
        /// EVM chain ids the dApp asks for, required and optional.
        let requestedChains: [Int]
        let requiredChains: [Int]
    }

    /// One approved session: one dApp, one tz account acting as its Etherlink alias.
    struct Session: Decodable, Sendable, Equatable, Identifiable {
        var id: String { topic }
        let topic: String
        let pairingTopic: String
        let peer: Metadata
        /// The tz address the session acts for, and its EVM alias (lowercase).
        let account: String
        let alias: String
        let chains: [Int]
        let chain: Int
        let expiry: Int
        let acknowledged: Bool
    }

    /// A request waiting for the user. The library has already checked the chain and the
    /// address and worked out the digest a signature covers.
    struct Request: Decodable, Sendable, Equatable, Identifiable {
        enum Kind: String, Decodable, Sendable { case sendTransaction, personalSign, signTypedData }

        var id: String { key }
        let key: String
        let peer: Metadata
        let account: String
        let alias: String
        let chain: Int
        let kind: Kind
        // eth_sendTransaction
        let to: String?
        let data: String?
        let mutez: Int64?
        // personal_sign: the message bytes, hex; both signing kinds: the 32-byte digest, hex
        let message: String?
        let digest: String?
        // eth_signTypedData_v4: the data as the dApp sent it, and what the library read from it
        let typedData: String?
        let domainName: String?
        let domainChainId: Int?
        let verifyingContract: String?
        let primaryType: String?

        /// The transaction as the gateway call Signet sends.
        var call: EVMCall? {
            guard kind == .sendTransaction, let to, let mutez, mutez >= 0 else { return nil }
            return try? EVMCall(to: to, data: data, value: mutez == 0 ? "0" : "\(mutez)" + EVMCall.weiPerMutez.dropFirst())
        }

        /// personal_sign's message bytes.
        var messageBytes: Data? {
            guard kind == .personalSign, let hex = message else { return nil }
            return Data(hex: hex)
        }
    }

    struct Snapshot: Decodable, Sendable, Equatable {
        var configured: Bool
        var proposals: [Proposal]
        var requests: [Request]
        var sessions: [Session]

        static let empty = Snapshot(configured: false, proposals: [], requests: [], sessions: [])

        init(configured: Bool, proposals: [Proposal], requests: [Request], sessions: [Session]) {
            self.configured = configured
            self.proposals = proposals
            self.requests = requests
            self.sessions = sessions
        }

        /// Item by item, so one the host cannot read does not hide the rest.
        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            configured = (try? container.decode(Bool.self, forKey: .configured)) ?? false
            proposals = try container.decodeIfPresent([Lossy<Proposal>].self, forKey: .proposals)?.compactMap(\.value) ?? []
            requests = try container.decodeIfPresent([Lossy<Request>].self, forKey: .requests)?.compactMap(\.value) ?? []
            sessions = try container.decodeIfPresent([Lossy<Session>].self, forKey: .sessions)?.compactMap(\.value) ?? []
        }

        private enum CodingKeys: String, CodingKey { case configured, proposals, requests, sessions }

        private struct Lossy<T: Decodable>: Decodable {
            let value: T?
            init(from decoder: any Decoder) throws { value = try? T(from: decoder) }
        }
    }

    /// A JSON-RPC error for the dApp.
    struct ErrorReply: Error, Sendable, Equatable {
        let code: Int
        let message: String

        static let userRejected = ErrorReply(code: 5000, message: "User rejected.")
        static let unsupportedChains = ErrorReply(code: 5100, message: "Unsupported chains.")
        static let requestRejected = ErrorReply(code: 4001, message: "User rejected the request.")
        static func internalError(_ why: String) -> ErrorReply { ErrorReply(code: -32603, message: why) }
    }

    /// The relay's project id, from `Info.plist` (`SignetWalletConnectProjectID`); `nil` when the
    /// build has none, and then WalletConnect is shown but cannot pair.
    #if canImport(AppKit)
    static var projectID: String? {
        let value = (Bundle.main.object(forInfoDictionaryKey: "SignetWalletConnectProjectID") as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
        return value.isEmpty || value.hasPrefix("$(") ? nil : value
    }
    #else
    /// Off the Mac a SwiftPM build has no `Info.plist`: Signet's own project id (the one in
    /// `Info.plist`), unless `SIGNET_WALLETCONNECT_PROJECT_ID` names another (empty: none).
    static var projectID: String? {
        let value = (ProcessInfo.processInfo.environment["SIGNET_WALLETCONNECT_PROJECT_ID"] ?? "1ea6a685fd60489fba3ca8f31ae4c909").trimmingCharacters(in: .whitespaces)
        return value.isEmpty ? nil : value
    }

    /// The system named in the relay's user agent.
    #if os(Linux)
    static let platform = "linux"
    #else
    static let platform = "bsd"
    #endif
    #endif

    #if canImport(AppKit)
    static var appVersion: String { (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "0" }
    #else
    /// Off the Mac there is no Info.plist: a package build writes the version into the resource
    /// bundle as `version`; a plain build has none.
    static var appVersion: String {
        #if SWIFT_PACKAGE
        if let url = Bundle.module.url(forResource: "version", withExtension: nil),
           let version = (try? String(contentsOf: url, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines),
           !version.isEmpty {
            return version
        }
        #endif
        return "0"
    }
    #endif

    /// Signet as dApps see it.
    #if canImport(AppKit)
    static let metadata: [String: any Sendable] = [
        "name": "Signet", "description": "A Tezos wallet for macOS", "url": "https://signetwallet.org",
        "icons": ["https://signetwallet.org/img/signet-256.png"],
    ]
    #else
    static let metadata: [String: any Sendable] = [
        "name": "Signet", "description": "A Tezos wallet", "url": "https://signetwallet.org",
        "icons": ["https://signetwallet.org/img/signet-256.png"],
    ]
    #endif
}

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
}
