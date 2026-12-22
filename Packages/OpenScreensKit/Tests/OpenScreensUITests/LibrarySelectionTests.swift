import Foundation
import OpenScreensCore
import Testing
@testable import OpenScreensUI

/// What Return and Delete act on in the library.
struct LibrarySelectionTests {
    private let studio = Computer(name: "Studio", host: "studio.local", tags: ["render"])
    private let server = Computer(name: "Server", host: "server.local", tags: ["render", "ci"])
    private let laptop = Computer(name: "Laptop", host: "laptop.local")

    /// Selected in one section, it was deleted along with what was then
    /// selected in another.
    @Test func aComputerThatIsNotShownIsNotActedOn() {
        let selection: Set = [studio.id, laptop.id]
        #expect(selection.visible(among: [studio, server, laptop]) == selection)
        #expect(selection.visible(among: [server, laptop]) == [laptop.id])
        #expect(selection.visible(among: [server]).isEmpty)
    }

    @Test func aComputerUnderAFoldedTagIsNotShown() throws {
        let all = [studio, server, laptop]
        let selection = Set(all.map(\.id))
        let sections = LibraryTagSection.group(all)
        let render = try #require(sections.first { $0.tag == "render" }).id
        let ci = try #require(sections.first { $0.tag == "ci" }).id
        let untagged = try #require(sections.first { $0.tag == nil }).id

        // Under "ci" as well, the server is still there to be seen.
        #expect(selection.visible(among: all, folded: [render]) == [server.id, laptop.id])
        #expect(selection.visible(among: all, folded: [render, ci]) == [laptop.id])
        #expect(selection.visible(among: all, folded: [untagged]) == [studio.id, server.id])
    }
}
