import AppKit
import SwiftUI

/// App settings: appearance, where the wallet files live, how they are backed up, updates and
/// developer switches. Nodes are edited in `NetworksSheet`; the on-ramp is picked in `BuySheet`.
struct SettingsView: View {
    @Bindable var model: WalletViewModel
    @Bindable var updater: UpdaterService

    var body: some View {
        Form {
            appearanceSection
            if let directory = model.walletDirectory {
                walletDirectorySection(directory)
            }
            if let backupDirectory = model.backupDirectory {
                backupSection(backupDirectory)
            }
            passwordsSection
            notificationsSection
            nftSection
            updatesSection
            experimentalSection
            developerSection
        }
        .formStyle(.grouped)
        .frame(width: 480, height: 720)
        .navigationTitle("Settings")
        .appliesStoredAppearance()
    }

    // MARK: Sections

    @AppStorage(Appearance.key) private var appearance: Appearance = .system
    @AppStorage(Disclaimer.key) private var showsDisclaimer = true

    private var appearanceSection: some View {
        Section {
            Picker("Appearance", selection: $appearance) {
                ForEach(Appearance.allCases) { option in
                    Text(option.title).tag(option)
                }
            }
            .pickerStyle(.segmented)
            Toggle("Show the disclaimer at launch", isOn: $showsDisclaimer)
        }
    }

    @AppStorage(PasswordCacheSettings.key) private var passwordMinutes = 0

    /// How long a wallet password, once typed and found to be right, is remembered.
    private var passwordsSection: some View {
        Section {
            Stepper(value: Binding(get: { passwordMinutes }, set: { passwordMinutes = min(max($0, PasswordCacheSettings.range.lowerBound), PasswordCacheSettings.range.upperBound) }),
                    in: PasswordCacheSettings.range) {
                LabeledContent("Remember passwords", value: passwordMinutes == 0 ? "Never" : passwordMinutes == 1 ? "1 minute" : "\(passwordMinutes) minutes")
            }
            Text(passwordMinutes == 0
                 ? "Every operation from an encrypted account asks for its password."
                 : "Once you type an account's password and it opens the key, Signet keeps it in memory for \(passwordMinutes) minute\(passwordMinutes == 1 ? "" : "s") and does not ask again. It is never written to disk, and it is forgotten when the time is up, when the Mac sleeps or locks, or when Signet quits. Exporting a key and forgetting an account always ask.")
                .font(.callout)
                .foregroundStyle(.secondary)
            Button("Forget remembered passwords") { model.forgetRememberedPassphrases() }
        } header: {
            Text("Passwords")
        }
        .onChange(of: passwordMinutes) { model.forgetRememberedPassphrases() }
    }

    @AppStorage(DomainReminderSettings.key) private var domainReminders = true
    @State private var testReminderNote: String?

    private var notificationsSection: some View {
        Section {
            Toggle("Remind me before my Tezos Domains names expire", isOn: $domainReminders)
            Text(domainReminders
                 ? "Signet reminds you 2 months, 1 month, 2 weeks and 1 week before a name one of your accounts owns expires, then every day for the last week. It checks when it starts and once a day while it runs: a reminder that is due appears as an alert, with Renew to open the name on Tezos Domains, and the name stays on the dashboard until it is renewed. Nothing reaches you while Signet is closed."
                 : "No reminders about Tezos Domains names.")
                .font(.callout)
                .foregroundStyle(.secondary)
            if domainReminders, !SignetApp.isTestHost {
                HStack {
                    Button("Show a test reminder") { Task { await sendTestReminder() } }
                    if let testReminderNote { Text(testReminderNote).font(.callout).foregroundStyle(.secondary) }
                }
            }
        } header: {
            Text("Notifications")
        }
    }

    private func sendTestReminder() async {
        testReminderNote = "Looking up your names…"
        guard let names = await model.ownedDomainNamesForReminders() else { testReminderNote = "Tezos Domains could not be read."; return }
        guard !names.isEmpty else { testReminderNote = "None of your accounts owns a Tezos Domains name."; return }
        testReminderNote = nil
        if !(await DomainReminderService.shared.showTest(names)) { testReminderNote = "None of your names is still current." }
    }

    @AppStorage(NFTDownloadSettings.arrangeByAddressKey) private var arrangeNFTsByAddress = true

    private var nftSection: some View {
        Section {
            Toggle("Arrange NFTs by address", isOn: $arrangeNFTsByAddress)
            Text(arrangeNFTsByAddress
                 ? "Downloaded artwork goes into a folder named after the account's address, inside the wallet directory's nfts folder."
                 : "Downloaded artwork from every account goes into the wallet directory's nfts folder together.")
                .font(.callout)
                .foregroundStyle(.secondary)
        } header: {
            Text("NFTs")
        }
    }

    private var updatesSection: some View {
        Section {
            Toggle("Check for updates automatically", isOn: $updater.automaticallyChecksForUpdates)
            Toggle("Download and install them automatically", isOn: $updater.automaticallyDownloadsUpdates)
                .disabled(!updater.automaticallyChecksForUpdates)
            LabeledContent("Last checked") {
                HStack {
                    Text(updater.lastUpdateCheckDate.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "Never")
                        .foregroundStyle(.secondary)
                    Button("Check Now") { updater.checkForUpdates() }
                        .disabled(!updater.canCheckForUpdates)
                }
            }
        } header: {
            Text("Updates")
        } footer: {
            Text("New releases are fetched from GitHub and verified against the key built into the app before they are installed. Only Signet itself is replaced; your accounts stay in the wallet folder.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    @AppStorage(Layer2Branding.key) private var layer2Branding: Layer2Branding = .etherlink
    @AppStorage(ConsolidatedBalances.key) private var consolidatedBalances = false
    @AppStorage(ShowEVMAddress.key) private var showEVMAddress = false
    @AppStorage(TzaVisibility.key) private var tzaOnOwnNetworkOnly = true
    @AppStorage(LayerMarks.key) private var layerMarks: LayerMarks = .logos

    /// Features being tried out; each says what it changes.
    private var experimentalSection: some View {
        Section {
            Picker("Layer 2 branding", selection: $layer2Branding) {
                ForEach(Layer2Branding.allCases) { branding in
                    Label { Text(branding.name) } icon: { Image(nsImage: ChainSidePicker.smallLogo(branding.logo, points: 16)) }.tag(branding)
                }
            }
            Text(layer2Branding == .tezosX
                 ? "The Layer 2 is called Tezos X throughout Signet and shown with the Tezos X logo. Only the name and logo change: nodes, contracts and accounts are the same."
                 : "The Layer 2 is called Etherlink, with Etherlink's logo.")
                .font(.callout)
                .foregroundStyle(.secondary)
            Picker("Layer marks", selection: $layerMarks) {
                ForEach(LayerMarks.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            Text(layerMarks == .logos
                 ? "The Activity, Assets, NFTs and Domains tabs mark Tezos and \(Brand.l2) with their small logos."
                 : "The Activity, Assets, NFTs and Domains tabs mark Tezos and \(Brand.l2) as L1 and L2.")
                .font(.callout)
                .foregroundStyle(.secondary)
            Toggle("Consolidated balances", isOn: $consolidatedBalances)
            Text(consolidatedBalances
                 ? "The dashboard shows one tez balance: everything the account holds on Tezos, on \(Brand.l2) and shielded. Expand it to see spendable, staked, \(Brand.l2) and shielded separately."
                 : "Tez, \(Brand.l2) and shielded balances each have their own row.")
                .font(.callout)
                .foregroundStyle(.secondary)
            Toggle("Show EVM address", isOn: $showEVMAddress)
                .onChange(of: showEVMAddress) { Task { await model.refreshLinkedEVMAddress() } }
            Text(showEVMAddress
                 ? "Under the account's Tezos address, the header shows its address on \(Brand.l2)'s EVM side, once the account is linked there (Receive › EVM)."
                 : "The header shows the account's Tezos address only.")
                .font(.callout)
                .foregroundStyle(.secondary)
            Toggle("Only show stateful accounts on their own network", isOn: $tzaOnOwnNetworkOnly)
                .onChange(of: tzaOnOwnNetworkOnly) { model.tzaVisibilityRevision += 1; Task { await model.checkMemberKeys() } }
            Text(tzaOnOwnNetworkOnly
                 ? "A tza account and its keyring exist only on the network they were made on, so the account list leaves them out everywhere else. A key of one stays listed on a network where it holds tez or has revealed its key, since it is in use there as an account of its own. Upgraded tz1 to tz4 accounts are always listed."
                 : "Stateful accounts and the keys of their keyrings are listed on every network, even where they do not exist.")
                .font(.callout)
                .foregroundStyle(.secondary)
        } header: {
            Text("Experimental Features")
        }
    }

    @AppStorage(DeveloperSettings.dappDiagnosticsKey) private var dappDiagnosticsArmed = false

    private var developerSection: some View {
        Section {
            Toggle("Verbose dApp log on the next launch", isOn: $dappDiagnosticsArmed)
            if model.dapps.diagnostics {
                Text("Verbose dApp logging is on for this run; it switches itself off at the next launch.").font(.callout).foregroundStyle(.orange)
            }
        } header: {
            Text("Developer")
        } footer: {
            Text("The bridge log (~/Library/Logs/Signet/bridge.log) never contains keys, signatures or message contents. The verbose dApp log adds the relay SDK's own debugging output, which includes decrypted dApp traffic; it is armed for one launch only.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private func walletDirectorySection(_ directory: URL) -> some View {
        Section {
            LabeledContent("Wallet directory") {
                VStack(alignment: .trailing, spacing: 8) {
                    pathLabel(directory)
                    HStack {
                        Button("Show in Finder") { reveal(directory) }
                        Button("Use Default") {
                            if let fallback = model.defaultWalletDirectory { model.changeWalletDirectory(to: fallback) }
                        }
                        .disabled(model.isUsingDefaultWalletDirectory)
                        Button("Choose…") {
                            chooseFolder(title: "Choose Wallet Directory",
                                         message: "Pick the folder that holds (or will hold) the wallet files.",
                                         from: directory) { model.changeWalletDirectory(to: $0) }
                        }
                    }
                }
            }
        } footer: {
            Text("Wallet files are kept here in octez-client's format (public_key_hashs, public_keys, secret_keys). Choosing another directory switches to the wallets in it; nothing is moved or copied.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private func backupSection(_ backupDirectory: URL) -> some View {
        Section {
            LabeledContent("Backup folder") {
                VStack(alignment: .trailing, spacing: 8) {
                    pathLabel(backupDirectory)
                    HStack {
                        Button("Show in Finder") { reveal(backupDirectory) }
                        Button("Use Default") {
                            if let fallback = model.defaultBackupDirectory { model.setBackupDirectory(fallback) }
                        }
                        .disabled(model.isUsingDefaultBackupDirectory)
                        Button("Choose…") {
                            chooseFolder(title: "Choose Backup Folder",
                                         message: "Generations of the wallet files will be kept in this folder.",
                                         from: backupDirectory) { model.setBackupDirectory($0) }
                        }
                    }
                }
            }
            Stepper(value: Binding(get: { model.backupGenerations }, set: { model.setBackupGenerations($0) }),
                    in: BackupSettings.generationRange) {
                LabeledContent("Generations to keep", value: "\(model.backupGenerations)")
            }
            LabeledContent("Last backup") {
                HStack {
                    Text(lastBackupDescription)
                        .foregroundStyle(.secondary)
                    Button("Back Up Now") { Task { await model.backUp(force: true) } }
                }
            }
        } footer: {
            Text("The wallet files are copied here on every launch and after any key is created or renamed. Automatic copies are skipped when nothing has changed; Back Up Now always writes one. Only the newest generations are kept.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: Helpers

    private var lastBackupDescription: String {
        if let error = model.lastBackupError { return "Failed: \(error)" }
        guard let last = model.lastBackup else { return "Not yet" }
        let when = last.date.formatted(date: .abbreviated, time: .shortened)
        switch last.outcome {
        case .created: return "Saved \(when)"
        case .unchanged: return "Up to date (\(when))"
        case .nothingToBackUp: return "No wallet files yet"
        }
    }

    private func pathLabel(_ url: URL) -> some View {
        Text((url.path as NSString).abbreviatingWithTildeInPath)
            .font(.callout.monospaced())
            .textSelection(.enabled)
            .multilineTextAlignment(.trailing)
            .help(url.path)
    }

    private func reveal(_ url: URL) {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    private func chooseFolder(title: String, message: String, from current: URL, onChoose: (URL) -> Void) {
        let panel = NSOpenPanel()
        panel.title = title
        panel.message = message
        panel.prompt = "Use This Folder"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.directoryURL = FileManager.default.fileExists(atPath: current.path) ? current : current.deletingLastPathComponent()
        if panel.runModal() == .OK, let url = panel.url {
            onChoose(url)
        }
    }
}

#Preview {
    SettingsView(model: .preview(), updater: UpdaterService(starting: false))
}
