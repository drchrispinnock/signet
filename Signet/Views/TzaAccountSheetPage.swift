import AppKit
import SwiftUI

/// What a printed account sheet of a tza account carries. The account has no secret key of its
/// own: each key of its keyring has a recovery sheet of its own (Export secret key…). This page
/// ties them together: the address (as a QR code, which Scan QR code hands to Add address,
/// which adds it as the user's account once a key of its keyring is in the wallet), the chain,
/// the salt and keyring the address commits to (all that is needed to set it up before it is),
/// and which wallet entry holds each key. Nothing on it is secret.
struct TzaAccountSheet: Equatable, Sendable {
    struct Key: Equatable, Sendable {
        let name: String
        let scheme: String
        let publicKey: String
        /// The alias of the wallet entry holding its secret key, when the wallet holds it.
        let holder: String?
    }

    let alias: String
    let address: Address
    let network: String
    let chainID: String?
    /// From Signet's record; `nil` for an account made elsewhere (octez-client).
    let salt: String?
    /// `nil` when the node could not say.
    let isSetUp: Bool?
    let keys: [Key]
    /// True when `keys` is the keyring the chain has now; false when it is the initial keyring
    /// of the record (the account is not set up yet, or its keyring could not be read).
    let keysAreCurrent: Bool
    var date = Date()

    /// A public key shortened for print: post-quantum keys would fill the page.
    static func shortened(_ key: String) -> String {
        key.count > 40 ? "\(key.prefix(20))…\(key.suffix(12))" : key
    }
}

struct TzaAccountSheetPage: View {
    let sheet: TzaAccountSheet
    let paperSize: CGSize

    @MainActor static func print(_ sheet: TzaAccountSheet) {
        RecoverySheetPrinter.print(jobTitle: "Signet account sheet") { size in
            RecoverySheetPrinter.pdfData(pages: [AnyView(TzaAccountSheetPage(sheet: sheet, paperSize: size))], paperSize: size)
        }
    }

    private var status: String {
        switch sheet.isSetUp {
        case true?: "Set up on chain: its keyring is on chain, so the salt is no longer needed."
        case false?: "Not set up yet: it is set up with the salt and initial keyring below, signed by its default key. Keep this sheet until it is."
        case nil: "Unknown (the node could not be asked)."
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 18) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 64, height: 64)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Signet Stateful Account Sheet").font(.system(size: 22, weight: .semibold))
                    Rectangle().frame(height: 1.5)
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(sheet.alias).font(.system(size: 17, weight: .semibold))
                Text("Printed \(sheet.date.formatted(date: .long, time: .omitted))\(RecoverySheet.appVersion.isEmpty ? "" : " by Signet \(RecoverySheet.appVersion)")").font(.system(size: 10))
            }
            .padding(.top, 18)
            if let image = QRCode.image(for: sheet.address.value, size: 1000) {
                HStack {
                    Spacer()
                    VStack(spacing: 6) {
                        Image(nsImage: image).interpolation(.none).resizable().frame(width: 130, height: 130)
                        Text("Address").font(.system(size: 10))
                    }
                    Spacer()
                }
                .padding(.top, 12)
            }
            VStack(alignment: .leading, spacing: 9) {
                row("Address (tza, stateful account)", sheet.address.value)
                row("Network", sheet.chainID.map { "\(sheet.network) (chain \($0))" } ?? sheet.network)
                row("Status", status, monospaced: false)
                if let salt = sheet.salt { row("Salt", salt) }
                VStack(alignment: .leading, spacing: 4) {
                    Text(sheet.keysAreCurrent ? "Keyring" : "Initial keyring").font(.system(size: 10, weight: .semibold))
                    ForEach(sheet.keys, id: \.name) { key in
                        VStack(alignment: .leading, spacing: 1) {
                            Text("\(key.name)  ·  \(key.scheme)  ·  \(key.holder.map { "held as “\($0)”" } ?? "not in this wallet")")
                                .font(.system(size: 11, weight: .medium))
                            Text(TzaAccountSheet.shortened(key.publicKey)).font(.system(size: 10, design: .monospaced))
                        }
                    }
                }
            }
            .padding(.top, 14)
            Text("This sheet holds no secret key. The account is controlled by the keys of its keyring: print each key's own recovery sheet (select the key's entry, then Export secret key…), the rescue key's too (Keys… › Rescue key › Export…).")
                .font(.system(size: 11, weight: .semibold)).padding(9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(Rectangle().strokeBorder(lineWidth: 1.5)).padding(.top, 14)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 10)
            Text("To bring the account back in Signet: import a key of its keyring from its recovery sheet (Import account… or Scan QR code…), then scan the code above, or choose Add address… and type the address; Signet adds it as your account. octez-client names it with remember contract <name> <address> and signs with the same keys.")
                .font(.system(size: 10)).fixedSize(horizontal: false, vertical: true)
        }
        .padding(54)
        .frame(width: paperSize.width, height: paperSize.height, alignment: .topLeading)
        .foregroundStyle(.black)
        .background(.white)
        .environment(\.colorScheme, .light)
    }

    private func row(_ title: String, _ value: String, monospaced: Bool = true) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 10, weight: .semibold))
            Text(value)
                .font(.system(size: 11, design: monospaced ? .monospaced : .default))
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
