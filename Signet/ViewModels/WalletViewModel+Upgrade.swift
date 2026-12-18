import Foundation

/// Upgrading an implicit account (tz1 to tz4) to a stateful account (protocol Vienna;
/// `StatefulAccount`). In order:
/// 1. a rescue key, an SLH-DSA-SHA2-128s key, is made and written to the wallet directory as
///    `<account alias> (Rescue)`, encrypted with its own password when one is given, before it
///    signs anything; an earlier attempt's rescue key is used again;
/// 2. the bridge has the rescue key prove possession for the account on the node's chain and
///    the account sign the upgrader's statement, and checks both (`signAccountUpgrade`);
/// 3. the call to the upgrader is estimated (the node checks both signatures in simulation)
///    and, on approval, sent with exactly those limits (S14), bound to the context it was
///    estimated in (S31).
/// SLH-DSA is stateless, so a rescue key that signed for an attempt that was never sent is as
/// good as new. The account's own key keeps signing its operations as before.
extension WalletViewModel {
    /// Whether `wallet` is the kind of account the upgrade is for: tz1 to tz4, a key that signs
    /// messages (the acknowledgment is a signed message). Says nothing about the network.
    func canUpgrade(_ wallet: Wallet?) -> Bool {
        guard let wallet, let scheme = wallet.address.scheme, [.tz1, .tz2, .tz3, .tz4].contains(scheme) else { return false }
        return wallet.keyKind.canSign && wallet.keyKind.signsMessages
    }

    /// The Upgrade item: a suitable account on a network with stateful accounts, not upgraded yet.
    var canUpgradeSelectedAccount: Bool {
        guard canUpgrade(selectedWallet), !accountNotOnChain, let state = currentUpgradeState else { return false }
        return state.isAvailable && !state.isStateful
    }

    /// The Upgrade item shown but off: a suitable account on a network with stateful accounts
    /// that holds no tez yet, since the upgrade is an operation it pays for itself.
    var upgradeNeedsTez: Bool {
        canUpgrade(selectedWallet) && accountNotOnChain && statefulNetworks.contains(statefulNetworkKey)
    }

    /// Whether the selected account is a stateful account (header tag).
    /// A tza account is one from its creation.
    var selectedAccountIsStateful: Bool {
        if let wallet = selectedWallet, wallet.address.isTza { return knownKeyring(for: wallet) != nil }
        return currentUpgradeState?.isStateful == true
    }

    /// The selected account's rescue key, when the wallet directory holds it.
    var selectedRescueKey: Wallet? {
        guard let key = currentUpgradeState?.rescuePublicKey else { return nil }
        return wallets.first { $0.publicKey == key && !$0.address.isContract }
    }

    /// The state read for the selected account on the network and node in use, if any.
    private var currentUpgradeState: AccountUpgradeState? {
        guard let key = upgradeStateKey, accountUpgradeStateKey == key else { return nil }
        return accountUpgradeState
    }

    private var upgradeStateKey: String? {
        guard let wallet = selectedWallet, let scheme = wallet.address.scheme, [.tz1, .tz2, .tz3, .tz4].contains(scheme) else { return nil }
        return "\(network.name)|\(network.rpcURL.absoluteString)|\(wallet.address.value)"
    }

    /// Reads where the selected account stands; quietly nothing when it cannot be read.
    func refreshAccountUpgradeState() async {
        guard let key = upgradeStateKey, let wallet = selectedWallet else {
            accountUpgradeState = nil
            accountUpgradeStateKey = nil
            return
        }
        let state = try? await currentChain.accountUpgradeState(for: wallet.address)
        // The account, network or node may have changed while the node was asked.
        guard upgradeStateKey == key else { return }
        accountUpgradeState = state
        accountUpgradeStateKey = state == nil ? nil : key
        if let state { remember(state, for: wallet) }
    }

    /// Everything the upgrade needs, signed and estimated, bound to the context it was made in (S31).
    struct AccountUpgradeEstimate: Sendable {
        let estimate: TransferEstimate
        let upgrade: AccountUpgrade
        let context: BridgeContext
        let rescueKey: Wallet
        /// Whether this attempt made the rescue key (else an earlier attempt's is used again).
        let madeRescueKey: Bool
    }

    /// Steps 1 to 3 above for the selected account. `rescuePassword` protects a new rescue key
    /// (`nil`: stored in clear) and opens an earlier attempt's encrypted one; `passphrase` is the
    /// account's own password when its key is encrypted.
    func prepareAccountUpgrade(rescuePassword: String?, passphrase: String?) async throws -> AccountUpgradeEstimate {
        guard let wallet = selectedWallet, canUpgrade(wallet) else { throw UpgradeError.cannotUpgrade }
        let context = operationContext(for: wallet)
        let chain = currentChain
        let stillHere = { [weak self] in
            guard let self, self.operationContext(for: wallet) == context else { throw WalletError.contextChanged }
        }

        let state = try await chain.accountUpgradeState(for: wallet.address)
        try stillHere()
        guard state.isAvailable else { throw UpgradeError.notAvailable }
        guard !state.isStateful else { throw UpgradeError.alreadyStateful }

        // 1. An earlier attempt's rescue key, else a new one, on disk before it signs.
        let password = rescuePassword.flatMap { $0.isEmpty ? nil : $0 }
        let rescue: Wallet
        let made: Bool
        if let earlier = earlierRescueKey(for: wallet) {
            if password == nil, needsPassphrase(for: earlier) {
                throw UpgradeAttemptError.rescuePasswordNeeded(alias: earlier.alias)
            }
            rescue = earlier
            made = false
        } else {
            rescue = try await storeRescueKey(for: wallet, passphrase: password)
            made = true
            try stillHere()
        }

        // 2. Both signatures, checked in the bridge; the rescue key must be the one stored.
        guard let accountKey = try plainSigningKey(for: wallet, passphrase: passphrase) else { throw SendViewModel.SendError.noSecretKey }
        guard let rescueKey = try plainSigningKey(for: rescue, passphrase: password) else { throw SendViewModel.SendError.noSecretKey }
        let upgrade = try await chain.signAccountUpgrade(account: accountKey, rescue: rescueKey)
        try stillHere()
        guard upgrade.account == wallet.address, upgrade.rescuePublicKey == rescue.publicKey, upgrade.chainID == state.chainID else {
            throw UpgradeError.unexpectedReply("the signed upgrade names another account, key or chain")
        }

        // 3. The estimate, in the same context.
        let estimate = try await chain.estimateAccountUpgrade(from: wallet, upgrade: upgrade)
        try stillHere()
        return AccountUpgradeEstimate(estimate: estimate, upgrade: upgrade, context: context, rescueKey: rescue, madeRescueKey: made)
    }

    /// Sends the prepared upgrade with its approved limits and waits for the block. Refused if
    /// the account, network, node or directory changed since it was prepared (S31).
    func upgradeAccount(_ prepared: AccountUpgradeEstimate, passphrase: String?) async throws -> (hash: String, level: Int) {
        let wallet = prepared.context.wallet
        guard operationContext(for: wallet) == prepared.context, selectedWallet?.address == wallet.address else { throw WalletError.contextChanged }
        guard let limits = prepared.estimate.limits else { throw WalletError.notEstimated }
        guard let signer = try plainSigningKey(for: wallet, passphrase: passphrase) else { throw SendViewModel.SendError.noSecretKey }
        let chain = currentChain
        let sent = try await chain.sendAccountUpgrade(from: wallet, signer: signer, upgrade: prepared.upgrade, limits: limits)
        // The rescue key's proof of possession is also its keyring proof: kept, so that replacing
        // the keyring later (making another key default) need not open the rescue key.
        rememberKeyringProof(prepared.upgrade.rescueProof, chainID: prepared.upgrade.chainID, account: wallet.address, publicKey: prepared.upgrade.rescuePublicKey)
        let level: Int
        do {
            level = try await chain.waitForConfirmation(of: sent.hash)
        } catch where !sent.injected {
            throw WalletError.outcomeUnknown(sent.hash)
        }
        accountUpgradeState = nil
        accountUpgradeStateKey = nil
        await refreshAfterOperation()
        return (sent.hash, level)
    }

    /// The rescue key an earlier, unfinished attempt stored for `wallet`: `<alias> (Rescue)`, an
    /// SLH-DSA key Signet can sign with.
    func earlierRescueKey(for wallet: Wallet) -> Wallet? {
        let names = StatefulAccount.earlierRescueAliases(for: wallet.alias)
        return names.lazy.compactMap { name in
            self.wallets.first { $0.alias == name && $0.isSLHDSAKey && ($0.keyKind == .unencrypted || $0.keyKind == .encrypted) }
        }.first
    }

    enum UpgradeAttemptError: LocalizedError, Equatable {
        case rescuePasswordNeeded(alias: String)

        var errorDescription: String? {
            switch self {
            case .rescuePasswordNeeded(let alias):
                "An earlier attempt made the rescue key “\(alias)” for this account, protected by a password. Enter that password as the rescue key password to use it."
            }
        }
    }
}
