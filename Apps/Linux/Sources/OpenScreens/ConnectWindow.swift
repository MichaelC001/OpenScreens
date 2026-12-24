import CGtk
import Foundation

/// Keeps the app's windows alive while they are open.
enum App {
    nonisolated(unsafe) static var windows: [AnyObject] = []

    static func keep(_ window: AnyObject) { windows.append(window) }
    static func release(_ window: AnyObject) { windows.removeAll { $0 === window } }
}

/// The window the app opens with: which computer, and who to sign in as.
final class ConnectWindow: @unchecked Sendable {
    private let application: UnsafeMutablePointer<GtkApplication>
    private let window: UnsafeMutablePointer<GtkWidget>
    private let addressEntry: UnsafeMutablePointer<GtkWidget>
    private let userEntry: UnsafeMutablePointer<GtkWidget>
    private let passwordEntry: UnsafeMutablePointer<GtkWidget>
    private let clipboardCheck: UnsafeMutablePointer<GtkWidget>
    private let soundCheck: UnsafeMutablePointer<GtkWidget>
    private let microphoneCheck: UnsafeMutablePointer<GtkWidget>
    /// A row for each of the folders the PC may use.
    private let folderRows: UnsafeMutablePointer<GtkWidget>
    private var folders: [Settings.Folder] = []

    /// What the app asks of the people who use it, under everything else
    /// in the window: a star on the project's page, and to follow who makes
    /// it. The Mac, iPhone and iPad apps ask the same and go to the same
    /// places, which are `AppLinks` there.
    private static func support() -> UnsafeMutablePointer<GtkWidget> {
        let column = gtk_box_new(GTK_ORIENTATION_VERTICAL, 2)!
        gtk_widget_set_margin_top(column, 8)
        gtk_box_append(cgtk_box(object(column)), gtk_separator_new(GTK_ORIENTATION_HORIZONTAL))

        func row(_ words: String, _ links: [(String, String)]) {
            let row = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 0)!
            let label = gtk_label_new(words)!
            gtk_label_set_xalign(cgtk_label(object(label)), 0)
            gtk_widget_set_hexpand(label, 1)
            gtk_box_append(cgtk_box(object(row)), label)
            for (name, address) in links {
                gtk_box_append(cgtk_box(object(row)), gtk_link_button_new_with_label(address, name))
            }
            gtk_box_append(cgtk_box(object(column)), row)
        }
        row("OpenScreens is free and open source.", [
            ("★ Star on GitHub", "https://github.com/burakgon/OpenScreens"),
        ])
        row("Made by Burak Goncu. Follow:", [
            ("GitHub", "https://github.com/burakgon"),
            ("X (Twitter)", "https://x.com/bgnceo"),
            ("LinkedIn", "https://www.linkedin.com/in/burak-g%C3%B6nc%C3%BC-66a01086"),
        ])
        return column
    }

    init(application: UnsafeMutablePointer<GtkApplication>) {
        self.application = application
        window = gtk_application_window_new(application)
        gtk_window_set_title(cgtk_window(object(window)), "OpenScreens")
        gtk_window_set_default_size(cgtk_window(object(window)), 460, -1)
        gtk_window_set_resizable(cgtk_window(object(window)), 0)

        let column = gtk_box_new(GTK_ORIENTATION_VERTICAL, 12)!
        for edge in [gtk_widget_set_margin_top, gtk_widget_set_margin_bottom, gtk_widget_set_margin_start, gtk_widget_set_margin_end] {
            edge(column, 24)
        }

        let title = gtk_label_new("Connect to a Windows PC")!
        gtk_widget_add_css_class(title, "title-2")
        gtk_widget_set_halign(title, GTK_ALIGN_START)
        gtk_box_append(cgtk_box(object(column)), title)

        let caption = gtk_label_new(
            "Over Remote Desktop, built into Windows Pro, Enterprise and Education: nothing to install on the PC. Turn it on there under Settings › System › Remote Desktop.")!
        gtk_label_set_wrap(cgtk_label(object(caption)), 1)
        gtk_label_set_xalign(cgtk_label(object(caption)), 0)
        gtk_widget_add_css_class(caption, "dim-label")
        gtk_box_append(cgtk_box(object(column)), caption)

        let grid = gtk_grid_new()!
        gtk_grid_set_row_spacing(cgtk_grid(object(grid)), 8)
        gtk_grid_set_column_spacing(cgtk_grid(object(grid)), 12)
        addressEntry = gtk_entry_new()
        gtk_entry_set_placeholder_text(cgtk_entry(object(addressEntry)), "Name or address, such as 192.168.1.20")
        userEntry = gtk_entry_new()
        gtk_entry_set_placeholder_text(cgtk_entry(object(userEntry)), "name, DOMAIN\\name or email")
        passwordEntry = gtk_password_entry_new()
        gtk_password_entry_set_show_peek_icon(OpaquePointer(passwordEntry), 1)
        for (row, (label, entry)) in [("Computer", addressEntry), ("User name", userEntry), ("Password", passwordEntry)].enumerated() {
            let name = gtk_label_new(label)!
            gtk_widget_set_halign(name, GTK_ALIGN_END)
            gtk_widget_set_hexpand(entry, 1)
            gtk_grid_attach(cgtk_grid(object(grid)), name, 0, Int32(row), 1, 1)
            gtk_grid_attach(cgtk_grid(object(grid)), entry, 1, Int32(row), 1, 1)
        }
        gtk_box_append(cgtk_box(object(column)), grid)

        clipboardCheck = gtk_check_button_new_with_label("Share the clipboard with the PC")
        soundCheck = gtk_check_button_new_with_label("Play the PC's sound here")
        microphoneCheck = gtk_check_button_new_with_label("Let programs on the PC hear the microphone")
        for check in [clipboardCheck, soundCheck, microphoneCheck] {
            gtk_box_append(cgtk_box(object(column)), check)
        }

        let folderTitle = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 12)!
        let folderCaption = gtk_label_new("Folders the PC has as drives, under This PC")!
        gtk_label_set_xalign(cgtk_label(object(folderCaption)), 0)
        gtk_widget_set_hexpand(folderCaption, 1)
        gtk_box_append(cgtk_box(object(folderTitle)), folderCaption)
        let addButton = gtk_button_new_with_label("Add Folder…")!
        gtk_box_append(cgtk_box(object(folderTitle)), addButton)
        folderRows = gtk_box_new(GTK_ORIENTATION_VERTICAL, 4)
        gtk_box_append(cgtk_box(object(column)), folderTitle)
        gtk_box_append(cgtk_box(object(column)), folderRows)

        let connectButton = gtk_button_new_with_label("Connect")!
        gtk_widget_add_css_class(connectButton, "suggested-action")
        gtk_widget_set_halign(connectButton, GTK_ALIGN_END)
        gtk_box_append(cgtk_box(object(column)), connectButton)
        gtk_box_append(cgtk_box(object(column)), Self.support())
        gtk_window_set_child(cgtk_window(object(window)), column)

        let last = Store.load().computers.first ?? Settings.Computer(address: "", username: "")
        gtk_editable_set_text(cgtk_editable(object(addressEntry)), last.address)
        gtk_editable_set_text(cgtk_editable(object(userEntry)), last.username)
        gtk_check_button_set_active(cgtk_check_button(object(clipboardCheck)), last.sharesClipboard ? 1 : 0)
        gtk_check_button_set_active(cgtk_check_button(object(soundCheck)), last.playsSound ? 1 : 0)
        gtk_check_button_set_active(cgtk_check_button(object(microphoneCheck)), last.sharesMicrophone ? 1 : 0)
        last.folders.forEach(add)

        Signal.plain(object(addButton), "clicked") { [unowned self] in self.chooseFolder() }
        Signal.plain(object(connectButton), "clicked") { [unowned self] in self.connect() }
        Signal.plain(object(passwordEntry), "activate") { [unowned self] in self.connect() }
        Signal.returning(object(window), "close-request") { [unowned self] in
            App.release(self)
            return false
        }
        gtk_window_present(cgtk_window(object(window)))
        gtk_widget_grab_focus(Store.load().computers.isEmpty ? addressEntry : passwordEntry)
    }

    // MARK: - Folders

    private func chooseFolder() {
        let dialog = gtk_file_dialog_new()!
        gtk_file_dialog_set_title(dialog, "Choose a Folder the PC May Use")
        let data = Unmanaged.passRetained(Closure<String, Void> { [weak self] path in
            self?.add(Settings.Folder(path: path))
        }).toOpaque()
        gtk_file_dialog_select_folder(dialog, cgtk_window(object(window)), nil, { source, result, data in
            let handler = Unmanaged<Closure<String, Void>>.fromOpaque(data!).takeRetainedValue()
            guard let file = gtk_file_dialog_select_folder_finish(OpaquePointer(source), result, nil) else { return }
            defer { g_object_unref(UnsafeMutableRawPointer(file)) }
            // One that is not on this computer has no path.
            guard let path = g_file_get_path(file) else { return }
            defer { g_free(path) }
            handler.body(String(cString: path))
        }, data)
        g_object_unref(UnsafeMutableRawPointer(dialog))
    }

    /// Not twice, however often it is chosen.
    private func add(_ folder: Settings.Folder) {
        guard !folders.contains(where: { $0.path == folder.path }) else { return }
        folders.append(folder)

        let row = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 8)!
        gtk_box_append(cgtk_box(object(row)), gtk_image_new_from_icon_name("folder-symbolic"))
        let name = gtk_label_new(folder.name)!
        gtk_label_set_xalign(cgtk_label(object(name)), 0)
        gtk_label_set_ellipsize(cgtk_label(object(name)), PANGO_ELLIPSIZE_MIDDLE)
        gtk_widget_set_hexpand(name, 1)
        gtk_widget_set_tooltip_text(name, folder.path)
        gtk_box_append(cgtk_box(object(row)), name)
        let readOnly = gtk_check_button_new_with_label("Read only")!
        gtk_check_button_set_active(cgtk_check_button(object(readOnly)), folder.isReadOnly ? 1 : 0)
        gtk_box_append(cgtk_box(object(row)), readOnly)
        let remove = gtk_button_new_from_icon_name("list-remove-symbolic")!
        gtk_widget_set_tooltip_text(remove, "Stop Sharing \(folder.name)")
        gtk_widget_add_css_class(remove, "flat")
        gtk_box_append(cgtk_box(object(row)), remove)
        gtk_box_append(cgtk_box(object(folderRows)), row)

        Signal.plain(object(readOnly), "toggled") { [unowned self] in
            guard let index = self.folders.firstIndex(where: { $0.path == folder.path }) else { return }
            self.folders[index].isReadOnly = gtk_check_button_get_active(cgtk_check_button(object(readOnly))) != 0
        }
        Signal.plain(object(remove), "clicked") { [unowned self] in
            self.folders.removeAll { $0.path == folder.path }
            gtk_box_remove(cgtk_box(object(self.folderRows)), row)
        }
    }

    // MARK: - Connecting

    private func connect() {
        guard let address = Address(text(of: addressEntry), defaultPort: 3389) else {
            Dialog.tell(on: window, message: "Which computer?", detail: "Type its name or address, with a port after a colon if it is not 3389.")
            return
        }
        let username = text(of: userEntry).trimmingCharacters(in: .whitespaces)
        guard !username.isEmpty else {
            Dialog.tell(on: window, message: "Who to sign in as?", detail: "Type the name of the Windows account, as name, DOMAIN\\name or the email of a Microsoft account.")
            return
        }
        let computer = Settings.Computer(
            address: text(of: addressEntry).trimmingCharacters(in: .whitespaces),
            username: username,
            sharesClipboard: gtk_check_button_get_active(cgtk_check_button(object(clipboardCheck))) != 0,
            playsSound: gtk_check_button_get_active(cgtk_check_button(object(soundCheck))) != 0,
            sharesMicrophone: gtk_check_button_get_active(cgtk_check_button(object(microphoneCheck))) != 0,
            folders: folders)
        Store.remember(computer)
        let password = text(of: passwordEntry)
        gtk_editable_set_text(cgtk_editable(object(passwordEntry)), "")
        App.keep(RemoteDesktopWindow(application: application, address: address, computer: computer, password: password))
    }
}

enum Dialog {
    /// Asks, and answers with the index of the button chosen; the first
    /// button is the one Escape stands for.
    static func choose(
        on parent: UnsafeMutablePointer<GtkWidget>, message: String, detail: String,
        buttons: [String], _ completion: @escaping (Int) -> Void
    ) {
        let dialog = cgtk_alert_dialog_new(message)!
        gtk_alert_dialog_set_detail(dialog, detail)
        let copies = buttons.map { strdup($0) }
        var array: [UnsafePointer<CChar>?] = copies.map { UnsafePointer($0) } + [nil]
        array.withUnsafeMutableBufferPointer { gtk_alert_dialog_set_buttons(dialog, $0.baseAddress) }
        copies.forEach { free($0) }
        gtk_alert_dialog_set_cancel_button(dialog, 0)
        gtk_alert_dialog_set_default_button(dialog, Int32(buttons.count - 1))
        let data = Unmanaged.passRetained(Closure<Int, Void> { completion($0) }).toOpaque()
        gtk_alert_dialog_choose(dialog, cgtk_window(object(parent)), nil, { source, result, data in
            let handler = Unmanaged<Closure<Int, Void>>.fromOpaque(data!).takeRetainedValue()
            let choice = gtk_alert_dialog_choose_finish(OpaquePointer(source), result, nil)
            handler.body(Int(choice))
        }, data)
        g_object_unref(UnsafeMutableRawPointer(dialog))
    }

    static func tell(on parent: UnsafeMutablePointer<GtkWidget>, message: String, detail: String) {
        choose(on: parent, message: message, detail: detail, buttons: ["OK"]) { _ in }
    }
}
