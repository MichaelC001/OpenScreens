import Foundation
import Testing
@testable import OpenScreensUI

/// The licences of what is in the app, which ask to come along with it.
@Suite struct AcknowledgementTests {
    private static let repository: URL = {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { url.deleteLastPathComponent() }
        return url
    }()

    private func file(_ path: String) throws -> String {
        try String(contentsOf: Self.repository.appending(path: path), encoding: .utf8)
    }

    @Test func everyTextIsInTheApp() throws {
        for acknowledgement in Acknowledgement.all {
            #expect(!acknowledgement.texts.isEmpty, "\(acknowledgement.name)")
            for name in acknowledgement.texts {
                let text = try #require(Acknowledgement.text(named: name), "\(name)")
                #expect(text.count > 500, "\(name)")
                #expect(acknowledgement.text.contains(text), "\(name)")
            }
        }
    }

    @Test func theTextsAreTheOnesTheWorkCameWith() throws {
        #expect(try Acknowledgement.text(named: "GPL-3.0") == file("LICENSE"))
        #expect(try Acknowledgement.text(named: "rootshellVNC") == file("Vendor/rootshell-vnc/LICENSE"))
        // As the repository's own notice has them, which is set in.
        let notice = try file("NOTICE.md").replacing(/\n {4}/, with: "\n")
        #expect(try notice.hasSuffix(#require(Acknowledgement.text(named: "Contributors"))))

        // The packages as they were fetched, where the tests run from the
        // command line and have them at hand.
        let packages = [
            "swift-nio/LICENSE.txt": "Apache-2.0", "swift-nio-ssh/LICENSE.txt": "Apache-2.0",
            "swift-nio-ssl/LICENSE.txt": "Apache-2.0", "swift-nio-transport-services/LICENSE.txt": "Apache-2.0",
            "swift-crypto/LICENSE.txt": "Apache-2.0", "swift-nio/NOTICE.txt": "SwiftNIO",
            "swift-nio-ssl/NOTICE.txt": "SwiftNIO-SSL", "swift-crypto/NOTICE.txt": "SwiftCrypto",
            "BigInt/LICENSE.md": "BigInt", "Sparkle/LICENSE": "Sparkle",
        ]
        for (path, name) in packages {
            guard let original = try? file("Packages/OpenScreensKit/.build/checkouts/" + path) else { continue }
            #expect(Acknowledgement.text(named: name) == original, "\(path)")
        }
    }

    /// Another package in the app has to be named here, with its licence.
    @Test func everyPackageIsNamed() throws {
        struct Resolved: Decodable {
            struct Pin: Decodable { var identity: String }
            var pins: [Pin]
        }
        let resolved = try JSONDecoder().decode(
            Resolved.self, from: Data(file("Packages/OpenScreensKit/Package.resolved").utf8))
        // Fetched for parts of other packages that the app has nothing of.
        let unused: Set = ["swift-asn1", "swift-system"]
        let named = Set(Acknowledgement.all.flatMap(\.packages))
        #expect(Set(resolved.pins.map(\.identity)) == named.union(unused))
    }
}
