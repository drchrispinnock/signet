import AppKit
import SwiftUI

/// Makes Vienna's consensus key proof with the selected account's key, as `octez-client create
/// consensus key proof for <key> and delegate <baker>` does: the key's signature of “Tezos
/// consensus key” ‖ chain ‖ baker ‖ key, which a baker on this chain needs to make this key its
/// consensus or companion key. It is bound to the chain and the baker, and it is public; the
/// secret key never leaves Signet. Encrypted keys are opened with their password first.
struct ConsensusKeyProofSheet: View {
    @Bindable var model: WalletViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var baker = ""
    @State private var passphrase = ""
    @State private var proof: String?
    @State private var rule: ConsensusKeyProofRule?
    @State private var copied: String?
    @State private var isWorking = false
    @State private var errorMessage: String?

    private var wallet: Wallet? { model.selectedWallet }
    private var needsPassphrase: Bool { model.needsOwnPassphrase(for: wallet) }
    private var bakerAddress: Address { Address(baker.trimmingCharacters(in: .whitespacesAndNewlines)) }
    /// A baker is named by its key hash: tz1 to tz4.
    private var bakerIsValid: Bool {
        guard bakerAddress.isValidAccount, let scheme = bakerAddress.scheme else { return false }
        return [.tz1, .tz2, .tz3, .tz4].contains(scheme)
    }
    private var canCreate: Bool { bakerIsValid && !isWorking && (!needsPassphrase || !passphrase.isEmpty) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                if let wallet { AccountAvatarView(address: wallet.address, size: 40) }
                VStack(alignment: .leading, spacing: 2) {
                    Text("Create consensus key proof").font(.title2.weight(.semibold))
                    if let wallet { Text("\(wallet.alias)  \(wallet.address.shortened())").font(.callout).foregroundStyle(.secondary) }
                }
            }

            Text("From protocol Vienna a baker that makes a key its consensus or companion key must show this key's proof, made for that baker on this chain. Give the baker's address; the proof can be shared freely and is the same one octez-client's “create consensus key proof for … and delegate …” prints.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if rule == .blsKeysOnly {
                Label(wallet?.scheme == .tz4
                      ? "\(model.network.name) runs a protocol before Vienna: its bakers give a tz4 key's plain proof of possession (Create proof of possession…), not this one."
                      : "\(model.network.name) runs a protocol before Vienna, which asks no proof for this kind of key. This proof is for Vienna's chains.",
                      systemImage: "info.circle")
                    .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }

            Form {
                if let publicKey = wallet?.publicKey { valueRow(title: "Public key", value: publicKey) }
                if let proof {
                    LabeledContent("Baker", value: bakerAddress.value).font(.callout.monospaced())
                    LabeledContent("Chain", value: model.network.name)
                    valueRow(title: "Consensus key proof", value: proof)
                } else {
                    TextField("Baker", text: $baker, prompt: Text("tz1… address of the baker"))
                        .font(.body.monospaced())
                        .autocorrectionDisabled()
                        .onSubmit { if canCreate { prove() } }
                    if !baker.isEmpty, !bakerIsValid {
                        Text("A baker's address is a tz1, tz2, tz3 or tz4 address.").font(.callout).foregroundStyle(.secondary)
                    }
                    if needsPassphrase, let wallet {
                        SecureField("Password for “\(wallet.alias)”", text: $passphrase)
                            .onSubmit { if canCreate { prove() } }
                    }
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)

            if let errorMessage { Text(errorMessage).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }

            HStack {
                if isWorking { ProgressView().controlSize(.small); Text("Signing…").font(.callout).foregroundStyle(.secondary) }
                Spacer()
                if proof == nil {
                    Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                    Button("Create", action: prove)
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(.borderedProminent)
                        .disabled(!canCreate)
                } else {
                    Button("Another Baker…") { proof = nil; baker = "" }
                    Button("Done") { dismiss() }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                }
            }
        }
        .padding(20)
        .frame(width: 560)
        .task {
            rule = await model.consensusKeyProofRule()
            // A baker proving its own key for itself: the account is the likeliest baker.
            if baker.isEmpty, let wallet, model.delegateInfo?.isBaker == true { baker = wallet.address.value }
        }
        .onDisappear { proof = nil; passphrase = "" }
    }

    private func valueRow(title: String, value: String) -> some View {
        LabeledContent(title) {
            HStack(spacing: 8) {
                Text(value)
                    .font(.callout.monospaced())
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                    .frame(maxWidth: 300, alignment: .trailing)
                Button { copy(value) } label: { Image(systemName: copied == value ? "checkmark" : "doc.on.doc") }
                    .buttonStyle(.borderless)
                    .help("Copy to clipboard")
            }
        }
    }

    private func prove() {
        guard let wallet, canCreate else { return }
        errorMessage = nil
        isWorking = true
        let baker = bakerAddress
        Task {
            defer { isWorking = false }
            do {
                proof = try await model.consensusKeyProof(by: wallet, forBaker: baker, passphrase: needsPassphrase ? passphrase : nil)
                passphrase = ""
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func copy(_ value: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(value, forType: .string)
        copied = value
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            if copied == value { copied = nil }
        }
    }
}

#Preview {
    ConsensusKeyProofSheet(model: .preview())
}
