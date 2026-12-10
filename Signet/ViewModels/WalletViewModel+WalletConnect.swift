import Foundation

/// An Etherlink EVM chain a WalletConnect session can use: a network's Layer 2, turned on, with
/// a known EVM chain id.
struct WalletConnectChain: Sendable, Equatable, Identifiable {
    /// The Layer 2 network (`Network.layer2`), whose Michelson node carries out the calls.
    let network: Network
    let chainID: Int
    var id: Int { chainID }
    var name: String { network.name }
}

enum WalletConnectError: Error, Equatable, LocalizedError {
    case layer2Off(Int)
    case notOurAccount
    case cannotSignMessages(String)
    case wrongChain(Int, expected: Int)
    case unknownOutcome(String)
    case badSignature

    var errorDescription: String? {
        switch self {
        case .layer2Off(let chain): "This request is for EVM chain \(chain), which is not on in Networks. Turn Layer 2 on for that network and try again."
        case .notOurAccount: "The account this session acts for is no longer in this wallet."
        case .cannotSignMessages(let alias): "\(alias) cannot sign messages for a dApp (AirGap Vault signs operations only)."
        case .wrongChain(let asked, let expected): "The data to sign is for chain \(asked), but this session is on chain \(expected). Signet refuses it."
        case .unknownOutcome(let hash): "Operation \(hash.prefix(12))… was signed but the node's answer was lost. It may still be included; the dApp was told it failed."
        case .badSignature: "The signer returned a signature Signet could not read."
        }
    }
}

extension WalletViewModel {
    /// The Etherlink chains on offer now: every network shown whose Layer 2 is on and whose EVM
    /// chain id is known.
    var walletConnectChains: [WalletConnectChain] {
        offeredNetworks.compactMap { resolved($0).layer2 }.compactMap { network in
            network.l2EVMChainID.map { WalletConnectChain(network: network, chainID: $0) }
        }
    }

    var canUseWalletConnect: Bool { !walletConnectChains.isEmpty }

    /// Accounts that can act on Etherlink's EVM side: tz1–tz3 keys Signet signs with.
    var walletConnectAccounts: [Wallet] {
        wallets.filter { $0.keyKind.canSign && $0.address.isUsableOnEtherlink && !$0.address.isContract }
    }

    private func context(for request: WalletConnectManager.PendingRequest) throws -> (Wallet, WalletConnectChain) {
        guard let chain = walletConnectChains.first(where: { $0.chainID == request.chain }) else { throw WalletConnectError.layer2Off(request.chain) }
        guard let wallet = wallets.first(where: { $0.address.value == request.account && $0.keyKind.canSign }) else { throw WalletConnectError.notOurAccount }
        return (wallet, chain)
    }

    /// The fee for a dApp's transaction, simulated on the session's Etherlink: a call that would
    /// revert fails here, before anything is signed.
    func estimateWalletConnect(_ request: WalletConnectManager.PendingRequest) async throws -> TransferEstimate {
        guard case .sendTransaction(let call, _) = request.request else { throw ChainError.notALayer2Service }
        let (wallet, chain) = try context(for: request)
        return try await chainService(for: chain.network).estimateEVMCall(from: wallet, call: call)
    }

    /// Signs and sends the dApp's transaction with exactly the approved limits (S14), answers
    /// the dApp with the EVM transaction hash and watches the operation into a block, which
    /// clears its recovery record (S15). An operation still waiting from this account is waited
    /// for first, as for Octez Connect dApps.
    func approveWalletConnect(_ request: WalletConnectManager.PendingRequest, estimate: TransferEstimate, passphrase: String?) async throws -> String {
        guard case .sendTransaction(let call, _) = request.request else { throw ChainError.notALayer2Service }
        let (wallet, chain) = try context(for: request)
        guard let limits = estimate.limits else { throw SendViewModel.SendError.notEstimated }
        guard let signer = try signingKey(for: wallet, passphrase: passphrase) else { throw SendViewModel.SendError.noSecretKey }
        let service = chainService(for: chain.network)
        if let previous = try await service.pendingOperation(for: wallet.address) {
            _ = try await service.waitForConfirmation(of: previous.hash)
        }
        let sent = try await service.sendEVMCall(from: wallet, signer: signer, call: call, limits: limits)
        guard let hash = EVMCall.transactionHash(forOperation: sent.hash) else { throw WalletConnectError.badSignature }
        if !sent.injected {
            // The reply was lost: the operation may or may not be in. Only a block can tell.
            do { _ = try await service.waitForConfirmation(of: sent.hash) } catch { throw WalletConnectError.unknownOutcome(sent.hash) }
        } else {
            Task { _ = try? await service.waitForConfirmation(of: sent.hash) }
        }
        await walletConnect.respond(request, with: .success(.string(hash)))
        return hash
    }

    /// The digest a signing request asks for, worked out here from what the dApp sent.
    func walletConnectDigest(_ request: WalletConnectManager.PendingRequest) throws -> Data {
        switch request.request {
        case .personalSign(let message, _):
            return EVMSignature.personalMessageHash(message)
        case .signTypedData(let json, _):
            let typed = try EIP712(json: json)
            if let chainID = typed.domainChainID, chainID != request.chain { throw WalletConnectError.wrongChain(chainID, expected: request.chain) }
            return try typed.hash()
        default:
            throw ChainError.notALayer2Service
        }
    }

    /// Signs a `personal_sign` or `eth_signTypedData_v4` request as the alias's ERC-1271
    /// verifier expects (`EVMSignature`) and answers the dApp with the signature, wrapped in
    /// ERC-6492 while the alias has no code yet.
    func signWalletConnect(_ request: WalletConnectManager.PendingRequest, passphrase: String?) async throws -> String {
        let (wallet, chain) = try context(for: request)
        guard wallet.keyKind.signsMessages else { throw WalletConnectError.cannotSignMessages(wallet.alias) }
        let digest = try walletConnectDigest(request)
        guard let signer = try signingKey(for: wallet, passphrase: passphrase) else { throw SendViewModel.SendError.noSecretKey }
        let signed = try await chainService(for: chain.network).signPayload(signer: signer, payloadHex: digest.hexString)
        guard var signature = EVMSignature.rawSignature(signed.signature) else { throw WalletConnectError.badSignature }
        if let node = chain.network.l2EVMRPCURL {
            let code = try await evmCodeReader(node, request.alias)
            if code == "0x" {
                signature = EVMSignature.wrapForUnmaterializedAlias(signature: signature, account: wallet.address.value, publicKey: wallet.publicKey ?? signed.publicKey)
            }
        }
        let answer = "0x" + signature.hexString
        await walletConnect.respond(request, with: .success(.string(answer)))
        return answer
    }

    func rejectWalletConnect(_ request: WalletConnectManager.PendingRequest) async {
        await walletConnect.respond(request, with: .failure(.requestRejected))
    }
}
