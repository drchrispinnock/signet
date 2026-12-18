import Foundation

/// A tza account (protocol Vienna): an account that is a keyring from the start, with no key of
/// its own. Its address commits to the keyring (names and public keys, without proofs) and a salt
/// of at most 32 bytes, so it is known before the account exists. It is created in two steps:
/// a plain transfer funds the address, then its `init_account` (paid by the account itself)
/// installs the keyring, every key with its proof of possession for the tza address, signed by
/// name with a key of that keyring. Vienna requires a `default` key and an SLH-DSA `rescue_key`.
/// Signet keeps the record from the moment the keys are made, before anything is funded, so an
/// interrupted creation can always be finished (`AppState.tzaAccounts`), and writes the account
/// to the `contracts` alias file as octez-client's `init tza account` does.
struct TzaAccount: Codable, Hashable, Sendable {
    /// The account's alias (in `contracts`).
    var alias: String
    var address: Address
    /// The network it was made for, by name, and that network's chain id when known: a keyring
    /// lives on one chain, so the account exists only there.
    var network: String
    var chainID: String?
    /// The salt, in lowercase hexadecimal.
    var salt: String
    /// The keyring it commits to, in order: `default` first, `rescue_key` last.
    var keys: [KeyringKey]

    /// The keyring with every key's proof, in order; `nil` while a proof is missing.
    func provenKeys(proofs: [String: String]) -> [ProvenKey]? {
        let proven = keys.compactMap { key in proofs[key.publicKey].map { ProvenKey(name: key.name, publicKey: key.publicKey, proof: $0) } }
        return proven.count == keys.count ? proven : nil
    }

    /// As the bridge's `tzaAddress` and `initTzaParams` read keys.
    static func keysJSON(_ keys: [KeyringKey]) -> String {
        let objects = keys.map { ["name": $0.name, "publicKey": $0.publicKey] }
        return String(data: (try? JSONSerialization.data(withJSONObject: objects, options: [.sortedKeys])) ?? Data("[]".utf8), encoding: .utf8) ?? "[]"
    }

    static func keysJSON(_ keys: [ProvenKey]) -> String {
        let objects = keys.map { ["name": $0.name, "publicKey": $0.publicKey, "proof": $0.proof] }
        return String(data: (try? JSONSerialization.data(withJSONObject: objects, options: [.sortedKeys])) ?? Data("[]".utf8), encoding: .utf8) ?? "[]"
    }

    /// A fresh random salt of 32 bytes, as octez-client makes one.
    static func randomSalt() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    /// The schemes the `default` key of a new tza account can have: ML-DSA-44 first (a tza
    /// account is where a post-quantum key signs for itself), then tz1 to tz3. tz4 and SLH-DSA
    /// are left out: BLS needs a proof of possession of its own kind and SLH-DSA signatures make
    /// every operation dear.
    static let defaultKeySchemes: [AddressScheme] = [.tz5, .tz1, .tz2, .tz3]
}

enum TzaError: LocalizedError, Equatable {
    case notAvailable
    case notFunded
    case alreadyCreated
    case unknown(String)

    var errorDescription: String? {
        switch self {
        case .notAvailable: "This network does not have tza accounts."
        case .notFunded: "The account holds no tez yet: fund it first, since it pays for its own creation."
        case .alreadyCreated: "This account already exists on the chain."
        case .unknown(let address): "Signet has no record of how \(address) was made, so it cannot create it."
        }
    }
}

/// Settings > Accounts: "Show tza accounts only on their own network" (UserDefaults
/// `tzaOnOwnNetworkOnly`, on by default). A tza account exists on the one chain its keyring was
/// created on, so elsewhere it is an address nobody can use; with this on, the account list
/// leaves it out on every other network. An account Signet has no record of (made by
/// octez-client) is always shown.
enum TzaVisibility {
    static let key = "tzaOnOwnNetworkOnly"
    static var isOn: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }
}
