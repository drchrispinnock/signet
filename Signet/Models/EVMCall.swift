import Foundation

/// One EVM call made by a tz account through Etherlink's gateway (EVM dApps): the transaction
/// a dApp asks for (`to`, `data`, `value`), carried out as the gateway's generic `%call` on the
/// Michelson interface, signed by the tz key. On the EVM side it runs from the account's alias
/// (`EtherlinkAlias.address(for:)`), which is both `msg.sender` and `tx.origin`, with `value`
/// as `msg.value`; any calldata goes through as it is (checked live on Previewnet, 28 November
/// 2026; see `docs/spec/EVMdapps.md`). The bridge's `evmCallParams` builds the parameter and
/// checks the same rules again.
struct EVMCall: Sendable, Hashable {
    /// Destination, lowercase `0x` and 40 hex digits.
    let to: String
    /// Calldata, lowercase hex without `0x`; empty for a plain transfer of tez.
    let data: String
    /// What goes with the call, in mutez (1 mutez is 10¹² wei on the EVM side).
    let mutez: Int64

    /// The bridge's limit on calldata, in bytes (`EVM_CALLDATA_LIMIT`).
    static let calldataLimit = 64 * 1024
    /// Wei in one mutez.
    static let weiPerMutez = "1000000000000"

    enum Problem: Error, Equatable, LocalizedError {
        case address
        case data
        case dataTooLong
        case value
        case finerThanMutez
        case valueTooLarge

        var errorDescription: String? {
            switch self {
            case .address: "The destination is not an EVM address."
            case .data: "The call data is not hex bytes starting with a function selector."
            case .dataTooLong: "The call data is longer than \(EVMCall.calldataLimit / 1024) KB."
            case .value: "The amount is not a whole number of wei."
            case .finerThanMutez: "The amount is finer than a mutez (0.000001 tez), which Tezos cannot send."
            case .valueTooLarge: "The amount is larger than any tez balance."
            }
        }
    }

    /// From a dApp's request: `value` in wei as a JSON-RPC quantity (`0x…`) or decimal,
    /// `nil` meaning 0; `data` as `0x` hex, `nil` or `0x` meaning none.
    init(to: String, data: String?, value: String?) throws(Problem) {
        let target = to.lowercased()
        guard target.count == 42, target.hasPrefix("0x"), target.dropFirst(2).allSatisfy(\.isHexDigit) else { throw .address }
        var calldata = (data ?? "").lowercased()
        if calldata.hasPrefix("0x") { calldata.removeFirst(2) }
        guard calldata.count % 2 == 0, calldata.allSatisfy(\.isHexDigit), calldata.isEmpty || calldata.count >= 8 else { throw .data }
        guard calldata.count / 2 <= Self.calldataLimit else { throw .dataTooLong }
        self.to = target
        self.data = calldata
        self.mutez = try Self.mutez(fromWei: value ?? "0")
    }

    var tez: Decimal { Decimal(mutez) / 1_000_000 }
    /// The 4-byte function selector, `0x` and 8 hex digits, or `nil` for a plain transfer.
    var selector: String? { data.isEmpty ? nil : "0x" + data.prefix(8) }

    /// Wei (hex quantity or decimal) to mutez, exactly: a value that is not a whole number of
    /// mutez, or larger than 2⁵³ mutez, is refused rather than rounded.
    static func mutez(fromWei text: String) throws(Problem) -> Int64 {
        let trimmed = text.trimmingCharacters(in: .whitespaces).lowercased()
        var digits: [UInt8] = [0]   // decimal digits, most significant first
        func multiplyAdd(_ base: UInt8, _ add: UInt8) {
            var carry = Int(add)
            for index in digits.indices.reversed() {
                let value = Int(digits[index]) * Int(base) + carry
                digits[index] = UInt8(value % 10)
                carry = value / 10
            }
            while carry > 0 { digits.insert(UInt8(carry % 10), at: 0); carry /= 10 }
        }
        if trimmed.hasPrefix("0x") {
            let hex = trimmed.dropFirst(2)
            guard !hex.isEmpty, hex.count <= 64 else { throw .value }
            for character in hex {
                guard let nibble = character.hexDigitValue else { throw .value }
                multiplyAdd(16, UInt8(nibble))
            }
        } else {
            guard !trimmed.isEmpty, trimmed.count <= 78, trimmed.allSatisfy(\.isASCII) else { throw .value }
            for character in trimmed {
                guard let digit = character.wholeNumberValue else { throw .value }
                multiplyAdd(10, UInt8(digit))
            }
        }
        while digits.count > 1, digits.first == 0 { digits.removeFirst() }
        let decimal = digits.map(String.init).joined()
        if decimal == "0" { return 0 }
        guard decimal.count > 12, decimal.hasSuffix("000000000000") else { throw .finerThanMutez }
        guard let mutez = Int64(decimal.dropLast(12)), mutez <= 1 << 53 else { throw .valueTooLarge }
        return mutez
    }

    /// The hash under which the EVM side reports the call: Keccak-256 of "evm" followed by
    /// the 32 bytes of the operation hash (octez.js's `getEthereumTransactionHash`). dApps
    /// poll `eth_getTransactionReceipt` with it. `nil` for anything but an `o…` hash.
    static func transactionHash(forOperation hash: String) -> String? {
        guard let decoded = Base58.checkDecode(hash), decoded.count == 34, decoded.prefix(2) == [5, 116] else { return nil }
        let digest = Keccak.hash256(Data("evm".utf8) + Data(decoded.suffix(32)))
        return "0x" + digest.map { String(format: "%02x", $0) }.joined()
    }
}

extension EVMCall {
    /// A plain transfer of `mutez` to an EVM address: no calldata, so the gateway's `%call`
    /// credits the tez to `to` (Send on Etherlink to a 0x address).
    init(transferTo to: EVMAddress, mutez: Int64) {
        self.to = to.value
        self.data = ""
        self.mutez = mutez
    }
}

/// An EVM account address (`0x` and 40 hex digits), as typed into Send on Etherlink. Mixed case
/// must be a correct EIP-55 checksum, so a mistyped character is caught; all lower or all upper
/// case carries no checksum and is taken as it is.
struct EVMAddress: Sendable, Hashable {
    /// Lowercase `0x` and 40 hex digits.
    let value: String

    enum Problem: Error, Equatable {
        case notAnAddress
        case badChecksum
    }

    init(_ text: String) throws(Problem) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count == 42, trimmed.hasPrefix("0x") || trimmed.hasPrefix("0X") else { throw .notAnAddress }
        let digits = trimmed.dropFirst(2)
        guard digits.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { throw .notAnAddress }
        let lower = "0x" + digits.lowercased()
        let isMixed = digits.contains(where: \.isLowercase) && digits.contains(where: \.isUppercase)
        if isMixed, Self.checksummed(lower) != "0x" + digits { throw .badChecksum }
        self.value = lower
    }

    /// Looks like an attempt at an EVM address: starts with `0x`.
    static func looksLike(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.hasPrefix("0x") || trimmed.hasPrefix("0X")
    }

    /// The EIP-55 form, for display.
    var checksummed: String { Self.checksummed(value) }

    var shortened: String { String(checksummed.prefix(8)) + "…" + String(checksummed.suffix(6)) }

    private static func checksummed(_ lower: String) -> String {
        let hex = lower.dropFirst(2)
        let hash = Keccak.hash256(Data(hex.utf8))
        var out = "0x"
        for (index, character) in hex.enumerated() {
            let byte = hash[hash.startIndex + index / 2]
            let nibble = index % 2 == 0 ? byte >> 4 : byte & 0x0f
            out.append(character.isLetter && nibble >= 8 ? Character(character.uppercased()) : character)
        }
        return out
    }
}
