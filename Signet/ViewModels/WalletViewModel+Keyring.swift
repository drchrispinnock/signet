import Foundation

/// The keyring of a stateful account (protocol Vienna; `Keyring`, `NamedCall`).
///
/// A key change is a call of the account to its own `%add_key` or `%remove_key`, and the protocol
/// requires it to carry a *named-key signature* (the bridge's `keyring.js`; octez.js makes the
/// signature), by a key of the keyring Signet holds, `default` first. A new key is made by Signet
/// and written to the wallet directory as an ordinary octez alias, `<account> (<name>)`,
/// **before** anything is signed, so a key the chain may come to hold is never lost; an attempt
/// that was not sent leaves it there, and the next attempt for that name uses it again. The new
/// key then makes its own proof of possession for the account and chain.
///
/// Every key of the keyring Signet holds can sign the account's layer 1 operations by name: the
/// header's "Signs with" chooses which (`chooseSigningKey`), and `signingKey(for:)` wraps it as
/// `SigningKey.stateful`. Without a choice the account signs plainly with its own key while that
/// is `default`, which Vienna accepts. On layer 2 the account is not stateful and always signs
/// plainly.
extension WalletViewModel {
    /// Whether the selected account's keyring can be shown and changed here: a stateful account
    /// whose keyring Signet has read.
    var canManageSelectedKeyring: Bool {
        guard let wallet = selectedWallet else { return false }
        return knownKeyring(for: wallet) != nil
    }

    // MARK: Reading keyrings

    /// Where `knownKeyrings` keeps `wallet`'s keyring on the network and node in use.
    func keyringKey(for wallet: Wallet) -> String {
        "\(network.name)|\(network.rpcURL.absoluteString)|\(wallet.address.value)"
    }

    /// `wallet`'s keyring as last read on the network in use; `nil` when it is not known to be a
    /// stateful account.
    func knownKeyring(for wallet: Wallet) -> [KeyringKey]? { knownKeyrings[keyringKey(for: wallet)]?.keyring }

    func remember(_ state: AccountUpgradeState?, for wallet: Wallet) {
        let key = keyringKey(for: wallet)
        if let state, state.isStateful { knownKeyrings[key] = state } else { knownKeyrings[key] = nil }
    }

    /// Reads which of the wallet's tz1–tz4 accounts are stateful, and their keyrings, once per
    /// network, node and account list (again after a failed read), so the account menu can group
    /// each stateful account with its keys and signing finds them. A network without stateful
    /// accounts is asked once, for the first account.
    func checkKeyrings() async {
        let candidates = wallets.filter { $0.keyKind != .none && !$0.isSLHDSAKey && ($0.address.isTza || [.tz1, .tz2, .tz3, .tz4].contains($0.address.scheme)) }
        let context = ([network.name, network.rpcURL.absoluteString] + candidates.map { "\($0.alias)=\($0.address.value)" }.sorted()).joined(separator: "|")
        guard context != keyringsContext, let first = candidates.first else { return }
        keyringsContext = context
        let chain = currentChain
        guard let probe = try? await chain.accountUpgradeState(for: first.address) else { keyringsContext = nil; return }
        guard keyringsContext == context, probe.isAvailable else { return }
        statefulNetworks.insert(statefulNetworkKey)
        let found = await withTaskGroup(of: (Wallet, AccountUpgradeState?).self) { group in
            for wallet in candidates {
                group.addTask { (wallet, try? await chain.accountUpgradeState(for: wallet.address)) }
            }
            var result: [(Wallet, AccountUpgradeState?)] = []
            for await item in group { result.append(item) }
            return result
        }
        guard keyringsContext == context else { return }
        for (wallet, state) in found where state != nil { remember(state, for: wallet) }
        if found.contains(where: { $0.1 == nil }) { keyringsContext = nil }
    }

    /// Reads the selected account's keyring again.
    func reloadSelectedKeyring() async throws {
        guard let wallet = selectedWallet else { return }
        let context = operationContext(for: wallet)
        let state = try await currentChain.accountUpgradeState(for: wallet.address)
        guard operationContext(for: wallet) == context else { throw WalletError.contextChanged }
        remember(state, for: wallet)
        accountUpgradeState = state
        accountUpgradeStateKey = keyringKey(for: wallet)
    }

    // MARK: Who holds which key

    /// The wallet entry holding the secret of `key` of `account`'s keyring: the account itself for
    /// its own key, else a key Signet holds in software. Never the rescue key, which does not sign.
    func walletHolding(_ key: KeyringKey, of account: Wallet) -> Wallet? {
        guard !key.isRescueKey else { return nil }
        if account.publicKey == key.publicKey { return account }
        return wallets.first { $0.publicKey == key.publicKey && [.unencrypted, .encrypted].contains($0.keyKind) }
    }

    /// The keys of `account`'s keyring (as last read) Signet can sign its operations with, in
    /// keyring order: its own key (however it is held) and the keys it holds in software.
    func signingKeyOptions(for account: Wallet) -> [(key: KeyringKey, wallet: Wallet)] {
        guard let keyring = knownKeyring(for: account) else { return [] }
        return keyring.compactMap { key in
            guard let holder = walletHolding(key, of: account) else { return nil }
            guard holder.id == account.id || [.unencrypted, .encrypted].contains(holder.keyKind) else { return nil }
            return (key, holder)
        }
    }

    /// The key of `account`'s keyring that signs its keyring changes: `default` when Signet holds
    /// it in software, else the first key it holds in software (a change is always signed by name,
    /// which a Ledger, AirGap or remote signer cannot make yet).
    func keyringChangeSigner(of account: Wallet) -> (key: KeyringKey, wallet: Wallet)? {
        let options = signingKeyOptions(for: account).filter { [.unencrypted, .encrypted].contains($0.wallet.keyKind) }
        return options.first { $0.key.isDefault } ?? options.first
    }

    /// Wallet entries holding a key of a stateful account's keyring other than the account's own
    /// (as last read): the account menu lists them under that account rather than on their own.
    var keyringKeyHolders: Set<String> {
        var ids = Set<String>()
        for account in wallets where account.keyKind != .none {
            for key in knownKeyring(for: account) ?? [] {
                if let holder = walletHolding(key, of: account), holder.id != account.id { ids.insert(holder.id) }
            }
        }
        return ids
    }

    /// Whether `wallet` is a rescue key: an SLH-DSA key that is not a signing key of a keyring
    /// Signet has read (one added with Keys… is listed with the keyring keys instead).
    func isRescueKey(_ wallet: Wallet) -> Bool { wallet.isSLHDSAKey && !keyringKeyHolders.contains(wallet.id) }

    /// The stateful account (as last read) `wallet` holds a key of, with that key, if any.
    func keyringAccount(holding wallet: Wallet) -> (account: Wallet, key: KeyringKey)? {
        guard let publicKey = wallet.publicKey else { return nil }
        for account in wallets where account.id != wallet.id {
            if let key = knownKeyring(for: account)?.first(where: { $0.publicKey == publicKey && !$0.isRescueKey }) { return (account, key) }
        }
        return nil
    }

    // MARK: Which key signs

    /// The key chosen in the header to sign `account`'s operations, while its keyring (as last
    /// read) still has it and Signet still holds it.
    func preferredSigningKey(of account: Wallet) -> (key: KeyringKey, wallet: Wallet)? {
        _ = signingChoiceRevision
        guard let id = preferredSigningKeyID(for: account) else { return nil }
        return signingKeyOptions(for: account).first { $0.key.publicKey == id }
    }

    /// The key that signs `account`'s layer 1 operations: the one chosen in the header, else its
    /// own key while that is `default`, else the first key Signet holds (`default` first).
    func operationSigningKey(of account: Wallet) -> (key: KeyringKey, wallet: Wallet)? {
        if let chosen = preferredSigningKey(of: account) { return chosen }
        let options = signingKeyOptions(for: account)
        return options.first { $0.key.isDefault && $0.wallet.id == account.id } ?? keyringChangeSigner(of: account)
    }

    /// Makes `key` sign `account`'s layer 1 operations from now on (in this wallet: the chain is
    /// not told). Choosing the account's own `default` key forgets the choice.
    func chooseSigningKey(_ key: KeyringKey, for account: Wallet) {
        guard let option = signingKeyOptions(for: account).first(where: { $0.key == key }) else { return }
        setPreferredSigningKeyID(option.key.isDefault && option.wallet.id == account.id ? nil : key.publicKey, for: account)
    }

    /// For a stateful account (as last read) whose layer 1 operations another key of its keyring
    /// signs (one chosen in the header, or any key once `default` is no longer its own), the
    /// wallet entry holding that key and its name; `nil` when it signs plainly with its own key.
    func keyringSigner(for wallet: Wallet) throws -> (wallet: Wallet, keyName: String)? {
        guard let account = wallets.first(where: { $0.address == wallet.address }), let keyring = knownKeyring(for: account) else { return nil }
        if let chosen = preferredSigningKey(of: account), !(chosen.key.isDefault && chosen.wallet.id == account.id) {
            return (chosen.wallet, chosen.key.name)
        }
        guard let defaultKey = keyring.first(where: \.isDefault), defaultKey.publicKey != account.publicKey else { return nil }
        guard let holder = keyringChangeSigner(of: account) else {
            throw [.ledger, .remote, .airgap].contains(account.keyKind) ? KeyringError.cannotSign : KeyringError.noKey(StatefulAccount.defaultKeyName)
        }
        return (holder.wallet, holder.key.name)
    }

    /// The wallet entry whose key (and password) signs `wallet`'s layer 1 operations.
    func walletThatSigns(_ wallet: Wallet) -> Wallet {
        ((try? keyringSigner(for: wallet)) ?? nil)?.wallet ?? wallet
    }

    /// `wallet` as a layer 1 estimate must present it: signed by another key of its keyring, with
    /// that key as its public key, so the node prices that key's named-key signature (an ML-DSA
    /// signature costs far more to check than an Ed25519 one). A stateful account is revealed, so
    /// the key is never used for a reveal. Not for layer 2, where the account is not stateful.
    func estimating(_ wallet: Wallet) -> Wallet {
        guard let signer = (try? keyringSigner(for: wallet)) ?? nil, let key = signer.wallet.publicKey, key != wallet.publicKey else { return wallet }
        var copy = wallet
        copy.publicKey = key
        copy.proofOfPossession = nil
        return copy
    }

    // MARK: Changing the keyring

    struct NamedCallEstimate: Sendable {
        let estimate: TransferEstimate
        let call: NamedCall
        /// The key of the keyring that signs, and the wallet entry that holds it.
        let keyName: String
        let signer: Wallet
        let context: BridgeContext
        /// For an added key: the alias it is stored under, and whether this attempt made it.
        let keyAlias: String?
        let madeKey: Bool
    }

    /// Why a new key's password stops the add: a password is needed to open an earlier attempt's
    /// encrypted key.
    enum KeyringAttemptError: LocalizedError, Equatable {
        case keyPasswordNeeded(String)
        /// Making a key default: these keys must prove possession again and their passwords are
        /// needed (the sheet asks for them and tries again).
        case passwordsNeeded([Wallet])

        var errorDescription: String? {
            switch self {
            case .keyPasswordNeeded(let alias): "An earlier attempt stored this key, encrypted, as “\(alias)”. Enter its password to use it."
            case .passwordsNeeded(let wallets): "Enter the password of " + wallets.map { "“\($0.alias)”" }.joined(separator: ", ") + " so that it can prove possession again."
            }
        }
    }

    /// Makes (or reuses) a key of `scheme` (one of `Keyring.addableSchemes`), stores it as
    /// `<account> (<name>)` (encrypted with `keyPassword` when given), has it make its proof of
    /// possession, and estimates adding it to the keyring as `name`, signed by the key Signet holds
    /// (`default` first).
    func prepareAddKey(name: String, scheme: AddressScheme, keyPassword: String?) async throws -> NamedCallEstimate {
        guard let wallet = selectedWallet else { throw KeyringError.notStateful }
        guard Keyring.isValidName(name) else { throw KeyringError.badName }
        guard Keyring.addableSchemes.contains(scheme) else { throw KeyringError.unsupportedScheme }
        let keyPassword = keyPassword.flatMap { $0.isEmpty ? nil : $0 }
        if let keyPassword, keyPassword.count < Self.minimumPassphraseLength { throw WalletError.passphraseTooShort }
        let context = operationContext(for: wallet)
        let chain = currentChain
        let stillHere = { [weak self] in
            guard let self, self.operationContext(for: wallet) == context else { throw WalletError.contextChanged }
        }

        let state = try await chain.accountUpgradeState(for: wallet.address)
        try stillHere()
        guard state.isStateful, let keyring = state.keyring else { throw KeyringError.notStateful }
        remember(state, for: wallet)
        guard keyring.first(where: { $0.name == name }) == nil else { throw KeyringError.nameTaken(name) }
        guard keyring.count < Keyring.maximumKeys else { throw KeyringError.full }
        guard let signing = keyringChangeSigner(of: wallet) else { throw KeyringError.cannotSign }

        // An earlier attempt's key for this name, still not in the keyring, else a new one.
        let alias = Keyring.alias(for: wallet.alias, keyName: name)
        let holder: Wallet
        let madeKey: Bool
        if let earlier = wallets.first(where: { $0.alias == alias }) {
            guard let key = earlier.publicKey, key.hasPrefix(Keyring.publicKeyPrefix(for: scheme)), [.unencrypted, .encrypted].contains(earlier.keyKind),
                  !keyring.contains(where: { $0.publicKey == key }) else { throw WalletError.aliasExists(alias) }
            if earlier.keyKind == .encrypted, keyPassword == nil, needsOwnPassphrase(for: earlier) { throw KeyringAttemptError.keyPasswordNeeded(alias) }
            holder = earlier
            madeKey = false
        } else {
            holder = try await storeKeyringKey(alias: alias, scheme: scheme, passphrase: keyPassword)
            try stillHere()
            madeKey = true
        }

        guard let publicKey = holder.publicKey, let keySigner = try plainSigningKey(for: holder, passphrase: keyPassword) else { throw KeyringError.noKey(name) }
        let proof = try await chain.keyringProof(by: keySigner, for: wallet.address)
        try stillHere()
        rememberKeyringProof(proof, chainID: state.chainID, account: wallet.address, publicKey: publicKey)
        let call = NamedCall.addKey(name: name, publicKey: publicKey, proof: proof)
        let estimate = try await chain.estimateNamedCall(call, from: wallet.address, keyName: signing.key.name, signingPublicKey: signing.key.publicKey)
        try stillHere()
        return NamedCallEstimate(estimate: estimate, call: call, keyName: signing.key.name, signer: signing.wallet, context: context, keyAlias: alias, madeKey: madeKey)
    }

    /// Estimates removing the key `name` (never `default` or the rescue key), signed by the key
    /// Signet holds (`default` first).
    func prepareRemoveKey(name: String) async throws -> NamedCallEstimate {
        guard let wallet = selectedWallet else { throw KeyringError.notStateful }
        guard name != StatefulAccount.defaultKeyName, name != StatefulAccount.rescueKeyName else { throw KeyringError.cannotRemove(name) }
        let context = operationContext(for: wallet)
        let chain = currentChain
        let state = try await chain.accountUpgradeState(for: wallet.address)
        guard operationContext(for: wallet) == context else { throw WalletError.contextChanged }
        guard state.isStateful, let keyring = state.keyring else { throw KeyringError.notStateful }
        remember(state, for: wallet)
        guard keyring.contains(where: { $0.name == name }) else { throw KeyringError.badName }
        guard let signing = keyringChangeSigner(of: wallet) else { throw KeyringError.cannotSign }
        let call = NamedCall.removeKey(name: name)
        let estimate = try await chain.estimateNamedCall(call, from: wallet.address, keyName: signing.key.name, signingPublicKey: signing.key.publicKey)
        guard operationContext(for: wallet) == context else { throw WalletError.contextChanged }
        return NamedCallEstimate(estimate: estimate, call: call, keyName: signing.key.name, signer: signing.wallet, context: context, keyAlias: nil, madeKey: false)
    }

    /// The wallet entry that can make `key`'s keyring proof for `account`: a key Signet holds in
    /// software (the rescue key included), never a Ledger, AirGap or remote signer.
    func proofHolder(of key: KeyringKey, for account: Wallet) -> Wallet? {
        let software: [KeyKind] = [.unencrypted, .encrypted]
        if account.publicKey == key.publicKey, software.contains(account.keyKind) { return account }
        return wallets.first { $0.publicKey == key.publicKey && software.contains($0.keyKind) }
    }

    /// Estimates making the key `name` the account's `default` (`%set_keys`): the old default is
    /// kept as `keepOldAs`, or dropped when that is `nil`; every other key, the rescue key among
    /// them, stays. The protocol checks a fresh proof for every key of the new keyring, so each is
    /// one Signet made before (kept since) or made now by the key, whose password, when it is
    /// encrypted and not remembered, comes from `passwords` (by wallet id), else the call throws
    /// `KeyringAttemptError.passwordsNeeded` naming the keys. Signed by name by the key that
    /// signs keyring changes (`default` first).
    func prepareSetDefault(name: String, keepOldAs: String?, passwords: [String: String]) async throws -> NamedCallEstimate {
        guard let wallet = selectedWallet else { throw KeyringError.notStateful }
        if let keepOldAs, !Keyring.isValidName(keepOldAs) { throw KeyringError.badName }
        let context = operationContext(for: wallet)
        let chain = currentChain
        let stillHere = { [weak self] in
            guard let self, self.operationContext(for: wallet) == context else { throw WalletError.contextChanged }
        }
        let state = try await chain.accountUpgradeState(for: wallet.address)
        try stillHere()
        guard state.isStateful, let keyring = state.keyring else { throw KeyringError.notStateful }
        remember(state, for: wallet)
        guard let newKeys = Keyring.withDefault(name, keepingOldAs: keepOldAs, in: keyring) else {
            if let keepOldAs, keyring.contains(where: { $0.name == keepOldAs }) { throw KeyringError.nameTaken(keepOldAs) }
            throw KeyringError.badName
        }
        return try await prepareSetKeys(newKeys, of: wallet, state: state, keyring: keyring, passwords: passwords, context: context)
    }

    /// Estimates replacing `wallet`'s keyring with `newKeys` (`%set_keys`), each key proving
    /// possession: a proof Signet made before (kept since), or one made now by the key, whose
    /// password comes from `passwords` (by wallet id) when it is encrypted and not remembered.
    func prepareSetKeys(_ newKeys: [KeyringKey], of wallet: Wallet, state: AccountUpgradeState, keyring: [KeyringKey],
                        passwords: [String: String], context: BridgeContext,
                        keyAlias: String? = nil, madeKey: Bool = false) async throws -> NamedCallEstimate {
        let chain = currentChain
        let stillHere = { [weak self] in
            guard let self, self.operationContext(for: wallet) == context else { throw WalletError.contextChanged }
        }
        guard let signing = keyringChangeSigner(of: wallet) else { throw KeyringError.cannotSign }

        // Which keys prove possession now, and which passwords that needs.
        var plan: [(key: KeyringKey, holder: Wallet?)] = []
        var needed: [Wallet] = []
        for key in newKeys {
            if cachedKeyringProof(chainID: state.chainID, account: wallet.address, publicKey: key.publicKey) != nil {
                plan.append((key, nil))
                continue
            }
            guard let holder = proofHolder(of: key, for: wallet) else {
                throw KeyringError.cannotProve(keyring.first { $0.publicKey == key.publicKey }?.name ?? key.name)
            }
            if holder.keyKind == .encrypted, needsOwnPassphrase(for: holder), (passwords[holder.id] ?? "").isEmpty, !needed.contains(holder) { needed.append(holder) }
            plan.append((key, holder))
        }
        if !needed.isEmpty { throw KeyringAttemptError.passwordsNeeded(needed) }

        var proven: [ProvenKey] = []
        for (key, holder) in plan {
            let proof: String
            if let holder {
                let password = passwords[holder.id].flatMap { $0.isEmpty ? nil : $0 }
                guard let signer = try plainSigningKey(for: holder, passphrase: password) else { throw KeyringError.noKey(key.name) }
                proof = try await chain.keyringProof(by: signer, for: wallet.address)
                try stillHere()
                rememberKeyringProof(proof, chainID: state.chainID, account: wallet.address, publicKey: key.publicKey)
            } else {
                proof = cachedKeyringProof(chainID: state.chainID, account: wallet.address, publicKey: key.publicKey) ?? ""
            }
            proven.append(ProvenKey(name: key.name, publicKey: key.publicKey, proof: proof))
        }
        let call = NamedCall.setKeys(proven)
        let estimate = try await chain.estimateNamedCall(call, from: wallet.address, keyName: signing.key.name, signingPublicKey: signing.key.publicKey)
        try stillHere()
        return NamedCallEstimate(estimate: estimate, call: call, keyName: signing.key.name, signer: signing.wallet, context: context, keyAlias: keyAlias, madeKey: madeKey)
    }

    // MARK: The rescue key

    /// The wallet entry holding `key` of `account`'s keyring in software, rescue key included:
    /// what Keys… exports.
    func softwareHolder(of key: KeyringKey, for account: Wallet) -> Wallet? {
        let software: [KeyKind] = [.unencrypted, .encrypted]
        if account.publicKey == key.publicKey { return software.contains(account.keyKind) ? account : nil }
        return allWallets.first { $0.publicKey == key.publicKey && software.contains($0.keyKind) }
    }

    /// The wallet entry holding the rescue key of `account`'s keyring (as last read), if Signet
    /// holds it in software.
    func rescueKeyHolder(of account: Wallet) -> Wallet? {
        guard let key = knownKeyring(for: account)?.first(where: \.isRescueKey) else { return nil }
        return allWallets.first { $0.publicKey == key.publicKey && [.unencrypted, .encrypted].contains($0.keyKind) }
    }

    /// An SLH-DSA key an earlier, unsent replacement made for `account`: stored as its rescue
    /// key, in no keyring Signet knows of. SLH-DSA is stateless, so using it again is safe.
    private func unsentRescueKey(of account: Wallet, current: String?) -> Wallet? {
        let memberships = keyringMemberships()
        return allWallets.first { wallet in
            wallet.alias.hasPrefix("\(account.alias) (Rescue") && wallet.isSLHDSAKey && wallet.publicKey != current
                && [.unencrypted, .encrypted].contains(wallet.keyKind) && wallet.publicKey.map { memberships[$0] == nil } == true
        }
    }

    /// Estimates replacing the selected account's rescue key: a new SLH-DSA key, stored as
    /// `<account> (Rescue n)` before anything is signed (with `rescuePassword` when given), or
    /// the key an unsent attempt made; then `%set_keys` with every key as it is and the new
    /// rescue key, each proving possession (`prepareSetKeys`).
    func prepareReplaceRescueKey(rescuePassword: String?, passwords: [String: String] = [:]) async throws -> NamedCallEstimate {
        guard let wallet = selectedWallet else { throw KeyringError.notStateful }
        let context = operationContext(for: wallet)
        let state = try await currentChain.accountUpgradeState(for: wallet.address)
        guard operationContext(for: wallet) == context else { throw WalletError.contextChanged }
        guard state.isStateful, let keyring = state.keyring else { throw KeyringError.notStateful }
        remember(state, for: wallet)
        guard keyringChangeSigner(of: wallet) != nil else { throw KeyringError.cannotSign }
        let current = state.rescuePublicKey
        var passwords = passwords
        let rescue: Wallet
        let made: Bool
        if let earlier = unsentRescueKey(of: wallet, current: current) {
            rescue = earlier
            made = false
        } else {
            rescue = try await storeRescueKey(for: wallet, passphrase: rescuePassword)
            made = true
            if let rescuePassword { passwords[rescue.id] = rescuePassword }
        }
        guard operationContext(for: wallet) == context, let publicKey = rescue.publicKey else { throw WalletError.contextChanged }
        let newKeys = keyring.map { $0.isRescueKey ? KeyringKey(name: $0.name, publicKey: publicKey) : $0 }
        return try await prepareSetKeys(newKeys, of: wallet, state: state, keyring: keyring, passwords: passwords, context: context,
                                        keyAlias: rescue.alias, madeKey: made)
    }

    /// Signs the prepared change with its key and the approved limits (S14), waits for its block
    /// and reads the keyring again. `passphrase` opens the signing key when it is encrypted.
    func performNamedCall(_ prepared: NamedCallEstimate, passphrase: String?) async throws -> (hash: String, level: Int) {
        let account = prepared.context.wallet
        guard operationContext(for: account) == prepared.context, selectedWallet?.address == account.address else { throw WalletError.contextChanged }
        guard let limits = prepared.estimate.limits else { throw WalletError.notEstimated }
        guard [.unencrypted, .encrypted].contains(prepared.signer.keyKind), let inner = try plainSigningKey(for: prepared.signer, passphrase: passphrase) else {
            throw KeyringError.cannotSign
        }
        let signer = SigningKey.stateful(inner, account: account.address, keyName: prepared.keyName)
        let chain = currentChain
        let sent = try await chain.sendNamedCall(prepared.call, from: account.address, keyName: prepared.keyName, signer: signer, limits: limits)
        let level: Int
        do {
            level = try await chain.waitForConfirmation(of: sent.hash)
        } catch where !sent.injected {
            throw WalletError.outcomeUnknown(sent.hash)
        }
        let before = knownKeyring(for: account)
        try? await reloadSelectedKeyring()
        if let before, let after = knownKeyring(for: account) { rememberRenames(from: before, to: after, for: account) }
        // A removed key that was chosen to sign: the choice goes with it.
        if preferredSigningKeyID(for: account) != nil, preferredSigningKey(of: account) == nil { setPreferredSigningKeyID(nil, for: account) }
        await refreshAfterOperation()
        return (sent.hash, level)
    }
}
