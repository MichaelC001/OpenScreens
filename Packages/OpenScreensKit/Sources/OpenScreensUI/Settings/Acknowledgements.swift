import OpenScreensCore
import SwiftUI

/// Somebody's work that is in the app, and the licence it is under.
///
/// The licences ask that they come along with the app, whole: their texts
/// are in it, and shown from here.
struct Acknowledgement: Identifiable {
    /// What it is called, or whose it is.
    var name: String
    var detail: LocalizedStringResource
    /// The packages this is about, as Swift names them.
    var packages: [String] = []
    /// The texts that go with it, by their names in the app.
    var texts: [String]

    var id: String { name }

    static let all: [Acknowledgement] = {
        var all = [
            Acknowledgement(
                name: "OpenScreens",
                detail: "GNU General Public License, version 3 or later, © Burak Goncu and the OpenScreens contributors.",
                texts: ["GPL-3.0"]),
            Acknowledgement(
                name: "rootshellVNC",
                detail: "RFB protocol engine with Apple Screen Sharing support. MIT License, © Rootshell LLC, Kit Knox.",
                texts: ["rootshellVNC"]),
            Acknowledgement(
                name: "SwiftNIO",
                detail: "Networking, with SwiftNIO SSH, SwiftNIO SSL and SwiftNIO Transport Services. Apache License 2.0, © Apple Inc. and the SwiftNIO project authors.",
                packages: ["swift-nio", "swift-nio-ssh", "swift-nio-ssl", "swift-nio-transport-services"],
                texts: ["SwiftNIO", "SwiftNIO-SSL", "Apache-2.0"]),
            Acknowledgement(
                name: "Swift Crypto",
                detail: "Cryptography, with Swift Atomics and Swift Collections. Apache License 2.0, © Apple Inc. and the project authors.",
                packages: ["swift-crypto", "swift-atomics", "swift-collections"],
                texts: ["SwiftCrypto", "Apache-2.0"]),
            Acknowledgement(
                name: "BoringSSL",
                detail: "Encryption of connections to computers with a certificate. Apache License 2.0, © The OpenSSL Project Authors, The BoringSSL Authors and others.",
                texts: ["BoringSSL", "Apache-2.0"]),
            Acknowledgement(
                name: "BigInt",
                detail: "Arbitrary-precision arithmetic. MIT License, © Károly Lőrentey.",
                packages: ["bigint"],
                texts: ["BigInt"]),
        ]
        #if os(macOS)
        all.append(Acknowledgement(
            name: "Sparkle",
            detail: "Updates of the Mac app. MIT License, © Andy Matuschak and others.",
            packages: ["sparkle"],
            texts: ["Sparkle"]))
        #endif
        all.append(Acknowledgement(
            name: String(localized: "Contributors"),
            detail: "Code contributed before OpenScreens moved to the GPL. MIT License, © Justus Tan, anatoly505, Aland Baban, Zach Langbert, Sangrak Choi, Pilar Perez, Mohammad Abu-Garbeyyeh.",
            texts: ["Contributors"]))
        return all
    }()

    /// The texts, whole and in a row.
    var text: String {
        texts.compactMap(Self.text(named:)).joined(separator: "\n\n\n")
    }

    static func text(named name: String) -> String? {
        Bundle.module.url(forResource: name + ".txt", withExtension: nil)
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) }
    }
}

/// The app's own licence and those of what is in it, each a press away.
struct AcknowledgementsSection: View {
    var body: some View {
        Section {
            ForEach(Acknowledgement.all) { AcknowledgementRow(acknowledgement: $0) }
        } header: {
            Text("Acknowledgements and Licenses")
        } footer: {
            Text("OpenScreens is released under the GNU General Public License, version 3 or later. It is an independent project and is not affiliated with Apple Inc. or any other remote-desktop vendor.")
        }
    }
}

private struct AcknowledgementRow: View {
    let acknowledgement: Acknowledgement
    #if os(macOS)
    @State private var showsLicense = false
    #endif

    var body: some View {
        Group {
            #if os(iOS)
            NavigationLink {
                LicenseText(acknowledgement: acknowledgement)
            } label: {
                description
            }
            #else
            // A Mac's settings have no pages to go down into.
            Button {
                showsLicense = true
            } label: {
                HStack(spacing: 8) {
                    description
                    Image(systemName: "chevron.forward")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .sheet(isPresented: $showsLicense) {
                LicenseSheet(acknowledgement: acknowledgement)
            }
            #endif
        }
        .accessibilityHint("Shows the license")
    }

    private var description: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: acknowledgement.name)
                .font(.body.weight(.medium))
            Text(acknowledgement.detail)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct LicenseText: View {
    let acknowledgement: Acknowledgement

    var body: some View {
        ScrollView {
            // As they were written, in lines of a set length: those are
            // made to be read in a type of one width.
            Text(verbatim: acknowledgement.text)
                .font(.system(size: 11, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
        }
        .navigationTitle(Text(verbatim: acknowledgement.name))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }
}

#if os(macOS)
private struct LicenseSheet: View {
    @Environment(\.dismiss) private var dismiss
    let acknowledgement: Acknowledgement

    var body: some View {
        NavigationStack {
            LicenseText(acknowledgement: acknowledgement)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                }
        }
        .frame(width: 600, height: 520)
    }
}
#endif
