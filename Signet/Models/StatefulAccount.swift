import Foundation

/// Stateful accounts (protocol Vienna). An implicit account (tz1 to tz4) upgrades by calling the
/// native upgrader with a rescue key; from then on the account has a keyring, named keys whose
/// hash (the authenticator hash, 32 bytes) the chain keeps. The address, balance, delegate and
/// key stay as they are, and the account's own key (named `default` in the keyring) still signs
/// its operations with a plain signature.

/// One named key of a keyring.
struct KeyringKey: Equatable, Hashable, Sendable, Codable {
    let name: String
    /// Base58 public key (edpk…, SLpk…, …).
    let publicKey: String
}

/// Where an account stands, read from the node.
struct AccountUpgradeState: Equatable, Sendable {
    /// The upgrader's address; `nil` when the network's protocol has no stateful accounts.
    let upgrader: Address?
    let chainID: String
    /// The keyring's hash (64 hex digits); `nil` for an account that is not stateful.
    let authenticatorHash: String?
    /// The keyring; `nil` for an account that is not stateful.
    let keyring: [KeyringKey]?

    var isAvailable: Bool { upgrader != nil }
    var isStateful: Bool { authenticatorHash != nil }
    /// The rescue key in the keyring, SLpk….
    var rescuePublicKey: String? { keyring?.first { $0.name == StatefulAccount.rescueKeyName }?.publicKey }
}

/// The upgrader call, signed: the rescue key, its proof of possession for the account on the
/// chain, and the account's acknowledgment of the statement (`statement`, as the upgrader
/// rebuilds it).
struct AccountUpgrade: Equatable, Sendable {
    let chainID: String
    let account: Address
    let rescuePublicKey: String
    let rescueProof: String
    let acknowledgment: String
    let statement: String
}

enum StatefulAccount {
    /// The name the upgrader gives the rescue key in the keyring.
    static let rescueKeyName = "rescue_key"
    /// The name of the account's own key in the keyring.
    static let defaultKeyName = "default"
    /// The upgrader, at the same address on every chain that has one.
    static let upgrader = Address("KT1UpgradeToStatefuLAccountNow2YZN5k")

    /// The alias a new rescue key of `account` is stored under: `<alias> (Rescue)`, then
    /// `(Rescue 2)` and on, skipping every alias in `taken`.
    static func rescueAlias(for account: String, taken: Set<String>) -> String {
        let base = "\(account) (Rescue)"
        if !taken.contains(base) { return base }
        var n = 2
        while taken.contains("\(account) (Rescue \(n))") { n += 1 }
        return "\(account) (Rescue \(n))"
    }

    /// The aliases an earlier attempt may have stored `account`'s rescue key under (the first
    /// builds wrote `<alias>-rescue`).
    static func earlierRescueAliases(for account: String) -> [String] {
        ["\(account) (Rescue)", "\(account)-rescue"]
    }

    /// The public key of a clear SLH-DSA secret key (SLsk…): FIPS 205 keeps it as the last 32
    /// bytes of the 64-byte secret key. `nil` for anything else.
    static func rescuePublicKey(ofSecretKey secretKey: String) -> String? {
        guard let body = Base58.checkDecode(secretKey), body.count == TezosPrefix.slsk.count + 64,
              Array(body.prefix(TezosPrefix.slsk.count)) == TezosPrefix.slsk else { return nil }
        return Base58.checkEncode(prefix: TezosPrefix.slpk, payload: Array(body.suffix(32)))
    }
}

enum UpgradeError: LocalizedError, Equatable {
    /// The network's protocol has no stateful accounts (no upgrader).
    case notAvailable
    case alreadyStateful
    /// Only tz1 to tz4 accounts whose key can sign a message (not AirGap, not watch-only).
    case cannotUpgrade
    /// The node answered something else than what was signed.
    case unexpectedReply(String)

    var errorDescription: String? {
        switch self {
        case .notAvailable: "This network does not have stateful accounts."
        case .alreadyStateful: "This account is a stateful account already."
        case .cannotUpgrade: "Only tz1 to tz4 accounts whose key Signet can sign messages with can be upgraded."
        case .unexpectedReply(let detail): "Unexpected reply while preparing the upgrade: \(detail)"
        }
    }
}

extension Wallet {
    /// An SLH-DSA key (SLpk…): on Vienna, a rescue key or a key added to a keyring
    /// (`WalletViewModel.isRescueKey` tells them apart). Its tz6 address holds no tez of its own;
    /// it lives in the wallet directory as octez-client keeps one (`gen keys --sig slhdsa`).
    var isSLHDSAKey: Bool { publicKey?.hasPrefix("SLpk") == true }
}
