import CGtk
import Foundation

// What Swift needs to talk to GLib: closures as signal handlers, and a way
// back onto GTK's thread, which owns every widget.

/// A Swift closure, kept alive for as long as GLib holds on to it.
final class Closure<Arguments, Result>: @unchecked Sendable {
    let body: (Arguments) -> Result
    init(_ body: @escaping (Arguments) -> Result) { self.body = body }
}

private let releaseHandler: GClosureNotify = { data, _ in
    guard let data else { return }
    Unmanaged<AnyObject>.fromOpaque(data).release()
}

@discardableResult
private func connect<Trampoline>(
    _ instance: UnsafeMutableRawPointer, _ signal: String, _ trampoline: Trampoline, _ box: AnyObject
) -> gulong {
    g_signal_connect_data(
        instance, signal, unsafeBitCast(trampoline, to: GCallback.self),
        Unmanaged.passRetained(box).toOpaque(), releaseHandler, GConnectFlags(rawValue: 0))
}

private func box<Arguments, Result>(_ data: gpointer?) -> Closure<Arguments, Result> {
    Unmanaged<Closure<Arguments, Result>>.fromOpaque(data!).takeUnretainedValue()
}

/// A raw pointer to any GObject, for the functions that take one.
func object<T>(_ pointer: UnsafeMutablePointer<T>) -> UnsafeMutableRawPointer {
    UnsafeMutableRawPointer(pointer)
}

enum Signal {
    /// `void (*)(GObject *, gpointer)`: clicked, activate, changed. Returns
    /// the handler's number, for `g_signal_handler_disconnect`.
    @discardableResult
    static func plain(_ instance: UnsafeMutableRawPointer, _ name: String, _ action: @escaping () -> Void) -> gulong {
        let trampoline: @convention(c) (gpointer?, gpointer?) -> Void = { _, data in
            (box(data) as Closure<Void, Void>).body(())
        }
        return connect(instance, name, trampoline, Closure<Void, Void> { _ in action() })
    }

    /// `gboolean (*)(GObject *, gpointer)`: close-request.
    static func returning(_ instance: UnsafeMutableRawPointer, _ name: String, _ action: @escaping () -> Bool) {
        let trampoline: @convention(c) (gpointer?, gpointer?) -> gboolean = { _, data in
            (box(data) as Closure<Void, Bool>).body(()) ? 1 : 0
        }
        connect(instance, name, trampoline, Closure<Void, Bool> { _ in action() })
    }

    /// GtkEventControllerKey's key-pressed and key-released: keyval,
    /// hardware keycode and modifiers. Returns whether the key was used.
    static func key(
        _ instance: UnsafeMutableRawPointer, _ name: String,
        _ action: @escaping (_ keyval: UInt32, _ keycode: UInt32) -> Bool
    ) {
        let trampoline: @convention(c) (gpointer?, guint, guint, GdkModifierType, gpointer?) -> gboolean = {
            _, keyval, keycode, _, data in
            (box(data) as Closure<(UInt32, UInt32), Bool>).body((keyval, keycode)) ? 1 : 0
        }
        connect(instance, name, trampoline, Closure<(UInt32, UInt32), Bool> { action($0.0, $0.1) })
    }

    /// GtkEventControllerMotion's motion and enter: where the pointer is.
    static func point(_ instance: UnsafeMutableRawPointer, _ name: String, _ action: @escaping (Double, Double) -> Void) {
        let trampoline: @convention(c) (gpointer?, Double, Double, gpointer?) -> Void = { _, x, y, data in
            (box(data) as Closure<(Double, Double), Void>).body((x, y))
        }
        connect(instance, name, trampoline, Closure<(Double, Double), Void> { action($0.0, $0.1) })
    }

    /// GtkGestureClick's pressed and released: presses so far, and where.
    static func click(_ instance: UnsafeMutableRawPointer, _ name: String, _ action: @escaping (Double, Double) -> Void) {
        let trampoline: @convention(c) (gpointer?, gint, Double, Double, gpointer?) -> Void = { _, _, x, y, data in
            (box(data) as Closure<(Double, Double), Void>).body((x, y))
        }
        connect(instance, name, trampoline, Closure<(Double, Double), Void> { action($0.0, $0.1) })
    }

    /// GtkEventControllerScroll's scroll: how far, in steps of a wheel.
    static func scroll(_ instance: UnsafeMutableRawPointer, _ name: String, _ action: @escaping (Double, Double) -> Bool) {
        let trampoline: @convention(c) (gpointer?, Double, Double, gpointer?) -> gboolean = { _, dx, dy, data in
            (box(data) as Closure<(Double, Double), Bool>).body((dx, dy)) ? 1 : 0
        }
        connect(instance, name, trampoline, Closure<(Double, Double), Bool> { action($0.0, $0.1) })
    }

    /// GtkDrawingArea's resize: its new size.
    static func size(_ instance: UnsafeMutableRawPointer, _ name: String, _ action: @escaping (Int, Int) -> Void) {
        let trampoline: @convention(c) (gpointer?, gint, gint, gpointer?) -> Void = { _, width, height, data in
            (box(data) as Closure<(Int, Int), Void>).body((Int(width), Int(height)))
        }
        connect(instance, name, trampoline, Closure<(Int, Int), Void> { action($0.0, $0.1) })
    }
}

/// Runs `body` on GTK's thread at its next quiet moment.
func onGtk(_ body: @escaping @Sendable () -> Void) {
    let data = Unmanaged.passRetained(Closure<Void, Void> { _ in body() }).toOpaque()
    g_idle_add_full(0, { data in
        Unmanaged<Closure<Void, Void>>.fromOpaque(data!).takeRetainedValue().body(())
        return 0
    }, data, nil)
}

/// Runs `body` on GTK's thread after `milliseconds`.
@discardableResult
func after(milliseconds: UInt32, _ body: @escaping () -> Void) -> guint {
    let data = Unmanaged.passRetained(Closure<Void, Void> { _ in body() }).toOpaque()
    return g_timeout_add_full(0, milliseconds, { data in
        Unmanaged<Closure<Void, Void>>.fromOpaque(data!).takeRetainedValue().body(())
        return 0
    }, data, nil)
}

/// The text of an editable widget.
func text(of widget: UnsafeMutablePointer<GtkWidget>) -> String {
    String(cString: gtk_editable_get_text(cgtk_editable(object(widget))))
}
