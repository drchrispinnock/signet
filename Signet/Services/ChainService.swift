import Foundation

/// Everything the UI needs from the chain and indexers, behind one protocol so views can be
/// driven by mock data until the Taquito bridge is in place.
protocol ChainService: Sendable {
    func tezBalance(for address: Address) async throws -> TezBalance
    func etherlinkBalance(for address: Address) async throws -> Decimal
    func tokenBalances(for address: Address) async throws -> [AssetBalance]
    func domains(for address: Address) async throws -> [String]
    /// Every Tezos Domains name the account owns or that points at it (the Domains tab);
    /// `nil` when the network has no Tezos Domains.
    func tezosDomains(for address: Address) async throws -> [TezosDomain]?
    func nfts(for address: Address) async throws -> [NFT]
    /// Tokens and NFTs from one indexer snapshot, with whether it is complete (S26).
    func portfolio(for address: Address) async throws -> Portfolio
    /// Most recent operations touching the address, newest first.
    func recentTransactions(for address: Address, limit: Int) async throws -> [TezosTransaction]

    /// Forward Tezos Domains lookup: `name.tez` → address, or `nil` if unregistered.
    func resolveDomain(_ name: String) async throws -> Address?
    /// Indexer-known identity for an address (TzProfiles via TzKT), or `nil`.
    func accountProfile(for address: Address) async throws -> AccountProfile?

    /// Cost of a transfer, computed without any secret key, with the limits to send it under.
    func estimateTransfer(from wallet: Wallet, to destination: Address, amount: Decimal) async throws -> TransferEstimate
    /// Signs and injects a transfer with exactly the approved `limits` (S14).
    func sendTransfer(from wallet: Wallet, signer: SigningKey, to destination: Address, amount: Decimal, limits: OperationLimits) async throws -> SentOperation
    /// Sends the same signed bytes again after an unknown outcome; the hash cannot change (S15).
    func pendingOperation(for address: Address) async throws -> SentOperation?
    func rebroadcast(_ sent: SentOperation) async throws -> SentOperation
    /// Waits for the operation to be included. Returns the block level.
    func waitForConfirmation(of operationHash: String) async throws -> Int

    // Delegation, staking and baking.
    func delegateInfo(for address: Address) async throws -> DelegateInfo
    /// Bakers to offer in the picker, most popular first.
    func bakers(limit: Int) async throws -> [BakerCandidate]
    func estimateStaking(_ operation: StakingOperation, from wallet: Wallet) async throws -> TransferEstimate
    /// Signs and injects a staking-family operation with exactly the approved `limits` (S14).
    func performStaking(_ operation: StakingOperation, from wallet: Wallet, signer: SigningKey, limits: OperationLimits) async throws -> SentOperation
    /// BLS proof of possession for one of our tz4 keys.
    func proofOfPossession(signer: SigningKey) async throws -> String
    /// Which consensus and companion keys need a proof on the node's protocol.
    func consensusKeyProofRule() async throws -> ConsensusKeyProofRule
    /// Vienna's proof, by the key in `signer`, that `delegate` may set it as its consensus or
    /// companion key on this chain (software keys only).
    func consensusKeyProof(signer: SigningKey, delegate: Address) async throws -> String
    /// Whether a pasted `proof` is `publicKey`'s Vienna proof for `delegate` on this chain; a
    /// malformed one is not (the node would refuse to read the request at all).
    func verifyConsensusKeyProof(_ proof: String, publicKey: String, delegate: Address) async throws -> ConsensusKeyProofCheck

    // Stateful accounts (protocol Vienna).
    /// Whether the node's protocol has stateful accounts, its chain, and `address`'s keyring.
    func accountUpgradeState(for address: Address) async throws -> AccountUpgradeState
    /// The rescue key's proof of possession and the account's acknowledgment, made and checked
    /// for the node's chain (a signing call: `account` and `rescue` carry secrets or devices).
    func signAccountUpgrade(account: SigningKey, rescue: SigningKey) async throws -> AccountUpgrade
    /// The upgrader call from `wallet` (the node checks both signatures in simulation).
    func estimateAccountUpgrade(from wallet: Wallet, upgrade: AccountUpgrade) async throws -> TransferEstimate
    /// Signs and injects the upgrade with exactly the approved `limits` (S14).
    func sendAccountUpgrade(from wallet: Wallet, signer: SigningKey, upgrade: AccountUpgrade, limits: OperationLimits) async throws -> SentOperation
    /// The proof, made by the key `signer` holds (one Signet holds itself), that the key may
    /// enter `account`'s keyring on this chain; checked before it is returned.
    func keyringProof(by signer: SigningKey, for account: Address) async throws -> String
    /// Fee and limits for `call` from the stateful account `source`, signed by its key `keyName`
    /// (whose public key is `signingPublicKey`).
    func estimateNamedCall(_ call: NamedCall, from source: Address, keyName: String, signingPublicKey: String) async throws -> TransferEstimate
    /// Signs `call` with the key `keyName` (`signer`, a `.stateful` key) and sends it with the
    /// approved limits (S14).
    func sendNamedCall(_ call: NamedCall, from source: Address, keyName: String, signer: SigningKey, limits: OperationLimits) async throws -> SentOperation
    /// The tza address `keys` (names and public keys, in order) and `salt` commit to.
    func tzaAddress(keys: [KeyringKey], salt: String) async throws -> Address
    /// Fee, burn and limits for creating `account` (funded) with `keys`, signed by its key whose
    /// public key is `signingPublicKey`.
    func estimateInitTza(_ account: TzaAccount, keys: [ProvenKey], signingPublicKey: String) async throws -> TokenTransferEstimate
    /// Creates `account`, signed by `signer` (a `.stateful` key of its keyring), with exactly the
    /// approved limits (S14).
    func sendInitTza(_ account: TzaAccount, keys: [ProvenKey], signer: SigningKey, limits: BatchLimits) async throws -> SentOperation

    // Etherlink bridge (0.9.1): a layer 1 deposit to the wallet's own account on the rollup.
    func estimateEtherlinkDeposit(from wallet: Wallet, amount: Decimal) async throws -> TransferEstimate
    /// Signs and injects the deposit with exactly the approved `limits` (S14).
    func sendEtherlinkDeposit(from wallet: Wallet, signer: SigningKey, amount: Decimal, limits: OperationLimits) async throws -> SentOperation

    // Shielded tez (TzEL): the layer 1 deposit into a deposit pool through the bridge ticketer's
    // `mint`; the rollup credits `deposit:<pubkeyHash>` and the wallet shields it from there.
    func estimateShieldDeposit(from wallet: Wallet, deposit: ShieldDeposit) async throws -> TransferEstimate
    /// Signs and injects the deposit with exactly the approved `limits` (S14).
    func sendShieldDeposit(from wallet: Wallet, signer: SigningKey, deposit: ShieldDeposit, limits: OperationLimits) async throws -> SentOperation
    /// Executing an unshield's outbox message on layer 1 (the ticketer's `burn` paying the
    /// recipient), once the rollup commitment covering it is cemented.
    func estimateOutboxExecution(from wallet: Wallet, execution: OutboxExecution) async throws -> TransferEstimate
    /// Signs and injects the execution with exactly the approved `limits` (S14).
    func sendOutboxExecution(from wallet: Wallet, signer: SigningKey, execution: OutboxExecution, limits: OperationLimits) async throws -> SentOperation

    // Etherlink alias (0.9.3), on a Layer 2 (Michelson interface) service only: whether the
    // account's EVM-side address exists on chain yet, and the gateway call that creates it.
    func etherlinkAliasStatus(for address: Address) async throws -> EtherlinkAliasStatus
    func estimateEtherlinkLink(from wallet: Wallet) async throws -> TransferEstimate
    /// Signs and injects the link call with exactly the approved `limits` (S14).
    func sendEtherlinkLink(from wallet: Wallet, signer: SigningKey, limits: OperationLimits) async throws -> SentOperation
    /// Withdrawals from the Michelson interface to Tezos: the approved-limits estimate and send.
    /// Layer 2 services only.
    func estimateEtherlinkWithdrawal(from wallet: Wallet, amount: Decimal) async throws -> TransferEstimate
    /// A signing call: pays `amount` out to the same account on layer 1 after the rollup's challenge window.
    func sendEtherlinkWithdrawal(from wallet: Wallet, signer: SigningKey, amount: Decimal, limits: OperationLimits) async throws -> SentOperation

    /// An EVM call from the account's alias through the gateway's `%call` (EVM dApps), on a
    /// Layer 2 service only. The estimate fails for a call that would revert.
    func estimateEVMCall(from wallet: Wallet, call: EVMCall) async throws -> TransferEstimate
    /// A signing call: runs `call` on the EVM side with the approved `limits` (S14).
    func sendEVMCall(from wallet: Wallet, signer: SigningKey, call: EVMCall, limits: OperationLimits) async throws -> SentOperation

    /// Signs raw bytes (hex) with no watermark, e.g. a packed "Tezos Signed Message". Returns the
    /// signer's public key and the prefixed signature (edsig/spsig/p2sig…).
    func signPayload(signer: SigningKey, payloadHex: String) async throws -> SignedPayload

    // Governance.
    func governanceInfo(for address: Address) async throws -> GovernanceInfo
    /// Injects an upvote or ballot. Returns the operation hash.
    func performGovernance(_ operation: GovernanceOperation, from wallet: Wallet, signer: SigningKey) async throws -> String

    // Etherlink governance: layer 1 contracts, called with an ordinary fee.
    /// The bakers `address` is the Etherlink voting key of on `contract` (the delegation contract's `list_voters`).
    /// The bakers `address` votes for on governance `contract`, from `votingContract` (the
    /// voting-rights contract set in Networks) or, when `nil`, the one `contract` names.
    func etherlinkVotingRights(for address: Address, contract: Address, votingContract: Address?) async throws -> [Address]
    func etherlinkGovernanceState(contract: Address, for address: Address) async throws -> EtherlinkGovernance.State
    func estimateEtherlinkGovernance(_ operation: EtherlinkGovernance.Operation, contract: Address, from wallet: Wallet) async throws -> TransferEstimate
    /// Signs and injects the call with exactly the approved `limits` (S14).
    func sendEtherlinkGovernance(_ operation: EtherlinkGovernance.Operation, contract: Address, from wallet: Wallet, signer: SigningKey, limits: OperationLimits) async throws -> SentOperation

    // FA2 tokens (NFT Transfer and Burn, 0.9.13): one `transfer` call per contract in one
    // operation group, estimated with a read-only signer and sent with exactly the approved
    // per-operation limits (S14).
    func estimateTokenTransfer(_ request: TokenTransferRequest, from wallet: Wallet) async throws -> TokenTransferEstimate
    func sendTokenTransfer(_ request: TokenTransferRequest, from wallet: Wallet, signer: SigningKey, limits: BatchLimits) async throws -> SentOperation
}

/// Everything the indexer knows the account holds, and how much of it was fetched (S26): a
/// partial page or an unavailable indexer is said so, never shown as "no tokens".
struct Portfolio: Equatable, Sendable {
    enum State: Equatable, Sendable {
        case complete
        /// The indexer has more than was fetched; older holdings may be missing.
        case partial(fetched: Int)
        case unavailable(String)
    }
    var tokens: [AssetBalance]
    var nfts: [NFT]
    var state: State

    static let empty = Portfolio(tokens: [], nfts: [], state: .complete)

    /// Every holding tagged as Etherlink's.
    func onLayer2() -> Portfolio {
        Portfolio(tokens: tokens.map { $0.onLayer2() }, nfts: nfts.map { $0.onLayer2() }, state: state)
    }

    /// This (layer 1) portfolio with Etherlink's holdings added: tokens appended, NFTs of both
    /// layers newest first so they intermingle. The state stays layer 1's: an unavailable
    /// layer 1 indexer keeps the last known lists, Etherlink's included.
    func adding(_ other: Portfolio) -> Portfolio {
        Portfolio(tokens: tokens + other.tokens, nfts: Self.newestFirst(nfts + other.nfts), state: state)
    }

    /// `nfts` by date, newest first; undated ones keep their place after the dated (the sort is stable).
    static func newestFirst(_ nfts: [NFT]) -> [NFT] {
        nfts.sorted { a, b in
            switch (a.date, b.date) {
            case (let x?, let y?): x > y
            case (.some, nil): true
            default: false
            }
        }
    }
}

extension ChainService {
    func tezosDomains(for address: Address) async throws -> [TezosDomain]? { nil }
    func accountUpgradeState(for address: Address) async throws -> AccountUpgradeState { throw UpgradeError.notAvailable }
    func signAccountUpgrade(account: SigningKey, rescue: SigningKey) async throws -> AccountUpgrade { throw UpgradeError.notAvailable }
    func estimateAccountUpgrade(from wallet: Wallet, upgrade: AccountUpgrade) async throws -> TransferEstimate { throw UpgradeError.notAvailable }
    func sendAccountUpgrade(from wallet: Wallet, signer: SigningKey, upgrade: AccountUpgrade, limits: OperationLimits) async throws -> SentOperation { throw UpgradeError.notAvailable }
    func keyringProof(by signer: SigningKey, for account: Address) async throws -> String { throw UpgradeError.notAvailable }
    func estimateNamedCall(_ call: NamedCall, from source: Address, keyName: String, signingPublicKey: String) async throws -> TransferEstimate { throw UpgradeError.notAvailable }
    func sendNamedCall(_ call: NamedCall, from source: Address, keyName: String, signer: SigningKey, limits: OperationLimits) async throws -> SentOperation { throw UpgradeError.notAvailable }
    func tzaAddress(keys: [KeyringKey], salt: String) async throws -> Address { throw TzaError.notAvailable }
    func estimateInitTza(_ account: TzaAccount, keys: [ProvenKey], signingPublicKey: String) async throws -> TokenTransferEstimate { throw TzaError.notAvailable }
    func sendInitTza(_ account: TzaAccount, keys: [ProvenKey], signer: SigningKey, limits: BatchLimits) async throws -> SentOperation { throw TzaError.notAvailable }
    func estimateEtherlinkWithdrawal(from wallet: Wallet, amount: Decimal) async throws -> TransferEstimate { throw ChainError.notALayer2Service }
    func sendEtherlinkWithdrawal(from wallet: Wallet, signer: SigningKey, amount: Decimal, limits: OperationLimits) async throws -> SentOperation { throw ChainError.notALayer2Service }
    func estimateEVMCall(from wallet: Wallet, call: EVMCall) async throws -> TransferEstimate { throw ChainError.notALayer2Service }
    func sendEVMCall(from wallet: Wallet, signer: SigningKey, call: EVMCall, limits: OperationLimits) async throws -> SentOperation { throw ChainError.notALayer2Service }

    func pendingOperation(for address: Address) async throws -> SentOperation? { nil }
    func portfolio(for address: Address) async throws -> Portfolio {
        async let tokens = tokenBalances(for: address)
        async let nfts = nfts(for: address)
        return Portfolio(tokens: try await tokens, nfts: try await nfts, state: .complete)
    }
}

struct SignedPayload: Equatable, Sendable {
    let publicKey: String
    let signature: String
}

/// Errors the UI distinguishes from generic failures.
enum ChainError: LocalizedError, Equatable {
    /// The node has no record of this account: it has never received tez on this network.
    case accountNotOnChain(Address)
    /// The password did not decrypt the wallet's key.
    case wrongPassphrase
    /// The user declined on the Ledger.
    case ledgerDeclined
    /// The Ledger is showing the dashboard or another app.
    case ledgerAppNotOpen
    /// The Ledger is locked (PIN screen).
    case ledgerLocked
    /// No Ledger on USB.
    case ledgerNotConnected
    /// The connected Ledger derives a different key at this path (wrong device or seed).
    case ledgerWrongDevice(String)
    /// The secret key on disk does not derive the account's address (edited or swapped directory).
    case keyAddressMismatch(String)
    /// The network has Etherlink off or no Etherlink node to ask.
    case noEtherlinkNode
    /// The network has no known bridge contract for depositing to Etherlink.
    case noEtherlinkBridge
    /// Asked of a layer 1 service: alias status and linking live on the Layer 2 node.
    case notALayer2Service
    /// The Layer 2 node still derives EVM aliases as before Etherlink 8.0.
    case etherlinkAliasNotUpgraded
    /// A token transfer with no tokens, a bad contract, token id or amount, or an amount of 0.
    case invalidTokenTransfer
    /// A node answered with another chain's id than the one pinned for it (S12).
    case wrongChain(expected: String, found: String)
    /// Estimating an unrevealed tz4 account's operation: the reveal needs the key's BLS proof of
    /// possession, which only the secret key can make (`ChainService.proofOfPossession`).
    case proofOfPossessionRequired
    /// Vienna: the consensus or companion key came without its proof (`missing_consensus_key_proof`).
    case consensusKeyProofMissing
    /// Vienna: the proof is not this key's for this baker on this chain (`incorrect_consensus_key_proof`).
    case consensusKeyProofIncorrect
    /// A pasted proof that is not one well-formed signature (extra text, a damaged character).
    case consensusKeyProofMalformed
    /// The node refused to simulate because the source cannot pay: it holds no tez on this
    /// network (`empty_implicit_contract`) or too little for the fee (`balance_too_low`).
    case cannotPayFee

    var errorDescription: String? {
        switch self {
        case .accountNotOnChain: "Key not found on chain"
        case .noEtherlinkNode: "\(Brand.l2) is not enabled for this network."
        case .noEtherlinkBridge: "Signet knows no \(Brand.l2) bridge for this network."
        case .notALayer2Service: "This needs the Layer 2 node."
        case .etherlinkAliasNotUpgraded: "This network has not upgraded to \(Brand.l2) 8.0 yet, which changes the account's address on the EVM side. Linking waits for the upgrade."
        case .invalidTokenTransfer: "Choose at least one token and a whole number of editions, up to \(TokenTransferRequest.maxTokens) tokens at once."
        case .wrongChain(let expected, let found): "The node serves chain \(found), not \(expected)."
        case .proofOfPossessionRequired: "This account's first operation reveals its key with a proof of possession, which needs the secret key."
        case .cannotPayFee: "This account holds no tez on this network, or too little to pay the fee."
        case .consensusKeyProofMalformed: "That is not a proof: the field should hold a single signature (edsig…, spsig1…, p2sig… or BLsig…) and nothing else. Clear it and paste the proof again."
        case .consensusKeyProofMissing: "On this network every consensus and companion key needs its proof of possession."
        case .consensusKeyProofIncorrect: "The proof of possession is not this key's proof for this baker on this network. Make it again with octez-client create consensus key proof for <key> and delegate <baker>, on the network the baker is on."
        case .wrongPassphrase: "Incorrect password for this account."
        case .ledgerDeclined: "Declined on the Ledger."
        case .ledgerAppNotOpen: "Open the Tezos app on your Ledger and try again."
        case .ledgerLocked: "Unlock your Ledger and try again."
        case .ledgerNotConnected: "No Ledger is connected. Plug it in, unlock it and open the Tezos app."
        case .ledgerWrongDevice(let detail): detail
        case .keyAddressMismatch(let detail): detail
        }
    }

    /// Recognises the bridge's error text for the cases above, so every signing path maps them
    /// the same way (`TaquitoBridge.BridgeError.typed` is the one place that applies it).
    static func fromBridgeMessage(_ message: String) -> ChainError? {
        let lower = message.lowercased()
        if lower.contains("decrypt") || lower.contains("passphrase") { return .wrongPassphrase }
        if lower.contains("0x6985") || lower.contains("denied by the user") || lower.contains("conditions_of_use_not_satisfied") { return .ledgerDeclined }
        if lower.contains("0x5515") || lower.contains("locked_device") || lower.contains("locked device") { return .ledgerLocked }
        if lower.contains("0x6e00") || lower.contains("0x6d00") || lower.contains("0x6511") || lower.contains("0x6e01") || lower.contains("0x6d02")
            || lower.contains("cla_not_supported") || lower.contains("ins_not_supported") { return .ledgerAppNotOpen }
        if lower.contains("no ledger is connected") || lower.contains("was unplugged") { return .ledgerNotConnected }
        if lower.contains("does not hold this key") { return .ledgerWrongDevice(message) }
        if lower.contains("does not derive the account's address") { return .keyAddressMismatch(message) }
        if lower.contains("proof of possession required") { return .proofOfPossessionRequired }
        if lower.contains("missing_consensus_key_proof") { return .consensusKeyProofMissing }
        if lower.contains("incorrect_consensus_key_proof") { return .consensusKeyProofIncorrect }
        if lower.contains("empty_implicit_contract") || lower.contains("empty implicit contract")
            || lower.contains("balance_too_low") || lower.contains("subtraction_underflow") { return .cannotPayFee }
        return nil
    }
}

extension TaquitoBridge.BridgeError {
    /// The `ChainError` this failure stands for when the bridge's text is one every signing path
    /// words the same way (wrong password, Ledger trouble, a key for another address); otherwise
    /// the bridge error itself, untouched.
    var asChainError: any Error {
        if case .javaScript(let message) = self, let known = ChainError.fromBridgeMessage(message) { return known }
        return self
    }

    /// Runs a bridge call and rethrows a bridge failure through `asChainError`. Any other error
    /// passes through unchanged, so a typed catch keeps exactly its scope.
    static func typed<T>(_ body: () async throws -> T) async throws -> T {
        do {
            return try await body()
        } catch let error as TaquitoBridge.BridgeError {
            throw error.asChainError
        }
    }
}

/// Whether a tz account's address on Etherlink's EVM side exists on chain. The address itself
/// is a pure function of the tz address (`EtherlinkAlias`), but the rollup only creates the
/// account behind it, with the forwarder that passes tez on to the tz account, when the
/// account makes its first cross-interface call. Before that, the gateway's `resolveAddress`
/// view reports the address as derived (1) rather than recorded (0), and tez sent to it sit at
/// an address nobody controls.
enum EtherlinkAliasStatus: Equatable, Sendable {
    /// Recorded on chain: tez sent to the alias reach the account.
    case linked(evmAddress: String)
    /// Only derived so far: the account must link itself first.
    case unlinked(evmAddress: String)
    /// The node still answers the alias from before Etherlink 8.0 (`EtherlinkAlias.legacyAddress`):
    /// the network has not upgraded, so no alias is shown or linked until it does.
    case awaitingUpgrade

    var isLinked: Bool { if case .linked = self { true } else { false } }
    var evmAddress: String? {
        switch self {
        case .linked(let address), .unlinked(let address): address
        case .awaitingUpgrade: nil
        }
    }
}

/// A layer 1 deposit into a TzEL deposit pool: the ticketer to call, the rollup it feeds, the
/// pool (`pubkey_hash`, hex) and the tez to attach.
struct ShieldDeposit: Hashable, Sendable {
    let ticketer: Address
    let rollup: String
    let pubkeyHash: String
    let amount: Decimal
}

/// A rollup outbox message to execute on layer 1: the rollup, the cemented commitment the
/// rollup node proved it against and that proof (hex).
struct OutboxExecution: Hashable, Sendable {
    let rollup: String
    let cementedCommitment: String
    let outputProof: String
}
