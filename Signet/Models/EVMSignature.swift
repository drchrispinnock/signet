import Foundation

/// Message signatures for a tz account's Etherlink alias (WalletConnect `personal_sign` and
/// `eth_signTypedData_v4`). The alias has no EVM key; on Etherlink it is an EIP-7702 delegation
/// to the kernel's `AliasForwarder`, whose ERC-1271 `isValidSignature(hash, signature)` checks
/// a Tezos signature, by the key stored when the alias was made, over `blake2b_256(hash)`. That
/// is exactly what a Tezos signer produces when it signs the 32 hash bytes with no watermark,
/// and the signature is the raw 64 bytes (checked on Etherlink mainnet with viem, thirdweb and
/// Privy: github.com/trilitech/privy-1271-test-dapp, `TEZOS-X-ALIASES.md`).
///
/// Signet works out the hash itself from what the dApp asked to sign, so the key only ever
/// signs 32 bytes: never an operation, block or consensus message, which are longer and
/// watermarked. While the alias has no code yet, the signature is wrapped in ERC-6492 with the
/// gateway's `materializeAlias` as the "factory", so a verifier can make the alias inside its
/// own `eth_call`; nothing is written on chain.
enum EVMSignature {
    /// The runtime gateway precompile, whose `materializeAlias(string,string,string)` anyone may call.
    static let gateway = "ff00000000000000000000000000000000000007"
    static let erc6492Magic = Data((0..<16).flatMap { _ in [UInt8(0x64), 0x92] })

    /// EIP-191 version 0x45, what `personal_sign` signs: Keccak-256 of
    /// "\x19Ethereum Signed Message:\n" ‖ the length in decimal ‖ the message.
    static func personalMessageHash(_ message: Data) -> Data {
        Keccak.hash256(Data("\u{19}Ethereum Signed Message:\n\(message.count)".utf8) + message)
    }

    /// The raw 64-byte signature inside a Tezos `edsig…`, `spsig1…`, `p2sig…` or generic `sig…`.
    static func rawSignature(_ prefixed: String) -> Data? {
        guard let decoded = Base58.checkDecode(prefixed) else { return nil }
        let prefix: Int
        if prefixed.hasPrefix("edsig") || prefixed.hasPrefix("spsig1") { prefix = 5 }
        else if prefixed.hasPrefix("p2sig") { prefix = 4 }
        else if prefixed.hasPrefix("sig") { prefix = 3 }
        else { return nil }
        guard decoded.count == prefix + 64 else { return nil }
        return Data(decoded.suffix(64))
    }

    /// The ERC-6492 form: `abi.encode(gateway, materializeAlias("tezos", account, publicKey), signature) ‖ magic`.
    static func wrapForUnmaterializedAlias(signature: Data, account: String, publicKey: String) -> Data {
        let selector = Keccak.hash256(Data("materializeAlias(string,string,string)".utf8)).prefix(4)
        let call = Data(selector) + ABI.encode([.string("tezos"), .string(account), .string(publicKey)])
        return ABI.encode([.address(gateway), .bytes(call), .bytes(signature)]) + erc6492Magic
    }
}

/// Just enough of the Solidity ABI encoding for the calls above.
enum ABI {
    enum Value {
        case address(String)   // 40 hex digits, with or without 0x
        case bytes(Data)
        case string(String)
    }

    static func encode(_ values: [Value]) -> Data {
        var head = Data()
        var tail = Data()
        let headSize = 32 * values.count
        for value in values {
            switch value {
            case .address(let hex):
                head += Data(repeating: 0, count: 12) + (Data(hex: hex) ?? Data(count: 20))
            case .bytes(let data):
                head += word(headSize + tail.count)
                tail += dynamic(data)
            case .string(let text):
                head += word(headSize + tail.count)
                tail += dynamic(Data(text.utf8))
            }
        }
        return head + tail
    }

    static func word(_ value: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: 32)
        var rest = UInt64(value)
        for index in (24..<32).reversed() { bytes[index] = UInt8(rest & 0xff); rest >>= 8 }
        return Data(bytes)
    }

    private static func dynamic(_ data: Data) -> Data {
        word(data.count) + data + Data(repeating: 0, count: (32 - data.count % 32) % 32)
    }
}

/// EIP-712 typed data hashing, `keccak256(0x19 0x01 ‖ domainSeparator ‖ hashStruct(message))`,
/// for `eth_signTypedData_v4`: structs, arrays (fixed and dynamic, nested), `string`, `bytes`,
/// `bytesN`, `address`, `bool`, `uintN` and `intN` (numbers as JSON numbers, decimal or hex
/// strings). Anything outside the standard is refused rather than guessed at.
struct EIP712 {
    struct Field: Equatable { let name: String; let type: String }

    enum Failure: Error, Equatable, LocalizedError {
        case notTypedData
        case unknownType(String)
        case badValue(String)

        var errorDescription: String? {
            switch self {
            case .notTypedData: "The dApp's data is not EIP-712 typed data."
            case .unknownType(let type): "The typed data uses a type Signet does not know: \(type)."
            case .badValue(let field): "The typed data has a value Signet cannot read in \(field)."
            }
        }
    }

    let types: [String: [Field]]
    let primaryType: String
    let domain: JSONValue
    let message: JSONValue

    init(json text: String) throws(Failure) {
        guard let data = text.data(using: .utf8), JSONBudget.accepts(data, depthLimit: 32, nodeLimit: 20_000, stringLimit: 256 * 1024),
              let object = try? JSONSerialization.jsonObject(with: data) else { throw .notTypedData }
        let value = JSONValue(exact: object)
        guard let typesObject = value["types"]?.objectValue, let primary = value["primaryType"]?.stringValue,
              let domain = value["domain"], domain.objectValue != nil, let message = value["message"]
        else { throw .notTypedData }
        var types: [String: [Field]] = [:]
        for (name, fields) in typesObject {
            guard let list = fields.arrayValue else { throw .notTypedData }
            types[name] = try list.map { field throws(Failure) in
                guard let name = field["name"]?.stringValue, let type = field["type"]?.stringValue else { throw .notTypedData }
                return Field(name: name, type: type)
            }
        }
        // A dApp may leave the domain's type out; it is then the fields the domain carries, in
        // the standard order (as viem and ethers do).
        if types["EIP712Domain"] == nil {
            let order: [(String, String)] = [("name", "string"), ("version", "string"), ("chainId", "uint256"), ("verifyingContract", "address"), ("salt", "bytes32")]
            types["EIP712Domain"] = order.filter { domain[$0.0] != nil }.map { Field(name: $0.0, type: $0.1) }
        }
        guard types[primary] != nil else { throw .unknownType(primary) }
        self.types = types
        self.primaryType = primary
        self.domain = domain
        self.message = message
    }

    /// What the account signs (before Tezos' own Blake2b): the EIP-712 digest.
    func hash() throws(Failure) -> Data {
        let domainSeparator = try hashStruct("EIP712Domain", domain)
        if primaryType == "EIP712Domain" { return Keccak.hash256(Data([0x19, 0x01]) + domainSeparator) }
        return Keccak.hash256(Data([0x19, 0x01]) + domainSeparator + (try hashStruct(primaryType, message)))
    }

    /// The domain's `name`, `chainId` and `verifyingContract`, for the sheet.
    var domainName: String? { domain["name"]?.stringValue }
    var domainChainID: Int? { domain["chainId"].flatMap { try? Self.integer($0, bits: 256, signed: false, field: "chainId") }.flatMap { Int($0.hexString, radix: 16) } }
    var verifyingContract: String? { domain["verifyingContract"]?.stringValue?.lowercased() }

    // MARK: Encoding

    func hashStruct(_ type: String, _ value: JSONValue) throws(Failure) -> Data {
        Keccak.hash256(try typeHash(type) + (try encodeData(type, value)))
    }

    private func typeHash(_ type: String) throws(Failure) -> Data {
        Keccak.hash256(Data(try encodeType(type).utf8))
    }

    /// `Primary(fields)` followed by every struct it uses, sorted by name.
    private func encodeType(_ type: String) throws(Failure) -> String {
        var found: Set<String> = []
        try dependencies(of: type, into: &found)
        found.remove(type)
        return try ([type] + found.sorted()).map { name throws(Failure) in
            guard let fields = types[name] else { throw .unknownType(name) }
            return name + "(" + fields.map { "\($0.type) \($0.name)" }.joined(separator: ",") + ")"
        }.joined()
    }

    private func dependencies(of type: String, into found: inout Set<String>) throws(Failure) {
        let base = Self.baseType(type)
        guard let fields = types[base], !found.contains(base) else { return }
        found.insert(base)
        for field in fields { try dependencies(of: field.type, into: &found) }
    }

    private func encodeData(_ type: String, _ value: JSONValue) throws(Failure) -> Data {
        guard let fields = types[type], let object = value.objectValue else { throw .badValue(type) }
        var out = Data()
        for field in fields {
            out += try encodeValue(field.type, object[field.name] ?? .null, field: field.name)
        }
        return out
    }

    private func encodeValue(_ type: String, _ value: JSONValue, field: String) throws(Failure) -> Data {
        if type.hasSuffix("]") {
            guard let open = type.lastIndex(of: "["), let items = value.arrayValue else { throw .badValue(field) }
            let inner = String(type[..<open])
            let size = type[type.index(after: open)..<type.index(before: type.endIndex)]
            if !size.isEmpty, Int(size) != items.count { throw .badValue(field) }
            var joined = Data()
            for item in items { joined += try encodeValue(inner, item, field: field) }
            return Keccak.hash256(joined)
        }
        if types[type] != nil { return try hashStruct(type, value) }
        switch type {
        case "string":
            guard let text = value.stringValue else { throw .badValue(field) }
            return Keccak.hash256(Data(text.utf8))
        case "bytes":
            guard let text = value.stringValue, let bytes = Data(hex: text) else { throw .badValue(field) }
            return Keccak.hash256(bytes)
        case "address":
            guard let text = value.stringValue, let bytes = Data(hex: text), bytes.count == 20 else { throw .badValue(field) }
            return Data(repeating: 0, count: 12) + bytes
        case "bool":
            let flag: Bool
            switch value {
            case .bool(let b): flag = b
            case .string(let s) where s == "true" || s == "false": flag = s == "true"
            case .number(let n) where n == 0 || n == 1: flag = n == 1
            default: throw .badValue(field)
            }
            return Data(repeating: 0, count: 31) + Data([flag ? 1 : 0])
        default:
            if type.hasPrefix("bytes"), let size = Int(type.dropFirst(5)), (1...32).contains(size) {
                guard let text = value.stringValue, let bytes = Data(hex: text), bytes.count == size else { throw .badValue(field) }
                return bytes + Data(repeating: 0, count: 32 - size)
            }
            for (prefix, signed) in [("uint", false), ("int", true)] where type.hasPrefix(prefix) {
                let digits = type.dropFirst(prefix.count)
                let bits = digits.isEmpty ? 256 : Int(digits) ?? 0
                guard bits % 8 == 0, (8...256).contains(bits) else { throw .unknownType(type) }
                return try Self.integer(value, bits: bits, signed: signed, field: field)
            }
            throw .unknownType(type)
        }
    }

    private static func baseType(_ type: String) -> String {
        type.firstIndex(of: "[").map { String(type[..<$0]) } ?? type
    }

    /// A number as a 32-byte big-endian word (two's complement for negatives), checked to fit
    /// `bits`.
    static func integer(_ value: JSONValue, bits: Int, signed: Bool, field: String) throws(Failure) -> Data {
        var text: String
        switch value {
        case .string(let s): text = s.trimmingCharacters(in: .whitespaces)
        case .number(let n):
            guard n.isFinite, n == n.rounded(), abs(n) < 9_007_199_254_740_992 else { throw .badValue(field) }
            text = String(Int64(n))
        default: throw .badValue(field)
        }
        let negative = text.hasPrefix("-")
        if negative { text.removeFirst() }
        guard !negative || signed, !text.isEmpty else { throw .badValue(field) }
        var bytes = [UInt8](repeating: 0, count: 32)
        func multiplyAdd(_ base: Int, _ add: Int) throws(Failure) {
            var carry = add
            for index in (0..<32).reversed() {
                let next = Int(bytes[index]) * base + carry
                bytes[index] = UInt8(next & 0xff)
                carry = next >> 8
            }
            if carry != 0 { throw .badValue(field) }
        }
        if text.lowercased().hasPrefix("0x") {
            let hex = text.dropFirst(2)
            guard !hex.isEmpty else { throw .badValue(field) }
            for character in hex {
                guard let digit = character.hexDigitValue else { throw .badValue(field) }
                try multiplyAdd(16, digit)
            }
        } else {
            for character in text {
                guard let digit = character.wholeNumberValue, character.isASCII else { throw .badValue(field) }
                try multiplyAdd(10, digit)
            }
        }
        // Range: unsigned below 2^bits; signed magnitude below 2^(bits-1) (or equal, when negative).
        let limitBits = signed ? bits - 1 : bits
        let magnitudeBits = bytes.firstIndex(where: { $0 != 0 }).map { (32 - $0) * 8 - bytes[$0].leadingZeroBitCount } ?? 0
        let isPowerOfTwo = magnitudeBits > 0 && bytes.filter { $0 != 0 }.count == 1 && bytes.first(where: { $0 != 0 })!.nonzeroBitCount == 1
        if magnitudeBits > limitBits + (negative && isPowerOfTwo && magnitudeBits == limitBits + 1 ? 1 : 0) { throw .badValue(field) }
        if negative {
            for index in 0..<32 { bytes[index] = ~bytes[index] }
            for index in (0..<32).reversed() {
                let (sum, overflow) = bytes[index].addingReportingOverflow(1)
                bytes[index] = sum
                if !overflow { break }
            }
        }
        return Data(bytes)
    }
}
