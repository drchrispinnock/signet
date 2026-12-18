import Foundation
import Testing
@testable import Signet

/// Vienna's consensus and companion key proofs: every key proves it is held, for one baker on one
/// chain. The rule, the routing to the raw path (octez.js 25.1 forges BLS proofs only), the wording
/// of the node's refusals and the model's choice of key. The bridge's own checks are in
/// `TaquitoBridge/test/consensus-key.cjs`.
@MainActor
struct ConsensusKeyProofTests {
    @Test func everyKeyNeedsAProofFromVienna() {
        #expect(ConsensusKeyProofRule.everyKey.needsProof(for: "edpkvPb2LKtv9bt23HPrPSS3x93nK1xBsdeumtmP9XF6avbng4MoLw"))
        #expect(ConsensusKeyProofRule.everyKey.needsProof(for: "BLpk1rfHVF9yGNzPmrSwZS84wtcX7upz8JN74A2NSRpeb4ToM4VuL5oePVdS9D7tfKEQBTKPrLwS"))
        #expect(!ConsensusKeyProofRule.blsKeysOnly.needsProof(for: "edpkvPb2LKtv9bt23HPrPSS3x93nK1xBsdeumtmP9XF6avbng4MoLw"))
        #expect(ConsensusKeyProofRule.blsKeysOnly.needsProof(for: "BLpk1rfHVF9yGNzPmrSwZS84wtcX7upz8JN74A2NSRpeb4ToM4VuL5oePVdS9D7tfKEQBTKPrLwS"))
    }

    @Test func classicKeyProofsGoThroughTheRawPath() {
        let ed = "edpkvPb2LKtv9bt23HPrPSS3x93nK1xBsdeumtmP9XF6avbng4MoLw"
        #expect(!TaquitoChainService.needsRawPath(ed, nil))
        #expect(TaquitoChainService.needsRawPath(ed, "edsigtccRP9TL9En7aRCzyU8TANBjbKXKnyJdTxs8p7S632mYq6j4KP4Sq6kb7uHxMAvRdefgCoMVG7dFSSmVoQRjBHkXEWLioZ"))
        #expect(!TaquitoChainService.needsRawPath("BLpk1rfHVF9yGNzPmrSwZS84wtcX7upz8JN74A2NSRpeb4ToM4VuL5oePVdS9D7tfKEQBTKPrLwS", "BLsigB1Y7ZMNfRbe7zjaz7dcFS2GyhxKsKvh3VVKGNUh2EoKE4reAc4BeiHd3MRwxisdRoKeu76HPUKMCCvrWt6PMKhimJWXWTSyk2KBBa"))
        #expect(TaquitoChainService.needsRawPath("xmpkSomething", nil))
        // tz7 (BLS48-581) keys and proofs: the raw path, which forges them as Viennanet does.
        #expect(TaquitoChainService.needsRawPath("B8pk3PA6YZPgHDH8AQ5oGveXgKHZH1RUEJept87JuWLJKruw3SG8LQbnNGtTY8UdfKAQUWCHRh3MsvDoTaRAXpyg4M3TUp8UnjCHMWseSdZ9Uc", "B8sigSomething"))
    }

    /// Text copied from a terminal can carry a line break where the terminal wrapped it.
    @Test func pastedTextLosesItsWhitespace() {
        let proof = "edsigtwW2uLYtMwgYi6QTtQdAa2K7jiWz99e7JELVbhxJiEapGUAzt1MnzgevWcCsuW9gq9ZvFRMZt3TCZ75ifSyXgqjc6CSTuV"
        let wrapped = "  " + proof.prefix(50) + "\n  " + proof.dropFirst(50) + " \n"
        #expect(WalletViewModel.pastedToken(wrapped) == proof)
        #expect(WalletViewModel.keyFieldContent("edpkvPb2LKtv9bt23HPrPSS3x\n93nK1xBsdeumtmP9XF6avbng4MoLw") == .publicKey("edpkvPb2LKtv9bt23HPrPSS3x93nK1xBsdeumtmP9XF6avbng4MoLw"))
    }

    @Test func wordsTheNodesRefusals() {
        #expect(ChainError.fromBridgeMessage("(permanent) proto.027-PtVienna.validate.operation.missing_consensus_key_proof") == .consensusKeyProofMissing)
        #expect(ChainError.fromBridgeMessage("(permanent) proto.027-PtVienna.validate.operation.incorrect_consensus_key_proof") == .consensusKeyProofIncorrect)
    }

    @Test func onlySoftwareKeysMakeTheProof() async throws {
        let baker = Wallet(alias: "Baker", address: Address("tz1aZdzC9xfjR4Yztm9MDDfnsEgGQCm1dj8Y"), scheme: .tz1, publicKey: "edpkvYDVYeSXT8rDQTGTAiUPRvFzZM4DKgTF7PMYCwNiFR1zR2mEGY", keyKind: .unencrypted)
        let key = Wallet(alias: "Consensus", address: Address("tz1TEiGT883b5GzoZ4zzjGtRWsKn3UvqdXJK"), scheme: .tz1, publicKey: "edpkvPb2LKtv9bt23HPrPSS3x93nK1xBsdeumtmP9XF6avbng4MoLw", keyKind: .unencrypted)
        var ledger = key
        ledger.keyKind = .ledger
        #expect(WalletViewModel.canProveConsensusKey(key))
        #expect(!WalletViewModel.canProveConsensusKey(ledger))

        let store = InMemoryWalletStore()
        try store.add(baker, secretKey: "edsk3QoqBuvdamxouPhin7swCvkQNgq4jP5KZPbwWNnwdZpSpJiEbq")
        try store.add(key, secretKey: "edsk3QoqBuvdamxouPhin7swCvkQNgq4jP5KZPbwWNnwdZpSpJiEbq")
        let model = WalletViewModel(wallets: [baker, key], chain: MockChainService(), walletStore: store)
        model.select(baker)
        #expect(try await model.consensusKeyProof(by: key, passphrase: nil) == "edsigMockConsensusKeyProof")
        await #expect(throws: SendViewModel.SendError.noSecretKey) { _ = try await model.consensusKeyProof(by: ledger, passphrase: nil) }

        // A pasted proof is checked before anything is estimated.
        try await model.checkPastedConsensusKeyProof("edsigMockConsensusKeyProof", publicKey: key.publicKey!)
        await #expect(throws: ChainError.consensusKeyProofIncorrect) {
            try await model.checkPastedConsensusKeyProof("edsigMockConsensusKeyProofx", publicKey: key.publicKey!)
        }
        await #expect(throws: ChainError.consensusKeyProofMalformed) {
            try await model.checkPastedConsensusKeyProof("old proof edsigMockConsensusKeyProof", publicKey: key.publicKey!)
        }

        // A tz7 key's proof cannot be verified in Signet: its form is checked and the node does
        // the rest when the update is estimated.
        let tz7 = "B8pk3PA6YZPgHDH8AQ5oGveXgKHZH1RUEJept87JuWLJKruw3SG8LQbnNGtTY8UdfKAQUWCHRh3MsvDoTaRAXpyg4M3TUp8UnjCHMWseSdZ9Uc"
        try await model.checkPastedConsensusKeyProof("B8sigMockProof", publicKey: tz7)
        await #expect(throws: ChainError.consensusKeyProofIncorrect) {
            try await model.checkPastedConsensusKeyProof("edsigMockConsensusKeyProof", publicKey: tz7)
        }
    }

    /// "Create consensus key proof…": the selected account's key, for a baker typed in.
    @Test func createsAProofForAnyBaker() async throws {
        let key = Wallet(alias: "Consensus", address: Address("tz1TEiGT883b5GzoZ4zzjGtRWsKn3UvqdXJK"), scheme: .tz1, publicKey: "edpkvPb2LKtv9bt23HPrPSS3x93nK1xBsdeumtmP9XF6avbng4MoLw", keyKind: .unencrypted)
        let watched = Wallet(alias: "Watched", address: Address("tz1aZdzC9xfjR4Yztm9MDDfnsEgGQCm1dj8Y"), keyKind: .none)
        let store = InMemoryWalletStore()
        try store.add(key, secretKey: "edsk3QoqBuvdamxouPhin7swCvkQNgq4jP5KZPbwWNnwdZpSpJiEbq")
        try store.addWatchOnly(watched)
        let model = WalletViewModel(wallets: [key, watched], chain: MockChainService(), walletStore: store)
        model.select(key)
        #expect(model.canProveConsensusKey)
        #expect(try await model.consensusKeyProof(by: key, forBaker: watched.address, passphrase: nil) == "edsigMockConsensusKeyProof")
        model.select(watched)
        #expect(!model.canProveConsensusKey, "no key in Signet")
    }
}

/// Live on Viennanet: a fresh tz1 baker sets a tz1 consensus key and a tz4 companion key, each
/// with the proof Signet makes, after the node has refused the update without a proof and with a
/// proof made for another baker.
struct ViennanetConsensusKeyTests {
    @Test(.tags(.network), .liveNetwork, .timeLimit(.minutes(6)))
    func setsConsensusAndCompanionKeysWithTheirProofs() async throws {
        let chain = TaquitoChainService(network: .viennanet)
        #expect(try await chain.consensusKeyProofRule() == .everyKey)

        let material = try await KeyGenerator().generate(scheme: .tz1)
        let wallet = Wallet(alias: "vienna-baker", address: Address(material.address), scheme: .tz1, publicKey: material.publicKey, keyKind: .unencrypted)
        let signer = SigningKey.secret(material.secretKey, passphrase: nil, address: wallet.address)
        _ = try await FaucetService(network: .viennanet)!.requestTez(to: wallet.address, amount: 50)
        var funded = false
        for _ in 0..<30 { try await Task.sleep(for: .seconds(4)); if let b = try? await chain.tezBalance(for: wallet.address), b.spendable >= 50 { funded = true; break } }
        try #require(funded)
        let reg = try await chain.performStaking(.registerAsBaker, from: wallet, signer: signer, limits: try #require(try await chain.estimateStaking(.registerAsBaker, from: wallet).limits)).hash
        _ = try await chain.waitForConfirmation(of: reg)

        // A tz1 consensus key: refused without its proof and with another baker's.
        let consensus = try await KeyGenerator().generate(scheme: .tz1)
        let consensusSigner = SigningKey.secret(consensus.secretKey, passphrase: nil, address: Address(consensus.address))
        await #expect(throws: ChainError.consensusKeyProofMissing) {
            _ = try await chain.estimateStaking(.updateConsensusKey(publicKey: consensus.publicKey, proof: nil), from: wallet)
        }
        let othersProof = try await chain.consensusKeyProof(signer: consensusSigner, delegate: Address("tz1KqTpEZ7Yob7QbPE4Hy4Wo8fHG8LhKxZSx"))
        await #expect(throws: ChainError.consensusKeyProofIncorrect) {
            _ = try await chain.estimateStaking(.updateConsensusKey(publicKey: consensus.publicKey, proof: othersProof), from: wallet)
        }
        let proof = try await chain.consensusKeyProof(signer: consensusSigner, delegate: wallet.address)
        #expect(proof.hasPrefix("edsig"))
        // What the sheet checks before estimating a pasted proof.
        #expect(try await chain.verifyConsensusKeyProof(proof, publicKey: consensus.publicKey, delegate: wallet.address) == .valid)
        #expect(try await chain.verifyConsensusKeyProof(othersProof, publicKey: consensus.publicKey, delegate: wallet.address) == .wrong)
        #expect(try await chain.verifyConsensusKeyProof(String(proof.dropLast()) + "x", publicKey: consensus.publicKey, delegate: wallet.address) == .malformed)
        #expect(try await chain.verifyConsensusKeyProof(othersProof + proof, publicKey: consensus.publicKey, delegate: wallet.address) == .malformed)
        let setConsensus = StakingOperation.updateConsensusKey(publicKey: consensus.publicKey, proof: proof)
        let c = try await chain.performStaking(setConsensus, from: wallet, signer: signer, limits: try #require(try await chain.estimateStaking(setConsensus, from: wallet).limits)).hash
        _ = try await chain.waitForConfirmation(of: c)

        // A tz4 companion key, proved with the chain-bound proof-of-possession signature.
        let companion = try await KeyGenerator().generate(scheme: .tz4)
        let companionProof = try await chain.consensusKeyProof(signer: .secret(companion.secretKey, passphrase: nil, address: Address(companion.address)), delegate: wallet.address)
        #expect(companionProof.hasPrefix("BLsig"))
        let setCompanion = StakingOperation.updateCompanionKey(publicKey: companion.publicKey, proof: companionProof)
        let k = try await chain.performStaking(setCompanion, from: wallet, signer: signer, limits: try #require(try await chain.estimateStaking(setCompanion, from: wallet).limits)).hash
        _ = try await chain.waitForConfirmation(of: k)

        try await Task.sleep(for: .seconds(4))
        let baker = try #require(try await chain.delegateInfo(for: wallet.address).baker)
        #expect(baker.pendingConsensusKeys.contains(Address(consensus.address)) || baker.consensusKey == Address(consensus.address), Comment(rawValue: "\(baker)"))
        #expect(baker.pendingCompanionKeys.contains(Address(companion.address)) || baker.companionKey == Address(companion.address), Comment(rawValue: "\(baker)"))
        print("Viennanet: registered \(reg), consensus key \(c), companion key \(k)")
    }

    /// A fresh tz1 baker sets a tz7 (BLS48-581) consensus key and a tz7 companion key, as Vienna
    /// allows (`tz7_consensus_key_enable`), each with the proof made where the key lives (here the
    /// bridge, standing in for octez-client): the raw path forges the B8pk key and its B8sig
    /// proof, and the node checks the proof, refusing one made for another baker.
    @Test(.tags(.network), .liveNetwork, .timeLimit(.minutes(6)))
    func setsTz7ConsensusAndCompanionKeys() async throws {
        let chain = TaquitoChainService(network: .viennanet)
        let material = try await KeyGenerator().generate(scheme: .tz1)
        let wallet = Wallet(alias: "vienna-tz7-baker", address: Address(material.address), scheme: .tz1, publicKey: material.publicKey, keyKind: .unencrypted)
        let signer = SigningKey.secret(material.secretKey, passphrase: nil, address: wallet.address)
        _ = try await FaucetService(network: .viennanet)!.requestTez(to: wallet.address, amount: 50)
        var funded = false
        for _ in 0..<30 { try await Task.sleep(for: .seconds(4)); if let b = try? await chain.tezBalance(for: wallet.address), b.spendable >= 50 { funded = true; break } }
        try #require(funded)
        let reg = try await chain.performStaking(.registerAsBaker, from: wallet, signer: signer, limits: try #require(try await chain.estimateStaking(.registerAsBaker, from: wallet).limits)).hash
        _ = try await chain.waitForConfirmation(of: reg)

        func tz7Key() async throws -> (publicKey: String, address: Address, signer: SigningKey) {
            let r = try await TaquitoBridge.shared.call("generateKeyPair", ["tz7"])
            let pk = try #require(r["publicKey"]?.stringValue), address = Address(try #require(r["address"]?.stringValue))
            #expect(pk.hasPrefix("B8pk") && address.value.hasPrefix("tz7"))
            return (pk, address, .secret(try #require(r["secretKey"]?.stringValue), passphrase: nil, address: address))
        }

        let consensus = try await tz7Key()
        let othersProof = try await chain.consensusKeyProof(signer: consensus.signer, delegate: Address("tz1KqTpEZ7Yob7QbPE4Hy4Wo8fHG8LhKxZSx"))
        #expect(othersProof.hasPrefix("B8sig"))
        // Signet cannot verify it: the form passes, the node refuses it.
        #expect(try await chain.verifyConsensusKeyProof(othersProof, publicKey: consensus.publicKey, delegate: wallet.address) == .unchecked)
        await #expect(throws: ChainError.consensusKeyProofIncorrect) {
            _ = try await chain.estimateStaking(.updateConsensusKey(publicKey: consensus.publicKey, proof: othersProof), from: wallet)
        }
        let proof = try await chain.consensusKeyProof(signer: consensus.signer, delegate: wallet.address)
        let setConsensus = StakingOperation.updateConsensusKey(publicKey: consensus.publicKey, proof: proof)
        let c = try await chain.performStaking(setConsensus, from: wallet, signer: signer, limits: try #require(try await chain.estimateStaking(setConsensus, from: wallet).limits)).hash
        _ = try await chain.waitForConfirmation(of: c)

        let companion = try await tz7Key()
        let companionProof = try await chain.consensusKeyProof(signer: companion.signer, delegate: wallet.address)
        let setCompanion = StakingOperation.updateCompanionKey(publicKey: companion.publicKey, proof: companionProof)
        let k = try await chain.performStaking(setCompanion, from: wallet, signer: signer, limits: try #require(try await chain.estimateStaking(setCompanion, from: wallet).limits)).hash
        _ = try await chain.waitForConfirmation(of: k)

        try await Task.sleep(for: .seconds(4))
        let baker = try #require(try await chain.delegateInfo(for: wallet.address).baker)
        #expect(baker.pendingConsensusKeys.contains(consensus.address) || baker.consensusKey == consensus.address, Comment(rawValue: "\(baker)"))
        #expect(baker.pendingCompanionKeys.contains(companion.address) || baker.companionKey == companion.address, Comment(rawValue: "\(baker)"))
        print("Viennanet tz7: registered \(reg), consensus key \(c), companion key \(k)")
    }
}
