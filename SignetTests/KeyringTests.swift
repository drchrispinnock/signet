import Foundation
import Testing
@testable import Signet

/// A stateful account's keyring (protocol Vienna) on the mock chain: adding and removing keys,
/// choosing the key that signs ("Signs with") and what that changes for signing and estimates.
/// The bridge's side, against operations Viennanet applied, is `TaquitoBridge/test/keyring.cjs`.
@MainActor
struct KeyringTests {
    /// A fresh tz1 account upgraded on the mock chain, its model and store.
    private func upgradedAccount(_ alias: String) async throws -> (WalletViewModel, Wallet, InMemoryWalletStore) {
        let material = try await KeyGenerator().generate(scheme: .tz1)
        let wallet = Wallet(alias: alias, address: Address(material.address), scheme: .tz1, publicKey: material.publicKey, keyKind: .unencrypted)
        let store = InMemoryWalletStore()
        try store.add(wallet, secretKey: material.secretKey)
        let model = WalletViewModel(wallets: [wallet], chain: MockChainService(), walletStore: store)
        model.select(wallet)
        let upgrade = try await model.prepareAccountUpgrade(rescuePassword: nil, passphrase: nil)
        _ = try await model.upgradeAccount(upgrade, passphrase: nil)
        await model.refreshAccountUpgradeState()
        try #require(model.selectedAccountIsStateful)
        return (model, wallet, store)
    }

    @Test func checksKeyNames() {
        #expect(Keyring.isValidName("laptop"))
        #expect(Keyring.isValidName("pq_2-b"))
        #expect(!Keyring.isValidName(""))
        #expect(!Keyring.isValidName("has space"))
        #expect(!Keyring.isValidName(String(repeating: "k", count: 32)))
        #expect(Keyring.alias(for: "Alice", keyName: "laptop") == "Alice (laptop)")
        #expect(Keyring.schemeName(ofPublicKey: "mdpk1234") == "ML-DSA-44")
        #expect(Keyring.addableSchemes.first == .tz5 && Keyring.addableSchemes.contains(.tz6))
    }

    @Test func addsAKeyAndSignsWithIt() async throws {
        let (model, account, store) = try await upgradedAccount("Keyholder")
        #expect(model.canManageSelectedKeyring)
        #expect(model.signingKeyOptions(for: account).map(\.key.name) == ["default"])
        #expect(model.walletThatSigns(account) == account)

        let prepared = try await model.prepareAddKey(name: "laptop", scheme: .tz1, keyPassword: nil)
        #expect(prepared.madeKey)
        #expect(prepared.keyAlias == "Keyholder (laptop)")
        #expect(prepared.keyName == "default")
        #expect(prepared.signer.id == account.id)
        guard case .addKey(let name, let publicKey, let proof) = prepared.call else { Issue.record("not an add"); return }
        #expect(name == "laptop" && !proof.isEmpty)
        // The key is on disk before anything is sent.
        let laptop = try #require(try store.load().first { $0.alias == "Keyholder (laptop)" })
        #expect(laptop.publicKey == publicKey)

        _ = try await model.performNamedCall(prepared, passphrase: nil)
        let options = model.signingKeyOptions(for: account)
        #expect(Set(options.map(\.key.name)) == ["default", "laptop"])
        let holder = try #require(model.wallets.first { $0.alias == "Keyholder (laptop)" })
        #expect(model.keyringKeyHolders.contains(holder.id), "listed under Keyring keys, not My accounts")
        #expect(model.keyringAccount(holding: holder)?.account.address == account.address)

        // The account's own key still signs plainly until another is chosen.
        #expect(try model.keyringSigner(for: account) == nil)
        guard case .secret? = try model.signingKey(for: account, passphrase: nil) else { Issue.record("expected a plain signer"); return }

        let laptopKey = try #require(options.first { $0.key.name == "laptop" }?.key)
        model.chooseSigningKey(laptopKey, for: account)
        #expect(model.operationSigningKey(of: account)?.key.name == "laptop")
        #expect(model.walletThatSigns(account).id == holder.id)
        #expect(model.estimating(account).publicKey == holder.publicKey, "estimates price the laptop key's signature")
        #expect(model.estimating(account).address == account.address)
        guard case .stateful(let inner, let source, let keyName)? = try model.signingKey(for: account, passphrase: nil) else {
            Issue.record("expected a named-key signer"); return
        }
        #expect(source == account.address && keyName == "laptop")
        guard case .secret(_, _, let address) = inner else { Issue.record("expected the laptop's secret"); return }
        #expect(address == holder.address)
        // Layer 2 knows nothing of keyrings: the account's own key signs there.
        guard case .secret(_, _, let l2Address)? = try model.signingKey(for: account, passphrase: nil, layer: 2) else { Issue.record("expected a plain signer"); return }
        #expect(l2Address == account.address)

        // Choosing default again forgets the choice.
        let defaultKey = try #require(options.first { $0.key.isDefault }?.key)
        model.chooseSigningKey(defaultKey, for: account)
        #expect(model.preferredSigningKeyID(for: account) == nil)
        #expect(model.walletThatSigns(account) == account)
    }

    @Test func removesKeysButNeverDefaultOrTheRescueKey() async throws {
        let (model, account, _) = try await upgradedAccount("Remover")
        await #expect(throws: KeyringError.self) { _ = try await model.prepareRemoveKey(name: "default") }
        await #expect(throws: KeyringError.self) { _ = try await model.prepareRemoveKey(name: "rescue_key") }
        await #expect(throws: KeyringError.self) { _ = try await model.prepareAddKey(name: "default", scheme: .tz1, keyPassword: nil) }

        _ = try await model.performNamedCall(try await model.prepareAddKey(name: "spare", scheme: .tz5, keyPassword: nil), passphrase: nil)
        let spare = try #require(model.signingKeyOptions(for: account).first { $0.key.name == "spare" })
        #expect(spare.key.isPostQuantum)
        model.chooseSigningKey(spare.key, for: account)
        #expect(model.operationSigningKey(of: account)?.key.name == "spare")

        let removal = try await model.prepareRemoveKey(name: "spare")
        #expect(removal.keyName == "default")
        _ = try await model.performNamedCall(removal, passphrase: nil)
        #expect(model.signingKeyOptions(for: account).map(\.key.name) == ["default"])
        #expect(model.preferredSigningKeyID(for: account) == nil, "the choice went with the key")
        #expect(model.walletThatSigns(account) == account)
    }

    @Test func buildsTheKeyringWithANewDefault() {
        let keys = [KeyringKey(name: "laptop", publicKey: "mdpkL"), KeyringKey(name: "default", publicKey: "edpkD"),
                    KeyringKey(name: "phone", publicKey: "edpkP"), KeyringKey(name: "rescue_key", publicKey: "SLpkR")]
        let kept = Keyring.withDefault("laptop", keepingOldAs: "previous", in: keys)
        #expect(kept?.map(\.name) == ["default", "previous", "phone", "rescue_key"])
        #expect(kept?.map(\.publicKey) == ["mdpkL", "edpkD", "edpkP", "SLpkR"])
        #expect(Keyring.withDefault("laptop", keepingOldAs: nil, in: keys)?.map(\.name) == ["default", "phone", "rescue_key"])
        // The old default may take the chosen key's name, but not another key's.
        #expect(Keyring.withDefault("laptop", keepingOldAs: "laptop", in: keys)?.map(\.name) == ["default", "laptop", "phone", "rescue_key"])
        #expect(Keyring.withDefault("laptop", keepingOldAs: "phone", in: keys) == nil)
        #expect(Keyring.withDefault("laptop", keepingOldAs: "rescue_key", in: keys) == nil)
        #expect(Keyring.withDefault("default", keepingOldAs: nil, in: keys) == nil)
        #expect(Keyring.withDefault("rescue_key", keepingOldAs: nil, in: keys) == nil)
        #expect(Keyring.withDefault("nobody", keepingOldAs: nil, in: keys) == nil)
    }

    @Test func makesAnotherKeyDefaultKeepingTheOldOne() async throws {
        let (model, account, store) = try await upgradedAccount("Rotator")
        _ = try await model.performNamedCall(try await model.prepareAddKey(name: "laptop", scheme: .tz5, keyPassword: "correct horse"), passphrase: nil)
        let laptop = try #require(model.wallets.first { $0.alias == "Rotator (laptop)" })

        // The laptop's proof and the rescue key's (from the upgrade) were kept: no password asked.
        let prepared = try await model.prepareSetDefault(name: "laptop", keepOldAs: "previous", passwords: [:])
        guard case .setKeys(let keys) = prepared.call else { Issue.record("not a set_keys"); return }
        #expect(keys.map(\.name) == ["default", "previous", "rescue_key"])
        #expect(keys.map(\.publicKey) == [laptop.publicKey, account.publicKey, model.selectedRescueKey?.publicKey])
        #expect(keys.allSatisfy { !$0.proof.isEmpty })
        #expect(prepared.keyName == "default" && prepared.signer.id == account.id, "signed by the old default")
        _ = try await model.performNamedCall(prepared, passphrase: nil)

        let keyring = try #require(model.knownKeyring(for: account))
        let newDefault = try #require(keyring.first { $0.isDefault })
        let previous = try #require(keyring.first { $0.name == "previous" })
        #expect(newDefault.publicKey == laptop.publicKey)
        #expect(model.formerKeyName(of: newDefault, for: account) == "laptop")
        #expect(model.formerKeyName(of: previous, for: account) == "default")
        // Now the default is no longer the address's key: everything on layer 1 signs by name.
        let signer = try #require(try model.keyringSigner(for: account))
        #expect(signer.keyName == "default" && signer.wallet.id == laptop.id)
        #expect(model.walletThatSigns(account).id == laptop.id)

        // Another model on the same directory has kept no proofs: it asks for the passwords.
        let fresh = WalletViewModel(wallets: try store.load(), chain: MockChainService(), walletStore: store)
        let again = try #require(fresh.wallets.first { $0.address == account.address })
        fresh.select(again)
        await fresh.refreshAccountUpgradeState()
        do {
            _ = try await fresh.prepareSetDefault(name: "previous", keepOldAs: "laptop", passwords: [:])
            Issue.record("expected the laptop key's password to be asked for")
        } catch WalletViewModel.KeyringAttemptError.passwordsNeeded(let wallets) {
            #expect(wallets.map(\.alias) == ["Rotator (laptop)"])
        }
        let back = try await fresh.prepareSetDefault(name: "previous", keepOldAs: "laptop", passwords: [laptop.id: "correct horse"])
        guard case .setKeys(let backKeys) = back.call else { Issue.record("not a set_keys"); return }
        #expect(backKeys.map(\.name) == ["default", "laptop", "rescue_key"])
        #expect(backKeys.first?.publicKey == account.publicKey)
    }

    @Test func tellsAnSLHDSAKeyringKeyFromTheRescueKey() async throws {
        let (model, account, _) = try await upgradedAccount("Slow")
        _ = try await model.performNamedCall(try await model.prepareAddKey(name: "slow", scheme: .tz6, keyPassword: nil), passphrase: nil)
        let slow = try #require(model.wallets.first { $0.alias == "Slow (slow)" })
        let rescue = try #require(model.selectedRescueKey)
        #expect(slow.isSLHDSAKey && rescue.isSLHDSAKey)
        #expect(!model.isRescueKey(slow))
        #expect(model.isRescueKey(rescue))
        #expect(model.signingKeyOptions(for: account).map(\.key.name).contains("slow"))
    }

    @Test func plainAccountsHaveNoKeyring() async throws {
        let material = try await KeyGenerator().generate(scheme: .tz1)
        let wallet = Wallet(alias: "Plain", address: Address(material.address), scheme: .tz1, publicKey: material.publicKey, keyKind: .unencrypted)
        let model = WalletViewModel(wallets: [wallet], chain: MockChainService())
        model.select(wallet)
        await model.refreshAccountUpgradeState()
        #expect(!model.canManageSelectedKeyring)
        #expect(model.signingKeyOptions(for: wallet).isEmpty)
        #expect(model.estimating(wallet) == wallet)
        await #expect(throws: KeyringError.self) { _ = try await model.prepareAddKey(name: "laptop", scheme: .tz1, keyPassword: nil) }
    }
}
