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

    @Test func makesFundsAndCreatesATzaAccount() async throws {
        let (model, funder, store) = try await model()
        let account = try await model.makeTzaAccount(alias: "Vault", defaultScheme: .tz5, passphrase: nil, rescuePassphrase: "correct horse")

        // Everything is in the wallet before a tez moves.
        #expect(account.address.isTza && account.keyKind == .keyring)
        #expect(try store.loadContracts().contains { $0.alias == "Vault" && $0.address == account.address })
        let record = try #require(model.tzaRecord(for: account))
        #expect(record.network == Network.weeklynet.name && record.salt.count == 64)
        #expect(record.keys.map(\.name) == ["default", "rescue_key"])
        let defaultKey = try #require(model.wallets.first { $0.alias == "Vault (default)" })
        let rescueKey = try #require(model.wallets.first { $0.alias == "Vault (Rescue)" })
        #expect(defaultKey.scheme == .tz5 && defaultKey.keyKind == .unencrypted && defaultKey.publicKey == record.keys[0].publicKey)
        #expect(rescueKey.isSLHDSAKey && rescueKey.keyKind == .encrypted && rescueKey.publicKey == record.keys[1].publicKey)
        #expect(model.isTzaPending(account))
        #expect(!model.tzaFunders.contains { $0.id == account.id }, "a pending tza account funds nothing")
        #expect(model.tzaFunders.contains { $0.id == funder.id })

        // Funding: a plain transfer from one of the wallet's accounts.
        let funding = try await model.estimateTzaFunding(account, from: funder, amount: 2)
        #expect(funding.amount == 2 && funding.context.wallet.id == funder.id)
        _ = try await model.fundTza(account, approved: funding, passphrase: nil)

        // The encrypted rescue key must prove possession: its password is asked for.
        await #expect(throws: WalletViewModel.KeyringAttemptError.passwordsNeeded([rescueKey])) {
            try await model.prepareInitTza(account)
        }
        let prepared = try await model.prepareInitTza(account, passwords: [rescueKey.id: "correct horse"])
        #expect(prepared.signer.id == defaultKey.id)
        #expect(prepared.keys.map(\.name) == ["default", "rescue_key"] && prepared.keys.allSatisfy { !$0.proof.isEmpty })
        #expect(prepared.estimate.burn > 0)
        // The proofs are kept: a second attempt opens no key.
        _ = try await model.prepareInitTza(account)

        _ = try await model.createTza(prepared, passphrase: nil)
        #expect(!model.isTzaPending(account))
        #expect(model.knownKeyring(for: account)?.map(\.name) == ["default", "rescue_key"])
        #expect(model.keyringKeyHolders.contains(defaultKey.id), "its keys are listed under the account")
        model.select(account)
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
