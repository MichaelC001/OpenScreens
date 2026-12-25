import Foundation

/// Where the app points people for more.
public enum AppLinks {
    public static let repository = URL(string: "https://github.com/burakgon/OpenScreens")!
    /// Where the files of the project are, for a link from one to another.
    static let files = URL(string: "https://github.com/burakgon/OpenScreens/blob/main/")!
    public static let issues = URL(string: "https://github.com/burakgon/OpenScreens/issues")!
    public static let documentation = URL(string: "https://github.com/burakgon/OpenScreens#readme")!
    /// How to set up each kind of computer, and where to ask.
    public static let support = URL(string: "https://github.com/burakgon/OpenScreens/blob/main/SUPPORT.md")!
    /// What the app does with what it is told, which is also in the App
    /// Store's and TestFlight's page of it.
    public static let privacyPolicy = URL(string: "https://github.com/burakgon/OpenScreens/blob/main/PRIVACY.md")!
    public static let releases = URL(string: "https://github.com/burakgon/OpenScreens/releases")!
    /// The newest release, for downloading by hand.
    public static let latestRelease = URL(string: "https://github.com/burakgon/OpenScreens/releases/latest")!
    /// Where Tailscale access tokens and OAuth clients are created.
    public static let tailscaleKeys = URL(string: "https://login.tailscale.com/admin/settings/keys")!

    /// Who makes the app, as the name is written on GitHub, and where to
    /// follow what comes next. The read-me and the Linux app say the same.
    public static let developerName = "Burak Goncu"
    public static let developerOnGitHub = URL(string: "https://github.com/burakgon")!
    public static let developerOnX = URL(string: "https://x.com/bgnceo")!
    public static let developerOnLinkedIn = URL(
        string: "https://www.linkedin.com/in/burak-g%C3%B6nc%C3%BC-66a01086")!
}
