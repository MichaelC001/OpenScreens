#if os(macOS)

import Foundation
import Synchronization
import Testing
@testable import OpenScreensCore

extension SSHTests {
    /// Copies folders with many files in them, which go several at a time.
    @Suite("SFTP folders with many files", .timeLimit(.minutes(1)))
    struct SFTPFolderTests {
        private typealias Hostile = SFTPHostileServerTests

        /// Leaves requests unanswered until there are `count` of them. A
        /// client that waits for the answer to one before it sends the next
        /// never gets there.
        private final class Gathering: Sendable {
            private let count: Int
            private let waiting = Mutex<[UInt32]>([])

            init(_ count: Int) {
                self.count = count
            }

            /// - Returns: How to react to the request with this ID. The one
            ///   that makes them complete has all of them refused.
            func add(_ id: UInt32) -> SFTPTestServer.Reaction {
                waiting.withLock { waiting in
                    waiting.append(id)
                    guard waiting.count == count else {
                        return waiting.count < count ? .ignore : .serve
                    }
                    return .reply(waiting.map {
                        .status(id: $0, code: .noSuchFile, message: "", language: "")
                    })
                }
            }
        }

        private static let contents: [String: Data] = Dictionary(uniqueKeysWithValues: (10..<30).map {
            ("file \($0).txt", Data(String(repeating: "\($0) ", count: $0).utf8))
        })
        private static let total = Int64(contents.values.reduce(0) { $0 + $1.count })

        /// Whether what was reported only ever goes up, from nothing to all.
        private func addsUp(_ progress: [[Int64?]]) -> Bool {
            let moved = progress.compactMap(\.first).compactMap(\.self)
            return progress.first == [0, Self.total] && progress.last == [Self.total, Self.total]
                && moved == moved.sorted()
        }

        /// They went one after the other, each with four trips to the server
        /// and back, however small it was.
        @Test func eightFilesAreDownloadedAtOnce() async throws {
            let asked = Gathering(8)
            try await SFTPTestServer.run(script: { request in
                // A server may refuse to say how large an open file is.
                guard case .fstat(let id, _) = request else { return .serve }
                return asked.add(id)
            }) { server in
                let local = try TemporaryDirectory()
                for (name, contents) in Self.contents {
                    server.volume.addFile(name, contents: contents)
                }
                let client = try await server.connect()
                let sftp = try await client.openSFTP()

                let progress = Recorder<[Int64?]>()
                let copy = local.file("copy")
                try await sftp.downloadDirectory(remotePath: "/", to: copy) { completed, total in
                    progress.record([completed, total])
                }

                #expect(try Hostile.names(in: copy) == Self.contents.keys.sorted())
                for (name, contents) in Self.contents {
                    #expect(try Data(contentsOf: copy.appending(path: name)) == contents)
                }
                #expect(addsUp(progress.values))
                await client.close()
            }
        }

        @Test func eightFilesAreUploadedAtOnce() async throws {
            let asked = Gathering(8)
            try await SFTPTestServer.run(script: { request in
                // What is asked first about each: whether it is there already.
                guard case .lstat(let id, _) = request else { return .serve }
                return asked.add(id)
            }) { server in
                let local = try TemporaryDirectory()
                let tree = local.file("tree")
                try FileManager.default.createDirectory(at: tree, withIntermediateDirectories: true)
                for (name, contents) in Self.contents {
                    try contents.write(to: tree.appending(path: name))
                }
                let client = try await server.connect()
                let sftp = try await client.openSFTP()

                let progress = Recorder<[Int64?]>()
                try await sftp.uploadDirectory(localURL: tree, to: "/tree") { completed, total in
                    progress.record([completed, total])
                }

                #expect(server.volume.paths == ["/tree"] + Self.contents.keys.sorted().map { "/tree/" + $0 })
                for (name, contents) in Self.contents {
                    #expect(server.volume.contents(of: "/tree/" + name) == contents)
                }
                #expect(addsUp(progress.values))
                await client.close()
            }
        }

        /// One megabyte is on the wire at a time, however many files it is
        /// of: what is asked after a copy was cancelled comes behind it.
        @Test(arguments: [true, false])
        func filesCopiedAtOnceShareTheWindow(isDownload: Bool) async throws {
            let requests = Tally()
            try await SFTPTestServer.run(script: { request in
                switch request {
                case .read, .write:
                    requests.next()
                    return .ignore
                default:
                    return .serve
                }
            }) { server in
                let local = try TemporaryDirectory()
                let tree = local.file("tree")
                try FileManager.default.createDirectory(at: tree, withIntermediateDirectories: true)
                let folder = server.volume.addDirectory("folder")
                for name in ["one", "two", "three"] {
                    let contents = Data.testPattern(count: 1 << 20)
                    if isDownload {
                        server.volume.addFile(name, in: folder, contents: contents)
                    } else {
                        try contents.write(to: tree.appending(path: name))
                    }
                }
                let client = try await server.connect()
                let sftp = try await client.openSFTP()
                let transfer = Task {
                    if isDownload {
                        try await sftp.downloadDirectory(remotePath: folder, to: tree)
                    } else {
                        try await sftp.uploadDirectory(localURL: tree, to: folder)
                    }
                }
                #expect(await server.waitForRequests { _ in requests.value >= SFTPClient.transferPipelineDepth })
                try await Task.sleep(for: .milliseconds(100))
                #expect(requests.value == SFTPClient.transferPipelineDepth)

                // Those that found no room in the window are let go as well.
                transfer.cancel()
                await #expect(throws: CancellationError.self) {
                    try await Hostile.finishing(within: .seconds(8)) { try await transfer.value }
                }
                #expect(requests.value == SFTPClient.transferPipelineDepth)
                if isDownload {
                    #expect(try Hostile.names(in: tree).isEmpty)
                } else {
                    #expect(await server.waitForRequests { _ in server.volume.paths == [folder] })
                }
                await client.close()
            }
        }

        /// Has as many files open at a time as it is told to, and says of one
        /// more what a server says that has no number for "too many".
        private final class FewHandles: Sendable {
            private let limit: Int
            private let open = Mutex((now: 0, most: 0))

            init(_ limit: Int) {
                self.limit = limit
            }

            var most: Int { open.withLock { $0.most } }

            func react(to request: SFTPPacket) -> SFTPTestServer.Reaction {
                switch request {
                case .open(let id, _, _, _), .opendir(let id, _):
                    open.withLock { open in
                        guard open.now < limit else {
                            return .reply([.status(id: id, code: .failure, message: "Failure", language: "")])
                        }
                        open.now += 1
                        open.most = max(open.most, open.now)
                        return .serve
                    }
                case .close:
                    open.withLock { open in
                        open.now -= 1
                        return .serve
                    }
                default:
                    .serve
                }
            }
        }

        /// One file open at a time is all that was asked of a server before,
        /// and some do not allow many more. The copy ended there.
        @Test(arguments: [1, 3, 7], [true, false])
        func aServerThatAllowsFewOpenFilesIsGivenTheFilesInTurn(limit: Int, isDownload: Bool) async throws {
            let handles = FewHandles(limit)
            try await SFTPTestServer.run(script: { handles.react(to: $0) }) { server in
                let local = try TemporaryDirectory()
                let tree = local.file("tree")
                try FileManager.default.createDirectory(at: tree, withIntermediateDirectories: true)
                let folder = server.volume.addDirectory("folder")
                for (name, contents) in Self.contents {
                    if isDownload {
                        server.volume.addFile(name, in: folder, contents: contents)
                    } else {
                        try contents.write(to: tree.appending(path: name))
                    }
                }
                let client = try await server.connect()
                let sftp = try await client.openSFTP()

                let progress = Recorder<[Int64?]>()
                if isDownload {
                    try await sftp.downloadDirectory(remotePath: folder, to: tree) { completed, total in
                        progress.record([completed, total])
                    }
                } else {
                    try await sftp.uploadDirectory(localURL: tree, to: folder) { completed, total in
                        progress.record([completed, total])
                    }
                }

                #expect(try Hostile.names(in: tree) == Self.contents.keys.sorted())
                for (name, contents) in Self.contents {
                    #expect(try Data(contentsOf: tree.appending(path: name)) == contents)
                    #expect(server.volume.contents(of: folder + "/" + name) == contents)
                }
                #expect(server.volume.paths.count == Self.contents.count + 1, "\(server.volume.paths)")
                #expect(addsUp(progress.values))
                #expect(handles.most == limit)
                await client.close()
            }
        }

        /// A file the server will not open at all is asked for once more, by
        /// itself, and ends the copy.
        @Test func aFileThatIsNeverOpenedEndsTheCopyOfItsFolder() async throws {
            let asked = Tally()
            try await SFTPTestServer.run(script: { request in
                guard case .open(let id, "/file 13.txt", _, _) = request else { return .serve }
                asked.next()
                return .reply([.status(id: id, code: .failure, message: "Bad sector", language: "")])
            }) { server in
                let local = try TemporaryDirectory()
                for (name, contents) in Self.contents {
                    server.volume.addFile(name, contents: contents)
                }
                let client = try await server.connect()
                let sftp = try await client.openSFTP()

                let error = await #expect(throws: SFTPError.self) {
                    try await Hostile.finishing(within: .seconds(8)) {
                        try await sftp.downloadDirectory(remotePath: "/", to: local.file("copy"))
                    }
                }

                #expect(error?.statusCode == .failure)
                #expect(asked.value == 2)
                #expect(await server.waitForRequests { _ in server.volume.openHandleCount == 0 })
                await client.close()
            }
        }

        /// The error is the server's own about the one file, and does not
        /// wait for the files beside it, which are given up on.
        @Test func aFileThatCannotBeReadEndsTheCopyOfItsFolder() async throws {
            let reads = Tally()
            let refusal = Mutex<UInt32?>(nil)
            try await SFTPTestServer.run(script: { request in
                switch request {
                case .open(let id, "/file 13.txt", _, _):
                    refusal.withLock { $0 = id }
                    return .ignore
                case .read:
                    // Refused once the others are being read, which are
                    // never answered.
                    guard reads.next() == 7, let id = refusal.withLock({ $0 }) else { return .ignore }
                    return .reply([.status(id: id, code: .permissionDenied, message: "", language: "")])
                default:
                    return .serve
                }
            }) { server in
                let local = try TemporaryDirectory()
                for (name, contents) in Self.contents {
                    server.volume.addFile(name, contents: contents)
                }
                let client = try await server.connect()
                let sftp = try await client.openSFTP()
                let copy = local.file("copy")

                let error = await #expect(throws: SFTPError.self) {
                    try await Hostile.finishing(within: .seconds(8)) {
                        try await sftp.downloadDirectory(remotePath: "/", to: copy)
                    }
                }

                #expect(error?.statusCode == .permissionDenied)
                #expect(try Hostile.names(in: copy).isEmpty)
                #expect(await server.waitForRequests { _ in server.volume.openHandleCount == 0 })
                await client.close()
            }
        }
    }
}

#endif
