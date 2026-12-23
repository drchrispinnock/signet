import Foundation
import Testing
@testable import Signet

/// Etherlink (0.9): per-network Etherlink settings and the dashboard's Etherlink balance row.
extension Network {
    /// The network with Layer 2 switched on at its shipped node, as a user would in Settings.
    var l2On: Network { usingL2(enabled: true, node: l2RPCURL) }
}

struct EtherlinkNetworkTests {
    @Test func layerTwoIsOnByDefaultAndShippedForMainnetAndShadownet() {
        #expect(Network.mainnet.hasL2 && Network.mainnet.l2RPCURL?.host() == "michelson.etherlink.mainnet.octez.io")
        #expect(Network.shadownet.hasL2 && Network.shadownet.l2RPCURL?.host() == "michelson.etherlink.shadownet.octez.io")
        #expect(Network.mainnet.l2On.hasL2 && Network.mainnet.l2On.isUsingDefaultL2Node && Network.mainnet.l2On == Network.mainnet)
        #expect(Network.mainnet.expectedL2ChainID == "NetXohUVN5QWR4f" && Network.shadownet.expectedL2ChainID == "NetXtLrzvQDobza")
        for network in [Network.bakingnet, .ushuaianet, .viennanet, .quantumnet, .custom] {
            #expect(!network.l2Enabled && network.l2RPCURL == nil && !network.hasL2, "\(network.name)")
        }
        // Switched on without a node is not usable yet; off with a node keeps the node for later.
        let on = Network.bakingnet.usingL2(enabled: true, node: nil)
        #expect(on.l2Enabled && !on.hasL2)
        let off = Network.mainnet.usingL2(enabled: false, node: Network.mainnet.l2RPCURL)
        #expect(!off.hasL2 && off.isUsingDefaultL2Node && off != Network.mainnet)
    }

    @Test func theLayer2NetworkIsTheMichelsonInterfaceWithItsOwnIndexer() throws {
        #expect(Network.shadownet.usingL2(enabled: false, node: Network.shadownet.l2RPCURL).layer2 == nil)
        let l2 = try #require(Network.shadownet.layer2)   // on by default
        #expect(l2.rpcURL == Network.shadownet.l2RPCURL && l2.expectedChainID == "NetXtLrzvQDobza" && l2.layerNumber == 2)
        #expect(l2.tzktURL?.host() == "api.shadownet.etherlink.tzkt.io" && l2.explorerURL(operation: "ooX")?.absoluteString == "https://shadownet.etherlink.tzkt.io/ooX")
        #expect(l2.layer2 == nil && !l2.hasL2 && !l2.isMainnet)
        #expect(Network.mainnet.l2On.layer2?.tzktURL?.host() == "api.etherlink.tzkt.io")
        #expect(Network.bakingnet.l2On.layer2 == nil)
    }

    @Test func onlyTz1ToTz3KeysAreUsableOnTheRollup() {
        #expect(Address("tz1VSUr8wwNhLAzempoch5d6hLRiTh8Cjcjb").isUsableOnEtherlink)
        #expect(Address("tz2BFTyPeYRzxd5aiBchbXN3WCZhx7BqbMBq").isUsableOnEtherlink)
        #expect(Address("tz3WXYtyDUNL91qfiCJtVUX746QpNv5i5ve5").isUsableOnEtherlink)
        #expect(!Address("tz4HVR6aty9KwsQFHh81C1G7gBdhxT8kuytm").isUsableOnEtherlink)
        #expect(!Address("KT1Mkqf6TnMVmhAAuBJCizkzAu4Nhg6DTPmM").isUsableOnEtherlink)
        // A scheme check only: a malformed tz1 passes it and is caught by validity elsewhere.
        #expect(Address("tz1nonsense").isUsableOnEtherlink && !Address("tz1nonsense").isValidAccount && !Address("").isUsableOnEtherlink)
    }
}

struct EtherlinkLinkErrorTests {
    /// The node's refusal to simulate for an account with nothing to pay (a fresh account on
    /// Etherlink, or one with too little) is a typed error, so Receive can say "bridge some tez
    /// first" instead of showing the node's text.
    @Test func anEmptyOrPoorSourceIsCannotPayFee() {
        #expect(ChainError.fromBridgeMessage("(permanent) proto.023-PtSeouLo.implicit.empty_implicit_contract: Empty implicit contract (tz1abc)") == .cannotPayFee)
        #expect(ChainError.fromBridgeMessage("proto.023-PtSeouLo.contract.balance_too_low") == .cannotPayFee)
        #expect(ChainError.fromBridgeMessage("tez.subtraction_underflow") == .cannotPayFee)
        #expect(ChainError.fromBridgeMessage("Http error (502)") == nil)
        #expect(ChainError.cannotPayFee.localizedDescription.contains("no tez"))
    }
}

@MainActor
struct EtherlinkSettingsTests {
    @Test func etherlinkChoicesAreKeptPerNetworkAndSurviveNodeChanges() {
        let state = InMemoryAppStateStore()
        let model = WalletViewModel(wallets: WalletViewModel.sampleWallets, chain: MockChainService(), stateStore: state)
        #expect(model.network.name == "Mainnet" && model.isL2Enabled(for: .mainnet) && model.network.hasL2)

        // Off, on the network in use: applied at once and saved because it differs from the default.
        model.setL2Enabled(false, for: .mainnet)
        #expect(!model.network.hasL2 && !model.isL2Enabled(for: .mainnet))
        #expect(state.load().l2Enabled == ["Mainnet": false] && state.load().l2NodeURLs == nil)
        model.setL2Enabled(true, for: .mainnet)
        #expect(model.network.hasL2 && model.network.isUsingDefaultL2Node && state.load().l2Enabled == nil)
        // Changing the layer 1 node keeps the Etherlink choice.
        #expect(model.setNode("rpc.example.org"))
        #expect(model.network.hasL2 && model.network.rpcURL.host() == "rpc.example.org")
        model.useDefaultNode()
        #expect(model.network.hasL2)

        // Another network, without switching: on needs a node before it counts.
        model.setL2Enabled(true, for: .bakingnet)
        #expect(model.isL2Enabled(for: .bakingnet) && model.l2NodeURL(for: .bakingnet) == nil)
        #expect(!model.setL2Node("not a url", for: .bakingnet))
        #expect(model.setL2Node("l2.example.org", for: .bakingnet))
        #expect(state.load().l2NodeURLs == ["Bakingnet": "https://l2.example.org"] && state.load().l2Enabled == ["Bakingnet": true])
        model.switchNetwork(to: .bakingnet)
        #expect(model.network.hasL2 && model.network.l2RPCURL?.host() == "l2.example.org")
        model.useDefaultL2Node(for: .bakingnet)
        #expect(model.network.l2Enabled && !model.network.hasL2 && state.load().l2NodeURLs == nil)

        // A fresh model over the same state resolves the same choices; Mainnet turned off stays off.
        model.setL2Enabled(false, for: .mainnet)
        let again = WalletViewModel(wallets: WalletViewModel.sampleWallets, chain: MockChainService(), stateStore: state)
        #expect(again.network.name == "Bakingnet" && again.isL2Enabled(for: .bakingnet) && !again.isL2Enabled(for: .mainnet))
        #expect(again.l2NodeURL(for: .mainnet) == Network.mainnet.l2DefaultRPCURL && again.isL2Enabled(for: .shadownet))
    }

    @Test func layer2IsTurnedOnOnceForMainnetAndShadownet() {
        // A user who turned Layer 2 off under 0.9 or 0.9.1 has "off" saved for it.
        var old = AppState()
        old.l2Enabled = ["Mainnet": false, "Shadownet": false, "Bakingnet": true, "Shadownet (Previewnet)": false]
        let state = InMemoryAppStateStore(old)
        let model = WalletViewModel(wallets: WalletViewModel.sampleWallets, chain: MockChainService(), stateStore: state)
        #expect(model.isL2Enabled(for: .mainnet) && model.isL2Enabled(for: .shadownet) && model.network.hasL2)
        #expect(model.isL2Enabled(for: .bakingnet) && !model.isL2Enabled(for: .shadownetPreviewnet), "other networks keep their choice")
        #expect(state.load().l2Enabled == ["Bakingnet": true, "Shadownet (Previewnet)": false] && state.load().layer2TurnedOnByDefault == true)

        // Once only: turned off again, it stays off on the next launch.
        model.setL2Enabled(false, for: .mainnet)
        let again = WalletViewModel(wallets: WalletViewModel.sampleWallets, chain: MockChainService(), stateStore: state)
        #expect(!again.isL2Enabled(for: .mainnet) && again.isL2Enabled(for: .shadownet))
        var marked = AppState()
        marked.layer2TurnedOnByDefault = true
        marked.l2Enabled = ["Shadownet": false]
        #expect(!marked.turnLayer2OnOnce() && marked.l2Enabled == ["Shadownet": false])
    }
}

@MainActor
struct EtherlinkRowTests {
    static let tz4 = Wallet(alias: "bls", address: Address("tz4HVR6aty9KwsQFHh81C1G7gBdhxT8kuytm"), keyKind: .unencrypted)

    private func etherlinkRow(_ model: WalletViewModel) -> AssetBalance? { model.assets.first { $0.kind == .etherlink } }

    @Test func rowFollowsTheNetworkSettingAndTheKeyKind() async {
        let model = WalletViewModel(wallets: WalletViewModel.sampleWallets + [Self.tz4], chain: MockChainService()).layer2Off()
        await model.refresh()
        #expect(model.assets.map(\.id) == ["tez"])          // Layer 2 off
        model.setL2Enabled(true, for: .mainnet)
        await model.refresh()
        #expect(model.assets.map(\.id) == ["tez", "etherlink"])
        #expect(etherlinkRow(model)?.amount == Decimal(string: "5432.1") && etherlinkRow(model)?.unavailable == nil)

        model.setL2Enabled(false, for: .mainnet)
        await model.refresh()
        #expect(model.assets.map(\.id) == ["tez"])

        model.setL2Enabled(true, for: .mainnet)
        model.select(Self.tz4)
        await model.refresh()
        #expect(model.assets.map(\.id) == ["tez"])

        model.select(WalletViewModel.sampleWallets[0])
        model.switchNetwork(to: .bakingnet)
        await model.refresh()
        #expect(model.assets.map(\.id) == ["tez"])
    }

    struct FailingEtherlink: TestChainService {
        let notOnChain: Bool
        func tezBalance(for address: Address) async throws -> TezBalance {
            if notOnChain { throw ChainError.accountNotOnChain(address) }
            return TezBalance(spendable: 12)
        }
        func etherlinkBalance(for address: Address) async throws -> Decimal { throw URLError(.cannotConnectToHost) }
    }

    @Test func anUnreachableEtherlinkNodeBlanksOnlyThatRow() async {
        let model = WalletViewModel(wallets: WalletViewModel.sampleWallets, chain: FailingEtherlink(notOnChain: false))
        model.setL2Enabled(true, for: .mainnet)
        await model.refresh()
        #expect(model.errorMessage == nil && model.assets.map(\.id) == ["tez", "etherlink"])
        #expect(etherlinkRow(model)?.unavailable?.contains("Etherlink balance unavailable") == true)
    }

    @Test func anAccountNotOnLayer1ShowsNoEtherlinkRow() async {
        let model = WalletViewModel(wallets: WalletViewModel.sampleWallets, chain: FailingEtherlink(notOnChain: true))
        model.setL2Enabled(true, for: .mainnet)
        await model.refresh()
        #expect(model.accountNotOnChain && model.assets.isEmpty)
    }
}

/// Live: the Shadownet Etherlink endpoint answers as a Tezos node and refuses a wrong chain id.
struct EtherlinkLiveTests {
    /// A transfer between two tz accounts on the Michelson interface, through the ordinary
    /// Taquito path against the Layer 2 node: fund on layer 1, deposit through the bridge, then
    /// send on Etherlink and watch both balances move.
    @Test(.tags(.network), .liveNetwork, .timeLimit(.minutes(8)))
    func sendsTezBetweenAccountsOnEtherlink() async throws {
        let layer1 = TaquitoChainService(network: Network.shadownet.l2On)
        let layer2 = TaquitoChainService(network: try #require(Network.shadownet.l2On.layer2))
        let generator = KeyGenerator()
        let payer = try await generator.generate(scheme: .tz1)
        let payee = try await generator.generate(scheme: .tz2)
        let wallet = Wallet(alias: "l2-payer", address: Address(payer.address), scheme: .tz1, publicKey: payer.publicKey, keyKind: .unencrypted)
        let signer = SigningKey.secret(payer.secretKey, passphrase: nil, address: wallet.address)

        let faucet = try #require(FaucetService(network: .shadownet))
        _ = try await faucet.requestTez(to: wallet.address, amount: 10)
        var funded = false
        for _ in 0..<40 { try await Task.sleep(for: .seconds(4)); if let b = try? await layer1.tezBalance(for: wallet.address), b.spendable >= 10 { funded = true; break } }
        #expect(funded)

        let deposit = try await layer1.estimateEtherlinkDeposit(from: wallet, amount: 3)
        let sent = try await layer1.sendEtherlinkDeposit(from: wallet, signer: signer, amount: 3, limits: try #require(deposit.limits))
        _ = try await layer1.waitForConfirmation(of: sent.hash)
        var credited = false
        for _ in 0..<45 { try await Task.sleep(for: .seconds(4)); if let b = try? await layer1.etherlinkBalance(for: wallet.address), b >= 3 { credited = true; break } }
        #expect(credited)

        // Now the account is on Etherlink: an ordinary transfer there, fee and all.
        let before = try await layer2.tezBalance(for: wallet.address)
        #expect(before.spendable == 3)
        let estimate = try await layer2.estimateTransfer(from: wallet, to: Address(payee.address), amount: 1)
        #expect(estimate.limits != nil)
        let transfer = try await layer2.sendTransfer(from: wallet, signer: signer, to: Address(payee.address), amount: 1, limits: try #require(estimate.limits))
        print("etherlink transfer \(transfer.hash)")
        let level = try await layer2.waitForConfirmation(of: transfer.hash)
        #expect(level > 0)
        #expect(try await layer2.tezBalance(for: Address(payee.address)).spendable == 1)
        #expect(try await layer2.tezBalance(for: wallet.address).spendable < 2)
    }

    @Test(.tags(.network), .liveNetwork, .timeLimit(.minutes(1)))
    func readsABalanceFromShadownetEtherlink() async throws {
        let chain = TaquitoChainService(network: Network.shadownet.l2On)
        let balance = try await chain.etherlinkBalance(for: Address("tz1KqTpEZ7Yob7QbPE4Hy4Wo8fHG8LhKxZSx"))
        #expect(balance >= 0)
        // Shadownet has Layer 2 on by default since 0.9.23, so turn it off to see the refusal.
        var l2Off = Network.shadownet
        l2Off.l2Enabled = false
        await #expect(throws: ChainError.noEtherlinkNode) { _ = try await TaquitoChainService(network: l2Off).etherlinkBalance(for: Address("tz1KqTpEZ7Yob7QbPE4Hy4Wo8fHG8LhKxZSx")) }
        var wrongChain = Network.shadownet.l2On
        wrongChain.expectedL2ChainID = Network.mainnet.expectedL2ChainID
        await #expect(throws: ChainError.wrongChain(expected: Network.mainnet.expectedL2ChainID!, found: Network.shadownet.expectedL2ChainID!)) {
            try await TaquitoChainService(network: wrongChain).etherlinkBalance(for: Address("tz1KqTpEZ7Yob7QbPE4Hy4Wo8fHG8LhKxZSx"))
        }
    }
}

// MARK: - Alias linking (0.9.3)

/// The EVM-side address is shown only once it exists on chain; before that the account links
/// itself with a gateway no-op on the Layer 2 node.
@MainActor
struct EtherlinkAliasTests {
    @Test func statusAndLinkGoThroughTheLayer2Service() async throws {
        let store = InMemoryWalletStore()
        try store.add(WalletViewModel.sampleWallets[0], secretKey: "edskSAMPLE")
        try store.add(WalletViewModel.sampleWallets[1], secretKey: "edeskSAMPLE")
        let model = WalletViewModel(wallets: WalletViewModel.sampleWallets, chain: MockChainService(), walletStore: store).layer2Off()
        MockChainService.linkedAliases = []
        let me = WalletViewModel.sampleWallets[0]
        let alias = EtherlinkAlias.address(for: me.address)

        #expect(try await model.etherlinkAliasStatus() == nil)                                   // Layer 2 off
        model.setL2Enabled(true, for: .mainnet)
        #expect(try await model.etherlinkAliasStatus() == .unlinked(evmAddress: alias))
        await #expect(throws: WalletViewModel.WalletError.notEstimated) { _ = try await model.linkToEtherlink(limits: nil, passphrase: nil) }
        let estimate = try await model.estimateEtherlinkLink()
        #expect(estimate.fee > 0 && estimate.limits != nil)
        let (hash, level) = try await model.linkToEtherlink(limits: estimate.limits, passphrase: nil)
        #expect(hash == "ooMockLink" && level > 0)
        #expect(try await model.etherlinkAliasStatus() == .linked(evmAddress: alias))

        // An encrypted key needs its password; a watch-only or tz4 account cannot link at all.
        model.select(WalletViewModel.sampleWallets[1])
        let again = try await model.estimateEtherlinkLink()
        await #expect(throws: ChainError.wrongPassphrase) { _ = try await model.linkToEtherlink(limits: again.limits, passphrase: "wrong") }
        let watch = Wallet(alias: "watch", address: Address("tz3WXYtyDUNL91qfiCJtVUX746QpNv5i5ve5"))
        let tz4 = Wallet(alias: "bls", address: Address("tz4HVR6aty9KwsQFHh81C1G7gBdhxT8kuytm"), publicKey: "BLpk", keyKind: .unencrypted)
        let others = WalletViewModel(wallets: [watch, tz4], chain: MockChainService())
        others.setL2Enabled(true, for: .mainnet)
        await #expect(throws: SendViewModel.SendError.self) { _ = try await others.estimateEtherlinkLink() }
        others.select(tz4)
        #expect(try await others.etherlinkAliasStatus() == nil)
    }

    @Test func viewRepliesAreParsedAndCheckedAgainstTheDerivedAddress() throws {
        let me = Address("tz1VSVEv2mCtMYczcTDyeVg4DRUvy57ENN8E")
        let alias = "0xfc6caaaee1482a2243dcbebfeccaa10e495d985a"     // Etherlink 8.0
        let legacy = "0x68767b38768e554a31735268b2d356d5cc75d96c"    // before 8.0
        func reply(_ kind: String, _ named: String) -> Data {
            Data(#"{"data":{"prim":"Some","args":[{"prim":"Pair","args":[{"int":"\#(kind)"},{"string":"\#(named)"}]}]}}"#.utf8)
        }
        #expect(try TaquitoChainService.aliasStatus(from: reply("0", "0xFC6caaAEe1482a2243DCbebfECCaa10E495D985a"), for: me) == .linked(evmAddress: alias))
        #expect(try TaquitoChainService.aliasStatus(from: reply("1", alias), for: me) == .unlinked(evmAddress: alias))
        // A node before Etherlink 8.0, as the Shadownet gateway answered (checksum-cased): no alias yet.
        #expect(try TaquitoChainService.aliasStatus(from: reply("0", "0x68767b38768E554A31735268b2d356d5Cc75D96c"), for: me) == .awaitingUpgrade)
        #expect(try TaquitoChainService.aliasStatus(from: reply("1", legacy), for: me) == .awaitingUpgrade)
        #expect(throws: (any Error).self) { try TaquitoChainService.aliasStatus(from: reply("2", legacy), for: me) }
        #expect(throws: (any Error).self) { try TaquitoChainService.aliasStatus(from: reply("0", "0x16142132dd616dd8f61b8972ae4b9fcf8a22a450"), for: me) }
        #expect(throws: (any Error).self) { try TaquitoChainService.aliasStatus(from: reply("2", alias), for: me) }
        #expect(throws: (any Error).self) { try TaquitoChainService.aliasStatus(from: Data(#"{"data":{"prim":"None"}}"#.utf8), for: me) }
    }

    /// A Layer 2 node still on the old kernel: linking would make the alias that stops being the
    /// account's at the upgrade, so it is refused before anything is signed.
    @Test @MainActor func linkingWaitsForEtherlink8() async throws {
        struct OldKernel: TestChainService {
            func tezBalance(for address: Address) async throws -> TezBalance { TezBalance(spendable: 1) }
            func etherlinkAliasStatus(for address: Address) async throws -> EtherlinkAliasStatus { .awaitingUpgrade }
            func sendEtherlinkLink(from wallet: Wallet, signer: SigningKey, limits: OperationLimits) async throws -> SentOperation { Issue.record("signed on an old kernel"); return SentOperation(hash: "ooNo") }
        }
        let store = InMemoryWalletStore()
        try store.add(WalletViewModel.sampleWallets[0], secretKey: "edskSAMPLE")
        let model = WalletViewModel(wallets: [WalletViewModel.sampleWallets[0]], chain: OldKernel(), walletStore: store)
        model.setL2Enabled(true, for: .mainnet)
        #expect(try await model.etherlinkAliasStatus() == .awaitingUpgrade)
        await #expect(throws: ChainError.etherlinkAliasNotUpgraded) { _ = try await model.linkToEtherlink(limits: OperationLimits(feeMutez: "1", gasLimit: 1, storageLimit: 0), passphrase: nil) }
    }

    @Test func layer1ServicesRefuseAliasCalls() async throws {
        let layer1 = TaquitoChainService(network: Network.shadownet.l2On)
        await #expect(throws: ChainError.notALayer2Service) { _ = try await layer1.etherlinkAliasStatus(for: Address("tz1VSUr8wwNhLAzempoch5d6hLRiTh8Cjcjb")) }
        await #expect(throws: ChainError.notALayer2Service) { _ = try await layer1.estimateEtherlinkLink(from: WalletViewModel.sampleWallets[0]) }
        #expect(TaquitoBridge.kind(of: "sendEtherlinkLink") == .signing)
    }
}

extension EtherlinkLiveTests {
    /// Previewnet runs Etherlink 8.0: its gateway answers the new derivation for every scheme.
    @Test(.tags(.network), .liveNetwork)
    func previewnetAnswersTheEtherlink8Alias() async throws {
        let layer2 = TaquitoChainService(network: try #require(Network.shadownetPreviewnet.layer2))
        for tz in ["tz1aAdmy1MiGhnRkw8RWS6xbUpTuSRh3ZB4y", "tz2BFTyPeYRzxd5aiBchbXN3WCZhx7BqbMBq", "tz3WXYtyDUNL91qfiCJtVUX746QpNv5i5ve5"] {
            let status = try await layer2.etherlinkAliasStatus(for: Address(tz))
            #expect(status.evmAddress == EtherlinkAlias.address(for: Address(tz)), Comment(rawValue: tz))
        }
    }

    /// A fresh account is only derived on Etherlink until it links itself; after the gateway
    /// no-op the view records it. The account needs tez on Etherlink first (bridge deposit).
    /// Run on Previewnet, which has Etherlink 8.0 (layer 1 is Shadownet's).
    @Test(.tags(.network), .liveNetwork, .timeLimit(.minutes(8)))
    func linksAFreshAccountToItsEtherlinkAlias() async throws {
        let layer1 = TaquitoChainService(network: Network.shadownetPreviewnet)
        let layer2 = TaquitoChainService(network: try #require(Network.shadownetPreviewnet.layer2))
        let material = try await KeyGenerator().generate(scheme: .tz1)
        let wallet = Wallet(alias: "link-test", address: Address(material.address), scheme: .tz1, publicKey: material.publicKey, keyKind: .unencrypted)
        let signer = SigningKey.secret(material.secretKey, passphrase: nil, address: wallet.address)
        let alias = EtherlinkAlias.address(for: wallet.address)
        #expect(try await layer2.etherlinkAliasStatus(for: wallet.address) == .unlinked(evmAddress: alias))

        let faucet = try #require(FaucetService(network: .shadownet))
        _ = try await faucet.requestTez(to: wallet.address, amount: 10)
        var funded = false
        for _ in 0..<40 { try await Task.sleep(for: .seconds(4)); if let b = try? await layer1.tezBalance(for: wallet.address), b.spendable >= 10 { funded = true; break } }
        #expect(funded)
        let deposit = try await layer1.estimateEtherlinkDeposit(from: wallet, amount: 2)
        let sent = try await layer1.sendEtherlinkDeposit(from: wallet, signer: signer, amount: 2, limits: try #require(deposit.limits))
        _ = try await layer1.waitForConfirmation(of: sent.hash)
        var credited = false
        for _ in 0..<45 { try await Task.sleep(for: .seconds(4)); if let b = try? await layer1.etherlinkBalance(for: wallet.address), b >= 2 { credited = true; break } }
        #expect(credited)
        // Money on the Michelson side does not link the EVM side.
        #expect(try await layer2.etherlinkAliasStatus(for: wallet.address) == .unlinked(evmAddress: alias))

        let estimate = try await layer2.estimateEtherlinkLink(from: wallet)
        #expect(estimate.fee > 0 && estimate.limits != nil)
        let link = try await layer2.sendEtherlinkLink(from: wallet, signer: signer, limits: try #require(estimate.limits))
        print("etherlink link \(link.hash)")
        #expect(try await layer2.waitForConfirmation(of: link.hash) > 0)
        #expect(try await layer2.etherlinkAliasStatus(for: wallet.address) == .linked(evmAddress: alias))
    }

    /// EVM dApps: calls from a fresh tz1 through the gateway's `%call`, read back on the EVM
    /// side. A plain transfer to a fresh EVM address arrives; raw calldata reaches a logging
    /// contract with the alias as `msg.sender` and `tx.origin`; a call that reverts is refused
    /// at the estimate. The two contracts were deployed on Previewnet for the spike of 28
    /// November 2026 (`docs/spec/EVMdapps.md`); after a Previewnet reset those parts are
    /// skipped with a note until they are deployed again.
    @Test(.tags(.network), .liveNetwork, .timeLimit(.minutes(10)))
    func callsTheEVMSideOfPreviewnetFromATezosAccount() async throws {
        let layer1 = TaquitoChainService(network: Network.shadownetPreviewnet)
        let layer2Network = try #require(Network.shadownetPreviewnet.layer2)
        let layer2 = TaquitoChainService(network: layer2Network)
        let node = EVMNode(url: try #require(layer2Network.l2EVMRPCURL))
        #expect(try await node.chainID() == 128064)
        let material = try await KeyGenerator().generate(scheme: .tz1)
        let wallet = Wallet(alias: "evm-test", address: Address(material.address), scheme: .tz1, publicKey: material.publicKey, keyKind: .unencrypted)
        let signer = SigningKey.secret(material.secretKey, passphrase: nil, address: wallet.address)
        let alias = EtherlinkAlias.address(for: wallet.address)

        let faucet = try #require(FaucetService(network: .shadownet))
        _ = try await faucet.requestTez(to: wallet.address, amount: 10)
        var funded = false
        for _ in 0..<40 { try await Task.sleep(for: .seconds(4)); if let b = try? await layer1.tezBalance(for: wallet.address), b.spendable >= 10 { funded = true; break } }
        #expect(funded)
        let deposit = try await layer1.estimateEtherlinkDeposit(from: wallet, amount: 5)
        _ = try await layer1.waitForConfirmation(of: try await layer1.sendEtherlinkDeposit(from: wallet, signer: signer, amount: 5, limits: try #require(deposit.limits)).hash)
        var credited = false
        for _ in 0..<45 { try await Task.sleep(for: .seconds(4)); if let b = try? await layer1.etherlinkBalance(for: wallet.address), b >= 5 { credited = true; break } }
        try #require(credited)

        func run(_ call: EVMCall) async throws -> EVMNode.Receipt {
            let estimate = try await layer2.estimateEVMCall(from: wallet, call: call)
            #expect(estimate.burn == 0 && estimate.fee < Decimal(string: "0.01")!)
            let sent = try await layer2.sendEVMCall(from: wallet, signer: signer, call: call, limits: try #require(estimate.limits))
            #expect(try await layer2.waitForConfirmation(of: sent.hash) > 0)
            let hash = try #require(EVMCall.transactionHash(forOperation: sent.hash))
            for _ in 0..<15 { if let receipt = try await node.receipt(for: hash) { return receipt }; try await Task.sleep(for: .seconds(2)) }
            throw EVMNode.Failure.badReply
        }

        // A plain transfer of 1 tez to an address nobody has used.
        let fresh = "0x" + (0..<20).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
        let transfer = try await run(try EVMCall(to: fresh, data: nil, value: "1000000000000000000"))
        #expect(transfer.succeeded && transfer.from == alias)
        #expect(try await node.balance(of: fresh) == "1000000000000000000")

        let logger = "0xa52e14cfd6b809da2ac1f0d4243fa590618d081a", reverter = "0xba717ce7c6e16b3bb9069c0fb77ae32afd1d0ac8"
        guard try await node.code(at: logger).count > 2, try await node.code(at: reverter).count > 2 else {
            print("Previewnet has been reset: deploy the logger and reverter again (docs/spec/EVMdapps.md) to run the rest")
            return
        }
        // Raw calldata with an unknown selector and 0.5 tez reaches the logger as it is.
        let calldata = "c0ffee00" + String(repeating: "42", count: 40)
        let logged = try await run(try EVMCall(to: logger, data: "0x" + calldata, value: "500000000000000000"))
        let entry = try #require(logged.logs.first { $0.address == logger })
        let word = { (index: Int) in String(entry.data.dropFirst(2 + 64 * index).prefix(64)) }
        #expect(logged.succeeded && logged.from == alias)
        #expect(word(0).hasSuffix(alias.dropFirst(2)) && word(1).hasSuffix(alias.dropFirst(2)), "msg.sender and tx.origin are the alias")
        #expect(word(2) == String(format: "%064llx", 500_000_000_000_000_000 as UInt64))
        #expect(entry.data.dropFirst(2 + 64 * 3) == calldata)
        // A reverting call is refused before anything is signed.
        await #expect(throws: (any Error).self) { try await layer2.estimateEVMCall(from: wallet, call: try EVMCall(to: reverter, data: "0xdeadbeef", value: nil)) }
    }

    /// Send to a 0x address on Shadownet's Etherlink, the testnet people use: a fresh tz1 is
    /// funded, deposits to Etherlink, and the Send sheet's model pays a fresh EVM address
    /// through the gateway; the EVM node then shows the tez there, sent from the alias.
    @Test(.tags(.network), .liveNetwork, .timeLimit(.minutes(10)))
    @MainActor func sendsTezToAnEVMAddressOnShadownetEtherlink() async throws {
        let layer1 = TaquitoChainService(network: .shadownet)
        let layer2Network = try #require(Network.shadownet.layer2)
        let layer2 = TaquitoChainService(network: layer2Network)
        let node = EVMNode(url: try #require(layer2Network.l2EVMRPCURL))
        #expect(try await node.chainID() == 127823)
        let material = try await KeyGenerator().generate(scheme: .tz1)
        let wallet = Wallet(alias: "evm-send-test", address: Address(material.address), scheme: .tz1, publicKey: material.publicKey, keyKind: .unencrypted)
        let signer = SigningKey.secret(material.secretKey, passphrase: nil, address: wallet.address)

        let faucet = try #require(FaucetService(network: .shadownet))
        _ = try await faucet.requestTez(to: wallet.address, amount: 6)
        var funded = false
        for _ in 0..<40 { try await Task.sleep(for: .seconds(4)); if let b = try? await layer1.tezBalance(for: wallet.address), b.spendable >= 6 { funded = true; break } }
        try #require(funded)
        let deposit = try await layer1.estimateEtherlinkDeposit(from: wallet, amount: 3)
        _ = try await layer1.waitForConfirmation(of: try await layer1.sendEtherlinkDeposit(from: wallet, signer: signer, amount: 3, limits: try #require(deposit.limits)).hash)
        var credited: Decimal?
        for _ in 0..<45 { try await Task.sleep(for: .seconds(4)); if let b = try? await layer1.etherlinkBalance(for: wallet.address), b >= 3 { credited = b; break } }
        try #require(credited != nil)

        let fresh = "0x" + (0..<20).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
        let send = SendViewModel(sender: wallet, wallets: [wallet], chain: layer2, spendable: credited,
                                       implicitAccountsOnly: true, acceptsEVMAddresses: true,
                                       signerProvider: { _, _ in signer })
        send.recipientText = fresh
        send.amountText = "1.25"
        #expect(send.evmRecipient != nil)
        await send.proceedToConfirm()
        #expect(send.step == .confirm, "\(String(describing: send.errorMessage))")
        await send.send()
        guard case .confirmed = send.step else { Issue.record("not confirmed: \(String(describing: send.errorMessage))"); return }
        let hash = try #require(send.evmTransactionHash)
        var receipt: EVMNode.Receipt?
        for _ in 0..<15 { if let r = try await node.receipt(for: hash) { receipt = r; break }; try await Task.sleep(for: .seconds(2)) }
        #expect(receipt?.succeeded == true && receipt?.from == EtherlinkAlias.address(for: wallet.address))
        #expect(try await node.balance(of: fresh) == "1250000000000000000")
    }
}

/// F20: the saved-state encoding of a network's node, Layer 2 and links is a pure value round trip.
struct AppStateNetworkTests {
    @Test func rememberingDefaultsSavesNothingAndResolvingGivesThemBack() throws {
        var state = AppState()
        state.remember(.shadownet)
        #expect(state == AppState(), "a network on its defaults leaves every map nil")
        #expect(state.resolved(.shadownet) == .shadownet && state.resolved(.mainnet).l2Enabled)
    }

    @Test func customChoicesRoundTripSparsely() throws {
        let node = try #require(URL(string: "https://node.example.org"))
        let l2 = try #require(URL(string: "https://l2.example.org"))
        let explorer = try #require(URL(string: "https://explorer.example.org"))
        let custom = Network.shadownet.usingNode(node).usingL2(enabled: false, node: l2).usingShielded(enabled: true).using(explorer, for: .explorer).using(nil, for: .faucet)
        var state = AppState()
        state.remember(custom)
        #expect(state.nodeURLs == ["Shadownet": node.absoluteString] && state.l2NodeURLs == ["Shadownet": l2.absoluteString] && state.l2Enabled == ["Shadownet": false])
        #expect(state.shieldedEnabled == ["Shadownet": true])
        // TzEL items: the shipped ones overlaid with what was saved; the shipped text or nil drops an entry; junk is ignored.
        state.setShieldedField("http://rollup.example.org:8932", for: .rollupNode, of: .shadownet)
        state.setShieldedField(ShieldedConfig.shadownet.operatorURL.absoluteString, for: .operatorURL, of: .shadownet)
        #expect(state.shieldedSettings == ["Shadownet": ["rollupNode": "http://rollup.example.org:8932"]], "only what differs from what we ship")
        var resolvedShielded = state.resolved(.shadownet).shielded
        #expect(resolvedShielded?.rollupNode.absoluteString == "http://rollup.example.org:8932" && resolvedShielded?.operatorURL == ShieldedConfig.shadownet.operatorURL && resolvedShielded?.producer == ShieldedConfig.shadownet.producer)
        state.shieldedSettings = ["Shadownet": ["producerFee": "lots", "rollupAddress": "sr1Ghq66tYK9y3r8CC1Tf8i8m5nxh8nTvZEf"]]
        resolvedShielded = state.resolved(.shadownet).shielded
        #expect(resolvedShielded?.producerFeeMutez == 100_000 && resolvedShielded?.rollupAddress == "sr1Ghq66tYK9y3r8CC1Tf8i8m5nxh8nTvZEf", "invalid saved text is ignored, valid applied")
        #expect(ShieldedConfig.Setting.rollupAddress.normalised("sr1bad") == nil && ShieldedConfig.Setting.producerFee.normalised("0") == nil && ShieldedConfig.Setting.ticketer.normalised("tz1VSUr8wwNhLAzempoch5d6hLRiTh8Cjcjb") == nil)
        #expect(ShieldedConfig.Setting.producerFee.normalised(" 250000 ") == "250000" && ShieldedConfig.Setting.operatorURL.normalised("http://user:pw@x.org") == nil && ShieldedConfig.Setting.rollupNode.normalised("rollup.example.org:8932/") == "https://rollup.example.org:8932")
        // A network we ship nothing for shields once every item is filled in, with the producer address as pasted JSON.
        let producer = ShieldedConfig.shadownet.text(for: .producerAddress)
        #expect(ShieldedConfig.paymentAddressFields(from: producer)?.count == 6 && ShieldedConfig.Setting.producerAddress.normalised("{\"index\": 1, \"address\": \(producer)}") == producer && ShieldedConfig.Setting.producerAddress.normalised("{\"d_j\": \"aa\"}") == nil)
        state.shieldedSettings = nil
        for (setting, text) in [(ShieldedConfig.Setting.rollupNode, "https://rollup.quantumnet.example"), (.rollupAddress, "sr1Ghq66tYK9y3r8CC1Tf8i8m5nxh8nTvZEf"), (.ticketer, "KT1RCZzNe8G4VQ94YWqb6Xz4q9WGWVdMWSB4"), (.operatorURL, "https://operator.quantumnet.example"), (.provingURL, "https://proving.quantumnet.example"), (.producerFee, "100000")] {
            state.setShieldedField(text, for: setting, of: .quantumnet)
            #expect(state.resolved(.quantumnet).shielded == nil, "incomplete: \(setting)")
        }
        state.setShieldedField(producer, for: .producerAddress, of: .quantumnet)
        let quantumnet = state.resolved(.quantumnet.usingShielded(enabled: true)).shielded
        #expect(quantumnet?.rollupNode.absoluteString == "https://rollup.quantumnet.example" && quantumnet?.ticketer.value == "KT1RCZzNe8G4VQ94YWqb6Xz4q9WGWVdMWSB4" && (try? quantumnet?.producerAddressJSON()) == ShieldedConfig.paymentAddressFields(from: producer))
        #expect(state.shieldedFields(for: .quantumnet).count == 7 && state.shieldedFields(for: .mainnet).isEmpty)
        state.setShieldedField(nil, for: .producerAddress, of: .quantumnet)
        #expect(state.resolved(.quantumnet).shielded == nil && state.shieldedSettings?["Quantumnet"]?.count == 6)
        state.shieldedSettings = nil
        #expect(state.serviceURLs == ["Shadownet": ["explorer": explorer.absoluteString, "faucet": ""]], "only what differs, and \"\" for off")
        let back = state.resolved(.shadownet)
        #expect(back == custom && back.rpcURL == node && !back.hasL2 && back.l2RPCURL == l2 && back.explorerURL == explorer && back.faucetURL == nil)
        #expect(back.shieldedEnabled && !state.resolved(.mainnet).shieldedEnabled)
        #expect(state.resolved(.mainnet) == .mainnet, "another network is untouched")
        // Back to the defaults: the maps empty out to nil again.
        state.remember(.shadownet)
        #expect(state == AppState())
    }

    @Test func savedTextThatIsNotAURLIsIgnoredAndLayer2StaysAsShipped() throws {
        var state = AppState()
        state.nodeURLs = ["Shadownet": "not a url"]
        state.l2NodeURLs = ["Shadownet": "::nope::"]
        state.serviceURLs = ["Shadownet": ["tzkt": "nor this", "explorer": ""]]
        let back = state.resolved(.shadownet)
        #expect(back.rpcURL == Network.shadownet.defaultRPCURL && back.l2Enabled && back.l2RPCURL == Network.shadownet.l2DefaultRPCURL)
        #expect(back.tzktURL == Network.shadownet.defaultTzKTURL && back.explorerURL == nil)
    }
}

@MainActor
struct NetworkLinkSettingsTests {
    @Test func inactiveNodeEditsPreserveUnrelatedSavedOverrides() {
        var original = AppState()
        original.l2Enabled = ["Shadownet": false]
        original.layer2TurnedOnByDefault = true
        original.shieldedEnabled = ["Shadownet": true]
        original.l2NodeURLs = ["Shadownet": "invalid saved L2 text"]
        original.serviceURLs = ["Shadownet": ["tzkt": "invalid saved service text", "explorer": "", "future-service": "preserve me"]]
        let store = InMemoryAppStateStore(original)
        let model = WalletViewModel(wallets: [], chain: MockChainService(), stateStore: store)
        #expect(model.setNode("https://node.example.org", for: .shadownet))
        #expect(store.load().nodeURLs == ["Shadownet": "https://node.example.org"])
        let custom = store.load()
        model.useDefaultNode(for: .shadownet)
        for saved in [custom, store.load()] {
            #expect(saved.l2Enabled == original.l2Enabled)
            #expect(saved.shieldedEnabled == original.shieldedEnabled)
            #expect(saved.l2NodeURLs == original.l2NodeURLs)
            #expect(saved.serviceURLs == original.serviceURLs)
        }
        #expect(store.load().nodeURLs == nil && model.network == .mainnet)
    }

    @Test func linksAreKeptPerNetworkAndSurviveRelaunch() {
        let state = InMemoryAppStateStore()
        let model = WalletViewModel(wallets: WalletViewModel.sampleWallets, chain: MockChainService(), stateStore: state)
        #expect(model.network.name == "Mainnet")

        // Another network, without switching: saved only where it differs from the default.
        #expect(!model.setServiceURL("not a url", for: .explorer, in: .shadownet))
        #expect(model.setServiceURL("explorer.example.org", for: .explorer, in: .shadownet))
        #expect(model.serviceURL(for: .explorer, in: .shadownet)?.host() == "explorer.example.org")
        #expect(state.load().serviceURLs == ["Shadownet": ["explorer": "https://explorer.example.org"]])
        #expect(model.network.explorerURL == Network.mainnet.explorerURL)

        // Empty text turns a link off; it is saved as "" so the default does not come back.
        #expect(model.setServiceURL("", for: .faucet, in: .shadownet))
        #expect(model.serviceURL(for: .faucet, in: .shadownet) == nil)
        #expect(state.load().serviceURLs?["Shadownet"]?["faucet"] == "")

        // The network in use: applied at once, and the chain service sees the new TzKT.
        #expect(model.setServiceURL("https://tzkt.example.org/", for: .tzkt, in: .mainnet))
        #expect(model.network.tzktURL == URL(string: "https://tzkt.example.org"))
        #expect(model.resolved(.mainnet).tzktURL == URL(string: "https://tzkt.example.org"))

        // Relaunch over the same state: everything comes back, and Use Default clears it.
        let second = WalletViewModel(wallets: WalletViewModel.sampleWallets, chain: MockChainService(), stateStore: state)
        #expect(second.network.tzktURL == URL(string: "https://tzkt.example.org"))
        second.switchNetwork(to: .shadownet)
        #expect(second.network.explorerURL(operation: "ooX") == URL(string: "https://explorer.example.org/#op/ooX"))
        #expect(second.network.faucetURL == nil)
        second.useDefaultServiceURL(for: .explorer, in: .shadownet)
        second.useDefaultServiceURL(for: .faucet, in: .shadownet)
        #expect(second.network.explorerURL == Network.shadownet.explorerURL && second.network.faucetURL == Network.shadownet.faucetURL)
        #expect(state.load().serviceURLs?["Shadownet"] == nil)
        second.useDefaultServiceURL(for: .tzkt, in: .mainnet)
        #expect(state.load().serviceURLs == nil)
    }

    @Test func mainnetNeverGetsAFaucet() {
        let model = WalletViewModel(wallets: WalletViewModel.sampleWallets, chain: MockChainService(), stateStore: InMemoryAppStateStore())
        #expect(!Network.mainnet.offers(.faucet))
        #expect(!model.setServiceURL("faucet.example.org", for: .faucet, in: .mainnet))
        #expect(model.network.faucetURL == nil)
        #expect(Network.mainnet.using(URL(string: "https://faucet.example.org"), for: .faucet).faucetURL == nil)
        #expect(Network.shadownet.offers(.faucet) && Network.custom.offers(.faucet))
    }
}

/// The "Enable Shielded Transactions" switch in Networks: per network, off by default, only
/// "on" is saved, and nothing else changes yet.
@MainActor
struct ShieldedSwitchTests {
    @Test func theSwitchIsPerNetworkAndSavedSparsely() {
        let state = InMemoryAppStateStore()
        let model = WalletViewModel(wallets: WalletViewModel.sampleWallets, chain: MockChainService(), stateStore: state)
        #expect(model.network == .mainnet && !model.isShieldedEnabled(for: .mainnet) && !model.isShieldedEnabled(for: .shadownet))
        #expect(state.load().shieldedEnabled == nil)

        // Another network, without switching to it.
        model.setShieldedEnabled(true, for: .shadownet)
        #expect(model.isShieldedEnabled(for: .shadownet) && !model.network.shieldedEnabled)
        #expect(state.load().shieldedEnabled == ["Shadownet": true] && model.network == .mainnet)

        // The network in use: applied at once, and the saved node, Layer 2 and links are untouched.
        model.setShieldedEnabled(true, for: .mainnet)
        #expect(model.network.shieldedEnabled && model.network.rpcURL == Network.mainnet.defaultRPCURL && model.network.l2Enabled)
        #expect(state.load().shieldedEnabled == ["Shadownet": true, "Mainnet": true] && state.load().nodeURLs == nil && state.load().l2Enabled == nil)

        // Relaunch over the same state: the choice comes back; off clears it.
        let again = WalletViewModel(wallets: [], chain: MockChainService(), stateStore: state)
        #expect(again.network.shieldedEnabled && again.isShieldedEnabled(for: .shadownet))
        again.setShieldedEnabled(false, for: .shadownet)
        again.setShieldedEnabled(false, for: .mainnet)
        #expect(state.load().shieldedEnabled == nil && !again.network.shieldedEnabled)
    }

    @Test func onlyShadownetAndQuantumnetHaveShieldedTransactionsToday() {
        // Shadownet (Previewnet) is Shadownet's layer 1, so it has Shadownet's shielded pool.
        #expect(Network.all.filter(\.shieldedAvailable).map(\.name) == ["Shadownet", "Shadownet (Previewnet)", "Quantumnet"])
        #expect(!Network.mainnet.shieldedAvailable && !Network.custom.shieldedAvailable && !Network.weeklynet.shieldedAvailable)
    }

    @Test func switchingNetworksKeepsEachChoice() {
        let model = WalletViewModel(wallets: [], chain: MockChainService())
        model.setShieldedEnabled(true, for: .shadownet)
        model.switchNetwork(to: .shadownet)
        #expect(model.network.shieldedEnabled)
        model.switchNetwork(to: .mainnet)
        #expect(!model.network.shieldedEnabled && model.isShieldedEnabled(for: .shadownet))
    }
}

/// The Shielded row: under Etherlink when that is shown, else under tez, only while the
/// network's shielded transactions are on, and 0 tz until the TzEL scan exists.
@MainActor
struct ShieldedRowTests {
    @Test func rowFollowsTheSwitchAndSitsUnderEtherlink() async {
        let model = WalletViewModel(wallets: WalletViewModel.sampleWallets, chain: MockChainService()).layer2Off()
        await model.refresh()
        #expect(model.assets.map(\.id) == ["tez"])

        model.setShieldedEnabled(true, for: .mainnet)
        await model.refresh()
        #expect(model.assets.map(\.id) == ["tez", "shielded"])
        let row = model.assets.first { $0.kind == .shielded }
        #expect(row?.amount == 0 && row?.symbol == "tz" && row?.name == "Shielded" && row?.unavailable == nil)
        #expect(row?.formattedAmount == "0 tz")

        model.setL2Enabled(true, for: .mainnet)
        await model.refresh()
        #expect(model.assets.map(\.id) == ["tez", "etherlink", "shielded"])

        model.setShieldedEnabled(false, for: .mainnet)
        await model.refresh()
        #expect(model.assets.map(\.id) == ["tez", "etherlink"])

        // Another network's switch does not show it here.
        model.setShieldedEnabled(true, for: .shadownet)
        await model.refresh()
        #expect(model.assets.map(\.id) == ["tez", "etherlink"])
    }

    @Test func noRowsAtAllWhenTheAccountIsNotOnChain() async {
        let model = WalletViewModel(wallets: WalletViewModel.sampleWallets, chain: EtherlinkRowTests.FailingEtherlink(notOnChain: true))
        model.setShieldedEnabled(true, for: .mainnet)
        await model.refresh()
        #expect(model.accountNotOnChain && model.assets.isEmpty)
    }
}

/// Etherlink's operations join the Recent transactions list, tagged as layer 2, while Layer 2
/// is on and the key is usable there; the layer 1 list stands alone otherwise.
@MainActor
struct EtherlinkHistoryTests {
    static let me = WalletViewModel.sampleWallets[0]
    static let tz4 = Wallet(alias: "bls", address: Address("tz4HVR6aty9KwsQFHh81C1G7gBdhxT8kuytm"), keyKind: .unencrypted)
    nonisolated static let epoch = Date(timeIntervalSince1970: 1_790_000_000)

    nonisolated static func row(_ hash: String, id: String, minutesAgo: Int) -> TezosTransaction {
        TezosTransaction(id: id, hash: hash, level: 100, timestamp: epoch.addingTimeInterval(-Double(minutesAgo) * 60), kind: .transaction, direction: .incoming,
                         counterparty: MockChainService.captainStake, counterpartyAlias: nil, amount: 1, fee: 0, entrypoint: nil, isApplied: true)
    }

    /// Answers each layer with its own rows; TzKT ids are per indexer, so both use "1".
    struct TwoLayers: TestChainService {
        let network: Network
        var layer2Fails = false
        func tezBalance(for address: Address) async throws -> TezBalance { TezBalance(spendable: 12) }
        func etherlinkBalance(for address: Address) async throws -> Decimal { 3 }
        func tokenBalances(for address: Address) async throws -> [AssetBalance] {
            if network.layerNumber == 2 {
                if layer2Fails { throw URLError(.cannotConnectToHost) }
                return [AssetBalance(id: "KT1l2:0", kind: .token(contract: "KT1l2", tokenId: "0"), name: "Rollup Coin", symbol: "ROLL", amount: 2)]
            }
            return [AssetBalance(id: "KT1l1:0", kind: .token(contract: "KT1l1", tokenId: "0"), name: "Base Coin", symbol: "BASE", amount: 1)]
        }
        func nfts(for address: Address) async throws -> [NFT] {
            if network.layerNumber == 2 {
                if layer2Fails { throw URLError(.cannotConnectToHost) }
                return [NFT(id: "KT1l2:1", contract: "KT1l2", tokenId: "1", name: "Rollup Art", balance: 1, thumbnailURL: nil)]
            }
            return [NFT(id: "KT1l1:1", contract: "KT1l1", tokenId: "1", name: "Base Art", balance: 1, thumbnailURL: nil)]
        }
        func recentTransactions(for address: Address, limit: Int) async throws -> [TezosTransaction] {
            if network.layerNumber == 2 {
                if layer2Fails { throw URLError(.cannotConnectToHost) }
                return [EtherlinkHistoryTests.row("ooL2new", id: "1", minutesAgo: 5), EtherlinkHistoryTests.row("ooL2old", id: "2", minutesAgo: 60)]
            }
            return [EtherlinkHistoryTests.row("ooL1", id: "1", minutesAgo: 30)]
        }
    }

    @Test func taggingKeepsTheRowAndMakesTheIdDistinct() {
        let tagged = Self.row("ooX", id: "7", minutesAgo: 1).onLayer2()
        #expect(tagged.isLayer2 && tagged.layer == 2 && tagged.id == "l2:7" && tagged.hash == "ooX")
        #expect(!Self.row("ooX", id: "7", minutesAgo: 1).isLayer2)
    }

    @Test func mergedHistoryIsNewestFirstAndCut() {
        let merged = WalletViewModel.mergedHistory([Self.row("a", id: "1", minutesAgo: 30)],
                                                   [Self.row("b", id: "1", minutesAgo: 5).onLayer2(), Self.row("c", id: "2", minutesAgo: 60).onLayer2()], limit: 2)
        #expect(merged.map(\.hash) == ["b", "a"])
        #expect(Set(merged.map(\.id)).count == 2)
    }

    @Test func etherlinkRowsJoinTheListOnlyWhileLayer2IsOn() async {
        let model = WalletViewModel(wallets: [Self.me, Self.tz4], chainFactory: { TwoLayers(network: $0) }).layer2Off()
        await model.refresh()
        #expect(model.transactions.map(\.hash) == ["ooL1"])

        model.setL2Enabled(true, for: .mainnet)
        await model.refresh()
        #expect(model.transactions.map(\.hash) == ["ooL2new", "ooL1", "ooL2old"])
        #expect(model.transactions.map(\.isLayer2) == [true, false, true])
        #expect(Set(model.transactions.map(\.id)).count == 3)

        // A key the rollup refuses has no Etherlink history.
        model.select(Self.tz4)
        await model.refresh()
        #expect(model.transactions.map(\.hash) == ["ooL1"])

        model.select(Self.me)
        model.setL2Enabled(false, for: .mainnet)
        await model.refresh()
        #expect(model.transactions.map(\.hash) == ["ooL1"])
    }

    @Test func theLayerTogglesCutTheListOnlyWhileLayer2IsOn() async {
        let model = WalletViewModel(wallets: [Self.me], chainFactory: { TwoLayers(network: $0) })
        model.setL2Enabled(true, for: .mainnet)
        await model.refresh()
        #expect(model.filtersLayers && model.shownLayers == [1, 2])
        #expect(model.visibleTransactions.map(\.hash) == ["ooL2new", "ooL1", "ooL2old"])
        #expect(model.visibleTokens.map(\.symbol) == ["BASE", "ROLL"] && model.visibleNFTs.map(\.name) == ["Base Art", "Rollup Art"])
        #expect(model.layerEmptyText(for: "tokens") == nil)
        model.shownLayers = [2]
        #expect(model.visibleTransactions.map(\.hash) == ["ooL2new", "ooL2old"])
        #expect(model.visibleTokens.map(\.symbol) == ["ROLL"] && model.visibleNFTs.map(\.name) == ["Rollup Art"])
        #expect(model.layerEmptyText(for: "tokens") == "No tokens on Etherlink in this account.")
        model.shownLayers = [1]
        #expect(model.visibleTransactions.map(\.hash) == ["ooL1"])
        #expect(model.visibleTokens.map(\.symbol) == ["BASE"] && model.visibleNFTs.map(\.name) == ["Base Art"])
        model.shownLayers = []
        #expect(model.visibleTransactions.isEmpty && model.transactions.count == 3)
        #expect(model.visibleTokens.isEmpty && model.visibleNFTs.isEmpty && model.tokens.count == 2 && model.nfts.count == 2)
        #expect(model.layerEmptyText(for: "NFTs") == "Select Tezos or Etherlink to show NFTs.")

        // Without Layer 2 the toggles are gone and the choice does not apply.
        model.setL2Enabled(false, for: .mainnet)
        await model.refresh()
        #expect(!model.filtersLayers && model.visibleTransactions.map(\.hash) == ["ooL1"])
        #expect(model.visibleTokens.map(\.symbol) == ["BASE"] && model.visibleNFTs.map(\.name) == ["Base Art"])
        #expect(model.layerEmptyText(for: "tokens") == nil)
    }

    @Test func etherlinkHoldingsJoinTheTabsTaggedAndDistinct() async {
        let model = WalletViewModel(wallets: [Self.me, Self.tz4], chainFactory: { TwoLayers(network: $0) })
        model.setL2Enabled(true, for: .mainnet)
        await model.refresh()
        #expect(model.tokens.map(\.id) == ["KT1l1:0", "l2:KT1l2:0"] && model.tokens.map(\.isLayer2) == [false, true])
        #expect(model.nfts.map(\.id) == ["KT1l1:1", "l2:KT1l2:1"] && model.nfts.map(\.isLayer2) == [false, true])
        #expect(model.portfolioState == .complete)

        // A key the rollup refuses has nothing on Etherlink.
        model.select(Self.tz4)
        await model.refresh()
        #expect(model.tokens.map(\.id) == ["KT1l1:0"] && model.nfts.map(\.id) == ["KT1l1:1"])
    }

    @Test func anUnreachableEtherlinkIndexerLeavesTheLayer1List() async {
        let model = WalletViewModel(wallets: [Self.me], chainFactory: { TwoLayers(network: $0, layer2Fails: true) })
        model.setL2Enabled(true, for: .mainnet)
        await model.refresh()
        #expect(model.transactions.map(\.hash) == ["ooL1"] && model.errorMessage == nil)
        #expect(model.tokens.map(\.id) == ["KT1l1:0"] && model.nfts.map(\.id) == ["KT1l1:1"] && model.portfolioState == .complete)
    }

    // MARK: Shadownet (Previewnet)

    @Test func previewnetIsShadownetWithAnotherRollup() throws {
        let previewnet = Network.shadownetPreviewnet
        // Layer 1 is Shadownet itself.
        #expect(previewnet.chain == Network.shadownet.chain)
        #expect(previewnet.expectedChainID == Network.shadownet.expectedChainID)
        #expect(previewnet.defaultRPCURL == Network.shadownet.defaultRPCURL)
        #expect(previewnet.faucetURL == Network.shadownet.faucetURL)
        // Layer 2 is Previewnet, on from the start, pinned to its own chain and bridge.
        #expect(previewnet.l2Enabled && previewnet.hasL2 && previewnet.canDepositToL2)
        #expect(previewnet.l2Rollup == "sr1BvTT7tVNneG2TeP18sixq57TxsZELebLu")
        #expect(previewnet.l2Rollup != Network.shadownet.l2Rollup)
        let layer2 = try #require(previewnet.layer2)
        #expect(layer2.name == "Shadownet (Previewnet) · Previewnet")
        #expect(layer2.chain == "previewnet")
        #expect(layer2.chain != Network.shadownet.usingL2(enabled: true, node: Network.shadownet.l2DefaultRPCURL).layer2?.chain)
        #expect(layer2.expectedChainID == "NetXY2oPPzkxUW1")
        #expect(layer2.dappType == nil && previewnet.dappType == nil)
        #expect(layer2.l2Name == "Previewnet")
        // Etherlink keeps its own name.
        #expect(Network.shadownet.l2Name == "Etherlink" && Network.shadownet.l2Enabled)
    }

    @Test func previewnetsLayer2IsSavedOnlyWhenTurnedOff() {
        var state = AppState()
        #expect(state.resolved(.shadownetPreviewnet).l2Enabled)
        state.remember(Network.shadownetPreviewnet)
        #expect(state.l2Enabled == nil)
        state.remember(Network.shadownetPreviewnet.usingL2(enabled: false, node: Network.shadownetPreviewnet.l2DefaultRPCURL))
        #expect(state.l2Enabled == ["Shadownet (Previewnet)": false])
        #expect(!state.resolved(.shadownetPreviewnet).l2Enabled)
        // Shadownet's own switch is unchanged: on, saved only when off.
        #expect(state.resolved(.shadownet).l2Enabled)
    }

    @Test @MainActor func previewnetIsOfferedOnlyWithShadownetsLayer2On() {
        let model = WalletViewModel(wallets: WalletViewModel.sampleWallets, chain: MockChainService())
        let name = Network.shadownetPreviewnet.name
        #expect(model.offeredNetworks.contains { $0.name == name })   // Shadownet's Layer 2 is on by default
        model.setL2Enabled(false, for: .shadownet)
        #expect(!model.offeredNetworks.contains { $0.name == name })
        model.setL2Enabled(true, for: .shadownet)
        #expect(model.offeredNetworks.contains { $0.name == name })
        model.setL2Enabled(false, for: .shadownet)
        #expect(!model.offeredNetworks.contains { $0.name == name })
        // While it is the network in use it stays listed, so the badge can show and leave it.
        model.switchNetwork(to: .shadownetPreviewnet)
        #expect(model.network.name == name && model.network.hasL2)
        #expect(model.offeredNetworks.contains { $0.name == name })
    }

    @Test func dAppsNamingShadownetStillReachShadownet() {
        let layer2 = [Network.shadownetPreviewnet.layer2!]
        #expect(DAppRequest.network(forType: "shadownet", rpcURL: nil, layer2: layer2)?.name == "Shadownet")
        #expect(DAppRequest.network(forType: "custom", rpcURL: Network.shadownet.defaultRPCURL, layer2: layer2)?.name == "Shadownet")
        // Previewnet's rollup is reached by naming its node, and only while it is offered.
        let node = URL(string: "https://michelson.previewnet.tezosx.nomadic-labs.com")!
        #expect(DAppRequest.network(forType: "custom", rpcURL: node, layer2: layer2)?.expectedChainID == "NetXY2oPPzkxUW1")
    }

    @Test func backupListsTheShadownetShieldedFileOnce() {
        #expect(WalletBackup.shieldedFiles.count == Set(WalletBackup.shieldedFiles).count)
    }
}

/// Etherlink → Tezos: estimated and sent through the Layer 2 service, and an estimate is good
/// only for its own direction and context (S31).
@MainActor
struct EtherlinkWithdrawalTests {
    func model(chain: any ChainService) throws -> WalletViewModel {
        let store = InMemoryWalletStore()
        try store.add(WalletViewModel.sampleWallets[0], secretKey: "edskSAMPLE")
        let model = WalletViewModel(wallets: [WalletViewModel.sampleWallets[0]], chain: chain, walletStore: store)
        model.setL2Enabled(true, for: .mainnet)
        return model
    }

    @Test func withdrawalsGoThroughTheLayer2ServiceInTheirOwnContext() async throws {
        let model = try model(chain: MockChainService())
        #expect(model.canBridge)
        #expect(model.canWithdrawFromEtherlink)
        let approved = try await model.estimateBridgeWithdrawal(amount: 2)
        #expect(approved.isWithdrawal && approved.amount == 2 && approved.estimate.limits != nil)
        // A deposit's estimate cannot send a withdrawal, nor the other way round, nor another amount.
        let deposit = try await model.estimateBridgeDeposit(amount: 2)
        await #expect(throws: WalletViewModel.WalletError.notEstimated) { _ = try await model.bridgeToTezos(amount: 2, approved: deposit, passphrase: nil) }
        await #expect(throws: WalletViewModel.WalletError.contextChanged) { _ = try await model.bridgeToEtherlink(amount: 2, approved: approved, passphrase: nil) }
        await #expect(throws: WalletViewModel.WalletError.contextChanged) { _ = try await model.bridgeToTezos(amount: 3, approved: approved, passphrase: nil) }
        let (hash, level) = try await model.bridgeToTezos(amount: 2, approved: approved, passphrase: nil)
        #expect(hash == "ooMockWithdraw" && level > 0)
    }

    @Test func withdrawalsNeedLayer2AndASigningKey() async throws {
        let model = try model(chain: MockChainService())
        model.setL2Enabled(false, for: .mainnet)
        #expect(!model.canWithdrawFromEtherlink)
        await #expect(throws: ChainError.noEtherlinkBridge) { _ = try await model.estimateBridgeWithdrawal(amount: 1) }
        #expect(TaquitoBridge.kind(of: "sendEtherlinkWithdrawal") == .signing)
    }
}

extension EtherlinkLiveTests {
    /// A fresh account deposits from Shadownet to Previewnet (Etherlink 8.0), then withdraws
    /// back through the gateway; the Etherlink balance drops by the amount and the fee. The
    /// tez reach layer 1 only after the challenge window (about 14 days), so that is not waited
    /// for. Shadownet's own Etherlink (a 7.x kernel) behaved the same on 26 November 2026.
    @Test(.tags(.network), .liveNetwork, .timeLimit(.minutes(8)))
    func withdrawsFromPreviewnetToTezos() async throws {
        let layer1 = TaquitoChainService(network: Network.shadownetPreviewnet)
        let layer2 = TaquitoChainService(network: try #require(Network.shadownetPreviewnet.layer2))
        let material = try await KeyGenerator().generate(scheme: .tz1)
        let wallet = Wallet(alias: "withdraw-test", address: Address(material.address), scheme: .tz1, publicKey: material.publicKey, keyKind: .unencrypted)
        let signer = SigningKey.secret(material.secretKey, passphrase: nil, address: wallet.address)
        let faucet = try #require(FaucetService(network: .shadownet))
        _ = try await faucet.requestTez(to: wallet.address, amount: 10)
        var funded = false
        for _ in 0..<40 { try await Task.sleep(for: .seconds(4)); if let b = try? await layer1.tezBalance(for: wallet.address), b.spendable >= 10 { funded = true; break } }
        #expect(funded)
        let deposit = try await layer1.estimateEtherlinkDeposit(from: wallet, amount: 3)
        let sent = try await layer1.sendEtherlinkDeposit(from: wallet, signer: signer, amount: 3, limits: try #require(deposit.limits))
        _ = try await layer1.waitForConfirmation(of: sent.hash)
        var credited = false
        for _ in 0..<45 { try await Task.sleep(for: .seconds(4)); if let b = try? await layer1.etherlinkBalance(for: wallet.address), b >= 3 { credited = true; break } }
        #expect(credited)

        let before = try await layer1.etherlinkBalance(for: wallet.address)
        let estimate = try await layer2.estimateEtherlinkWithdrawal(from: wallet, amount: 1)
        let withdrawal = try await layer2.sendEtherlinkWithdrawal(from: wallet, signer: signer, amount: 1, limits: try #require(estimate.limits))
        print("etherlink withdrawal \(withdrawal.hash)")
        #expect(try await layer2.waitForConfirmation(of: withdrawal.hash) > 0)
        let after = try await layer1.etherlinkBalance(for: wallet.address)
        // The amount and at most the approved fee: Etherlink 8.0 refunds unused gas.
        #expect(before - after > 1 && before - after <= 1 + estimate.fee)
    }
}
