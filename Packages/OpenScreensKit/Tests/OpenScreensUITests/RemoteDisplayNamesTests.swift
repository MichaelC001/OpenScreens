import CoreGraphics
import Testing
@testable import OpenScreensUI
import rootshellVNC

@Suite("What a Mac's displays are called")
struct RemoteDisplayNamesTests {

    private func display(_ id: UInt32, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> VNCRemoteDisplay {
        VNCRemoteDisplay(id: id, frame: CGRect(x: x, y: y, width: width, height: height))
    }

    @Test func theFirstListedIsTheMainDisplay() {
        #expect(RemoteDisplayNames.names(for: [display(2, 0, 0, 3440, 1440)]) == [2: "Main Display"])
    }

    @Test func anotherDisplayBelowIsTheBottomDisplay() {
        // A MacBook's display, the main one, above an external one.
        let names = RemoteDisplayNames.names(for: [
            display(1, 500, 0, 1512, 982),
            display(3, 0, 982, 2560, 1440),
        ])
        #expect(names == [1: "Main Display", 3: "Bottom Display"])
    }

    @Test func anotherDisplayAboveIsTheTopDisplay() {
        let names = RemoteDisplayNames.names(for: [
            display(3, 0, 982, 2560, 1440),
            display(1, 500, 0, 1512, 982),
        ])
        #expect(names == [3: "Main Display", 1: "Top Display"])
    }

    /// As a Mac with a display added on the left announced them.
    @Test func anotherDisplayBesideIsTheLeftOrRightDisplay() {
        #expect(RemoteDisplayNames.names(for: [
            display(2, 1920, 0, 3440, 1440),
            display(99, 0, 0, 1920, 1080),
        ]) == [2: "Main Display", 99: "Left Display"])
        #expect(RemoteDisplayNames.names(for: [
            display(2, 0, 0, 3440, 1440),
            display(99, 3440, 200, 1920, 1080),
        ]) == [2: "Main Display", 99: "Right Display"])
    }

    @Test func aDisplayThatOverlapsIsNumbered() {
        // Mirrored, or placed so that it is neither beside nor above.
        let names = RemoteDisplayNames.names(for: [
            display(1, 0, 0, 1920, 1080),
            display(2, 1000, 500, 1920, 1080),
        ])
        #expect(names == [1: "Main Display", 2: "Display 2"])
    }

    @Test func threeDisplaysAreNumberedInTheOrderListed() {
        let names = RemoteDisplayNames.names(for: [
            display(7, 1920, 0, 1920, 1080),
            display(4, 0, 0, 1920, 1080),
            display(9, 3840, 0, 1920, 1080),
        ])
        #expect(names == [7: "Main Display", 4: "Display 2", 9: "Display 3"])
    }
}
