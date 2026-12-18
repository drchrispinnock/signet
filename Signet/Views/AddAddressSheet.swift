import SwiftUI

/// Adds an address book entry: a named address Signet holds no key for.
struct AddAddressSheet: View {
    @Bindable var model: WalletViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var alias = ""
    @State private var address: String
    @State private var previewDomains: [String] = []
    @State private var suggestedName: String?
    @State private var errorMessage: String?
    @State private var isAdding = false
    @FocusState private var focus: Field?
    @State private var forgotten: [TzaAccount] = []

    private enum Field { case alias, address }

    init(model: WalletViewModel) {
        self.model = model
        // An address that Scan QR code found is already filled in.
        _address = State(initialValue: model.addAddressPrefill?.value ?? "")
    }

    private var trimmedAddress: Address { Address(address.trimmingCharacters(in: .whitespacesAndNewlines)) }
    private var addressLooksValid: Bool { trimmedAddress.isValidAccount }
    private var canAdd: Bool { !alias.trimmingCharacters(in: .whitespaces).isEmpty && addressLooksValid && !isAdding }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Add address")
                .font(.title2.weight(.semibold))

            Form {
                HStack {
                    TextField("Name", text: $alias, prompt: Text("e.g. Alice"))
                        .focused($focus, equals: .alias)
                    if let suggestedName, suggestedName != alias.trimmingCharacters(in: .whitespaces) {
                        Button("Use “\(suggestedName)”") { alias = suggestedName }
                            .help("Name from the account's TzProfile")
                    }
                }
                TextField("Address", text: $address, prompt: Text("tz1…, KT1… or tza…"))
                    .font(.body.monospaced())
                    .focused($focus, equals: .address)
                    .autocorrectionDisabled()
                    .onSubmit { if canAdd { add() } }

                LabeledContent("Preview") {
                    HStack(spacing: 10) {
                        if addressLooksValid {
                            AccountAvatarView(address: trimmedAddress, network: model.network, size: 32)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(trimmedAddress.shortened())
                                    .font(.callout.monospaced())
                                if let suggestedName {
                                    Text(suggestedName).font(.callout)
                                }
                                ForEach(previewDomains, id: \.self) { domain in
                                    Text(domain).font(.callout).foregroundStyle(.secondary)
                                }
                                if let scheme = trimmedAddress.scheme {
                                    Text(scheme.displayName).font(.caption).foregroundStyle(.tertiary)
                                } else if trimmedAddress.isContract {
                                    Text("Smart contract").font(.caption).foregroundStyle(.tertiary)
                                } else if trimmedAddress.isTza {
                                    Text("Stateful account (tza)").font(.caption).foregroundStyle(.tertiary)
                                }
                            }
                        } else if address.isEmpty {
                            Text("Paste or type an address").foregroundStyle(.tertiary)
                        } else {
                            Label("Not a valid Tezos address", systemImage: "exclamationmark.triangle")
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                }

                Text(trimmedAddress.isTza
                     ? "A stateful account is added as yours when Signet made it here or holds a key of its keyring (import the key first). Otherwise this only records the address: you can watch its balance and send to it, but not spend from it."
                     : "This only records the address. You can watch its balance and send to it, but not spend from it.")
                    .font(.callout)
                    .foregroundStyle(.secondary)

                if !forgotten.isEmpty {
                    Section("Forgotten stateful accounts") {
                        ForEach(forgotten, id: \.address) { record in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(record.alias)
                                    Text("\(record.address.shortened()) · \(record.network)").font(.caption.monospaced()).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("Restore") { restore(record) }
                                    .help("Fill in this account's address and name; Add brings it back as your account")
                            }
                        }
                        Text("Signet keeps the record of a stateful account it made (its salt and keyring) when the account is forgotten.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)

            if let errorMessage {
                Text(errorMessage).font(.callout).foregroundStyle(.red)
            }

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Add", action: add)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(!canAdd)
            }
        }
        .padding(20)
        .frame(width: 480)
        .onAppear {
            focus = .alias
            model.addAddressPrefill = nil
            forgotten = model.forgottenTzaRecords
        }
        .task(id: address) {
            previewDomains = []
            suggestedName = nil
            guard addressLooksValid else { return }
            try? await Task.sleep(for: .milliseconds(300))  // debounce typing
            guard !Task.isCancelled else { return }
            async let domains = model.domainNames(for: trimmedAddress)
            async let profile = model.profileName(for: trimmedAddress)
            previewDomains = await domains
            suggestedName = await profile
            // Offer the TzProfiles name as the alias when the user has not typed one yet.
            if let suggestedName, alias.trimmingCharacters(in: .whitespaces).isEmpty { alias = suggestedName }
        }
    }

    private func restore(_ record: TzaAccount) {
        address = record.address.value
        alias = model.allWalletAliases.contains(record.alias) ? "" : record.alias
        focus = .alias
    }

    private func add() {
        errorMessage = nil
        isAdding = true
        Task {
            defer { isAdding = false }
            do {
                try await model.addWatchOnlyWallet(alias: alias, address: address)
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

#Preview {
    AddAddressSheet(model: .preview())
}
