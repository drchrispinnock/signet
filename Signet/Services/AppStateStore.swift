import Foundation

/// UI state remembered between launches: which wallet was showing, which network was chosen
/// and any custom nodes.
struct AppState: Codable, Equatable, Sendable {
    var selectedWalletAlias: String?
    var networkName: String?
    /// Custom RPC nodes by network name, for networks where the user replaced the default.
    var nodeURLs: [String: String]?
    /// Layer 2 on or off by network name, only where the user changed it from the default
    /// (`Network.l2EnabledByDefault`: on for Mainnet, Shadownet and Previewnet, off elsewhere).
    var l2Enabled: [String: Bool]?
    /// Etherlink RPC nodes by network name, where the user replaced (or supplied) one.
    var l2NodeURLs: [String: String]?
    /// Shielded transactions on by network name, only where the user turned them on.
    var shieldedEnabled: [String: Bool]?
    /// TzEL services by network name, then by `ShieldedConfig.Setting` raw value: where the
    /// user replaced what we ship, or filled in a network we ship nothing for. Written by the
    /// model as fields are applied (`remember` leaves it alone), read back by `resolved`.
    var shieldedSettings: [String: [String: String]]?
    /// TzKT API, explorer and faucet links by network name, then by `Network.Service` raw
    /// value, only where the user replaced the default; an empty string means the link is off.
    var serviceURLs: [String: [String: String]]?
    /// Etherlink governance contracts by network name, then by `EtherlinkGovernance.Process`
    /// raw value, only where the user replaced what we ship; an empty string turns the process off.
    /// The voting-rights contract is kept here too, under `votingRightsKey`; empty means "the
    /// one the governance contracts name".
    var etherlinkGovernance: [String: [String: String]]?
    /// Set once Layer 2 has been switched on for the networks where it became the default
    /// (0.9.23); see `turnLayer2OnOnce()`.
    var layer2TurnedOnByDefault: Bool?
    /// The key of a stateful account's keyring chosen to sign its layer 1 operations ("Signs
    /// with"), as its public key, by "<network>|<address>"; only where another than the
    /// account's own key was chosen.
    var preferredSigningKeys: [String: String]?
    /// Keyring proofs Signet made, by "<chain id>|<account>|<public key>": not secret, and kept so
    /// that replacing a keyring later need not open every key again (the rescue key above all).
    var keyringProofs: [String: String]?
    /// The name each keyring key had before a change Signet made renamed it, by
    /// "<network>|<account>" then public key: shown as "was …" (the chain keeps only the current).
    var formerKeyNames: [String: [String: String]]?
    /// The tza accounts Signet made, by address, from the moment their keys were made: what
    /// finishing an interrupted creation needs, and on which network each account lives.
    var tzaAccounts: [String: TzaAccount]?
    /// tza addresses added to the address book: watch-only, though `contracts` names them like
    /// the user's own tza accounts.
    var watchedTza: [String]?
}

extension AppState {
    /// `base` with everything saved for it applied: its node, its Layer 2 switch and node, and
    /// its links. Saved text that is not a URL is ignored; Layer 2 is as the network ships it (on for Mainnet, Shadownet and Previewnet) unless saved otherwise.
    func resolved(_ base: Network) -> Network {
        var network = base
        if let saved = nodeURLs?[base.name], let url = Network.nodeURL(from: saved) { network = network.usingNode(url) }
        let l2Node = l2NodeURLs?[base.name].flatMap(Network.nodeURL(from:)) ?? base.l2DefaultRPCURL
        network = network.usingL2(enabled: l2Enabled?[base.name] ?? base.l2EnabledByDefault, node: l2Node)
        network = network.usingShielded(enabled: shieldedEnabled?[base.name] ?? false)
        let fields = shieldedFields(for: base)
        var shielded = ShieldedConfig(fields: fields)
        // The shipped producer address stays the bundled resource unless it was replaced.
        if let shipped = base.shieldedDefault, fields[.producerAddress] == shipped.text(for: .producerAddress) { shielded?.producer = shipped.producer }
        network = network.usingShielded(config: shielded)
        for service in Network.Service.allCases {
            guard let saved = serviceURLs?[base.name]?[service.rawValue] else { continue }
            // "" is a link the user turned off; anything that is not a URL is ignored.
            if saved.isEmpty {
                network = network.using(nil, for: service)
            } else if let url = Network.nodeURL(from: saved) {
                network = network.using(url, for: service)
            }
        }
        for process in EtherlinkGovernance.Process.allCases {
            guard let saved = etherlinkGovernance?[base.name]?[process.rawValue] else { continue }
            // "" is a process the user turned off; anything that is not a contract address is ignored.
            if saved.isEmpty {
                network = network.usingEtherlinkGovernance(nil, for: process)
            } else if let contract = EtherlinkGovernance.contractAddress(from: saved) {
                network = network.usingEtherlinkGovernance(contract, for: process)
            }
        }
        if let saved = etherlinkGovernance?[base.name]?[Self.votingRightsKey] {
            network = network.usingEtherlinkVotingContract(saved.isEmpty ? nil : EtherlinkGovernance.contractAddress(from: saved) ?? base.defaultEtherlinkVotingContract)
        }
        return network
    }

    static let votingRightsKey = "voting"

    /// Networks whose Layer 2 became on by default in 0.9.23.
    static let layer2OnByDefault = ["Mainnet", "Shadownet"]

    /// Once only: Layer 2 was on by default in 0.9 and 0.9.1, off from 0.9.2, and on again for
    /// Mainnet and Shadownet from 0.9.23, so a saved "off" for them (from any of those versions)
    /// is dropped and Layer 2 comes on. The marker keeps it from happening again, so a user who
    /// turns Layer 2 off afterwards keeps it off. Returns whether anything changed (to be saved).
    mutating func turnLayer2OnOnce() -> Bool {
        guard layer2TurnedOnByDefault != true else { return false }
        layer2TurnedOnByDefault = true
        if var flags = l2Enabled {
            for name in Self.layer2OnByDefault where flags[name] == false { flags[name] = nil }
            l2Enabled = flags.isEmpty ? nil : flags
        }
        return true
    }

    /// Records `net`'s node, Layer 2 choices and links, each only where it differs from the
    /// defaults, so the maps stay sparse and `nil` when nothing is custom.
    mutating func remember(_ net: Network) {
        rememberNode(of: net)
        rememberL2(of: net)
        rememberShielded(of: net)
        rememberServices(of: net)
        rememberEtherlinkGovernance(of: net)
    }

    mutating func rememberNode(of net: Network) {
        var nodes = nodeURLs ?? [:]
        nodes[net.name] = net.isUsingDefaultNode ? nil : net.rpcURL.absoluteString
        nodeURLs = nodes.isEmpty ? nil : nodes
    }

    /// Layer 2 is saved only where it differs from the network's default, as is its node.
    mutating func rememberL2(of net: Network) {
        var nodes = l2NodeURLs ?? [:]
        nodes[net.name] = net.isUsingDefaultL2Node ? nil : net.l2RPCURL?.absoluteString
        l2NodeURLs = nodes.isEmpty ? nil : nodes
        var flags = l2Enabled ?? [:]
        flags[net.name] = net.l2Enabled == net.l2EnabledByDefault ? nil : net.l2Enabled
        l2Enabled = flags.isEmpty ? nil : flags
    }

    /// Shielded transactions are off by default everywhere; only "on" is saved.
    mutating func rememberShielded(of net: Network) {
        var flags = shieldedEnabled ?? [:]
        flags[net.name] = net.shieldedEnabled ? true : nil
        shieldedEnabled = flags.isEmpty ? nil : flags
    }

    /// Every TzEL item of `base` as text: what we ship, overlaid with what the user saved
    /// (saved text that is not valid for its item is ignored). Blank where neither has it.
    func shieldedFields(for base: Network) -> [ShieldedConfig.Setting: String] {
        var fields: [ShieldedConfig.Setting: String] = [:]
        for setting in ShieldedConfig.Setting.allCases {
            if let shipped = base.shieldedDefault?.text(for: setting), !shipped.isEmpty { fields[setting] = shipped }
            if let saved = shieldedSettings?[base.name]?[setting.rawValue], let valid = setting.normalised(saved) { fields[setting] = valid }
        }
        return fields
    }

    /// Keeps one TzEL item of `base`: `nil` or the shipped text drops the entry, so the map
    /// holds only what differs from what we ship.
    mutating func setShieldedField(_ text: String?, for setting: ShieldedConfig.Setting, of base: Network) {
        var all = shieldedSettings ?? [:]
        var fields = all[base.name] ?? [:]
        fields[setting.rawValue] = (text == nil || text == base.shieldedDefault?.text(for: setting)) ? nil : text
        all[base.name] = fields.isEmpty ? nil : fields
        shieldedSettings = all.isEmpty ? nil : all
    }

    /// TzKT, explorer and faucet links ("" for a link turned off).
    mutating func rememberServices(of net: Network) {
        var all = serviceURLs ?? [:]
        var links = all[net.name] ?? [:]
        for service in Network.Service.allCases {
            links[service.rawValue] = net.isUsingDefault(service) ? nil : (net.url(for: service)?.absoluteString ?? "")
        }
        all[net.name] = links.isEmpty ? nil : links
        serviceURLs = all.isEmpty ? nil : all
    }

    /// Etherlink governance contracts ("" for a process turned off).
    mutating func rememberEtherlinkGovernance(of net: Network) {
        var all = etherlinkGovernance ?? [:]
        var contracts = all[net.name] ?? [:]
        for process in EtherlinkGovernance.Process.allCases {
            contracts[process.rawValue] = net.isUsingDefaultEtherlinkGovernance(process) ? nil : (net.etherlinkGovernance[process]?.value ?? "")
        }
        contracts[Self.votingRightsKey] = net.isUsingDefaultEtherlinkVotingContract ? nil : (net.etherlinkVotingContract?.value ?? "")
        all[net.name] = contracts.isEmpty ? nil : contracts
        etherlinkGovernance = all.isEmpty ? nil : all
    }
}

protocol AppStateStore: Sendable {
    func load() -> AppState
    func save(_ state: AppState) throws
}

/// `~/.signet/state`, a small JSON file next to the wallet files.
struct FileAppStateStore: AppStateStore {
    let url: URL

    init(directory: URL = TezosClientStore.defaultDirectory) {
        url = directory.appendingPathComponent("state")
    }

    func load() -> AppState {
        guard let data = try? Data(contentsOf: url),
              let state = try? JSONDecoder().decode(AppState.self, from: data)
        else { return AppState() }
        return state
    }

    func save(_ state: AppState) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try PrivateFile.write(try encoder.encode(state), to: url)
    }
}

/// For previews and tests. Share one instance between two models to simulate a relaunch.
final class InMemoryAppStateStore: AppStateStore, @unchecked Sendable {
    private let lock = NSLock()
    private var state: AppState

    init(_ state: AppState = AppState()) {
        self.state = state
    }

    func load() -> AppState { lock.withLock { state } }
    func save(_ state: AppState) throws { lock.withLock { self.state = state } }
}
