import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Reads from a Layer 2's EVM JSON-RPC node (`Network.l2EVMRPCURL`): what a dApp sees of a call
/// Signet made through the gateway. Signet never sends EVM transactions here; it only checks
/// receipts and the chain id, through `BoundedHTTP` like every other native read (S19).
struct EVMNode: Sendable {
    let url: URL
    var session: URLSession = .shared

    struct Log: Sendable, Equatable {
        let address: String
        let topics: [String]
        let data: String
    }

    struct Receipt: Sendable, Equatable {
        let transactionHash: String
        let succeeded: Bool
        let from: String
        let blockNumber: Int
        let logs: [Log]
    }

    enum Failure: Error, Equatable { case badReply, node(String) }

    /// The receipt for `hash`, or `nil` while the node does not know it.
    func receipt(for hash: String) async throws -> Receipt? {
        guard let object = try await call("eth_getTransactionReceipt", [hash]) else { return nil }
        return try Self.receipt(from: object)
    }

    /// Native balance in wei, as a decimal string (it may exceed 64 bits).
    func balance(of address: String) async throws -> String {
        guard let text = try await call("eth_getBalance", [address, "latest"]) as? String, text.hasPrefix("0x") else { throw Failure.badReply }
        return try Self.decimal(fromQuantity: text)
    }

    /// The code at `address`, lowercase `0x` hex (`0x` for none).
    func code(at address: String) async throws -> String {
        guard let text = try await call("eth_getCode", [address, "latest"]) as? String, text.hasPrefix("0x") else { throw Failure.badReply }
        return text.lowercased()
    }

    /// The EVM chain id the node serves.
    func chainID() async throws -> Int {
        guard let text = try await call("eth_chainId", []) as? String, let id = Self.quantity(text) else { throw Failure.badReply }
        return id
    }

    static func receipt(from object: Any) throws -> Receipt {
        guard let record = object as? [String: Any],
              let hash = record["transactionHash"] as? String,
              let status = (record["status"] as? String).flatMap(quantity),
              let from = record["from"] as? String,
              let block = (record["blockNumber"] as? String).flatMap(quantity),
              let logs = record["logs"] as? [[String: Any]]
        else { throw Failure.badReply }
        return Receipt(transactionHash: hash.lowercased(), succeeded: status == 1, from: from.lowercased(), blockNumber: block,
                       logs: try logs.map { log in
                           guard let address = log["address"] as? String, let topics = log["topics"] as? [String], let data = log["data"] as? String
                           else { throw Failure.badReply }
                           return Log(address: address.lowercased(), topics: topics.map { $0.lowercased() }, data: data.lowercased())
                       })
    }

    static func decimal(fromQuantity text: String) throws -> String {
        var digits: [Int] = [0]
        for character in text.dropFirst(2) {
            guard let nibble = character.hexDigitValue else { throw Failure.badReply }
            var carry = nibble
            for index in digits.indices.reversed() { let value = digits[index] * 16 + carry; digits[index] = value % 10; carry = value / 10 }
            while carry > 0 { digits.insert(carry % 10, at: 0); carry /= 10 }
        }
        while digits.count > 1, digits.first == 0 { digits.removeFirst() }
        return digits.map(String.init).joined()
    }

    static func quantity(_ text: String) -> Int? {
        guard text.hasPrefix("0x"), text.count > 2, text.count <= 15 else { return nil }
        return Int(text.dropFirst(2), radix: 16)
    }

    private func call(_ method: String, _ params: [Any]) async throws -> Any? {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": 1, "method": method, "params": params])
        let reply = try await BoundedHTTP.data(for: request, session: session, limit: 4 << 20, json: .page)
        guard reply.isSuccess, let object = try JSONSerialization.jsonObject(with: reply.data) as? [String: Any] else { throw Failure.badReply }
        if let error = object["error"] as? [String: Any] { throw Failure.node((error["message"] as? String) ?? "error") }
        let result = object["result"]
        return result is NSNull ? nil : result
    }
}
