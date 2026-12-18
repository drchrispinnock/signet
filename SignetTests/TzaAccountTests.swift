import Foundation
import Testing
@testable import Signet

/// tza accounts (protocol Vienna) on the mock chain: the keys and record made before anything
/// moves, funding, the proofs (and the passwords they need), creation, signing through the
/// keyring afterwards, and the account left out on other networks. The bridge's side, against
/// the tza account Viennanet created, is `TaquitoBridge/test/tza.cjs`.
@MainActor
struct TzaAccountTests {
    /// A model on Weeklynet (no pinned chain id, so the mock's chain matches) with a funded tz1.
    private func model() async throws -> (WalletViewModel, Wallet, InMemoryWalletStore) {
        let material = try await KeyGenerator().generate(scheme: .tz1)
        let funder = Wallet(alias: "Funder", address: Address(material.address), scheme: .tz1, publicKey: material.publicKey, keyKind: .unencrypted)
        let store = InMemoryWalletStore()
        try store.add(funder, secretKey: material.secretKey)
        let model = WalletViewModel(wallets: [funder], chain: MockChainService(), walletStore: store)
        model.switchNetwork(to: .weeklynet)
        model.select(funder)
        return (model, funder, store)
    }

    @Test func checksTzaAddresses() {
        #expect(Address("tzaN71WsQQ9qXV8K35QWc3mjFEC4s1DJGC9x").isTza)
        #expect(Address("tzaN71WsQQ9qXV8K35QWc3mjFEC4s1DJGC9x").isValidAccount)
        #expect(!Address("tzaN71WsQQ9qXV8K35QWc3mjFEC4s1DJGC9y").isValidAccount, "checksum")
        #expect(Address("tzaN71WsQQ9qXV8K35QWc3mjFEC4s1DJGC9x").scheme == nil, "a tza account has no key of its own")
        #expect(!Address("tzaN71WsQQ9qXV8K35QWc3mjFEC4s1DJGC9x").isContract)
        #expect(TzaAccount.defaultKeySchemes.first == .tz5)
        #expect(TzaAccount.randomSalt().count == 64)
        #expect(KeyKind.keyring.canSign && !KeyKind.keyring.signsMessages)
    }

    @Test func createsATzaAccountAndSetsItUp() async throws {
        let (model, _, store) = try await model()
        #expect(await model.networkHasStatefulAccounts())
        // Create account's "Stateful account": one password for both keys; the account is selected.
        try await model.createTzaAccount(alias: "Vault", passphrase: "correct horse")
        let account = try #require(model.selectedWallet)

        // Everything is in the wallet before a tez moves.
        #expect(account.address.isTza && account.keyKind == .keyring)
        #expect(try store.loadContracts().contains { $0.alias == "Vault" && $0.address == account.address })
        let record = try #require(model.tzaRecord(for: account))
        #expect(record.network == Network.weeklynet.name && record.salt.count == 64)
        #expect(record.keys.map(\.name) == ["default", "rescue_key"])
        let defaultKey = try #require(model.wallets.first { $0.alias == "Vault (default)" })
        let rescueKey = try #require(model.wallets.first { $0.alias == "Vault (Rescue)" })
        #expect(defaultKey.scheme == .tz5 && defaultKey.keyKind == .encrypted && defaultKey.publicKey == record.keys[0].publicKey)
        #expect(rescueKey.isSLHDSAKey && rescueKey.keyKind == .encrypted && rescueKey.publicKey == record.keys[1].publicKey)
        #expect(model.isTzaPending(account))
        // The mock chain says it holds tez: the dashboard offers to set it up.
        await model.refresh()
        #expect(model.selectedTzaNeedsSetup)

        // Both keys are encrypted and must prove possession: their password is asked for.
        await #expect(throws: WalletViewModel.KeyringAttemptError.passwordsNeeded([defaultKey, rescueKey])) {
            try await model.prepareInitTza(account)
        }
        let prepared = try await model.prepareInitTza(account, passwords: [defaultKey.id: "correct horse", rescueKey.id: "correct horse"])
        #expect(prepared.signer.id == defaultKey.id)
        #expect(prepared.keys.map(\.name) == ["default", "rescue_key"] && prepared.keys.allSatisfy { !$0.proof.isEmpty })
        #expect(prepared.estimate.burn > 0)
        // The proofs are kept: a second attempt opens no key.
        _ = try await model.prepareInitTza(account)

        _ = try await model.createTza(prepared, passphrase: "correct horse")
        #expect(!model.isTzaPending(account))
        #expect(!model.selectedTzaNeedsSetup)
        #expect(model.knownKeyring(for: account)?.map(\.name) == ["default", "rescue_key"])
        #expect(model.keyringKeyHolders.contains(defaultKey.id), "its keys are listed under the account")
        #expect(model.selectedAccountIsStateful && model.canManageSelectedKeyring)
        #expect(model.isRescueKey(rescueKey))

        // From now on its operations are signed by name with `default`, and estimated with its key.
        #expect(model.walletThatSigns(account).id == defaultKey.id)
        #expect(model.estimating(account).publicKey == defaultKey.publicKey)
        guard case .stateful(_, let source, let keyName)? = try model.signingKey(for: account, passphrase: nil) else {
            Issue.record("expected a named-key signer"); return
        }
        #expect(source == account.address && keyName == "default")

        await #expect(throws: TzaError.alreadyCreated) { try await model.prepareInitTza(account) }

        // Replacing the rescue key: a new SLH-DSA key, stored first, then `%set_keys` with the
        // proofs kept from the creation and the new key's own.
        let replacing = try await model.prepareReplaceRescueKey(rescuePassword: nil)
        #expect(replacing.madeKey && replacing.keyAlias == "Vault (Rescue 2)")
        let newRescue = try #require(model.wallets.first { $0.alias == "Vault (Rescue 2)" })
        guard case .setKeys(let keys) = replacing.call else { Issue.record("expected set_keys"); return }
        #expect(keys.map(\.name) == ["default", "rescue_key"] && keys.last?.publicKey == newRescue.publicKey)
        _ = try await model.performNamedCall(replacing, passphrase: "correct horse")
        #expect(model.knownKeyring(for: account)?.last?.publicKey == newRescue.publicKey)
        #expect(model.rescueKeyHolder(of: account)?.id == newRescue.id)
        let exported = try await model.exportSecretKey(of: newRescue, passphrase: nil)
        #expect(exported.clear.hasPrefix("SLsk"))

        // The printed account sheet: the keyring now, who holds each key, no secret.
        let sheet = try await model.tzaAccountSheet()
        #expect(sheet.isSetUp == true && sheet.keysAreCurrent && sheet.salt == record.salt)
        #expect(sheet.keys.map(\.holder) == ["Vault (default)", "Vault (Rescue 2)"])
    }

    @Test func addsTzaAddressesAndRestoresForgottenAccounts() async throws {
        let (model, _, store) = try await model()
        let account = try await model.makeTzaAccount(alias: "Kept", defaultScheme: .tz1, passphrase: nil, rescuePassphrase: nil)
        model.select(account)
        try await model.forgetSelectedWallet(passphrase: nil)
        #expect(!model.wallets.contains { $0.address == account.address })
        #expect(model.forgottenTzaRecords.map(\.address) == [account.address], "its record is kept")

        // Added again, it is the user's own: Signet made it here.
        try await model.addWatchOnlyWallet(alias: "Kept", address: account.address.value)
        #expect(model.selectedWallet?.address == account.address && model.selectedWallet?.keyKind == .keyring)
        #expect(model.forgottenTzaRecords.isEmpty)

        // Someone else's tza account is watched: in `contracts`, but holding no key.
        let other = try await MockChainService().tzaAddress(keys: [KeyringKey(name: "default", publicKey: "edpkOther")], salt: "00")
        try await model.addWatchOnlyWallet(alias: "Theirs", address: other.value)
        #expect(try store.loadContracts().contains { $0.address == other })
        let theirs = try #require(model.wallets.first { $0.address == other })
        #expect(theirs.keyKind == .none && !theirs.keyKind.canSign)
        model.select(theirs)
        #expect(!model.canPrintTzaAccountSheet)
        try await model.forgetSelectedWallet(passphrase: nil)
        #expect(!model.wallets.contains { $0.address == other })
    }

    @Test func leavesKeysOfStatefulAccountsOutWhereTheyAreNotUsed() async throws {
        let (model, _, _) = try await model()
        defer { UserDefaults.standard.removeObject(forKey: TzaVisibility.key) }
        UserDefaults.standard.removeObject(forKey: TzaVisibility.key)
        _ = try await model.makeTzaAccount(alias: "Member", defaultScheme: .tz1, passphrase: nil, rescuePassphrase: nil)
        let defaultKey = try #require(model.wallets.first { $0.alias == "Member (default)" })
        let rescueKey = try #require(model.wallets.first { $0.alias == "Member (Rescue)" })
        // Elsewhere the rescue key has never been seen; the default key holds tez there.
        MockChainService.unseenAccounts.insert(rescueKey.address)
        defer { MockChainService.unseenAccounts.remove(rescueKey.address) }

        // On its own network an unused key is left out of the account menu (Keys… has it); one
        // holding tez is an account of its own there too and stays.
        await model.checkMemberKeys()
        #expect(model.foldedKeyIDs.contains(rescueKey.id))
        #expect(!model.foldedKeyIDs.contains(defaultKey.id))
        #expect(model.wallets.contains { $0.id == rescueKey.id }, "still a wallet entry: it signs")

        model.switchNetwork(to: .shadownet)
        #expect(model.wallets.contains { $0.id == rescueKey.id }, "listed until the node has said")
        await model.checkMemberKeys()
        #expect(!model.wallets.contains { $0.id == rescueKey.id }, "not used on Shadownet")
        #expect(model.wallets.contains { $0.id == defaultKey.id }, "in use on Shadownet as an account of its own")

        UserDefaults.standard.set(false, forKey: TzaVisibility.key)
        model.tzaVisibilityRevision += 1
        #expect(model.wallets.contains { $0.id == rescueKey.id }, "the setting off lists everything")
        UserDefaults.standard.removeObject(forKey: TzaVisibility.key)
        model.tzaVisibilityRevision += 1

        model.switchNetwork(to: .weeklynet)
        #expect(model.wallets.contains { $0.id == rescueKey.id }, "its own network")
    }

    /// Octez Connect (trilitech/octez.connect#108): a tza account is announced as a
    /// `stateful_account` with the key that signs for it, its `default`; tz accounts stay
    /// `implicit`. Layer 2 knows nothing of keyrings, so a tza account has no key there.
    @Test func announcesTzaAccountsToDAppsAsStateful() async throws {
        let (model, _, _) = try await model()
        let account = try await model.makeTzaAccount(alias: "Dapp", defaultScheme: .tz1, passphrase: nil, rescuePassphrase: nil)
        let defaultKey = try #require(model.wallets.first { $0.alias == "Dapp (default)" })
        model.select(account)
        await model.refresh()
        _ = try await model.createTza(try await model.prepareInitTza(account), passphrase: nil)
        #expect(DAppConnectionManager.walletType(of: account) == "stateful_account")
        #expect(DAppConnectionManager.walletType(of: defaultKey) == "implicit")
        #expect(model.dAppAccountKey(for: account) == defaultKey.publicKey)
        #expect(model.dAppAccountKey(for: account, layer: 2) == nil)
        #expect(model.dAppAccountKey(for: defaultKey) == defaultKey.publicKey)
        // Operations sign by name with that key.
        guard case .stateful(_, let signsFor, let keyName) = try #require(try model.signingKey(for: account, passphrase: nil)) else {
            Issue.record("a tza account signs by name"); return
        }
        #expect(signsFor == account.address && keyName == "default")
    }

    @Test func refusesTakenNamesAndShortPasswords() async throws {
        let (model, _, _) = try await model()
        await #expect(throws: WalletViewModel.WalletError.aliasExists("Funder")) {
            try await model.makeTzaAccount(alias: "Funder", defaultScheme: .tz5, passphrase: nil, rescuePassphrase: nil)
        }
        await #expect(throws: WalletViewModel.WalletError.passphraseTooShort) {
            try await model.makeTzaAccount(alias: "Short", defaultScheme: .tz1, passphrase: "abc", rescuePassphrase: nil)
        }
        await #expect(throws: KeyringError.unsupportedScheme) {
            try await model.makeTzaAccount(alias: "Slow", defaultScheme: .tz6, passphrase: nil, rescuePassphrase: nil)
        }
        #expect(model.wallets.count == 1, "nothing was made")
    }

    @Test func leavesTheAccountOutOnOtherNetworks() async throws {
        let (model, _, _) = try await model()
        let account = try await model.makeTzaAccount(alias: "Here", defaultScheme: .tz1, passphrase: nil, rescuePassphrase: nil)
        #expect(model.wallets.contains { $0.id == account.id })
        defer { UserDefaults.standard.removeObject(forKey: TzaVisibility.key) }
        UserDefaults.standard.removeObject(forKey: TzaVisibility.key)

        model.switchNetwork(to: .shadownet)
        #expect(!model.wallets.contains { $0.id == account.id })
        #expect(model.wallets.contains { $0.alias == "Here (default)" }, "its keys are ordinary keys elsewhere")
        UserDefaults.standard.set(false, forKey: TzaVisibility.key)
        model.tzaVisibilityRevision += 1
        #expect(model.wallets.contains { $0.id == account.id })
        UserDefaults.standard.removeObject(forKey: TzaVisibility.key)

        model.switchNetwork(to: .weeklynet)
        #expect(model.wallets.contains { $0.id == account.id })
    }
}
