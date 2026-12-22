import Foundation
import Testing
@testable import OpenScreensCore
@testable import OpenScreensUI

/// What the file browser does with names it did not choose.
@MainActor
@Suite("File browser")
struct FileBrowserTests {

    private func scratchDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "OpenScreensFileBrowserTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// The server names the files. A name must not be able to put a download
    /// anywhere but the folder the user chose, and that includes a slash with
    /// a combining mark or an invisible character after it, which is not the
    /// character "/" and still separates folders.
    @Test(arguments: [
        "../../evil", "/etc/passwd", "a/b/c.txt", "..", ".", "", "nul\0byte",
        "../\u{0301}evil", "../\u{200D}evil", "a/\u{0301}b", "/\u{0301}", "\u{FEFF}/../evil", "..\0",
    ])
    func aRemoteNameCannotLeaveTheChosenFolder(name: String) throws {
        let directory = try scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let target = FileBrowser.unusedURL(for: name, in: directory)

        #expect(target.deletingLastPathComponent().standardizedFileURL == directory.standardizedFileURL)
        #expect(!target.lastPathComponent.isEmpty)
        #expect(target.lastPathComponent != "..")
        #expect(target.lastPathComponent != ".")
        #expect(!target.lastPathComponent.contains("\0"))
        #expect(SFTPPath.isUsableName(target.lastPathComponent))
    }

    @Test func aDownloadNeverReplacesWhatIsAlreadyThere() throws {
        let directory = try scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let first = FileBrowser.unusedURL(for: "Report.pdf", in: directory)
        #expect(first.lastPathComponent == "Report.pdf")
        try Data("one".utf8).write(to: first)

        let second = FileBrowser.unusedURL(for: "Report.pdf", in: directory)
        #expect(second.lastPathComponent == "Report 2.pdf")
        try Data("two".utf8).write(to: second)

        #expect(FileBrowser.unusedURL(for: "Report.pdf", in: directory).lastPathComponent == "Report 3.pdf")
        #expect(FileBrowser.unusedURL(for: "Notes", in: directory).lastPathComponent == "Notes")
        #expect(try Data(contentsOf: first) == Data("one".utf8))
    }

    @Test(arguments: [
        ("Projects", true), ("a b.txt", true), (".hidden", true), ("日本", true),
        ("", false), (".", false), ("..", false), ("a/b", false), ("/", false), ("a\0b", false),
        ("a/\u{0301}b", false), ("../\u{200D}up", false), ("e\u{0301}", true), ("..\u{200D}", true),
    ])
    func onlyAPlainNameCanBeGivenToAFolderOrARename(name: String, isUsable: Bool) {
        #expect(FileBrowser.isUsableName(name) == isUsable)
    }

    @Test func aTransferSaysWhenItCouldNotCopyEverything() {
        var transfer = FileBrowser.Transfer(name: "Photos", isUpload: false)
        #expect(transfer.skippedNote == nil)
        transfer.skippedCount = 1
        #expect(transfer.skippedNote == "1 item with a name that cannot be shown was skipped.")
        transfer.skippedCount = 12
        #expect(transfer.skippedNote == "12 items with names that cannot be shown were skipped.")
    }

    /// There is room for a few. The last few were shown whatever became of
    /// the others, so of ten files copied at once neither the one under way
    /// nor one that had failed was among them.
    @Test func theTransfersShownAreTheOnesToKnowAbout() {
        func shown(_ states: [FileBrowser.Transfer.State]) -> [String] {
            let transfers = states.enumerated().map { index, state in
                FileBrowser.Transfer(name: "\(index + 1)", isUpload: true, state: state)
            }
            return FileBrowser.mostTelling(of: transfers, limit: 4).map(\.name)
        }
        let failed = FileBrowser.Transfer.State.failed("Permission denied")

        #expect(shown([failed, .finished, .running] + Array(repeating: .waiting, count: 7)) == ["1", "3", "4", "5"])
        #expect(shown([failed] + Array(repeating: .finished, count: 9)) == ["1", "8", "9", "10"])
        #expect(shown(Array(repeating: .finished, count: 10)) == ["7", "8", "9", "10"])
        #expect(shown(Array(repeating: failed, count: 6) + [.running, .waiting]) == ["4", "5", "6", "7"])
        #expect(shown([.finished, .cancelled]) == ["1", "2"])
        #expect(shown([]) == [])
    }

    @Test func aFolderSaysWhenItHoldsMoreThanIsShown() {
        #expect(FileBrowser.unlistedNote(for: 0) == nil)
        #expect(FileBrowser.unlistedNote(for: 1) == "1 item with a name that cannot be shown is not listed.")
        #expect(FileBrowser.unlistedNote(for: 3) == "3 items with names that cannot be shown are not listed.")
    }

    @Test func pathsAreJoinedWithOneSlash() {
        #expect(FileBrowser.join("/Users/me", "Desktop") == "/Users/me/Desktop")
        #expect(FileBrowser.join("/", "tmp") == "/tmp")
        #expect(FileBrowser.join("/Users/me/", "Desktop") == "/Users/me/Desktop")
    }

    /// The system takes the picker down before it hands over what was picked.
    /// What the picker was for went with it, so that Upload and Download
    /// asked for files and folders and then copied nothing.
    @Test func whatAPickerIsForOutlastsThePicker() {
        let item = SFTPItem(
            name: "Report.pdf", directory: "/", attributes: SFTPAttributes(size: 12, mode: 0o100644))
        var picking = FilePicking()

        picking.begin(.download([item]))
        #expect(picking.isPresented)
        #expect(picking.picksFolder)
        picking.isPresented = false
        #expect(picking.purpose == .download([item]))

        picking.begin(.upload)
        #expect(picking.isPresented)
        #expect(!picking.picksFolder)
        picking.isPresented = false
        #expect(picking.purpose == .upload)
    }

    @Test func aBrowserWithNothingSavedAsksWhoToSignInAs() {
        let browser = FileBrowser(
            computer: Computer(name: "Studio", host: "studio.invalid"),
            credentials: CredentialStore(storage: InMemorySecretStorage()),
            sshKeys: SSHKeyStore(storage: InMemorySecretStorage()),
            knownHosts: KnownHostsStore(fileURL: nil))

        browser.start()

        #expect(browser.phase == .signIn(FileBrowser.SignInPrompt(message: nil, username: "")))
        browser.close()
    }
}
