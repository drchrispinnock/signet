import CryptoKit
import Foundation

/// Static data matching the sketch in spec/EXAMPLE.png. Used for previews and tests.
struct MockChainService: ChainService {
    static let captainStake = Address("tz1dCaMnnMJk76UodjewCK67ABiXWjcKj73N")

    /// Addresses the mock chain has never seen (tests of keys in use on a network).
    nonisolated(unsafe) static var unseenAccounts: Set<Address> = []

    func tezBalance(for address: Address) async throws -> TezBalance {
        if Self.unseenAccounts.contains(address) { throw ChainError.accountNotOnChain(address) }
        return TezBalance(spendable: Decimal(string: "1361.43")!, staked: 3000)
    }

    func etherlinkBalance(for address: Address) async throws -> Decimal {
        Decimal(string: "5432.1")!
    }

    func tokenBalances(for address: Address) async throws -> [AssetBalance] {
        guard address == Self.captainStake else { return [] }
        return [
            AssetBalance(id: "KT1FfjhvJZppBFQuUzNAdFPR1Z2jpD4XiXrF:0", kind: .token(contract: "KT1FfjhvJZppBFQuUzNAdFPR1Z2jpD4XiXrF", tokenId: "0"), name: "Aubergine", symbol: "GINE", amount: 30_000, standard: "fa2"),
            AssetBalance(id: "KT1MZg99PxMDEENwB4Fi64xkqAVh5d1rv8Z9:0", kind: .token(contract: "KT1MZg99PxMDEENwB4Fi64xkqAVh5d1rv8Z9", tokenId: "0"), name: "Tezos Pepe", symbol: "PEPE", amount: 5_000, standard: "fa2"),
            AssetBalance(id: "KT1VaEsVNiBoA56eToEK6n6BcPgh1tdx9eXi:0", kind: .token(contract: "KT1VaEsVNiBoA56eToEK6n6BcPgh1tdx9eXi", tokenId: "0"), name: "Temple Key", symbol: "TKEY", amount: Decimal(string: "1.047540545999871429")!, standard: "fa2"),
        ]
    }

    func domains(for address: Address) async throws -> [String] {
        address == Self.captainStake ? ["captstake.tez"] : ["mytez.tez"]
    }

    func tezosDomains(for address: Address) async throws -> [TezosDomain]? {
        let year: TimeInterval = 365 * 86_400
        return [
            TezosDomain(name: "mytez.tez", address: address, owner: address, expires: Date().addingTimeInterval(2 * year), isReverseRecord: true),
            TezosDomain(name: "shop.mytez.tez", address: Self.captainStake, owner: address, expires: nil, isReverseRecord: false),
            TezosDomain(name: "gift.tez", address: address, owner: Self.captainStake, expires: Date().addingTimeInterval(20 * 86_400), isReverseRecord: false),
        ]
    }

    func nfts(for address: Address) async throws -> [NFT] {
        (1...6).map { NFT(id: "mock:\($0)", contract: "KT1mock", tokenId: "\($0)", name: "NFT \($0)", balance: 1, thumbnailURL: nil) }
    }

    func recentTransactions(for address: Address, limit: Int) async throws -> [TezosTransaction] {
        let now = Date()
        return [
            TezosTransaction(id: "1", hash: "ooAAA111", level: 9_000_010, timestamp: now.addingTimeInterval(-3_600), kind: .transaction, direction: .incoming,
                             counterparty: Self.captainStake, counterpartyAlias: "Captain Stake", amount: 12.5, fee: 0, entrypoint: nil, isApplied: true),
            TezosTransaction(id: "2", hash: "ooBBB222", level: 9_000_000, timestamp: now.addingTimeInterval(-86_400), kind: .transaction, direction: .outgoing,
                             counterparty: Address("KT1RJ6PbjHpwc3M5rw5s2Nbmefwbuwbdxton"), counterpartyAlias: "objkt.com Marketplace", amount: 0, fee: 0.000521, entrypoint: "collect", isApplied: true),
            TezosTransaction(id: "3", hash: "ooCCC333", level: 8_999_000, timestamp: now.addingTimeInterval(-3 * 86_400), kind: .delegation, direction: .outgoing,
                             counterparty: Self.captainStake, counterpartyAlias: "Captain Stake", amount: 0, fee: 0.0003, entrypoint: nil, isApplied: true),
            TezosTransaction(id: "4", hash: "ooDDD444", level: 8_990_000, timestamp: now.addingTimeInterval(-9 * 86_400), kind: .transaction, direction: .outgoing,
                             counterparty: Address("tz2BFTyPeYRzxd5aiBchbXN3WCZhx7BqbMBq"), counterpartyAlias: nil, amount: 3, fee: 0.0004, entrypoint: nil, isApplied: false),
        ]
    }

    func resolveDomain(_ name: String) async throws -> Address? {
        name.lowercased() == "captstake.tez" ? Self.captainStake : nil
    }

    func accountProfile(for address: Address) async throws -> AccountProfile? {
        address == Self.captainStake ? AccountProfile(name: "Captain Stake", twitter: "captstake", description: "Truth, Justice, Staking.") : nil
    }

    func estimateTransfer(from wallet: Wallet, to destination: Address, amount: Decimal) async throws -> TransferEstimate {
        let burn: Decimal = destination == Self.captainStake ? 0 : Decimal(string: "0.06425")!
        return TransferEstimate(fee: Decimal(string: "0.000521")!, burn: burn, total: amount + Decimal(string: "0.000521")! + burn, gasLimit: 169, storageLimit: burn > 0 ? 257 : 0,
                                limits: OperationLimits(feeMutez: "521", gasLimit: 169, storageLimit: burn > 0 ? 257 : 0))
    }

    func sendTransfer(from wallet: Wallet, signer: SigningKey, to destination: Address, amount: Decimal, limits: OperationLimits) async throws -> SentOperation {
        if wallet.keyKind == .encrypted, case .secret(_, let passphrase, _) = signer, passphrase != "correct horse" { throw ChainError.wrongPassphrase }
        return SentOperation(hash: "ooMockOperationHash1111111111111111111111111111111111", signedBytes: "ab")
    }

    func rebroadcast(_ sent: SentOperation) async throws -> SentOperation { SentOperation(hash: sent.hash, signedBytes: sent.signedBytes) }

    func waitForConfirmation(of operationHash: String) async throws -> Int {
        9_000_000
    }

    func delegateInfo(for address: Address) async throws -> DelegateInfo {
        if address == Self.captainStake {
            return DelegateInfo(delegate: address, baker: .init(deactivated: false, gracePeriod: 1379, consensusKey: Address("tz4E128TU3t1TdLCJEY4oHg8gZzZNoNBknwh"), pendingConsensusKeys: [], companionKey: nil, pendingCompanionKeys: [], stakingParameters: StakingParameters(limitMillionth: 9_000_000, edgeBillionth: 10_000_000), pendingStakingParameters: []), delegateAcceptsStaking: true)
        }
        return DelegateInfo(delegate: Self.captainStake, baker: nil, delegateAcceptsStaking: true)
    }

    func bakers(limit: Int) async throws -> [BakerCandidate] {
        [BakerCandidate(address: Self.captainStake, alias: "Captain Stake", stakingBalance: 136_876, delegators: 38, stakers: 15, acceptsStaking: true),
         BakerCandidate(address: Address("tz3cqThj23Feu55KDynm7Vg81mCMpWDgzQZq"), alias: "Tezos Foundation Baker 1", stakingBalance: 24_666_552, delegators: 18, stakers: 4, acceptsStaking: true)]
    }

    func estimateStaking(_ operation: StakingOperation, from wallet: Wallet) async throws -> TransferEstimate {
        TransferEstimate(fee: Decimal(string: "0.000421")!, burn: 0, total: Decimal(string: "0.000421")!, gasLimit: 200, storageLimit: 0,
                         limits: OperationLimits(feeMutez: "421", gasLimit: 200, storageLimit: 0))
    }

    func estimateEtherlinkDeposit(from wallet: Wallet, amount: Decimal) async throws -> TransferEstimate {
        TransferEstimate(fee: Decimal(string: "0.001234")!, burn: 0, total: amount + Decimal(string: "0.001234")!, gasLimit: 3000, storageLimit: 0,
                         limits: OperationLimits(feeMutez: "1234", gasLimit: 3000, storageLimit: 0))
    }

    func sendEtherlinkDeposit(from wallet: Wallet, signer: SigningKey, amount: Decimal, limits: OperationLimits) async throws -> SentOperation {
        if wallet.keyKind == .encrypted, case .secret(_, let passphrase, _) = signer, passphrase != "correct horse" { throw ChainError.wrongPassphrase }
        return SentOperation(hash: "ooMockDeposit")
    }

    func estimateShieldDeposit(from wallet: Wallet, deposit: ShieldDeposit) async throws -> TransferEstimate {
        TransferEstimate(fee: 0.000654, burn: 0, total: deposit.amount + 0.000654, gasLimit: 3000, storageLimit: 0, limits: OperationLimits(feeMutez: "654", gasLimit: 3000, storageLimit: 0))
    }

    func sendShieldDeposit(from wallet: Wallet, signer: SigningKey, deposit: ShieldDeposit, limits: OperationLimits) async throws -> SentOperation {
        if wallet.keyKind == .encrypted, case .secret(_, let passphrase, _) = signer, passphrase != "correct horse" { throw ChainError.wrongPassphrase }
        return SentOperation(hash: "ooMockShieldDeposit")
    }

    func estimateOutboxExecution(from wallet: Wallet, execution: OutboxExecution) async throws -> TransferEstimate {
        TransferEstimate(fee: 0.001234, burn: 0, total: 0.001234, gasLimit: 6000, storageLimit: 0, limits: OperationLimits(feeMutez: "1234", gasLimit: 6000, storageLimit: 0))
    }

    func sendOutboxExecution(from wallet: Wallet, signer: SigningKey, execution: OutboxExecution, limits: OperationLimits) async throws -> SentOperation {
        if wallet.keyKind == .encrypted, case .secret(_, let passphrase, _) = signer, passphrase != "correct horse" { throw ChainError.wrongPassphrase }
        return SentOperation(hash: "ooMockOutbox")
    }

    /// Accounts upgraded so far in this process, with their rescue keys.
    nonisolated(unsafe) static var upgradedAccounts: [Address: String] = [:]
    /// Keys added to the keyrings of upgraded accounts, newest first (as `%add_key` puts them).
    nonisolated(unsafe) static var addedKeys: [Address: [KeyringKey]] = [:]
    /// The public keys of accounts as `accountUpgradeState` names their `default` key.
    nonisolated(unsafe) static var defaultKeys: [Address: String] = [:]
    /// Named calls sent so far, with the key that signed them.
    nonisolated(unsafe) static var namedCalls: [(call: NamedCall, keyName: String)] = []

    func accountUpgradeState(for address: Address) async throws -> AccountUpgradeState {
        if address.isTza {
            let keyring = Self.tzaKeyrings[address]
            return AccountUpgradeState(upgrader: StatefulAccount.upgrader, chainID: "NetXMockChainId1",
                                       authenticatorHash: keyring.map { _ in String(repeating: "cd", count: 32) }, keyring: keyring)
        }
        let rescue = Self.upgradedAccounts[address]
        let added = Self.addedKeys[address] ?? []
        return AccountUpgradeState(
            upgrader: StatefulAccount.upgrader, chainID: "NetXMockChainId1",
            authenticatorHash: rescue.map { _ in String(repeating: added.isEmpty ? "ab" : String(format: "%02x", added.count), count: 32) },
            keyring: rescue.map { added + [KeyringKey(name: StatefulAccount.defaultKeyName, publicKey: Self.defaultKeys[address] ?? "edpkMock"), KeyringKey(name: StatefulAccount.rescueKeyName, publicKey: $0)] }
        )
    }

    func keyringProof(by signer: SigningKey, for account: Address) async throws -> String {
        guard case .secret(let key, let passphrase, _) = signer else { throw KeyringError.cannotSign }
        if key.contains("esk"), passphrase != "correct horse" { throw ChainError.wrongPassphrase }
        return "sigMockKeyringProof"
    }

    /// tza accounts created so far in this process, with their keyrings.
    nonisolated(unsafe) static var tzaKeyrings: [Address: [KeyringKey]] = [:]

    func tzaAddress(keys: [KeyringKey], salt: String) async throws -> Address {
        let digest = SHA256.hash(data: Data((TzaAccount.keysJSON(keys) + salt).utf8))
        return Address(Base58.checkEncode(prefix: [6, 161, 241], payload: Array(digest.prefix(20))))
    }

    func estimateInitTza(_ account: TzaAccount, keys: [ProvenKey], signingPublicKey: String) async throws -> TokenTransferEstimate {
        guard try await tzaAddress(keys: account.keys, salt: account.salt) == account.address else { throw TzaError.unknown(account.address.value) }
        return TokenTransferEstimate(fee: Decimal(string: "0.0148")!, burn: Decimal(string: "0.354")!, limits: BatchLimits(operations: [.init(feeMutez: "14820", gasLimit: 4390, storageLimit: 1416)]))
    }

    func sendInitTza(_ account: TzaAccount, keys: [ProvenKey], signer: SigningKey, limits: BatchLimits) async throws -> SentOperation {
        guard case .stateful(let inner, let source, _) = signer, source == account.address else { throw KeyringError.cannotSign }
        if case .secret(let key, let passphrase, _) = inner, key.contains("esk"), passphrase != "correct horse" { throw ChainError.wrongPassphrase }
        Self.tzaKeyrings[account.address] = account.keys
        return SentOperation(hash: "ooMockInitTza")
    }

    func estimateNamedCall(_ call: NamedCall, from source: Address, keyName: String, signingPublicKey: String) async throws -> TransferEstimate {
        TransferEstimate(fee: Decimal(string: "0.0025")!, burn: 0, total: Decimal(string: "0.0025")!, gasLimit: 2400, storageLimit: 0,
                         limits: OperationLimits(feeMutez: "2500", gasLimit: 2400, storageLimit: 0))
    }

    func sendNamedCall(_ call: NamedCall, from source: Address, keyName: String, signer: SigningKey, limits: OperationLimits) async throws -> SentOperation {
        guard case .stateful(let inner, let account, let name) = signer, account == source, name == keyName else { throw KeyringError.cannotSign }
        if case .secret(let key, let passphrase, _) = inner, key.contains("esk"), passphrase != "correct horse" { throw ChainError.wrongPassphrase }
        Self.namedCalls.append((call, keyName))
        switch call {
        case .addKey(let name, let publicKey, _): Self.addedKeys[source, default: []].insert(KeyringKey(name: name, publicKey: publicKey), at: 0)
        case .removeKey(let name): Self.addedKeys[source]?.removeAll { $0.name == name }
        case .setKeys(let keys) where source.isTza:
            Self.tzaKeyrings[source] = keys.map { KeyringKey(name: $0.name, publicKey: $0.publicKey) }
        case .setKeys(let keys):
            if let key = keys.first(where: { $0.name == StatefulAccount.defaultKeyName }) { Self.defaultKeys[source] = key.publicKey }
            Self.addedKeys[source] = keys.filter { $0.name != StatefulAccount.defaultKeyName && $0.name != StatefulAccount.rescueKeyName }
                .map { KeyringKey(name: $0.name, publicKey: $0.publicKey) }
        case .transfer: break
        }
        return SentOperation(hash: "ooMockNamedCall")
    }

    func signAccountUpgrade(account: SigningKey, rescue: SigningKey) async throws -> AccountUpgrade {
        guard case .secret(let accountKey, let passphrase, let address) = account, case .secret(let rescueKey, _, _) = rescue else { throw UpgradeError.cannotUpgrade }
        if accountKey.hasPrefix("edesk"), passphrase != "correct horse" { throw ChainError.wrongPassphrase }
        guard let key = StatefulAccount.rescuePublicKey(ofSecretKey: rescueKey) else { throw ChainError.wrongPassphrase }
        return AccountUpgrade(chainID: "NetXMockChainId1", account: address, rescuePublicKey: key, rescueProof: "SLsigMockProof", acknowledgment: "edsigMockAcknowledgment",
                              statement: "Tezos: upgrade account \(address.value) on chain NetXMockChainId1 to a stateful account with rescue key \(key).")
    }

    func estimateAccountUpgrade(from wallet: Wallet, upgrade: AccountUpgrade) async throws -> TransferEstimate {
        TransferEstimate(fee: Decimal(string: "0.008653")!, burn: Decimal(string: "0.034")!, total: Decimal(string: "0.042653")!, gasLimit: 4980, storageLimit: 136,
                         limits: OperationLimits(feeMutez: "8653", gasLimit: 4980, storageLimit: 136))
    }

    func sendAccountUpgrade(from wallet: Wallet, signer: SigningKey, upgrade: AccountUpgrade, limits: OperationLimits) async throws -> SentOperation {
        if wallet.keyKind == .encrypted, case .secret(_, let passphrase, _) = signer, passphrase != "correct horse" { throw ChainError.wrongPassphrase }
        Self.upgradedAccounts[wallet.address] = upgrade.rescuePublicKey
        if let key = wallet.publicKey { Self.defaultKeys[wallet.address] = key }
        return SentOperation(hash: "ooMockUpgrade")
    }

    /// Accounts linked so far in this process; a link call adds the sender.
    nonisolated(unsafe) static var linkedAliases: Set<Address> = []

    func etherlinkAliasStatus(for address: Address) async throws -> EtherlinkAliasStatus {
        let alias = EtherlinkAlias.address(for: address)
        return Self.linkedAliases.contains(address) ? .linked(evmAddress: alias) : .unlinked(evmAddress: alias)
    }

    func estimateEtherlinkWithdrawal(from wallet: Wallet, amount: Decimal) async throws -> TransferEstimate {
        TransferEstimate(fee: Decimal(string: "0.001541")!, burn: 0, total: amount + Decimal(string: "0.001541")!, gasLimit: 6138, storageLimit: 0,
                         limits: OperationLimits(feeMutez: "1541", gasLimit: 6138, storageLimit: 0))
    }

    func sendEtherlinkWithdrawal(from wallet: Wallet, signer: SigningKey, amount: Decimal, limits: OperationLimits) async throws -> SentOperation {
        if wallet.keyKind == .encrypted, case .secret(_, let passphrase, _) = signer, passphrase != "correct horse" { throw ChainError.wrongPassphrase }
        return SentOperation(hash: "ooMockWithdraw")
    }

    /// A well-formed operation hash, so the EVM-side hash can be computed from it.
    static let mockEVMCallHash = "opTSW7iQkQ3DkjCEid7MY3DCXH1LyVuYDrU44nJt2o1RZRGfEaH"

    func estimateEVMCall(from wallet: Wallet, call: EVMCall) async throws -> TransferEstimate {
        TransferEstimate(fee: Decimal(string: "0.0013")!, burn: 0, total: Decimal(string: "0.0013")! + call.tez, gasLimit: 1300, storageLimit: 0,
                         limits: OperationLimits(feeMutez: "1300", gasLimit: 1300, storageLimit: 0))
    }

    func sendEVMCall(from wallet: Wallet, signer: SigningKey, call: EVMCall, limits: OperationLimits) async throws -> SentOperation {
        if wallet.keyKind == .encrypted, case .secret(_, let passphrase, _) = signer, passphrase != "correct horse" { throw ChainError.wrongPassphrase }
        return SentOperation(hash: Self.mockEVMCallHash)
    }

    func estimateEtherlinkLink(from wallet: Wallet) async throws -> TransferEstimate {
        TransferEstimate(fee: Decimal(string: "0.001291")!, burn: 0, total: Decimal(string: "0.001291")!, gasLimit: 2000, storageLimit: 0,
                         limits: OperationLimits(feeMutez: "1291", gasLimit: 2000, storageLimit: 0))
    }

    func sendEtherlinkLink(from wallet: Wallet, signer: SigningKey, limits: OperationLimits) async throws -> SentOperation {
        if wallet.keyKind == .encrypted, case .secret(_, let passphrase, _) = signer, passphrase != "correct horse" { throw ChainError.wrongPassphrase }
        Self.linkedAliases.insert(wallet.address)
        return SentOperation(hash: "ooMockLink")
    }

    func performStaking(_ operation: StakingOperation, from wallet: Wallet, signer: SigningKey, limits: OperationLimits) async throws -> SentOperation {
        if wallet.keyKind == .encrypted, case .secret(_, let passphrase, _) = signer, passphrase != "correct horse" { throw ChainError.wrongPassphrase }
        return SentOperation(hash: "ooMockStaking\(operation.bridgeKind)")
    }

    func proofOfPossession(signer: SigningKey) async throws -> String { "BLsigMockProof" }
    func consensusKeyProofRule() async throws -> ConsensusKeyProofRule { .blsKeysOnly }
    func consensusKeyProof(signer: SigningKey, delegate: Address) async throws -> String { "edsigMockConsensusKeyProof" }
    func verifyConsensusKeyProof(_ proof: String, publicKey: String, delegate: Address) async throws -> ConsensusKeyProofCheck {
        if publicKey.hasPrefix("B8pk") { return proof.hasPrefix("B8sig") ? .unchecked : .wrong }
        return proof == "edsigMockConsensusKeyProof" ? .valid : proof.hasPrefix("edsig") ? .wrong : .malformed
    }

    func signPayload(signer: SigningKey, payloadHex: String) async throws -> SignedPayload {
        if case .secret(_, let passphrase, _) = signer, passphrase == "wrong" { throw ChainError.wrongPassphrase }
        // A 32-byte digest (an EVM message for WalletConnect) gets a well-formed edsig: the
        // digest twice, so tests can see what was signed.
        if payloadHex.count == 64, let digest = Data(hex: payloadHex) {
            return SignedPayload(publicKey: "edpkMock", signature: Base58.checkEncode(prefix: [9, 245, 205, 134, 18], payload: [UInt8](digest + digest)))
        }
        return SignedPayload(publicKey: "edpkMock", signature: "edsigMock\(payloadHex.suffix(8))")
    }

    func governanceInfo(for address: Address) async throws -> GovernanceInfo {
        var info = GovernanceInfo(kind: .proposal, index: 184, position: 16754, remaining: 184845)
        info.proposals = [GovernanceInfo.Proposal(hash: "PtSeouLouXkxhg39oWzjxDWaCydNfR3RxCUrNe4Q9Ro8BTehcbh", votingPower: 123_456_789_000)]
        info.votingPower = address == Self.captainStake ? 1_234_567_000 : nil
        info.totalVotingPower = 600_000_000_000_000
        info.quorumPerTenThousand = 5500
        return info
    }

    func performGovernance(_ operation: GovernanceOperation, from wallet: Wallet, signer: SigningKey) async throws -> String {
        if wallet.keyKind == .encrypted, case .secret(_, let passphrase, _) = signer, passphrase != "correct horse" { throw ChainError.wrongPassphrase }
        return "ooMockGovernance\(operation.bridgeKind)"
    }

    /// The sample account votes for Captain Stake on Etherlink; nobody else is a voting key.
    static let etherlinkVotingKey = Address("tz1VSUr8wwNhLAzempoch5d6hLRiTh8Cjcjb")
    static let mockKernelHash = "0x009e07373751a43acbf0cd747b404f45130e0ad561c4b7da937e02eb812bd0f7e8"

    func etherlinkVotingRights(for address: Address, contract: Address, votingContract: Address?) async throws -> [Address] {
        address == Self.etherlinkVotingKey ? [Self.captainStake] : []
    }

    func etherlinkGovernanceState(contract: Address, for address: Address) async throws -> EtherlinkGovernance.State {
        var state = EtherlinkGovernance.State(contract: contract)
        state.periodIndex = 816
        state.remainingBlocks = 3780
        state.config = EtherlinkGovernance.Config(periodLength: 4800, upvotingLimit: 20, scale: 100, proposalQuorum: 5, promotionQuorum: 15, promotionSupermajority: 80)
        state.totalVotingPower = 654_433_650_040_589
        state.proposals = [EtherlinkGovernance.Proposal(hash: Self.mockKernelHash, proposers: [Self.captainStake], upvotes: 215_727_025_713_721)]
        state.votesFor = try await etherlinkVotingRights(for: address, contract: contract, votingContract: nil)
        state.votingPower = address == Self.captainStake || !state.votesFor.isEmpty ? 1_234_567_000 : 0
        return state
    }

    func estimateEtherlinkGovernance(_ operation: EtherlinkGovernance.Operation, contract: Address, from wallet: Wallet) async throws -> TransferEstimate {
        TransferEstimate(fee: Decimal(string: "0.001845")!, burn: 0, total: Decimal(string: "0.001845")!, gasLimit: 4200, storageLimit: 0,
                         limits: OperationLimits(feeMutez: "1845", gasLimit: 4200, storageLimit: 0))
    }

    func sendEtherlinkGovernance(_ operation: EtherlinkGovernance.Operation, contract: Address, from wallet: Wallet, signer: SigningKey, limits: OperationLimits) async throws -> SentOperation {
        if wallet.keyKind == .encrypted, case .secret(_, let passphrase, _) = signer, passphrase != "correct horse" { throw ChainError.wrongPassphrase }
        return SentOperation(hash: "ooMockEtherlink\(operation.entrypoint)")
    }

    func estimateTokenTransfer(_ request: TokenTransferRequest, from wallet: Wallet) async throws -> TokenTransferEstimate {
        guard request.isValid else { throw ChainError.invalidTokenTransfer }
        let operations = (0..<request.operationCount).map { _ in BatchLimits.Operation(feeMutez: "1500", gasLimit: 3000, storageLimit: 50) }
        return TokenTransferEstimate(fee: Decimal(operations.count) * Decimal(string: "0.0015")!, burn: Decimal(operations.count) * Decimal(string: "0.0125")!, limits: BatchLimits(operations: operations))
    }

    func sendTokenTransfer(_ request: TokenTransferRequest, from wallet: Wallet, signer: SigningKey, limits: BatchLimits) async throws -> SentOperation {
        if wallet.keyKind == .encrypted, case .secret(_, let passphrase, _) = signer, passphrase != "correct horse" { throw ChainError.wrongPassphrase }
        guard limits.operations.count == request.operationCount else { throw ChainError.invalidTokenTransfer }
        return SentOperation(hash: "ooMockTokens\(request.count)")
    }
}
