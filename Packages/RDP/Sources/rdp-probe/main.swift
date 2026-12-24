import Foundation
import RDP
import RDPTools

// rdp-probe host port credentials-file [seconds] [picture.png] [width height scale]
//
// The credentials file has `username=` and `password=` lines, so the
// password is not on the command line. Every certificate is accepted and its
// size printed: this is for trying a server, not for trusting one.

/// Unbuffered, so nothing is lost when a run is cut short.
@Sendable func say(_ line: String) {
    FileHandle.standardOutput.write(Data((line + "\n").utf8))
}

let arguments = CommandLine.arguments

// rdp-probe --compare dir: decodes bitmaps dumped with RDP_DUMP_DIR and
// compares them with `.ref` files a reference decoder wrote beside them.
if arguments.count == 3, arguments[1] == "--compare" {
    let directory = URL(fileURLWithPath: arguments[2])
    let files = try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0.hasSuffix(".bin") }.sorted()
    var compared = 0, differing = 0
    for name in files {
        let raw = try Data(contentsOf: directory.appendingPathComponent(name))
        let reference = try? Data(contentsOf: directory.appendingPathComponent(name + ".ref"))
        guard let reference else { continue }
        func field(_ i: Int) -> Int { Int(raw.withUnsafeBytes { $0.load(fromByteOffset: i * 4, as: UInt32.self) }) }
        let (width, height, bitsPerPixel) = (field(0), field(1), field(2))
        let mine = bitsPerPixel == 32
            ? try PlanarDebug.decode(raw.dropFirst(20), width: width, height: height)
            : try InterleavedDebug.decode(raw.dropFirst(20), width: width, height: height, bitsPerPixel: bitsPerPixel)
        compared += 1
        var worst = 0, count = 0, first: (Int, Int, [UInt8], [UInt8])?
        for i in 0..<(width * height) {
            for c in 0..<3 {
                let d = abs(Int(mine[i * 4 + c]) - Int(reference[i * 4 + c]))
                if d > 0 {
                    count += 1
                    worst = max(worst, d)
                    if first == nil { first = (i % width, i / width, Array(mine[(i*4)..<(i*4+4)]), Array(reference[(i*4)..<(i*4+4)])) }
                }
            }
        }
        if count > 0 {
            differing += 1
            if differing <= 8 {
                say("\(name) \(width)x\(height) header 0x\(String(raw[20], radix: 16)): \(count) values differ, worst \(worst), first at \(first!)")
            }
        }
    }
    say("compared \(compared), differing \(differing)")
    exit(0)
}

guard arguments.count >= 4 else {
    say("usage: rdp-probe host port credentials-file [seconds] [picture.png] [width height scale]")
    exit(2)
}
let host = arguments[1]
let port = Int(arguments[2]) ?? 3389
var credentials: [String: String] = [:]
for line in (try String(contentsOfFile: arguments[3], encoding: .utf8)).split(separator: "\n") {
    guard !line.hasPrefix("#"), let equals = line.firstIndex(of: "=") else { continue }
    credentials[String(line[..<equals])] = String(line[line.index(after: equals)...])
}
let seconds = arguments.count > 4 ? Double(arguments[4]) ?? 5 : 5
let picturePath = arguments.count > 5 ? arguments[5] : nil
var width = 1600, height = 900, scale = 100
if arguments.count > 8 {
    width = Int(arguments[6]) ?? width
    height = Int(arguments[7]) ?? height
    scale = Int(arguments[8]) ?? scale
}

let started = Date()
@Sendable func stamp() -> String { String(format: "%7.3f", Date().timeIntervalSince(started)) }

var configuration = RDPConfiguration(
    host: host, username: credentials["username"] ?? "", password: credentials["password"] ?? "",
    clientName: "rdp-probe", desktopWidth: width, desktopHeight: height,
    desktopScaleFactor: scale, deviceScaleFactor: RDPConfiguration.deviceScaleFactor(forPercent: scale))
configuration.clipboard = true
// RDP_EXPERIENCE="wallpaper=0,drag=0,animations=0,styles=0,smoothing=0,composition=0"
for setting in (ProcessInfo.processInfo.environment["RDP_EXPERIENCE"] ?? "").split(separator: ",") {
    let parts = setting.split(separator: "=")
    guard parts.count == 2 else { continue }
    let on = parts[1] != "0"
    switch parts[0] {
    case "wallpaper": configuration.experience.wallpaper = on
    case "drag": configuration.experience.windowContentsWhileDragging = on
    case "animations": configuration.experience.animations = on
    case "styles": configuration.experience.visualStyles = on
    case "smoothing": configuration.experience.fontSmoothing = on
    case "composition": configuration.experience.desktopComposition = on
    default: say("unknown experience setting \(parts[0])")
    }
}
let devices = RDPDevices.fromEnvironment(ProcessInfo.processInfo.environment)
let client = RDPClient(configuration: configuration, devices: devices, dial: {
    let stream = try await SocketByteStream.connect(host: host, port: port)
    say("\(stamp()) connected to \(host):\(port)")
    return stream
}) { certificate in
    say("\(stamp()) certificate: \(certificate.chain.count) in the chain, \(certificate.chain.first?.count ?? 0) bytes")
    return true
}

if ProcessInfo.processInfo.environment["RDP_LOG"] == "1" {
    await client.setLog { say("\(stamp())   \($0)") }
}

if let dumpDirectory = ProcessInfo.processInfo.environment["RDP_DUMP_DIR"] {
    let counter = Counter()
    let environment = ProcessInfo.processInfo.environment
    let smallest = Int(environment["RDP_DUMP_MIN"] ?? "") ?? 0
    let largest = Int(environment["RDP_DUMP_MAX"] ?? "") ?? Int.max
    await client.setBitmapTap { width, height, bpp, compressed, data in
        guard (smallest...largest).contains(data.count) else { return }
        let index = counter.next()
        guard index < 400 else { return }
        var header = Data()
        for value in [UInt32(width), UInt32(height), UInt32(bpp), compressed ? 1 : 0, UInt32(data.count)] {
            withUnsafeBytes(of: value.littleEndian) { header.append(contentsOf: $0) }
        }
        try? (header + data).write(to: URL(fileURLWithPath: "\(dumpDirectory)/bitmap-\(index).bin"))
    }
}

let watcher = Task {
    var pictures = 0
    var pixels = 0
    var pointers = 0
    for await event in client.events {
        switch event {
        case .phase(let phase):
            say("\(stamp()) phase: \(phase)")
        case .desktop(let w, let h):
            say("\(stamp()) desktop \(w)x\(h)")
        case .picture:
            let updates = await client.takeUpdates()
            pictures += 1
            pixels += updates.reduce(0) { $0 + $1.0.width * $1.0.height }
            if pictures <= 3 || pictures % 50 == 0 {
                say("\(stamp()) picture #\(pictures): \(updates.count) rects, \(pixels) pixels so far")
            }
        case .pointer(let update):
            pointers += 1
            if pointers <= 3 {
                switch update {
                case .shape(let p, let index): say("\(stamp()) pointer \(p.width)x\(p.height) hot \(p.hotspotX),\(p.hotspotY) cache \(index)")
                default: say("\(stamp()) pointer \(update)")
                }
            }
        case .clipboardText(let text):
            say("\(stamp()) server clipboard: \(text.prefix(60).debugDescription)")
        case .bell:
            say("\(stamp()) bell")
        case .folderNotShared(let folder, let problem):
            say("\(stamp()) folder \(folder.name) is not shared: \(problem)")
        case .ended(let error):
            say("\(stamp()) ended: \(error.map { "\($0)" } ?? "by the client")")
        }
    }
}

do {
    try await client.connect()
    say("\(stamp()) active; server name \(await client.serverName ?? "?")")
} catch {
    say("\(stamp()) failed: \(error)")
    exit(1)
}

// RDP_SCRIPT="wait 2; key super+r; type notepad; key return; type Hello"
if let script = ProcessInfo.processInfo.environment["RDP_SCRIPT"] {
    let names: [String: UInt32] = [
        "super": 0xFFEB, "ctrl": 0xFFE3, "alt": 0xFFE9, "shift": 0xFFE1, "return": 0xFF0D,
        "tab": 0xFF09, "escape": 0xFF1B, "backspace": 0xFF08, "f4": 0xFFC1, "up": 0xFF52,
        "down": 0xFF54, "left": 0xFF51, "right": 0xFF53, "delete": 0xFFFF,
    ]
    func keysym(_ name: String) -> UInt32 {
        if let named = names[name] { return named }
        let scalar = name.unicodeScalars.first!.value
        return scalar < 0x100 ? scalar : 0x0100_0000 | scalar
    }
    for step in script.split(separator: ";").map({ $0.trimmingCharacters(in: .whitespaces) }) {
        let parts = step.split(separator: " ", maxSplits: 1).map(String.init)
        guard let command = parts.first else { continue }
        let argument = parts.count > 1 ? parts[1] : ""
        switch command {
        case "wait":
            try await Task.sleep(for: .seconds(Double(argument) ?? 1))
        case "key":
            let keys = argument.split(separator: "+").map { keysym(String($0)) }
            for key in keys { try await client.key(key, down: true) }
            for key in keys.reversed() { try await client.key(key, down: false) }
            try await Task.sleep(for: .milliseconds(150))
        case "tap":
            // Pressed and let go in one call, as the app's input queue sends it.
            let keys = argument.split(separator: "+").map { keysym(String($0)) }
            try await client.send(
                keys.map { .key(keysym: $0, down: true, macKeyCode: nil) }
                    + keys.reversed().map { .key(keysym: $0, down: false, macKeyCode: nil) })
        case "type", "slowtype":
            for scalar in argument.unicodeScalars {
                let key = scalar.value < 0x100 ? scalar.value : 0x0100_0000 | scalar.value
                try await client.key(key, down: true)
                try await client.key(key, down: false)
                if command == "slowtype" { try await Task.sleep(for: .milliseconds(40)) }
            }
        case "shifttype":
            // As a keyboard types with Shift: Shift down, the key, Shift up
            // before the key is let go, 60 ms between characters.
            for scalar in argument.unicodeScalars {
                let key = scalar.value < 0x100 ? scalar.value : 0x0100_0000 | scalar.value
                let shifted = "~!@#$%^&*()_+{}|:\"<>?ABCDEFGHIJKLMNOPQRSTUVWXYZ".unicodeScalars.contains(scalar)
                if shifted { try await client.key(0xFFE1, down: true) }
                try await client.key(key, down: true)
                if shifted { try await client.key(0xFFE1, down: false) }
                try await client.key(key, down: false)
                try await Task.sleep(for: .milliseconds(60))
            }
        case "click":
            let xy = argument.split(separator: ",").compactMap { Int($0) }
            try await client.pointer(buttonMask: 0, x: xy[0], y: xy[1])
            try await client.pointer(buttonMask: 1, x: xy[0], y: xy[1])
            try await client.pointer(buttonMask: 0, x: xy[0], y: xy[1])
        case "clipboard":
            try await client.setClipboard(text: argument)
        case "share":
            // In place of the folders shared so far.
            await client.share(RDPDevices.folders(argument))
        case "resize":
            let wh = argument.split(separator: "x").compactMap { Int($0) }
            try await client.requestDesktopSize(width: wh[0], height: wh[1], scalePercent: wh.count > 2 ? wh[2] : 100)
        default:
            say("unknown step \(step)")
        }
        say("\(stamp()) did \(step)")
    }
}

try await Task.sleep(for: .seconds(seconds))
if let picturePath, let snapshot = await client.snapshot() {
    try PNG.encode(bgra: snapshot.bgra, width: snapshot.width, height: snapshot.height)
        .write(to: URL(fileURLWithPath: picturePath))
    say("\(stamp()) saved \(snapshot.width)x\(snapshot.height) to \(picturePath)")
}
say("\(stamp()) statistics: \(await client.statistics)")
await client.disconnect()
_ = await watcher.result

final class Counter: @unchecked Sendable {
    private var value = 0
    private let lock = NSLock()
    func next() -> Int { lock.lock(); defer { value += 1; lock.unlock() }; return value }
}
