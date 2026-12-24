import CGtk
import Foundation
import RDP
import RDPTools

/// A session with a Windows PC over Remote Desktop, in a window of its own.
///
/// The desktop is made the size of the window, in the screen's pixels, and
/// again whenever the window changes size; until the PC has done that, the
/// picture is scaled to fit. Everything here that touches a widget runs on
/// GTK's thread; the RDP client is an actor and runs wherever it likes.
final class RemoteDesktopWindow: @unchecked Sendable {
    private let window: UnsafeMutablePointer<GtkWidget>
    private let area: UnsafeMutablePointer<GtkWidget>
    private let status: UnsafeMutablePointer<GtkWidget>
    private let address: Address
    private let computer: Settings.Computer
    private let password: String
    private var client: RDPClient?
    private var input: AsyncStream<[RDPClient.Input]>.Continuation?

    // On GTK's thread only.
    private var pixels: UnsafeMutablePointer<UInt8>?
    private var surface: OpaquePointer?
    private var desktop = (width: 0, height: 0)
    private var buttonMask: UInt8 = 0
    /// The keysym each key that is down went down as, by hardware keycode.
    private var pressedKeys: [UInt32: UInt32] = [:]
    private var cursors: [Int: OpaquePointer] = [:]
    /// The handler that follows the clipboard, which outlives the window.
    private var clipboardHandler: (clipboard: UnsafeMutableRawPointer, number: gulong)?
    private var resizeGeneration = 0
    private var started = false
    private var ended = false
    private var closed = false

    init(application: UnsafeMutablePointer<GtkApplication>, address: Address, computer: Settings.Computer, password: String) {
        self.address = address
        self.computer = computer
        self.password = password

        window = gtk_application_window_new(application)
        gtk_window_set_title(cgtk_window(object(window)), "\(address.host) — OpenScreens")
        gtk_window_set_default_size(cgtk_window(object(window)), 1280, 800)

        let overlay = gtk_overlay_new()!
        area = gtk_drawing_area_new()
        gtk_widget_set_hexpand(area, 1)
        gtk_widget_set_vexpand(area, 1)
        gtk_widget_set_focusable(area, 1)
        gtk_overlay_set_child(cgtk_overlay(object(overlay)), area)

        status = gtk_label_new("Connecting…")
        gtk_label_set_wrap(cgtk_label(object(status)), 1)
        gtk_label_set_max_width_chars(cgtk_label(object(status)), 60)
        gtk_widget_set_halign(status, GTK_ALIGN_CENTER)
        gtk_widget_set_valign(status, GTK_ALIGN_CENTER)
        gtk_widget_add_css_class(status, "osd")
        gtk_widget_add_css_class(status, "title-3")
        gtk_widget_set_margin_start(status, 24)
        gtk_widget_set_margin_end(status, 24)
        gtk_overlay_add_overlay(cgtk_overlay(object(overlay)), status)
        gtk_window_set_child(cgtk_window(object(window)), overlay)

        let drawData = Unmanaged.passRetained(Closure<OpaquePointer, Void> { [unowned self] cairo in
            self.draw(cairo)
        }).toOpaque()
        gtk_drawing_area_set_draw_func(cgtk_drawing_area(object(area)), { _, cairo, _, _, data in
            guard let cairo else { return }
            Unmanaged<Closure<OpaquePointer, Void>>.fromOpaque(data!).takeUnretainedValue().body(cairo)
        }, drawData, { data in
            Unmanaged<Closure<OpaquePointer, Void>>.fromOpaque(data!).release()
        })

        Signal.size(object(area), "resize") { [unowned self] width, height in
            self.areaResized(width: width, height: height)
        }
        Signal.returning(object(window), "close-request") { [unowned self] in
            self.close()
            return false
        }
        installInput()
        gtk_window_present(cgtk_window(object(window)))
    }

    // MARK: - Connecting

    /// The window's size is known once it is on screen, and the session is
    /// asked for a desktop of that size from the start.
    private func start(width: Int, height: Int) {
        guard !started else { return }
        started = true
        let (scale, percent) = screenScale()
        let size = RDPConfiguration.usableSize(width: Int(Double(width) * scale), height: Int(Double(height) * scale))
        let configuration = RDPConfiguration(
            host: address.host,
            username: computer.username,
            password: password,
            clientName: Self.clientName,
            desktopWidth: size.width,
            desktopHeight: size.height,
            desktopScaleFactor: percent,
            deviceScaleFactor: RDPConfiguration.deviceScaleFactor(forPercent: percent),
            clipboard: computer.sharesClipboard)
        let host = address.host
        let port = address.port
        let client = RDPClient(
            configuration: configuration,
            devices: RDPDevices(
                player: computer.playsSound ? Loudspeaker() : nil,
                microphone: computer.sharesMicrophone ? Microphone() : nil,
                folders: computer.folders.map { RDPFolder(name: $0.name, path: $0.path, isReadOnly: $0.isReadOnly) }),
            dial: { try await SocketByteStream.connect(host: host, port: port) },
            trust: { [weak self] certificate in await self?.vouch(for: certificate) ?? false })
        self.client = client
        if ProcessInfo.processInfo.environment["OPENSCREENS_RDP_LOG"] == "1" {
            Task { await client.setLog { FileHandle.standardError.write(Data("[rdp] \($0)\n".utf8)) } }
        }

        let (stream, continuation) = AsyncStream.makeStream(of: [RDPClient.Input].self)
        input = continuation
        Task {
            for await batch in stream {
                try? await client.send(batch)
            }
        }
        Task { [weak self] in
            for await event in client.events {
                guard let self else { return }
                switch event {
                case .phase(let phase):
                    whileOpen { self.showStatus(Messages.phase(phase)) }
                case .desktop(let width, let height):
                    whileOpen { self.makeDesktop(width: width, height: height) }
                case .picture:
                    let updates = await client.takeUpdates()
                    whileOpen { self.apply(updates) }
                case .pointer(let update):
                    whileOpen { self.setPointer(update) }
                case .clipboardText(let text):
                    whileOpen { self.setLocalClipboard(text) }
                case .bell:
                    whileOpen { gtk_widget_error_bell(self.area) }
                case .folderNotShared(let folder, let problem):
                    whileOpen {
                        Dialog.tell(
                            on: self.window, message: "The PC does not have “\(folder.name)”",
                            detail: Messages.describe(problem))
                    }
                case .ended(let error):
                    whileOpen { self.end(error) }
                    return
                }
            }
        }
        Task { [weak self] in
            do {
                try await client.connect()
            } catch {
                guard let self else { return }
                whileOpen { self.end(error) }
            }
        }
    }

    /// Runs `body` on GTK's thread, unless the window has been closed by then:
    /// its widgets are gone with it, and what the PC sent may still be waiting
    /// for its turn.
    private func whileOpen(_ body: @escaping @Sendable () -> Void) {
        onGtk { if !self.closed { body() } }
    }

    /// The screen's scale, and the same in percent for Windows: 1.5 and 150
    /// on a screen at 150%.
    private func screenScale() -> (Double, Int) {
        var scale = Double(gtk_widget_get_scale_factor(area))
        if let native = gtk_widget_get_native(area), let surface = gtk_native_get_surface(native) {
            scale = gdk_surface_get_scale(surface)
        }
        scale = max(1, scale)
        return (scale, Int((scale * 100).rounded()))
    }

    private static var clientName: String {
        let name = ProcessInfo.processInfo.hostName.split(separator: ".").first.map(String.init) ?? "OpenScreens"
        return String(name.prefix(15))
    }

    // MARK: - The certificate

    /// A certificate nobody vouched for is shown the first time, as an SSH
    /// key is, and remembered; a different one later is asked about again.
    private func vouch(for certificate: RDPServerCertificate) async -> Bool {
        guard let leaf = certificate.chain.first else { return false }
        let fingerprint = Self.sha256(leaf)
        let key = "\(address.host.lowercased()):\(address.port)"
        let known = Store.load().knownHosts[key]
        if known == fingerprint { return true }
        let answer = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            onGtk {
                guard !self.closed else { return continuation.resume(returning: false) }
                self.ask(fingerprint: fingerprint, changed: known != nil) { continuation.resume(returning: $0) }
            }
        }
        if answer {
            var settings = Store.load()
            settings.knownHosts[key] = fingerprint
            Store.save(settings)
        }
        return answer
    }

    private func ask(fingerprint: String, changed: Bool, answer: @escaping (Bool) -> Void) {
        let pairs = stride(from: 0, to: fingerprint.count, by: 2).map {
            let start = fingerprint.index(fingerprint.startIndex, offsetBy: $0)
            return String(fingerprint[start..<fingerprint.index(start, offsetBy: 2)]).uppercased()
        }
        let lines = stride(from: 0, to: pairs.count, by: 16).map { pairs[$0..<min($0 + 16, pairs.count)].joined(separator: ":") }
        let message = changed ? "The certificate of \(address.host) has changed" : "Is this the computer you meant?"
        let detail = (changed
            ? "It is not the one this computer presented before. If nobody changed it, someone may be in the way.\n\n"
            : "OpenScreens has not met \(address.host) before. Compare its certificate's SHA-256 fingerprint with the one the computer shows:\n\n")
            + lines.joined(separator: "\n")
        Dialog.choose(on: window, message: message, detail: detail, buttons: ["Cancel", "Connect"]) { choice in
            answer(choice == 1)
        }
    }

    private static func sha256(_ data: Data) -> String {
        data.withUnsafeBytes { buffer in
            let checksum = g_compute_checksum_for_data(
                G_CHECKSUM_SHA256, buffer.bindMemory(to: guchar.self).baseAddress, gsize(buffer.count))!
            defer { g_free(checksum) }
            return String(cString: checksum)
        }
    }

    // MARK: - The picture

    private func makeDesktop(width: Int, height: Int) {
        freePicture()
        let count = width * height * 4
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: count)
        buffer.initialize(repeating: 0, count: count)
        pixels = buffer
        desktop = (width, height)
        // BGRA in memory is what Cairo calls RGB24 on a little-endian machine.
        surface = cairo_image_surface_create_for_data(buffer, CAIRO_FORMAT_RGB24, Int32(width), Int32(height), Int32(width * 4))
        gtk_widget_set_visible(status, 0)
        gtk_widget_grab_focus(area)
        gtk_widget_queue_draw(area)
    }

    /// Cairo's surface goes first, as it reads the pixels.
    private func freePicture() {
        if let surface { cairo_surface_destroy(surface) }
        surface = nil
        pixels?.deallocate()
        pixels = nil
    }

    private func apply(_ updates: [(RDPRect, Data)]) {
        guard let pixels, let surface, !updates.isEmpty else { return }
        cairo_surface_flush(surface)
        for (rect, data) in updates {
            guard rect.x >= 0, rect.y >= 0, rect.x + rect.width <= desktop.width,
                  rect.y + rect.height <= desktop.height, data.count >= rect.width * rect.height * 4 else { continue }
            data.withUnsafeBytes { source in
                let rowBytes = rect.width * 4
                for row in 0..<rect.height {
                    let target = pixels + ((rect.y + row) * desktop.width + rect.x) * 4
                    target.update(from: source.baseAddress!.assumingMemoryBound(to: UInt8.self) + row * rowBytes, count: rowBytes)
                }
            }
            cairo_surface_mark_dirty_rectangle(surface, Int32(rect.x), Int32(rect.y), Int32(rect.width), Int32(rect.height))
        }
        gtk_widget_queue_draw(area)
    }

    /// Where the desktop is drawn in the area, in the area's points.
    private func placement() -> (x: Double, y: Double, scale: Double)? {
        guard desktop.width > 0 else { return nil }
        let width = Double(gtk_widget_get_width(area))
        let height = Double(gtk_widget_get_height(area))
        let scale = min(width / Double(desktop.width), height / Double(desktop.height))
        return ((width - Double(desktop.width) * scale) / 2, (height - Double(desktop.height) * scale) / 2, scale)
    }

    private func draw(_ cairo: OpaquePointer) {
        cairo_set_source_rgb(cairo, 0.08, 0.08, 0.09)
        cairo_paint(cairo)
        guard let surface, let place = placement() else { return }
        cairo_translate(cairo, place.x, place.y)
        cairo_scale(cairo, place.scale, place.scale)
        cairo_set_source_surface(cairo, surface, 0, 0)
        cairo_pattern_set_filter(cairo_get_source(cairo), place.scale < 0.999 ? CAIRO_FILTER_GOOD : CAIRO_FILTER_NEAREST)
        cairo_paint(cairo)
    }

    private func areaResized(width: Int, height: Int) {
        guard width > 0, height > 0 else { return }
        guard started else {
            start(width: width, height: height)
            return
        }
        // Ask for a desktop of the new size once the window has stopped
        // changing for a moment.
        resizeGeneration += 1
        let generation = resizeGeneration
        after(milliseconds: 400) { [weak self] in
            guard let self, generation == self.resizeGeneration, !self.ended, let client = self.client else { return }
            let (scale, percent) = self.screenScale()
            let size = RDPConfiguration.usableSize(width: Int(Double(width) * scale), height: Int(Double(height) * scale))
            guard size.width != self.desktop.width || size.height != self.desktop.height else { return }
            Task {
                guard await client.canResizeDesktop else { return }
                try? await client.requestDesktopSize(width: size.width, height: size.height, scalePercent: percent)
            }
        }
    }

    // MARK: - The pointer

    private func setPointer(_ update: RDPPointerUpdate) {
        switch update {
        case .shape(let pointer, let index):
            guard let cursor = Self.cursor(pointer) else { return }
            if let old = cursors[index] { g_object_unref(UnsafeMutableRawPointer(old)) }
            cursors[index] = cursor
            gtk_widget_set_cursor(area, cursor)
        case .cached(let index):
            if let cursor = cursors[index] { gtk_widget_set_cursor(area, cursor) }
        case .hidden:
            gtk_widget_set_cursor_from_name(area, "none")
        case .systemDefault:
            gtk_widget_set_cursor(area, nil)
        }
    }

    private static func cursor(_ pointer: RDPPointer) -> OpaquePointer? {
        guard pointer.width > 0, pointer.height > 0, pointer.bgra.count >= pointer.width * pointer.height * 4 else { return nil }
        let bytes = pointer.bgra.withUnsafeBytes { g_bytes_new($0.baseAddress, gsize($0.count)) }
        guard let texture = gdk_memory_texture_new(
            Int32(pointer.width), Int32(pointer.height), GDK_MEMORY_B8G8R8A8, bytes, gsize(pointer.width * 4)) else { return nil }
        g_bytes_unref(bytes)
        let cursor = gdk_cursor_new_from_texture(texture, Int32(pointer.hotspotX), Int32(pointer.hotspotY), nil)
        g_object_unref(UnsafeMutableRawPointer(texture))
        return cursor
    }

    // MARK: - Input

    private func installInput() {
        let keys = gtk_event_controller_key_new()!
        gtk_event_controller_set_propagation_phase(keys, GTK_PHASE_CAPTURE)
        // GTK names a released key by what it would type at that moment, so
        // a ")" let go of after Shift comes back as "0". A key is released
        // as what it was pressed as.
        Signal.key(UnsafeMutableRawPointer(keys), "key-pressed") { [unowned self] keyval, keycode in
            let keysym = self.pressedKeys[keycode] ?? Keys.keysym(keyval)
            self.pressedKeys[keycode] = keysym
            self.send(.key(keysym: keysym, down: true, macKeyCode: Keys.macKeyCode(gtkKeycode: keycode)))
            return self.desktop.width > 0
        }
        Signal.key(UnsafeMutableRawPointer(keys), "key-released") { [unowned self] keyval, keycode in
            let keysym = self.pressedKeys.removeValue(forKey: keycode) ?? Keys.keysym(keyval)
            self.send(.key(keysym: keysym, down: false, macKeyCode: Keys.macKeyCode(gtkKeycode: keycode)))
            return self.desktop.width > 0
        }
        gtk_widget_add_controller(window, keys)

        let motion = gtk_event_controller_motion_new()!
        Signal.point(UnsafeMutableRawPointer(motion), "motion") { [unowned self] x, y in
            self.pointerMoved(x: x, y: y)
        }
        gtk_widget_add_controller(area, motion)

        let click = gtk_gesture_click_new()!
        gtk_gesture_single_set_button(cgtk_gesture_single(UnsafeMutableRawPointer(click)), 0)
        Signal.click(UnsafeMutableRawPointer(click), "pressed") { [unowned self] x, y in
            gtk_widget_grab_focus(self.area)
            self.button(Self.currentButton(click), down: true, x: x, y: y)
        }
        Signal.click(UnsafeMutableRawPointer(click), "released") { [unowned self] x, y in
            self.button(Self.currentButton(click), down: false, x: x, y: y)
        }
        gtk_widget_add_controller(area, click)

        let scroll = gtk_event_controller_scroll_new(GTK_EVENT_CONTROLLER_SCROLL_BOTH_AXES)!
        Signal.scroll(UnsafeMutableRawPointer(scroll), "scroll") { [unowned self] dx, dy in
            self.wheel(dx: dx, dy: dy)
            return true
        }
        gtk_widget_add_controller(area, scroll)

        let focus = gtk_event_controller_focus_new()!
        Signal.plain(UnsafeMutableRawPointer(focus), "leave") { [unowned self] in
            // Keys held when the window lost the keyboard would stay down.
            self.pressedKeys.removeAll()
            if let client = self.client { Task { try? await client.releaseAll() } }
        }
        gtk_widget_add_controller(window, focus)

        if computer.sharesClipboard, let display = gdk_display_get_default() {
            let clipboard = gdk_display_get_clipboard(display)!
            let number = Signal.plain(UnsafeMutableRawPointer(clipboard), "changed") { [unowned self] in
                self.localClipboardChanged(clipboard)
            }
            clipboardHandler = (UnsafeMutableRawPointer(clipboard), number)
        }
    }

    private static func currentButton(_ gesture: OpaquePointer) -> UInt32 {
        gtk_gesture_single_get_current_button(cgtk_gesture_single(UnsafeMutableRawPointer(gesture)))
    }

    private func send(_ event: RDPClient.Input) {
        guard desktop.width > 0, !ended else { return }
        input?.yield([event])
    }

    private func desktopPoint(x: Double, y: Double) -> (Int, Int)? {
        guard let place = placement() else { return nil }
        let px = Int(((x - place.x) / place.scale).rounded(.down))
        let py = Int(((y - place.y) / place.scale).rounded(.down))
        return (min(max(px, 0), desktop.width - 1), min(max(py, 0), desktop.height - 1))
    }

    private func pointerMoved(x: Double, y: Double) {
        guard let (px, py) = desktopPoint(x: x, y: y) else { return }
        lastPoint = (px, py)
        send(.pointer(buttonMask: buttonMask, x: px, y: py))
    }

    private func button(_ number: UInt32, down: Bool, x: Double, y: Double) {
        // An RFB button mask: left, middle, right.
        let bit: UInt8 = switch number {
        case 1: 1
        case 2: 2
        case 3: 4
        default: 0
        }
        guard bit != 0, let (px, py) = desktopPoint(x: x, y: y) else { return }
        lastPoint = (px, py)
        if down { buttonMask |= bit } else { buttonMask &= ~bit }
        send(.pointer(buttonMask: buttonMask, x: px, y: py))
    }

    /// GTK counts a wheel's notches as 1 and a touchpad's movement in
    /// fractions of one; Remote Desktop counts a notch as 120, positive away
    /// from the user.
    private func wheel(dx: Double, dy: Double) {
        let vertical = Int((-dy * 120).rounded())
        let horizontal = Int((dx * 120).rounded())
        guard vertical != 0 || horizontal != 0 else { return }
        send(.wheel(vertical: vertical, horizontal: horizontal, x: lastPoint.x, y: lastPoint.y))
    }

    private var lastPoint: (x: Int, y: Int) = (0, 0)

    // MARK: - The clipboard

    private func localClipboardChanged(_ clipboard: OpaquePointer) {
        // What this app put there came from the PC.
        guard gdk_clipboard_is_local(clipboard) == 0, let client else { return }
        let data = Unmanaged.passRetained(Closure<String, Void> { text in
            Task { try? await client.setClipboard(text: text) }
        }).toOpaque()
        gdk_clipboard_read_text_async(clipboard, nil, { source, result, data in
            let handler = Unmanaged<Closure<String, Void>>.fromOpaque(data!).takeRetainedValue()
            guard let text = gdk_clipboard_read_text_finish(OpaquePointer(source), result, nil) else { return }
            defer { g_free(text) }
            handler.body(String(cString: text))
        }, data)
    }

    private func setLocalClipboard(_ text: String) {
        guard computer.sharesClipboard, let display = gdk_display_get_default() else { return }
        gdk_clipboard_set_text(gdk_display_get_clipboard(display), text)
    }

    // MARK: - The end

    private func showStatus(_ text: String) {
        guard !ended else { return }
        gtk_label_set_text(cgtk_label(object(status)), text)
        gtk_widget_set_visible(status, 1)
    }

    private func end(_ error: (any Error)?) {
        guard !ended else { return }
        ended = true
        input?.finish()
        guard let error else { return }
        gtk_label_set_text(cgtk_label(object(status)), Messages.describe(error))
        gtk_widget_set_visible(status, 1)
    }

    private func close() {
        closed = true
        ended = true
        input?.finish()
        if let client { Task { await client.disconnect() } }

        if let (clipboard, number) = clipboardHandler { g_signal_handler_disconnect(clipboard, number) }
        clipboardHandler = nil
        freePicture()
        for cursor in cursors.values { g_object_unref(UnsafeMutableRawPointer(cursor)) }
        cursors.removeAll()
        // The widgets go once this has returned to GTK, and may still call
        // back into this object until then.
        onGtk { App.release(self) }
    }
}
