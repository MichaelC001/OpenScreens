# How OpenScreens is put together

One codebase builds the Mac app and the iPhone and iPad app. Almost all of it
lives in a Swift package; the app targets only create the model and show the
package's scenes.

```
Apps/
  macOS/, iOS/           @main, Info.plist, entitlements
  Linux/                 The app for Linux, a preview: GTK 4 over Packages/RDP
  Shared/                Assets, App Intents
  iOSUITests/            Interface tests that drive the app with touches
Packages/OpenScreensKit/
  Sources/
    OpenScreensCore/     Everything that is not interface
    OpenScreensUI/       SwiftUI, the session controller, the two canvases
    RFBTestServer/       A small screen-sharing server for tests and demos
    DemoServer/          `openscreens-demo-server`, which runs it
  Tests/
Packages/RDP/            The Remote Desktop client
Vendor/rootshell-vnc/    The protocol engine
```

## The layers

**The engine** (`Vendor/rootshell-vnc`) speaks RFB and Apple's Screen Sharing
extensions: authentication, the adaptive codecs of Standard mode, the HEVC
stream of High Performance mode, sound, the clipboard. It is
[rootshellVNC](https://github.com/kitknox/rootshell-vnc), vendored because
OpenScreens draws the picture in its own views and needs a few things the
package keeps to itself. The first commit under that directory is an
upstream release untouched, and a later release is taken in as one commit
named for it. Every local change is its own commit, prefixed `engine:`, so
`git log -- Vendor/rootshell-vnc` is the list of differences.

**OpenScreensCore** has no interface and no engine session in it, which is
what makes it testable:

| Folder | What is in it |
|---|---|
| `Models` | `Computer`, `ConnectionSettings` and friends. Every enum decodes leniently, so a library written by a newer version still loads. |
| `Store` | `LibraryDocument` (the file format and the merge), `LibraryStore`, preferences, and the keychain. |
| `Sync` | `CloudSyncEngine`, which mirrors the library to iCloud key-value storage. |
| `Discovery`, `Tailscale` | Finding computers: Bonjour through dns_sd, and the tailnet through Tailscale's API or local app. |
| `SSH` | Client, tunnel, SFTP, private keys, known hosts. Built on SwiftNIO SSH. |
| `Input` | Keysyms, key codes, and `HardwareKeyboard`, which decides what a key press means to the remote computer. |
| `Geometry` | `Viewport`: fit, fill, zoom, pan, and mapping a point in the view to a point of the picture. `DisplayArrangement`: where two displays go in the picture, and which remote pixel a point of it stands for. `SessionChromeLayout`: where the picture and the controls go on a touch screen, from what the screen keeps content clear of. |
| `Network` | Address parsing, links, Wake-on-LAN. |
| `RDP` | `RDPSessionDriver`, which runs the Remote Desktop client under the engine, and `SessionAudio`, which plays and records for it. |
| `Demo` | The demo computer: a small desktop that the app draws and runs by itself. |

**OpenScreensUI** is the app:

- `AppModel` owns the library, preferences, credentials, discovery, sync and
  the open sessions. There is one, shared by every window and by App
  Intents.
- `RemoteSession` sits between the interface and the engine for one
  connection. It decides when to ask for a password or show a host key,
  turns settings into an engine configuration, and is the only way input
  reaches the remote computer — which is what makes "observe only" absolute.
- `RemoteCanvas` is two views with one job, an `NSView` and a `UIView`. Each
  hosts the engine's video layers directly and turns its platform's events
  into calls on the session. Nothing about gestures or key events leaks
  above them.
- `FileBrowser` is one SSH connection to a computer for its files: it signs
  in the way a tunnel would, lists folders over SFTP and runs transfers one
  at a time. It is independent of any screen-sharing session.
- `FileTransferOverlay` is the other way files move, with a Mac: a drag onto
  the canvas is passed on as a drag on the Mac's own screen, and the engine
  copies what is dropped. The overlay shows where to drag files for copying
  them back, and each copy as it goes.

**The Remote Desktop client** (`Packages/RDP`) is OpenScreens' own, and
nothing in it is tied to Apple's systems: it builds and is tested on Linux
too. Given a byte stream, it negotiates, starts TLS on it, signs in with
CredSSP and NTLMv2, joins the MCS channels, exchanges capabilities and
keeps the desktop as a framebuffer, decoding the planar and interleaved
bitmaps Windows sends. It turns key and pointer events into RDP's input,
and carries the channels for the clipboard, display control, sound, the
microphone and folders.

It reaches the app through the engine. A `TransportSession` can run a
`ForeignSessionDriver` in place of its own RFB handshake and message loop,
and `RDPSessionDriver` in Core is one: what changed in the RDP client's
framebuffer goes up as raw framebuffer rectangles, the pointer as the
cached alpha cursors a Mac sends, the clipboard as text. So `VNCSession`,
the canvases, Picture in Picture, the statistics and reconnecting work the
same over either protocol, and `RemoteSession` only chooses the driver,
for a computer whose `remoteProtocol` is RDP.

A few things Windows does shape the client. Its self-signed certificate
may only encrypt a key, not sign one, which BoringSSL holds a server to:
such a server is reached with RSA key transport, tried when the modern
suites are refused for it, and remembered. Unicode keys that arrive
together get one another's character, so they are kept 30 ms apart from
the keys around them. And a server that is going to end a session says
why first; the client passes that on, and the engine does not reconnect
to a session someone ended on purpose.

**The demo computer** is a second driver. `DemoMachine` is an actor that has
windows, a clipboard and programs, takes pointer and key events and draws
what changed into a bitmap. `DemoSessionDriver` hands that to the engine as
the rectangles of a framebuffer, with no connection behind it, and all that
is above it takes it for a computer. So what is tried on it is the app's own
input, clipboard, sound and Picture in Picture, and not an imitation of
them. It is for people who have no computer to connect to yet, and for
whoever reviews the app for a store.

## Sound, the microphone and folders over Remote Desktop

What of this device a session may use is handed to the client as
`RDPDevices`: something that plays, something that records, and folders by
name and path. The client speaks the protocol and knows nothing of
loudspeakers. On Apple's systems `SessionAudio` in Core plays and records,
and on Linux the app's `Sound.swift` does, over PulseAudio.
`RDPSessionDevices` belongs to the session and outlives its connections, so
that a reconnect goes on with what there was.

**Sound** comes on the static channel `rdpsnd` or on the dynamic
`AUDIO_PLAYBACK_DVC`, whichever the server likes, and as AAC where it can be
decoded: Windows sends that in packets of 23 ms, and samples as they are in
pieces of 186. `RDPSoundBuffer` stands between the network, which brings it
in fits and starts, and the loudspeaker. As much waits there as the
connection has shown to need. Neither side waits for the other or takes
memory, so the thread that feeds the loudspeaker may read from it. Two
clocks are never quite the same, and what gathers through that is made up
for by playing half a percent faster for a while.

**The microphone** is opened when a program there begins to record and
closed when none does any more. The user is asked for it where they turn it
on, in the settings, and not in the middle of the first call. For as long as
it is open the session shows it: `SessionAudio` says `heard` when there is an
engine that records, and not when one was asked for, so the sign cannot be
missing while somebody is heard. Muting closes the microphone and sends
nothing, while the program there goes on recording.

**A folder** is a drive to the server, by [MS-RDPEFS]. Every request names a
file by a path from another computer, so `FolderTree` looks each part of it
up by itself, within the folder it has found before, by its descriptor and
without following a symbolic link. `..` is not a name. Nothing outside can be
reached that way, whatever is moved about here meanwhile, and links are not
shown at all. A drive that is to be read only refuses in one place all that
would change something. The folders are kept in a file beside the library
and not in it: a path here means nothing on the user's other devices.

What Windows does here is not all in the specification. A drive's name in
full is read as UTF-8 and not as UTF-16. An answer about a folder that is
shorter than five bytes makes it let go of all drives. Neither sound nor
folders come without the channel of the other, so both are always asked for.
xrdp knows a drive only by seven letters, and one code for a file that is
not there where there are two. Comments say so where it matters.

## A session, end to end

1. The library opens a `RemoteSession` for a `Computer` through
   `SessionManager`, which reuses one that is already open.
2. `start()` looks for credentials and either asks or connects. With an SSH
   tunnel it builds a transport provider from `SSHTunnelFactory`; the engine
   then makes its connection through that instead of dialling itself.
3. The canvas reports its size, and for a desktop that follows the window the
   engine asks the Mac for a virtual display of that size — or two, each half
   of it. A view smaller than a Mac's screen gets a desktop of its shape,
   scaled up to a minimum the computer's settings choose: 720 points across
   by default, 1024 for more space. A Mac does not say when it will not make
   a display that small, so once the resize has settled the session checks
   what it was given.
   A computer that is not a Mac is asked another way, and only where its
   server has said it lets a client resize its desktop: for one of
   `StandardDesktop`'s choosing, at one pixel to a point, since such a
   desktop is not drawn at twice its size.
4. Pointer events are mapped through `Viewport` to the picture and through
   `DisplayArrangement` to remote pixels. Key events go through
   `HardwareKeyboard`.
5. Ending the session releases every key and button that is down first, so
   nothing is left stuck on the other side.

## Servers that are not Macs

A VNC server is signed in to the way it asks. The engine chooses among what
the server offers: RSA-AES, which RealVNC and wayvnc speak, where it
encrypts the whole session; VeNCrypt with TLS; an encrypted sign-in before
a plain one; and a VNC password.

A server that encrypts its connections does it with a certificate or a key
that nobody has signed. The engine hands either to `RemoteSession`, which
makes a `ServerIdentity` of it and asks a `KnownHostsStore` of its own, as
it does for the SSH server of a tunnel: unknown is the user's to judge, on
record goes through, and anything else for the same computer is shown as a
change. The answer travels back to the engine before a password is sent.

## Updates

The Mac app updates itself. [Sparkle](https://sparkle-project.org) does the
part that must not be got wrong: it reads the feed of releases, downloads
one, checks the signatures, puts the app in place and opens it again. None
of what the user sees is Sparkle's. `SparkleUpdater` hands each step to an
`UpdateModel`, and the notice above the library, the sheet with the release
notes and the pane in Settings are drawn from that. `UpdateModel` knows
nothing of Sparkle, which is what lets its rules be tested: what the user
asked about is shown at once, and what was found in the background waits
beside a session instead of in front of it.

On iPhone and iPad updates are the App Store's and TestFlight's, and the
model has nothing behind it. What both platforms share is what comes after:
the app carries a copy of `CHANGELOG.md`, and the first launch of a new
version shows what it says about the releases since the one last seen.

`scripts/release-mac.sh` writes the feed, `appcast.xml`, signs it and the
disk image with the project's update key, and `scripts/publish-mac.sh`
attaches it to the release, where installed copies look for it.

What only an app that sells OpenScreens Pro has something of is marked in the
change log with `<!-- only where Pro is sold -->`, on a line of its own, and
the others leave it out. That these sell nothing is marked
`<!-- not where Pro is sold -->`: they say it, and the app that sells Pro does
not. That one shows the releases from 1.11.0 on, the first in the App Store.

## OpenScreens Pro

Only the app from the App Store sells anything, and it sells one thing:
High Performance without a daily limit. It is paid for by the month, by the
year or once, which are the three cases of `ProPlan`. `ProModel` knows whether
this build sells it, whether the person has it, and how to buy it. A build sells it
when it was made with RevenueCat's public key, `REVENUECAT_API_KEY` in
`Config/Signing.xcconfig`, which `scripts/release-ios.sh` insists on. Any
other build has everything and never opens the store. Only its release notes
mention Pro.

`AppStoreProStore` is StoreKit's side. What the App Store has on the device
decides, with or without a network. Where it has nothing to say, the answer
it gave last stands, because its list comes up empty now and then for
somebody who has bought it. What was bought where nobody pays, in TestFlight,
counts while the app runs and is not kept: the App Store's app may be
installed over the beta. A subscription is had for as long as the App Store
has it on its list, which includes the days it waits for a late payment. That
it is over nobody says, so the model asks again when what is paid for ends.
Whoever has both has the one that lasts the longest: buying Pro for good does
not cancel a subscription, and `ProMembership` says so. RevenueCat keeps the
books and decides nothing: `RevenueCatBooks` sends it the App Store's signed
record of a purchase, once from each device, and hears of nobody who buys
nothing. Of renewals and refunds Apple tells it.

The page follows guideline 3.1.2(c) of App Review. What is charged is the
largest price on it, the free days and what a year comes to in a month are
smaller and under that, and no button promises anything for free.

`HighPerformanceMeter` counts the High Performance on screen by the rule in
`HighPerformanceAllowance`: 20 minutes a day. A window that is closed or
hidden, a session that is paused and a locked device are not on screen;
Picture in Picture is. When the day's runs out the meter waits for a purchase
that is being made and asks the store once more, and then each session that
is on screen goes on in Standard, on a new connection of the same session.
One of the user's own on a Mac somebody else is using ends instead, because
Standard has no such sessions and would show the other person's screen. For
the same reason opening that computer again shows first what happened, and
the engine does not leave such a session for Standard on a bad network.

Pro is offered where it is of use, and seldom. `ProPage` is reached from
Settings, from a line above the library's computers that says how much is
left today, and from a session: its menu, the notice in the last minute, and
the one that says that the session goes on in Standard. With five minutes left
there is a notice too, which says so and offers nothing. The page opens by
itself only over the library, once a session is closed that shows High
Performance or would if there were any left. The first time takes three
minutes of it, enough to know what it is, and each time after that a day of
which half is used. `ProPrompt` has it do
that four times at most, however it was opened, with a week in between. Putting one
of the notices away that offer Pro counts as a no, and a no counts for a week
as well. The page does not open without a price to show, or while a purchase
is under way.
`RatingPrompt` says when the App Store is asked to ask for a rating: after
four days on which a session was of use, every four months at most, and not
on a day with an offer in it.

Pro, or another day, brings High Performance back: to an open session when it
is bought or the app comes to the front, and not in the middle of things at
midnight. Where whoever is at the Mac was asked to share their screen, it is
left to the user to choose from the menu, because they would be asked again.
The computer's own setting is never changed by any of this.

A computer that went on in Standard by itself when it was last asked for High
Performance, as a Mac with an Intel processor does, is left out of the limit:
nobody is to be told there that it is why, or that Pro would help. A link says
nothing of the computer behind it, and one that turns out to be no Mac is left
out as well.

`OPENSCREENS_PRO=free` in a debug build puts a stand-in store in the App
Store's place, and `OPENSCREENS_PRO_LEFT` says how many seconds are left
today. No test server has High Performance: with `OPENSCREENS_PRO_PRETENDS=1`
a session that is set to it counts as having it. With
`OPENSCREENS_PRO=appstore` it is StoreKit itself: `StoreUITests` buys, has a parent approve, gives back
and restores with it, against the prices in `OpenScreensPro.storekit`.

What the App Store says of the app, and what App Review is told, is in
[`app-store/listing.yml`](app-store/listing.yml), and has to agree with the
app. `scripts/app-store-listing.rb` holds it against Apple's limits and
against what App Store Connect has, and sends it there.

## Typing

A key press becomes a `KeyStroke`: what the key types on the local layout
with the modifiers held, what it types without Option, and which key a
Command shortcut would call it. The Mac canvas gets those from the keyboard
layout itself and combines dead keys; the iOS canvas gets them from `UIKey`.

`HardwareKeyboard` turns strokes into key events, differently for the two
kinds of remote computer:

- **A Mac** types exactly the character it is asked for, adding or cancelling
  Shift and Option to do it. So it is sent the finished character — `Ω`, not
  Option and `z` — which arrives as the same key press when the layouts
  match and as the same character when they do not. With Command held it
  leaves the modifiers alone and is sent the key the shortcut names.
- **Anything else** holds modifiers the usual RFB way. Option is Alt, but is
  only sent once something needs Alt, and never when it merely typed a
  symbol that the local layout keeps behind Option.

"Key Positions" sends virtual key codes to a Mac instead and lets its layout
decide. [apple-screen-sharing-notes.md](apple-screen-sharing-notes.md) has
the measurements behind these rules.

Some shortcuts never get to a canvas by themselves. On a Mac the app asks the
window server for them. On an iPad UIKit takes those of the menus every app
is given, Find's among them, before a view hears of the key, so the canvas
names each as a `UIKeyCommand` that goes before the system. What iPadOS
itself acts on, ⌘Tab, ⌘Space, ⌘Q, ⌘H and a few more, no app is given in any
way: `CommandStandIn` makes one of the ⌥ keys the other computer's ⌘ instead.

## The library and sync

The library is one JSON document: computers, groups, and a record of what was
deleted and when. Two copies are merged item by item — the later edit wins,
and a deletion wins over an edit made before it. The merge does not depend
on which copy is which or on the order copies arrive in, which is what lets
devices converge through a store as simple as iCloud key-value storage. A few
rules keep that honest:

- Dates are stored exactly. Rounding them could change what a merge decides
  after a relaunch.
- A change is always stamped later than what it was made from, even if that
  came from a clock running ahead.
- Connecting is not an edit. The time of the last connection is settled on
  its own, so connecting from a device that is behind cannot undo a change
  made elsewhere.
- A tie is settled by comparing the items' bytes, the same way on both
  sides.

Passwords, SSH keys and access tokens are never part of the document. They
live in the keychain, behind `SecretStorage`.

## Testing

- **Unit tests** cover Core: the merge is checked against a written-out
  specification over generated libraries, and the keyboard rules are pinned
  one by one.
- **End-to-end tests** run a real `RemoteSession` against `RFBTestServer` on
  loopback and check what arrived.
- **SSH tests** start a private, unprivileged `sshd`.
- **Interface tests** launch the iPhone app pointed at a server the test
  runs, and drive it with touches and key presses.
- **Engine tests** are upstream's, plus those for the local changes.
- **RDP tests** (`swift test --package-path Packages/RDP`) check NTLM
  against [MS-NLMP]'s worked example, the planar codec against tiles a
  Windows 11 server sent and the interleaved one against bitmaps FreeRDP
  encoded, both as FreeRDP decodes them, and every PDU the client writes
  or reads.
  `rdp-probe`, in the same package, connects to a real server from the
  command line, signs in, runs a script of keys and clipboard and saves
  the picture.
- **The compatibility lab** opens sessions to real VNC servers in a
  container and looks inside it at what arrived. It needs Docker and is run
  by hand: [`scripts/compat-lab`](../scripts/compat-lab/README.md).

Debug builds read a few environment variables at launch — open this address,
type this, press these keys, write a report — so a session with a real
computer can be scripted. `DebugAutomation.swift` documents them.
