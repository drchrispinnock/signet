import Foundation
import Testing
@testable import Signet

/// Upgrading an account to a stateful account (protocol Vienna): the rescue key Signet makes and
/// stores, the node's reply, and the model's flow on the mock chain. The bridge's own checks,
/// against an upgrade Viennanet applied, are in `TaquitoBridge/test/upgrade.cjs`.
@MainActor
struct UpgradeAccountTests {
    private static let alice = Wallet(alias: "Alice", address: Address("tz1aZdzC9xfjR4Yztm9MDDfnsEgGQCm1dj8Y"), scheme: .tz1,
                                      publicKey: "edpkvYDVYeSXT8rDQTGTAiUPRvFzZM4DKgTF7PMYCwNiFR1zR2mEGY", keyKind: .unencrypted)

    @Test func makesAnSLHDSARescueKey() async throws {
        let key = try await KeyGenerator().generateRescueKey()
        #expect(key.secretKey.hasPrefix("SLsk"))
        #expect(key.publicKey.hasPrefix("SLpk"))
        #expect(key.address.hasPrefix("tz6"))
        #expect(StatefulAccount.rescuePublicKey(ofSecretKey: key.secretKey) == key.publicKey)
        #expect(StatefulAccount.rescuePublicKey(ofSecretKey: "edsk3QoqBuvdamxouPhin7swCvkQNgq4jP5KZPbwWNnwdZpSpJiEbq") == nil)
        // Encrypted as octez-client encrypts it: SLesk, kept as an `encrypted:` entry.
        let encrypted = try await KeyGenerator().encrypt(secretKey: key.secretKey, passphrase: "rescue me")
        #expect(encrypted.hasPrefix("SLesk"))
        #expect(KeyKind.locator(forSecretKey: encrypted) == "encrypted:" + encrypted)
        #expect(Wallet(alias: "r", address: Address(key.address), scheme: .tz6, publicKey: key.publicKey, keyKind: .encrypted).isSLHDSAKey)
        #expect(!Self.alice.isSLHDSAKey)
    }

    @Test func namesTheRescueKeyAfterItsAccount() {
        #expect(StatefulAccount.rescueAlias(for: "Alice", taken: ["Alice"]) == "Alice (Rescue)")
        #expect(StatefulAccount.rescueAlias(for: "Alice", taken: ["Alice", "Alice (Rescue)", "Alice (Rescue 2)"]) == "Alice (Rescue 3)")
    }

    @Test func readsTheNodesReply() throws {
        let plain = try TaquitoChainService.accountUpgradeState(from: .object([
            "upgrader": .string("KT1UpgradeToStatefuLAccountNow2YZN5k"), "chainId": .string("NetXXGRzjzGYBK5"), "authenticatorHash": .null, "keyring": .null,
        ]))
        #expect(plain.isAvailable && !plain.isStateful && plain.keyring == nil)
        let upgraded = try TaquitoChainService.accountUpgradeState(from: .object([
            "upgrader": .string("KT1UpgradeToStatefuLAccountNow2YZN5k"), "chainId": .string("NetXXGRzjzGYBK5"),
            "authenticatorHash": .string("936bdc25651757d951ce08a52655db7020eb54e4924f81d0a53bf9fcf3823717"),
            "keyring": .array([
                .object(["name": .string("default"), "publicKey": .string("edpkvZctzgLo5ivzRAwKtoEyadqCNNVVPwaCyXoHs1258jEThmwwqi")]),
                .object(["name": .string("rescue_key"), "publicKey": .string("SLpk1SsgmzeetAuUynSX75kFsZTJyiFZscR5cbWWnm4KuiQQonmCS7")]),
            ]),
        ]))
        #expect(upgraded.isStateful)
        #expect(upgraded.rescuePublicKey == "SLpk1SsgmzeetAuUynSX75kFsZTJyiFZscR5cbWWnm4KuiQQonmCS7")
        let none = try TaquitoChainService.accountUpgradeState(from: .object(["upgrader": .null, "chainId": .string("NetXsqzbfFenSTS")]))
        #expect(!none.isAvailable)
        #expect(throws: UpgradeError.self) {
            _ = try TaquitoChainService.accountUpgradeState(from: .object(["chainId": .string("NetXXGRzjzGYBK5"), "authenticatorHash": .string("abcd")]))
        }
    }

    @Test func onlyAccountsThatSignMessagesUpgrade() {
        let model = WalletViewModel(wallets: [Self.alice], chain: MockChainService())
        #expect(model.canUpgrade(Self.alice))
        var airgap = Self.alice
        airgap.keyKind = .airgap
        #expect(!model.canUpgrade(airgap))
        var watch = Self.alice
        watch.keyKind = .none
        #expect(!model.canUpgrade(watch))
        #expect(!model.canUpgrade(Wallet(alias: "pq", address: Address("tz5WqCLsHRRiX7AXDKxbgXaV1nVLDDkVFkFf"), scheme: .tz5, keyKind: .unencrypted)))
    }

    /// An account with no tez cannot pay for its upgrade: the item is shown, off, saying so.
    @Test func anUnfundedAccountIsToldItNeedsTez() async throws {
        let account = try await KeyGenerator().generate(scheme: .tz1)
        let wallet = Wallet(alias: "Empty", address: Address(account.address), scheme: .tz1, publicKey: account.publicKey, keyKind: .unencrypted)
        let store = InMemoryWalletStore()
        try store.add(wallet, secretKey: account.secretKey)
        MockChainService.unseenAccounts.insert(wallet.address)
        defer { MockChainService.unseenAccounts.remove(wallet.address) }
        let model = WalletViewModel(wallets: [wallet], chain: MockChainService(), walletStore: store)
        model.switchNetwork(to: .weeklynet)
        model.select(wallet)
        await model.refresh()
        #expect(model.accountNotOnChain)
        #expect(!model.canUpgradeSelectedAccount)
        #expect(model.upgradeNeedsTez)
    }

    @Test func upgradesOnTheMockChain() async throws {
        let account = try await KeyGenerator().generate(scheme: .tz1)
        let wallet = Wallet(alias: "Upgrader", address: Address(account.address), scheme: .tz1, publicKey: account.publicKey, keyKind: .unencrypted)
        let store = InMemoryWalletStore()
        try store.add(wallet, secretKey: account.secretKey)
        let model = WalletViewModel(wallets: [wallet], chain: MockChainService(), walletStore: store)
        model.select(wallet)
        await model.refreshAccountUpgradeState()
        #expect(model.canUpgradeSelectedAccount)
        #expect(!model.selectedAccountIsStateful)

        // The rescue key is on disk, under the account's name, before the upgrade is sent.
        let first = try await model.prepareAccountUpgrade(rescuePassword: nil, passphrase: nil)
        #expect(first.madeRescueKey)
        #expect(first.rescueKey.alias == "Upgrader (Rescue)")
        #expect(first.rescueKey.isSLHDSAKey)
        #expect(model.isRescueKey(first.rescueKey))
        #expect(try store.load().contains { $0.alias == "Upgrader (Rescue)" && $0.publicKey == first.upgrade.rescuePublicKey })
        #expect(first.upgrade.statement.contains(first.upgrade.rescuePublicKey))
        #expect(model.selectedWallet?.alias == "Upgrader", "the selection stays on the account")

        // Preparing again (say after Back) uses the same rescue key.
        let again = try await model.prepareAccountUpgrade(rescuePassword: nil, passphrase: nil)
        #expect(!again.madeRescueKey)
        #expect(again.rescueKey.alias == "Upgrader (Rescue)")
        #expect(again.upgrade.rescuePublicKey == first.upgrade.rescuePublicKey)

        _ = try await model.upgradeAccount(again, passphrase: nil)
        await model.refreshAccountUpgradeState()
        #expect(model.selectedAccountIsStateful)
        #expect(!model.canUpgradeSelectedAccount)
        #expect(model.selectedRescueKey?.alias == "Upgrader (Rescue)")
        await #expect(throws: UpgradeError.alreadyStateful) { _ = try await model.prepareAccountUpgrade(rescuePassword: nil, passphrase: nil) }
    }

    @Test func refusesAnEstimateFromAnotherContext() async throws {
        let account = try await KeyGenerator().generate(scheme: .tz1)
        let wallet = Wallet(alias: "Mover", address: Address(account.address), scheme: .tz1, publicKey: account.publicKey, keyKind: .unencrypted)
        let store = InMemoryWalletStore()
        try store.add(wallet, secretKey: account.secretKey)
        try store.add(Self.alice, secretKey: "edsk3QoqBuvdamxouPhin7swCvkQNgq4jP5KZPbwWNnwdZpSpJiEbq")
        let model = WalletViewModel(wallets: [wallet, Self.alice], chain: MockChainService(), walletStore: store)
        model.select(wallet)
        let prepared = try await model.prepareAccountUpgrade(rescuePassword: nil, passphrase: nil)
        model.select(Self.alice)
        model.select(wallet)
        await #expect(throws: WalletViewModel.WalletError.contextChanged) { _ = try await model.upgradeAccount(prepared, passphrase: nil) }
    }
}

/// Live on Viennanet: a fresh tz1 account upgrades with a password-protected rescue key made and
/// stored by Signet, the node's keyring then holds both keys, and the account still sends.
@MainActor
struct ViennanetUpgradeTests {
    @Test(.tags(.network), .liveNetwork, .timeLimit(.minutes(6)))
    func upgradesAFreshAccountAndStillSends() async throws {
        let chain = TaquitoChainService(network: .viennanet)
        let material = try await KeyGenerator().generate(scheme: .tz1)
        let wallet = Wallet(alias: "vienna-upgrade", address: Address(material.address), scheme: .tz1, publicKey: material.publicKey, keyKind: .unencrypted)
        let store = InMemoryWalletStore()
        try store.add(wallet, secretKey: material.secretKey)
        _ = try await FaucetService(network: .viennanet)!.requestTez(to: wallet.address, amount: 20)
        var funded = false
        for _ in 0..<30 { try await Task.sleep(for: .seconds(4)); if let b = try? await chain.tezBalance(for: wallet.address), b.spendable >= 20 { funded = true; break } }
        try #require(funded)
        let signer = SigningKey.secret(material.secretKey, passphrase: nil, address: wallet.address)
        // The upgrade's acknowledgment needs the account's key revealed: send once first.
        let reveal = try await chain.sendTransfer(from: wallet, signer: signer, to: Address("tz1burnburnburnburnburnburnburjAYjjX"), amount: Decimal(string: "0.000001")!,
                                                  limits: try #require(try await chain.estimateTransfer(from: wallet, to: Address("tz1burnburnburnburnburnburnburjAYjjX"), amount: Decimal(string: "0.000001")!).limits))
        _ = try await chain.waitForConfirmation(of: reveal.hash)

        let model = WalletViewModel(wallets: [wallet], chain: chain, walletStore: store)
        model.select(wallet)
        await model.refreshAccountUpgradeState()
        #expect(model.canUpgradeSelectedAccount)
        let prepared = try await model.prepareAccountUpgrade(rescuePassword: "rescue me please", passphrase: nil)
        #expect(prepared.rescueKey.keyKind == .encrypted)
        #expect(prepared.estimate.limits != nil)
        let (hash, _) = try await model.upgradeAccount(prepared, passphrase: nil)

        let state = try await chain.accountUpgradeState(for: wallet.address)
        #expect(state.isStateful)
        #expect(state.keyring?.contains(KeyringKey(name: "default", publicKey: material.publicKey)) == true)
        #expect(state.rescuePublicKey == prepared.upgrade.rescuePublicKey)

        // The account's key still signs its operations.
        let after = try await chain.sendTransfer(from: wallet, signer: signer, to: Address("tz1burnburnburnburnburnburnburjAYjjX"), amount: Decimal(string: "0.000001")!,
                                                 limits: try #require(try await chain.estimateTransfer(from: wallet, to: Address("tz1burnburnburnburnburnburnburjAYjjX"), amount: Decimal(string: "0.000001")!).limits))
        _ = try await chain.waitForConfirmation(of: after.hash)
        print("Viennanet: upgraded \(wallet.address.value) in \(hash), then sent \(after.hash)")
    }
}
