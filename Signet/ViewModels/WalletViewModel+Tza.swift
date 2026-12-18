import Foundation

/// Creating a tza account (protocol Vienna; `TzaAccount`). In order:
/// 1. `makeTzaAccount` (Create account's "Stateful account"): its `default` key (ML-DSA-44) and its
///    SLH-DSA rescue key are made and written to the wallet directory as `<alias> (default)` and
///    `<alias> (Rescue)`, each encrypted with its own password when one is given; a random salt
///    is drawn, the address computed, the record kept (`AppState.tzaAccounts`) and the account
///    written to `contracts`, all before a single tez moves, so whatever happens next the
///    account and its keys are in the wallet;
/// 2. the user sends it tez (the dashboard shows "Not funded yet" with its address), since the
///    account pays for its own creation;
/// 3. "Set up account…" on the dashboard (`TzaSetupSheet`), `prepareInitTza`: each key proves possession for the tza address (proofs are kept, so a
///    retry opens no key again), then the `init_account` is estimated, signed by `default`;
/// 4. `createTza`: sent with exactly those limits (S14), bound to the context it was estimated
///    in (S31), then the keyring is read so the account signs through it from then on.
extension WalletViewModel {
    /// The record of a tza account Signet made, if any.
    func tzaRecord(for wallet: Wallet) -> TzaAccount? {
        guard wallet.address.isTza else { return nil }
        return tzaAccountRecords[wallet.address.value]
    }

    /// Whether `wallet` is a tza account Signet made for another network than the one in use,
    /// and so is left out of the account list (`TzaVisibility`).
    func isTzaElsewhere(_ wallet: Wallet) -> Bool {
        guard wallet.address.isTza, TzaVisibility.isOn, let record = tzaAccountRecords[wallet.address.value] else { return false }
        return record.network != network.name
    }

    /// Whether `wallet` is a tza account Signet made whose creation has not been seen on chain:
    /// the header offers to finish it.
    func isTzaPending(_ wallet: Wallet?) -> Bool {
        guard let wallet, tzaRecord(for: wallet) != nil else { return false }
        return knownKeyring(for: wallet) == nil
    }

    var statefulNetworkKey: String { "\(network.name)|\(network.rpcURL.absoluteString)" }

    /// Whether the node's protocol has stateful accounts, so Create account can offer a tza
    /// account: known from the last check of the wallet's accounts, else asked now.
    func networkHasStatefulAccounts() async -> Bool {
        let key = statefulNetworkKey
        if statefulNetworks.contains(key) { return true }
        guard let state = try? await currentChain.accountUpgradeState(for: Address("tz1burnburnburnburnburnburnburjAYjjX")), state.isAvailable else { return false }
        if statefulNetworkKey == key { statefulNetworks.insert(key) }
        return true
    }

    /// The selected account is a tza account that holds tez but is not created on chain yet:
    /// the dashboard offers to set it up.
    var selectedTzaNeedsSetup: Bool { isTzaPending(selectedWallet) && !accountNotOnChain }

    /// Create account's stateful account: an ML-DSA-44 `default` key and a rescue key, one
    /// password for both, the address and record kept; then it is selected, waiting for tez.
    func createTzaAccount(alias: String, passphrase: String?) async throws {
        let wallet = try await makeTzaAccount(alias: alias, defaultScheme: .tz5, passphrase: passphrase, rescuePassphrase: passphrase)
        select(wallet)
    }

    // MARK: 1. Keys, address and record

    /// Makes the keys of a new tza account `alias`, its address and its record, and writes the
    /// account to `contracts`. Nothing is sent.
    func makeTzaAccount(alias: String, defaultScheme: AddressScheme, passphrase: String?, rescuePassphrase: String?) async throws -> Wallet {
        let alias = alias.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !alias.isEmpty else { throw WalletError.emptyAlias }
        guard TzaAccount.defaultKeySchemes.contains(defaultScheme) else { throw KeyringError.unsupportedScheme }
        let passphrase = passphrase.flatMap { $0.isEmpty ? nil : $0 }
        let rescuePassphrase = rescuePassphrase.flatMap { $0.isEmpty ? nil : $0 }
        for password in [passphrase, rescuePassphrase].compactMap({ $0 }) where password.count < Self.minimumPassphraseLength {
            throw WalletError.passphraseTooShort
        }
        let defaultAlias = Keyring.alias(for: alias, keyName: StatefulAccount.defaultKeyName)
        let rescueAlias = "\(alias) (Rescue)"
        let allAliases = allWalletAliases
        for taken in [alias, defaultAlias, rescueAlias] where allAliases.contains(taken) { throw WalletError.aliasExists(taken) }
        let revision = currentDirectoryRevision
        let networkName = network.name
        let chainID = network.expectedChainID
        let chain = currentChain

        let defaultKey = try await storeKeyringKey(alias: defaultAlias, scheme: defaultScheme, passphrase: passphrase)
        let rescueKey = try await storeKeyringKey(alias: rescueAlias, scheme: .tz6, passphrase: rescuePassphrase)
        guard let defaultPublicKey = defaultKey.publicKey, let rescuePublicKey = rescueKey.publicKey else { throw KeyringError.noKey(StatefulAccount.defaultKeyName) }
        let keys = [KeyringKey(name: StatefulAccount.defaultKeyName, publicKey: defaultPublicKey),
                    KeyringKey(name: StatefulAccount.rescueKeyName, publicKey: rescuePublicKey)]
        let salt = TzaAccount.randomSalt()
        let address = try await chain.tzaAddress(keys: keys, salt: salt)
        guard network.name == networkName else { throw WalletError.contextChanged }
        let record = TzaAccount(alias: alias, address: address, network: networkName, chainID: chainID, salt: salt, keys: keys)
        try await storeTzaAccount(record, directoryRevision: revision)
        guard let wallet = wallets.first(where: { $0.address == address }) else { throw TzaError.unknown(address.value) }
        return wallet
    }

    // MARK: 2. Proofs and estimate

    struct TzaInitEstimate: Sendable {
        let estimate: TokenTransferEstimate
        let account: TzaAccount
        let keys: [ProvenKey]
        /// The wallet entry holding `default`, which signs.
        let signer: Wallet
        let context: BridgeContext
    }

    /// The wallet entry holding `key` in software, if any.
    private func softwareHolder(of key: KeyringKey) -> Wallet? {
        wallets.first { $0.publicKey == key.publicKey && [.unencrypted, .encrypted].contains($0.keyKind) }
    }

    /// Makes (or finds) every key's proof for the tza account and estimates its creation, signed
    /// by `default`. `passwords` opens encrypted keys by wallet id; a key that must prove
    /// possession and is locked fails with `KeyringAttemptError.passwordsNeeded`.
    func prepareInitTza(_ wallet: Wallet, passwords: [String: String] = [:]) async throws -> TzaInitEstimate {
        guard let record = tzaRecord(for: wallet) else { throw TzaError.unknown(wallet.address.value) }
        let context = operationContext(for: wallet)
        let chain = currentChain
        let stillHere = { [weak self] in
            guard let self, self.operationContext(for: wallet) == context else { throw WalletError.contextChanged }
        }
        let upgradeState = try await chain.accountUpgradeState(for: wallet.address)
        try stillHere()
        guard upgradeState.isAvailable else { throw TzaError.notAvailable }
        guard !upgradeState.isStateful else {
            remember(upgradeState, for: wallet)
            throw TzaError.alreadyCreated
        }
        if let pinned = record.chainID, pinned != upgradeState.chainID { throw TzaError.notAvailable }
        let chainID = upgradeState.chainID
        let balance = try? await chain.tezBalance(for: wallet.address)
        try stillHere()
        guard let balance, balance.spendable > 0 else { throw TzaError.notFunded }

        var proofs: [String: String] = [:]
        var locked: [Wallet] = []
        var toProve: [(KeyringKey, Wallet)] = []
        for key in record.keys {
            if let cached = cachedKeyringProof(chainID: chainID, account: wallet.address, publicKey: key.publicKey) {
                proofs[key.publicKey] = cached
                continue
            }
            guard let holder = softwareHolder(of: key) else { throw KeyringError.noKey(key.name) }
            if holder.keyKind == .encrypted, (passwords[holder.id] ?? "").isEmpty, needsOwnPassphrase(for: holder) { locked.append(holder) }
            toProve.append((key, holder))
        }
        if !locked.isEmpty { throw KeyringAttemptError.passwordsNeeded(locked) }
        for (key, holder) in toProve {
            guard let keySigner = try plainSigningKey(for: holder, passphrase: passwords[holder.id]) else { throw KeyringError.noKey(key.name) }
            let proof = try await chain.keyringProof(by: keySigner, for: wallet.address)
            try stillHere()
            rememberKeyringProof(proof, chainID: chainID, account: wallet.address, publicKey: key.publicKey)
            proofs[key.publicKey] = proof
        }
        guard let keys = record.provenKeys(proofs: proofs),
              let defaultKey = record.keys.first(where: \.isDefault), let signer = softwareHolder(of: defaultKey)
        else { throw KeyringError.noKey(StatefulAccount.defaultKeyName) }
        let estimate = try await chain.estimateInitTza(record, keys: keys, signingPublicKey: defaultKey.publicKey)
        try stillHere()
        return TzaInitEstimate(estimate: estimate, account: record, keys: keys, signer: signer, context: context)
    }

    // MARK: 3. Creation

    /// Creates the account with the approved limits, signed by `default` (`passphrase` opens it
    /// when encrypted), waits for its block and reads its keyring.
    func createTza(_ prepared: TzaInitEstimate, passphrase: String?) async throws -> (hash: String, level: Int) {
        let wallet = prepared.context.wallet
        guard operationContext(for: wallet) == prepared.context else { throw WalletError.contextChanged }
        guard let inner = try plainSigningKey(for: prepared.signer, passphrase: passphrase) else { throw KeyringError.cannotSign }
        let signer = SigningKey.stateful(inner, account: wallet.address, keyName: StatefulAccount.defaultKeyName)
        let chain = currentChain
        let sent = try await chain.sendInitTza(prepared.account, keys: prepared.keys, signer: signer, limits: prepared.estimate.limits)
        let level: Int
        do {
            level = try await chain.waitForConfirmation(of: sent.hash)
        } catch where !sent.injected {
            throw WalletError.outcomeUnknown(sent.hash)
        }
        if let state = try? await chain.accountUpgradeState(for: wallet.address) { remember(state, for: wallet) }
        await refreshAfterOperation()
        return (sent.hash, level)
    }
}

// MARK: - Keys of stateful accounts on other networks

/// Where a key belongs to a stateful account: by network name, or by chain id.
struct KeyringMembership: Hashable, Sendable {
    var account: String
    var network: String?
    var chain: String?
}

extension WalletViewModel {
    /// The stateful accounts each public key is a key of, as far as Signet knows: by network name
    /// (tza records, keyrings read this run) and by chain id (proofs it made, kept across runs;
    /// the rescue key's comes from the upgrade).
    func keyringMemberships() -> [String: Set<KeyringMembership>] {
        var result: [String: Set<KeyringMembership>] = [:]
        for record in tzaAccountRecords.values {
            for key in record.keys {
                result[key.publicKey, default: []].insert(KeyringMembership(account: record.address.value, network: record.network))
            }
        }
        for (place, state) in knownKeyrings {
            let parts = place.split(separator: "|", omittingEmptySubsequences: false)
            guard parts.count >= 3, let account = parts.last else { continue }
            for key in state.keyring ?? [] {
                result[key.publicKey, default: []].insert(KeyringMembership(account: String(account), network: String(parts[0])))
            }
        }
        for proof in keyringProofKeys {
            let parts = proof.split(separator: "|")
            guard parts.count == 3 else { continue }
            result[String(parts[2]), default: []].insert(KeyringMembership(account: String(parts[1]), chain: String(parts[0])))
        }
        return result
    }

    /// Whether `wallet` holds only keys of stateful accounts on other networks: it is a key of
    /// some other account's keyring, and of none on the network in use. A chain id says where only
    /// when the network in use pins its own.
    func isMemberKeyElsewhere(_ wallet: Wallet, memberships: [String: Set<KeyringMembership>]) -> Bool {
        guard !wallet.address.isTza, wallet.keyKind != .none, let key = wallet.publicKey else { return false }
        let others = (memberships[key] ?? []).filter { $0.account != wallet.address.value }
        guard !others.isEmpty else { return false }
        return !others.contains { member in
            if let name = member.network { return name == network.name }
            guard let chain = member.chain, let here = network.expectedChainID else { return true }
            return chain == here
        }
    }

    /// The accounts in `all` holding only keys of stateful accounts on other networks that the
    /// node here says are not in use: left out of the list (`TzaVisibility`). A key the node has
    /// not been asked about, or could not answer for, stays listed.
    func memberKeysElsewhere(in all: [Wallet]) -> Set<String> {
        let memberships = keyringMemberships()
        guard !memberships.isEmpty else { return [] }
        return Set(all.filter { memberKeyUse[memberKeyUseKey($0.address)] == false && isMemberKeyElsewhere($0, memberships: memberships) }.map(\.id))
    }

    /// Keys of a stateful account the wallet has, not in use on this network as accounts of their
    /// own: the account menu leaves them out (Keys… shows them, with Export…). A key whose
    /// account Signet no longer has, or one holding tez or revealed here, stays in the menu.
    var foldedKeyIDs: Set<String> {
        let memberships = keyringMemberships()
        guard !memberships.isEmpty else { return [] }
        let accounts = Set(allWallets.map(\.address.value))
        return Set(wallets.filter { wallet in
            guard !wallet.address.isTza, wallet.keyKind != .none, let key = wallet.publicKey,
                  memberKeyUse[memberKeyUseKey(wallet.address)] != true else { return false }
            return (memberships[key] ?? []).contains { $0.account != wallet.address.value && accounts.contains($0.account) }
        }.map(\.id))
    }

    func memberKeyUseKey(_ address: Address) -> String {
        "\(network.name)|\(network.rpcURL.absoluteString)|\(address.value)"
    }

    /// Asks the node in use, once per network and node, whether each key of a stateful account is
    /// in use here as an account of its own: a balance or a revealed key keeps it listed (and, on
    /// another network than its account's, shown at all).
    func checkMemberKeys() async {
        let memberships = keyringMemberships()
        let candidates = allWallets.filter { wallet in
            guard memberKeyUse[memberKeyUseKey(wallet.address)] == nil, !wallet.address.isTza, wallet.keyKind != .none,
                  let key = wallet.publicKey else { return false }
            return (memberships[key] ?? []).contains { $0.account != wallet.address.value }
        }
        guard !candidates.isEmpty else { return }
        let chain = currentChain
        let multisig = self.multisig
        let rpc = network.rpcURL
        let found = await withTaskGroup(of: (Address, Bool?).self) { group in
            for wallet in candidates {
                group.addTask {
                    let balance: Decimal?
                    do { balance = try await chain.tezBalance(for: wallet.address).total } catch ChainError.accountNotOnChain { balance = 0 } catch { balance = nil }
                    if let balance, balance > 0 { return (wallet.address, true) }
                    do {
                        let revealed = try await multisig.revealedPublicKey(rpcURL: rpc, address: wallet.address)
                        if revealed != nil { return (wallet.address, true) }
                        return (wallet.address, balance == nil ? nil : false)
                    } catch {
                        return (wallet.address, nil)
                    }
                }
            }
            var result: [(Address, Bool?)] = []
            for await item in group { result.append(item) }
            return result
        }
        guard network.rpcURL == rpc else { return }
        for (address, inUse) in found { if let inUse { memberKeyUse[memberKeyUseKey(address)] = inUse } }
    }
}

// MARK: - Adding, restoring and printing

extension WalletViewModel {
    /// Whether a tza address given to Add address is the user's own account: Signet made it
    /// here (a record, kept when the account is forgotten), or the wallet holds in software a key
    /// of the keyring the node has for it. A node that cannot say means watch-only.
    func ownsTzaAccount(_ address: Address) async -> Bool {
        if tzaAccountRecords[address.value] != nil { return true }
        guard let state = try? await currentChain.accountUpgradeState(for: address), let keyring = state.keyring else { return false }
        let probe = Wallet(alias: "", address: address, keyKind: .keyring)
        return keyring.contains { walletHolding($0, of: probe) != nil }
    }

    /// tza accounts Signet made in this directory that no alias names any more (forgotten):
    /// their records are kept, and Add address brings one back.
    var forgottenTzaRecords: [TzaAccount] {
        let named = Set(allWallets.map(\.address))
        return tzaAccountRecords.values.filter { !named.contains($0.address) }.sorted { $0.alias < $1.alias }
    }

    /// Whether the selected account is a tza account of the user's (not a watched address).
    var canPrintTzaAccountSheet: Bool { selectedWallet.map { $0.address.isTza && $0.keyKind == .keyring } ?? false }

    /// The printed account sheet of the selected tza account: Signet's record (salt, chain,
    /// initial keyring), and from the node whether it is set up and its keyring now.
    func tzaAccountSheet() async throws -> TzaAccountSheet {
        guard let wallet = selectedWallet, wallet.address.isTza else { throw TzaError.unknown(selectedWallet?.alias ?? "") }
        let context = operationContext(for: wallet)
        let record = tzaRecord(for: wallet)
        let state = try? await currentChain.accountUpgradeState(for: wallet.address)
        guard operationContext(for: wallet) == context else { throw WalletError.contextChanged }
        let current = state?.isStateful == true ? state?.keyring : nil
        let keys = current ?? record?.keys ?? []
        func holder(_ key: KeyringKey) -> String? {
            if key.isRescueKey { return allWallets.first { $0.publicKey == key.publicKey && [.unencrypted, .encrypted].contains($0.keyKind) }?.alias }
            return walletHolding(key, of: wallet)?.alias
        }
        return TzaAccountSheet(
            alias: wallet.alias, address: wallet.address, network: record?.network ?? network.name,
            chainID: record?.chainID ?? state?.chainID, salt: record?.salt,
            isSetUp: state.map(\.isStateful),
            keys: keys.map { .init(name: $0.name, scheme: $0.schemeName, publicKey: $0.publicKey, holder: holder($0)) },
            keysAreCurrent: current != nil)
    }
}
