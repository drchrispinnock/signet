import Foundation

/// The keyring of a stateful account (protocol Vienna; octez `script_native.ml`,
/// `Keyring_contract`): up to ten named public keys at the account's own address. An upgraded
/// account starts with `default` (its own key) and `rescue_key` (an SLH-DSA key that never
/// signs operations). Keys are added with `%add_key`, removed with `%remove_key` and replaced
/// with `%set_keys`, calls of the account to itself that only a named-key signature may make;
/// every key entering the keyring carries a proof of possession bound to the account and the
/// chain, made by that key.
enum Keyring {
    /// `Authenticator_repr.max_keys`.
    static let maximumKeys = 10

    /// The kinds of key Signet makes for a keyring: Ed25519, secp256k1, P-256, BLS12-381 and the
    /// post-quantum ML-DSA-44 (tz5), which Vienna takes only inside a keyring. Signet keeps its
    /// SLH-DSA keys for rescue keys.
    static let addableSchemes: [AddressScheme] = [.tz5, .tz1, .tz2, .tz3, .tz4]

    static func label(for scheme: AddressScheme) -> String {
        switch scheme {
        case .tz1: "Ed25519 (tz1)"
        case .tz2: "secp256k1 (tz2)"
        case .tz3: "P-256 (tz3)"
        case .tz4: "BLS12-381 (tz4)"
        case .tz5: "ML-DSA-44, post-quantum (tz5)"
        case .tz6: "SLH-DSA, post-quantum"
        }
    }

    /// The kind of a keyring key, from its public key's prefix: “ML-DSA-44”, “Ed25519”…
    static func schemeName(ofPublicKey key: String) -> String {
        switch key.prefix(4) {
        case "edpk": "Ed25519"
        case "sppk": "secp256k1"
        case "p2pk": "P-256"
        case "BLpk": "BLS12-381"
        case "mdpk": "ML-DSA-44"
        case "SLpk": "SLH-DSA"
        default: "other"
        }
    }

    /// The name the sheet suggests for a new key of `scheme`.
    static func suggestedName(for scheme: AddressScheme) -> String {
        switch scheme {
        case .tz1: "ed25519"
        case .tz2: "secp256k1"
        case .tz3: "p256"
        case .tz4: "bls"
        default: "pq"
        }
    }

    /// The base58 prefix of the public keys of `scheme`.
    static func publicKeyPrefix(for scheme: AddressScheme) -> String {
        switch scheme {
        case .tz1: "edpk"
        case .tz2: "sppk"
        case .tz3: "p2pk"
        case .tz4: "BLpk"
        case .tz5: "mdpk"
        case .tz6: "SLpk"
        }
    }

    /// A key name the keyring accepts, as the protocol checks it: 1 to 31 bytes of ASCII
    /// letters, digits, `_` and `-`.
    static func isValidName(_ name: String) -> Bool {
        (1...31).contains(name.utf8.count) && name.utf8.allSatisfy {
            (0x30...0x39).contains($0) || (0x41...0x5a).contains($0) || (0x61...0x7a).contains($0) || $0 == 0x5f || $0 == 0x2d
        }
    }

    /// The alias a key made for `account`'s keyring under `name` is stored under.
    static func alias(for account: String, keyName name: String) -> String { "\(account) (\(name))" }
}

extension KeyringKey: Identifiable {
    var id: String { name }
    var schemeName: String { Keyring.schemeName(ofPublicKey: publicKey) }
    var isDefault: Bool { name == StatefulAccount.defaultKeyName }
    var isRescueKey: Bool { name == StatefulAccount.rescueKeyName }
    /// Post-quantum schemes: ML-DSA-44 and SLH-DSA.
    var isPostQuantum: Bool { publicKey.hasPrefix("mdpk") || publicKey.hasPrefix("SLpk") }
}

/// What a key of a stateful account's keyring is asked to sign, as the bridge's
/// `namedCallParams` reads it: a keyring change (a call to the account itself) or a transfer.
enum NamedCall: Equatable, Sendable {
    /// A new key, with its proof of possession for the account and chain (made by that key).
    case addKey(name: String, publicKey: String, proof: String)
    case removeKey(name: String)
    case transfer(to: Address, mutez: String)

    var json: String {
        let object: [String: String] = switch self {
        case .addKey(let name, let publicKey, let proof): ["kind": "add", "name": name, "publicKey": publicKey, "proof": proof]
        case .removeKey(let name): ["kind": "remove", "name": name]
        case .transfer(let to, let mutez): ["kind": "transfer", "to": to.value, "amountMutez": mutez]
        }
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self)
    }
}

enum KeyringError: LocalizedError, Equatable {
    case notStateful
    /// Only keys held in the wallet sign with a named key yet (a Ledger, a remote signer or
    /// AirGap Vault would be shown bytes it cannot read).
    case cannotSign
    case badName
    case nameTaken(String)
    case full
    /// The wallet holds no secret for the keyring's key of that name.
    case noKey(String)
    case unsupportedScheme
    /// `default` and the rescue key stay: without `default` the account no longer signs as
    /// before, and the rescue key is what recovers it.
    case cannotRemove(String)

    var errorDescription: String? {
        switch self {
        case .notStateful: "This account is not a stateful account. Upgrade it first."
        case .cannotSign: "Only a key Signet holds itself can change the keyring or sign by name yet."
        case .badName: "A key name is 1 to 31 letters, digits, “_” or “-”."
        case .nameTaken(let name): "The keyring already has a key named “\(name)”."
        case .full: "A keyring holds at most \(Keyring.maximumKeys) keys."
        case .noKey(let name): "Signet does not hold the secret of the key named “\(name)”."
        case .unsupportedScheme: "Signet can add Ed25519, secp256k1, P-256, BLS and ML-DSA-44 keys."
        case .cannotRemove(let name): "The key “\(name)” stays in the keyring."
        }
    }
}
