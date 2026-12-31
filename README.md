<div align="center">

<img src="docs/images/icon.png" width="128" height="128" alt="OpenScreens icon">

# OpenScreens

**Open-source remote desktop for Mac, iPhone and iPad.**

Control a Mac the way Apple's own Screen Sharing does, High Performance and sound included.<br>
From an iPhone, an iPad or another Mac. Windows too, over Remote Desktop, and Linux over VNC.<br>
No account, no ads, and nothing of this project's between you and your computer.

[![CI](https://github.com/burakgon/OpenScreens/actions/workflows/ci.yml/badge.svg)](https://github.com/burakgon/OpenScreens/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/burakgon/OpenScreens?label=download)](https://github.com/burakgon/OpenScreens/releases/latest)
[![Stars](https://img.shields.io/github/stars/burakgon/OpenScreens?style=flat&label=stars&color=dfb317)](https://github.com/burakgon/OpenScreens/stargazers)
![Runs on](https://img.shields.io/badge/runs%20on-macOS%2015%2B%20%C2%B7%20iOS%2026%20%C2%B7%20iPadOS%2026-black)
![Controls](https://img.shields.io/badge/controls-Mac%20%C2%B7%20Windows%20%C2%B7%20Linux%20%C2%B7%20Raspberry%20Pi-2ea043)
![Languages](https://img.shields.io/badge/in-English%20%C2%B7%20%E7%AE%80%E4%BD%93%E4%B8%AD%E6%96%87-8250df)
![Swift](https://img.shields.io/badge/Swift-6-orange)
[![License](https://img.shields.io/badge/license-GPLv3-blue)](LICENSE)

**[Download](#install)** · **[What it does](#what-it-does)** ·
**[Getting started](#getting-started)** · **[How fast it is](#how-fast-it-is)** ·
**[Build it](#building-from-source)** · **[Questions](#questions-people-ask)**

<img src="docs/images/hero.png" alt="A Mac's desktop in an OpenScreens window on another Mac, and a second Mac's desktop on an iPhone" width="900">

</div>

- **Windows, with nothing to install.** Remote Desktop as Windows itself
  speaks it, with every pixel as Windows drew it. Its sound comes out here,
  its programs can hear your microphone, as a call needs, and folders of
  yours are drives in its File Explorer. New in 1.10: you see for as long as
  your microphone is heard that it is, and mute it with a press.
  [More](#windows-with-nothing-to-install-on-it).
- **Linux and Raspberry Pi, over VNC.** TigerVNC, TurboVNC and wayvnc send
  what changes as it changes. With a tenth of a second there and back, text
  on a TigerVNC desktop comes 50 times a second.
  [Set one up](#windows-linux-and-raspberry-pi).
- **From Linux, too.** A preview of the app for Linux connects to Windows
  PCs, with their sound, the microphone and your folders.
  [Get it](Apps/Linux/README.md).
- **Try it with nothing to connect to.** New in 1.10: a demo computer, drawn
  by the app itself, to type, draw, copy and hear something on.
  [Where it is](#getting-started).
- **High Performance, from a phone.** HEVC video at up to 60 frames a
  second, with the Mac's sound, on a desktop made for the screen in your
  hand. Apple makes no Screen Sharing app for iPhone or iPad. In the app
  from the App Store it runs for 20 minutes a day, and without a limit
  with [Pro](#openscreens-pro).
- **Smoother than Apple's own app.** Mac to Mac in Standard mode, 95 to 99%
  of the frames a Mac draws reach your screen, against 84 to 94% with
  Apple's Screen Sharing: [measured on the glass](#how-fast-it-is).
- **A Mac's trackpad, on the glass.** New in 1.6: a pinch, a turn and a
  three-finger tap reach the Mac as its own pinch to zoom, rotate and Look
  Up. [How](#a-macs-trackpad-on-the-glass).
- **An iPad's keyboard, for the other computer.** New in 1.9: ⌘F, ⌘G and
  the others that went to iPadOS' own menus get there, and ⌥ can stand in
  for the ⌘ of ⌘Tab, ⌘Space and ⌘Q, which iPadOS gives to no app.
  [How](#what-it-does).
- **A folding iPhone is a laptop.** Stand an iPhone Duo up half open: the
  desktop above the fold, a MacBook's keyboard and trackpad below it.
  [See it](#an-iphone-duo-stood-up-is-a-laptop).
- **Nothing in between.** Open source under the GPL. No account, no ads, no
  tracking, and no server of this project's. Tailscale, SSH tunnels and an
  SFTP file browser are built in.

<p align="center">
  <b>The Mac app and the Linux app are free and have no limit.</b> So is the iPhone and iPad app, if you build it yourself.<br>
  The one that is coming to the App Store is a free download, with High Performance for 20 minutes a day. <a href="#openscreens-pro">OpenScreens Pro</a> takes that limit away: by the month, by the year, or paid once.<br>
  If OpenScreens is useful to you, the ★ Star button at the top of this page is how other people find it.<br>
  Made by <a href="https://github.com/burakgon">Burak Goncu</a>. Follow on
  <a href="https://github.com/burakgon"><b>GitHub</b></a> ·
  <a href="https://x.com/bgnceo"><b>X</b></a> ·
  <a href="https://www.linkedin.com/in/burak-g%C3%B6nc%C3%BC-66a01086"><b>LinkedIn</b></a>
  for what comes next.
</p>

## Install

| Runs on | How to get it |
|---|---|
| **Mac**<br><sub>macOS 15 or later</sub> | **[Download the disk image](https://github.com/burakgon/OpenScreens/releases/latest)**, open it and drag OpenScreens to Applications. Signed with a Developer ID and notarised by Apple. |
| **iPhone&nbsp;and&nbsp;iPad**<br><sub>iOS and iPadOS 26 or later</sub> | Coming to the App Store with version 1.11.0: a free download, with [one thing to buy](#openscreens-pro). One app for iPhone, iPad and the folding iPhone Duo. You can also [build it yourself](#on-your-own-iphone-or-ipad), with no limit in it. |
| **Linux**,&nbsp;a&nbsp;preview<br><sub>GTK 4.12 or later</sub> | Download `OpenScreens-<version>-linux-x86_64.tar.gz` from the [latest release](https://github.com/burakgon/OpenScreens/releases/latest), unpack it and run `./openscreens`, or `./install.sh` to add it to your applications. It does Remote Desktop to Windows PCs, with sound, the microphone and shared folders; VNC and Macs are not in it yet. [Its own page](Apps/Linux/README.md) says more. |

The Mac app keeps itself up to date from then on. A new version is announced
at the top of the library with what is in it, and one click downloads it,
checks it against the project's signing key, installs it and opens the app
again. The app looks for one once a day, at this project's releases on
GitHub and nowhere else; **Settings › Updates** turns that off.

Then turn on Screen Sharing on the Mac you want to control and pick it from
**Nearby**: [getting started](#getting-started) is three short paragraphs.

## A Mac's trackpad, on the glass

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/trackpad-dark.svg">
  <img src="docs/images/trackpad-light.svg" width="900" alt="The trackpad's gestures. One finger moves the pointer, a tap clicks and a tap and a half drags. Two fingers scroll and coast when let go, and a tap with them is a right-click. A pinch zooms a photo, a map or a page around the pointer, a turn rotates what is under the pointer, and three fingers tapped look up the word under the pointer: these reach the Mac as its own gestures. Three or four fingers swiped are Mission Control, App Exposé and the next Space, sent as their keys.">
</picture>

Pull the trackpad out under the picture, stand an iPhone Duo up as a laptop,
or plug a display into the phone, and what is under your fingers is a Mac's
trackpad.

- **A pinch is the Mac's own pinch to zoom**, and two fingers turning are
  its own rotate, sent the way Apple's Screen Sharing sends them instead of
  as ⌘+ and ⌘− a step at a time. A photo, a map or a page zooms around the
  pointer, as far as the fingers spread. A three-finger tap is the Mac's
  own Look Up.
- **A gesture stays what it started as.** Every finger is read in one
  place, as a trackpad reads them: two fingers that start a scroll keep
  scrolling however far they drift apart, the finger that leaves the glass
  last moves nothing, and a scroll let go while moving coasts to a stop.
- **On the picture itself, two fingers decide once** between scrolling the
  Mac and zooming the picture, by whichever their movement is mostly made
  of.
- Mission Control, App Exposé and Spaces have no message of their own in
  Screen Sharing, and are sent as the keys for them.

<sub>Checked by sending the gestures to a Mac with macOS 27.2. A window
there that writes down what it is handed got every pinch, turn and Look Up,
with its phases and amounts; a picture in Preview zoomed two and a half
times around the pointer for fingers spread that far; a word in TextEdit
was looked up. How the trackpad reads fingers is tested with touches as
the system reports them, and has not been tried on a phone in the hand
yet. Neither has the trackpad of an iPad's Magic Keyboard, whose pinch and
turn go to the Mac the same way, nor a Mac with another version of
macOS.</sub>

<a id="how-fast-it-is"></a>

## Smoother than Apple's own Screen Sharing

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/speed-dark.svg">
  <img src="docs/images/speed-light.svg" width="900" alt="Frames on your screen in Standard mode: OpenScreens 1.4.0 shows 96 to 99% of a Mac's frames with a still desktop, 95 to 97% while scrolling and 98 to 99% with a moving picture; Apple's Screen Sharing 84 to 90, 91 to 94 and 87 to 90%; OpenScreens 1.3.0 59 to 61, 84 to 86 and 70 to 72%. The app's share of one processor core: 28 to 49% in Standard where 1.3.0 took 73 to 98%, and 19 to 22% in High Performance where it took 48 to 53%. A frame is on the screen two refreshes after the Mac drew it, and 0 to 2% of refreshes show two frames at once, against 6 to 16% for Apple's Screen Sharing.">
</picture>

- **More of what the Mac draws reaches your screen.** On the same Mac and
  the same day, in Standard mode, OpenScreens put 95 to 99% of the frames
  the Mac drew on the glass. Apple's Screen Sharing put 84 to 94% there.
- **Torn pictures are all but gone.** A refresh showing the top of one
  frame and the bottom of another: 0 to 2% of them, against 6 to 16% with
  Screen Sharing and up to 38% in 1.3.
- **Half the processor.** 28 to 49% of one core in Standard, where 1.3 took
  73 to 98%, and 19 to 22% in High Performance, where it took 48 to 53%.
- **As quick as the Mac itself.** A frame is on the glass two refreshes
  after the Mac drew it, in both modes: as soon as that Mac shows anything
  in a window.
- **The Mac's own colours.** High Performance used to show everything that
  was not grey more vivid than it is. It is now within 2 of 255 of what the
  screen itself shows.
- **A lost packet no longer stops the picture.** A Mac never sends one
  again. The picture before a lost one stands in for it, and the pictures
  after it are not held up:
  [what that mends, and what it does not](docs/PERFORMANCE.md#a-network-that-loses-packets).
- **A Linux computer keeps up from far away.** With a tenth of a second
  there and back, text that keeps changing on a TigerVNC desktop arrives 50
  times a second. In 1.7 it came 9 times:
  [how that was measured](docs/PERFORMANCE.md#linux-and-virtual-machines-over-vnc).

Measured on the glass: a program reads, off the display itself, which of
the other screen's frames a session showed, and how many refreshes late. A
Mac mini (M4) with a display of 3440 by 1440 at 50 Hz, connected to itself:

| | 1.3.0 | 1.4.0 | Apple's Screen Sharing |
|---|---|---|---|
| **Standard:** frames shown | 59–86% | 95–99% | 84–94% |
| Refreshes that show two frames at once | 6–38% | 0–2% | 6–16% |
| The app, of one processor core | 73–98% | 28–49% | |
| **High Performance:** frames shown | 99.8% | 99.6–99.8% | not measured |
| The app, of one processor core | 48–53% | 19–22% | |

Measured again with 1.6.0, High Performance showed 96 to 99% of a moving
picture's frames over five runs, on a Mac that had other work going on as
well. [docs/PERFORMANCE.md](docs/PERFORMANCE.md) has all of it, and what
was not measured: these are a Mac to itself, not a network, and there was
no iPhone.
[The bench](scripts/glass-bench/README.md) that measured it is in the
repository and measures any app that shows a screen in a window. If you
measure another app with it, or another Mac,
[say what you got](https://github.com/burakgon/OpenScreens/issues).

## Windows, with nothing to install on it

<p align="center">
  <img src="docs/images/ipad-windows-remote-desktop.png" width="760" alt="OpenScreens on an iPad, showing a Windows 11 desktop with the Start menu open">
</p>

OpenScreens speaks Remote Desktop, the protocol built into Windows, beside
VNC. Turn Remote Desktop on in the PC's settings, add the PC, and sign in
with your Windows account. Nothing goes on the PC.

- **Signed in the way Windows asks.** Network Level Authentication: the
  account is proved before a session starts, over TLS, and the password
  only goes to a server that has shown it holds the key of its
  certificate. The certificate is shown the first time, as SSH does.
- **The picture without loss.** Every pixel as Windows drew it, and the
  pointer as Windows draws it, with its shadow.
- **A desktop the size of your screen.** Windows makes its desktop fit
  the window or the iPhone or iPad, and again whenever that changes.
- **Windows as you want it, PC by PC.** Wallpaper, window contents while
  dragging, animations, visual styles and font smoothing, each on or off.
  What is left out is not sent: 0.3 MB in a session's first 10 seconds,
  against 6.7 to 8.2 MB with all of it. Windows Scale is Windows' own, 100%
  to 500%, and Full Resolution gives Windows every pixel of a Retina
  screen, so text is sharp instead of scaled up.
- **Typing that just works.** What your keyboard types arrives as typed,
  whatever keyboard layout Windows uses, and shortcuts with Ctrl, Alt or
  the Windows key are keys. Key Positions sends every key by its place
  instead, for games.
- **The clipboard both ways.** Text copied on either side can be pasted on
  the other.
- **Its sound here, and your voice there.** What Windows plays comes out of
  this device, or out of the PC, or nowhere, as the PC's settings here say.
  Turn the microphone on for a PC, and Teams, Zoom or whatever else runs
  there has it as a recording device: it hears you while it records, and at
  no other time. Both work at once, and on an iPhone or iPad the system is
  asked to keep what comes out of the loudspeaker out of the microphone.
- **You see that you are heard.** A red microphone is in the session for as
  long as a program there records you, and in its Picture in Picture window.
  Press it, or ⌃⌥⌘M on a Mac, and the microphone is closed until you press
  again.
- **Your folders as its drives.** Choose folders in the PC's settings, and
  Windows has each as a drive under This PC, to read and write or only to
  read. File Explorer and programs open, copy, rename and delete there as
  on any disk. The PC gets at what is in those folders and at nothing else
  of yours. Add one or take it away in the middle of a session. Which
  folders those are stays on this device.
- **The session it should be.** Windows puts you back in the session you
  left. If you sign out, or someone else takes the session over, the app
  says so and does not barge back in.

<sub>An iPad in the Simulator, connected over Remote Desktop to a Windows 11
evaluation copy in a virtual machine. Tested against Windows 11 Enterprise
(version 26H2), from the Mac, iPhone and iPad apps. Sound, the microphone and
folders were tried with version 24H2 and with xrdp on Linux: tones, which came
through whole both ways, and files copied in both directions with File
Explorer, which were the same afterwards. A call over WebRTC in Edge on the PC
[worked](docs/PERFORMANCE.md#sound-over-remote-desktop), with both sides
talking at once. A real microphone, Teams and Zoom have not been tried yet.
[Say how it goes](https://github.com/burakgon/OpenScreens/issues).</sub>

## An iPhone Duo, stood up, is a laptop

<p align="center">
  <img src="docs/images/duo-laptop.png" width="760" alt="An iPhone Duo stood up half open like a laptop: a Mac's desktop fills the half standing up, and the half lying down is a MacBook's keyboard and trackpad">
</p>

Stand an iPhone Duo up half open and it is a small MacBook. The half
standing up shows the computer, on a desktop made for it that fills it,
and the half lying down is a Mac's keyboard and trackpad, there the moment
the phone is stood up.

- **Keys are held for as long as they are touched**, so a shortcut is one
  too: hold ⌘ and tap C, or hold ⌘ and step through the app switcher with
  Tab. A modifier tapped on its own waits for the next key, and tapped twice
  stays on. With no function row, fn and the number row give Escape and F1
  to F12.
- **All of the lower half is the trackpad**, edge to edge, though only its
  middle is drawn as one, and it is a Mac's trackpad. One finger moves and
  clicks, a tap and a half drags, two scroll and coast and right-click, a
  pinch and a turn reach the Mac as its own pinch to zoom and rotate, three
  tap to look a word up, and three or four swipe for Mission Control, App
  Exposé and Spaces. A gesture stays what it started as: a scroll whose
  fingers drift apart does not start zooming.
- **Each way of holding it can keep its own answers** — how touches drive
  the pointer, whether the desktop is sized for the screen or for any Mac
  window, and whether the trackpad deck is out — under **Folding** in a
  computer's settings, on a phone whose hinge says how it is held. They
  are laid over the computer's own settings instead of changing them, so
  unfolding cannot leave the folded choices saved behind. Nothing is
  decided for you until you set it, or ask for the suggested answers.
- **A fold is waited out.** Folding passes the window through a run of
  sizes; while it does, the request for a desktop to match waits until
  the size has stopped changing, rather than asking the Mac for each.
- **Three-finger swipes can drive the Mac** instead of moving the picture:
  up for Mission Control, down for App Exposé, sideways for the next or
  previous Space. Off until it is turned on.
- **A display on the phone's cable takes the desktop** while a computer is
  open, at that display's size, with the pointer drawn on it. The phone
  becomes the trackpad, as wide as it is held, with its own keyboard a tap
  away, and a keyboard paired with the phone types there too. What has to
  be read or answered — signing in, a computer that could not be reached
  — stays on the phone, which is the half in your hand.

<sub>The picture is drawn from the Simulator's iPhone Duo: on its two halves
is the phone's inner screen as OpenScreens 1.4.1 shows it, stood up half open
and connected to the demo server; the phone around it is a model. That
version was tried by its contributor on an iPhone Duo, folded, half open
and stood up like a laptop, and with a display on the end of a cable; the
trackpad as 1.6.0 reads it has not been tried on one yet. There, going from the
inner screen to the outer one with a display attached closed the app once,
which has not been seen again or explained; in the Simulator's iPhone Duo,
shut and opened again six times with its external screen attached, it went
on running. The hinge is read from iOS 27.1, and a display is asked for
from iOS 27; below those, folding changes nothing and the app leaves
displays to the system.</sub>

## Picture in Picture

<p align="center">
  <img src="docs/images/ipad-picture-in-picture.png" width="760" alt="A session with a computer in Picture in Picture, floating over the Home Screen of an iPad">
</p>

Leave the app and the session comes with you, in a window over everything
else: a build, a render or a download on the computer, kept in a corner
while you do something else on your iPhone or iPad. The window shows the
session's own picture as it is drawn. It opens from a session's controls,
or by itself when you leave the app, as each computer's settings say, and
a session runs on in the background only while its window is up.

<sub>An iPad in the Simulator, with the demo server's drawn desktop in the
window.</sub>

## Screenshots

<p align="center">
  <img src="docs/images/mac-library.png" width="49%" alt="The library on the Mac, as a grid of screen previews">
  <img src="docs/images/mac-nearby.png" width="49%" alt="Computers found on the local network">
</p>
<p align="center">
  <img src="docs/images/ios-library.png" width="24%" alt="The library on iPhone">&nbsp;&nbsp;
  <img src="docs/images/ios-nearby.png" width="24%" alt="Nearby computers on iPhone">&nbsp;&nbsp;
  <img src="docs/images/ios-session.png" width="24%" alt="A session on iPhone, with the controls on glass">
</p>
<p align="center">
  <img src="docs/images/ios-duo-laptop.png" width="34%" alt="The inner screen of an iPhone Duo stood up half open: the desktop above the fold, a keyboard and trackpad below it">
</p>

<sub>The computers are invented and the desktops are drawn by the demo server
that comes with the project, so nobody's real screen is on show. The last
is the inner screen of the Simulator's iPhone Duo, stood up half open.</sub>

## What it controls

| Computer | What OpenScreens speaks to it |
|---|---|
| **Mac** | Apple's Screen Sharing, the way Apple's own app does: High Performance mode with sound, Standard and Full Quality. |
| **Linux** | VNC. TigerVNC, x11vnc, wayvnc, TurboVNC and KDE's Desktop Sharing each run for real in the [lab](scripts/compat-lab) that comes with the project, and sessions are tested against all five. |
| **Raspberry Pi** | VNC as Raspberry Pi OS turns it on, signed in with your user name and password on the Pi. Tried against the same server set up the same way, and not yet on a Pi itself. |
| **Windows** | Remote Desktop, built into Windows Pro, Enterprise and Education: nothing to install. With sound, your microphone and your folders. Tested against Windows 11. Or VNC, through a server installed there: TightVNC and UltraVNC are tried against Windows 11, RealVNC Server not yet. |
| **Virtual machines** | The VNC console QEMU gives a virtual machine, as Proxmox, libvirt and virt-manager show it. Keys go by their place, as from a keyboard plugged into the machine. |

The app itself runs on Mac, iPhone and iPad, and, as a preview that does
Remote Desktop to Windows, on Linux.
[Setting each of these up](#windows-linux-and-raspberry-pi) is a few lines,
further down. A session with any of them can go through an SSH tunnel or
Tailscale.

## Why not the Screen Sharing app that comes with a Mac?

Between two Macs it is very good, and OpenScreens speaks the same protocol
to the same Macs. What OpenScreens adds:

- **iPhone and iPad.** Apple makes no Screen Sharing app for them. Here
  High Performance mode, with sound and a desktop made for the screen in
  your hand, works from a phone: for 20 minutes a day in the app from the
  App Store, and without a limit with [Pro](#openscreens-pro) or in an app you
  build yourself.
- **Computers that are not Macs.** Windows over Remote Desktop, with
  nothing to install, and Linux and Raspberry Pi through the VNC servers
  people actually run, signed in to the way those servers ask:
  [see below](#windows-linux-and-raspberry-pi).
- **A way in from anywhere.** Your Tailscale devices listed beside your
  library, and SSH tunnels built in, keys and all.
- **Files without screen sharing.** An SFTP browser for anything that runs
  SSH.
- **A library.** Groups, tags, previews and search, the same on every
  device through iCloud.
- **The source.** Open source under the GPL. No account to make, no ads and
  no tracking.
- **A smoother picture, and measured to be.** On the same Mac, in Standard
  mode, OpenScreens puts 95 to 99% of the frames the other screen draws on
  the glass and Screen Sharing 84 to 94%, at the same delay:
  [how fast it is](#smoother-than-apples-own-screen-sharing).
- **A Mac's trackpad on the glass**, **a folding iPhone made a laptop**,
  and **Picture in Picture** on iPhone and iPad:
  [above](#a-macs-trackpad-on-the-glass).

## What it does

**The picture**

- **High Performance mode** for Apple silicon Macs: HEVC video at up to 60
  frames a second, the remote Mac's sound, and a desktop created at the size
  of your window or screen. A phone held upright gets an upright desktop
  made for a phone, with text large enough to read and no more pixels than
  it can show; ask for more space when you want the room instead.
- **One display, all of them side by side, or two virtual displays** of your
  own, which share the window: beside each other when it is wide, one above
  the other on a phone held upright. In Standard and Full Quality, One
  Display shows whichever of the Mac's displays you pick.
- **HDR** in High Performance, for one display made at the size of your
  window: what is brighter than white on the Mac is so here, on a display
  that can show it. It is off until you turn it on in a computer's settings.
- **Standard and Full Quality** modes for every Mac, and for Windows, Linux
  and Raspberry Pi computers running a VNC server. A VNC server with a
  desktop of its own, such as TigerVNC, makes it the size of your window
  or screen as well.
- Zoom, pan, fit, fill and actual size. A reconnect picks up where it left
  off, with the last picture still faintly there.

**The keyboard and pointer**

- **What you type is what arrives**, whichever keyboard layouts the two
  computers use. On a Turkish, German or French keyboard the symbols behind
  Option — `@ # { } [ ] \` — come out as those symbols, dead keys combine,
  and shortcuts land on the key they name. Prefer the remote layout to
  decide? Send key positions instead, as Apple's client does.
- Keystrokes to a Mac are encrypted, even in a session whose picture is not.
- On iPhone and iPad: touch the thing you want to click, or use the screen as
  a trackpad. Against a Mac running macOS 27.3 or later, Touch mode sends
  multitouch input natively to the Mac. Two-finger scrolling with momentum,
  pinch to zoom, right-click and drag gestures, a key bar for modifiers,
  arrows and function keys, and full support for hardware keyboards,
  trackpads, mice and Apple Pencil.
- **A Mac's trackpad gestures, as a Mac's.** On the trackpad under the
  picture, a pinch, a turn and a three-finger tap reach the Mac as its own
  pinch to zoom, rotate and Look Up:
  [above](#a-macs-trackpad-on-the-glass). The pinch and the turn of an
  iPad's Magic Keyboard trackpad are sent the same way, which has not been
  tried on an iPad yet.
- The picture has the screen to itself. The controls stand beside it where
  the screen has a strip to spare — the cover display of an iPhone Duo, any
  iPhone on its side — and elsewhere go away to a small handle the moment
  you touch the remote screen. A keyboard slides the picture up instead of
  shrinking it.
- Shortcuts in one tap — Mission Control, Spotlight, Control-Alt-Delete — and
  your own. Type Text sends a whole paragraph as keystrokes, and Type
  Password types the saved password where the cursor is.
- On a Mac, ⌘Tab, ⌘Space and Mission Control can go to the remote computer
  as well, while the pointer is over its screen.
- **On an iPad's keyboard**, shortcuts such as ⌘F, ⌘G and ⌥⌘F go to the
  remote computer, and not to the menus iPadOS gives every app. A few it
  gives to no app at all: ⌘Tab, ⌘Space, ⌘Q, ⌘H, ⌘M, ⌥⌘D and those for
  screenshots. For them, **Use ⌥ as ⌘** in a computer's settings makes the
  left or the right ⌥ the ⌘ of the remote computer, so that ⌥Tab is its
  app switcher and ⌥Q quits. Found and tried in the Simulator with iPadOS
  27.2, and not yet with a keyboard on an iPad.

**Getting there**

- **Nearby** finds the computers on your network that offer screen sharing.
- **Tailscale** lists the computers in your tailnet, so they are one tap away
  from anywhere. On the same network as the computer, pick it from Nearby
  instead: a session to a Tailscale address goes through Tailscale even at
  home, and the statistics say when one does.
- **SSH tunnels** carry the whole connection inside SSH, with a password or a
  key. A server's key is shown before it is trusted, and a changed key stops
  the connection.
- **Wake-on-LAN** wakes a sleeping computer first (from the Mac app).
- `vnc://` links, a menu bar item on the Mac, actions for Shortcuts, and an
  optional localhost-only MCP server for listing, searching, editing
  computers and opening sessions from other local tools (passwords never
  leave the app).

**Your library**

- Groups, global and per-group tags shown on cards and in the list,
  favourites, recents, search, sorting by manual order, name, last
  connected, address, protocol or kind, collapsible tag sections and
  compact cards.
- **iCloud sync** keeps it the same on every device. Passwords stay in your
  keychain and never go into the library file, iCloud's copy of it or a
  backup.
- Daily automatic backups, export and import.
- Lock the app behind Face ID or Touch ID.

**While connected**

- **Session tabs on the Mac.** Gather several open sessions into one window
  with native macOS window tabs, or open new sessions as tabs automatically.
- Shared clipboard. Curtain mode, which blanks the remote Mac's own screen
  while you work. Observe only. Lock the remote Mac when you disconnect.
- **A Mac someone else is using** asks, as Apple's Screen Sharing does,
  whether to share their screen or log you in to a session of your own
  beside theirs, which goes on undisturbed (in High Performance). New in
  1.11: over a bad network your session stays your own, or ends and says
  why. It never turns into their screen by itself.
- **Log in at the lock screen.** When a Mac is locked or at its login
  window, OpenScreens offers to type the password saved for it and press
  Return.
- **Drag and drop with a Mac.** Drop files on the picture and they are
  copied into whatever they land on there, a folder or the desktop. Drag
  files on the Mac to the top of the picture to copy them back. Or choose
  **Send Files** and they go to the Mac's Downloads folder. Nothing to set
  up: it uses the Screen Sharing connection itself.
- **Files.** Browse the computer's folders and copy files and whole folders
  in either direction, over SFTP, with nothing to install on the other end
  beyond Remote Login or an SSH server.
- **With a Windows PC**, its sound, your microphone and your folders, over
  Remote Desktop: [above](#windows-with-nothing-to-install-on-it).
- **Reconnect** starts a session afresh in the same window. In High
  Performance a Mac sends a whole picture only then, so this is what clears
  a part of the screen that a bad network has left wrong.
- Live statistics: mode, size, frame rate, bitrate, loss, whether the
  picture is decoded in hardware, how the connection is protected, and
  whether it goes through Tailscale.
- **Picture in Picture** on iPhone and iPad, so a session goes on in a
  corner while you use another app: [above](#picture-in-picture).

**A folding iPhone, and a screen plugged into one**

- **Stood up half open, an iPhone Duo is a laptop**, with a MacBook's
  keyboard and trackpad on the half lying down, and **a display on the
  phone's cable takes the desktop**: [above](#an-iphone-duo-stood-up-is-a-laptop).

**In your language**

- English and Simplified Chinese (简体中文), as the system is set. VNC, SSH,
  Tailscale and the names of the three modes stay as they are.
  [Another language](CONTRIBUTING.md#translations) is welcome.

**Keeping up to date**

- **The Mac app updates itself.** A new version is announced above the
  library, with what is in it. One click downloads it, checks it against the
  project's signing key, installs it and opens the app again. If a session
  is open by then, you are asked before the app closes.
- **What is new, after an update.** On Mac, iPhone and iPad the first launch
  after an update says what changed.

## Getting started

Only looking? **Try the Demo Computer** opens a small computer that the app
draws by itself, with something to type, draw, copy and hear, and needs no
network. It is in a library that is still empty, in Settings on iPhone and
iPad, and in the Help menu on a Mac.

On the Mac you want to control, open **System Settings › General › Sharing**
and turn on **Screen Sharing**. For High Performance mode that Mac needs
Apple silicon and macOS 14 or later.

In OpenScreens, pick the Mac from **Nearby**, or choose **Add Computer** and
type its name or address. Sign in with your account on that Mac.

OpenScreens asks once whether it may find devices on your local network: on
a Mac the first time it runs, on an iPhone or iPad when you open **Nearby**
or connect to a computer there. Allow it: macOS and iOS otherwise keep an
app from every computer on your network, and a connection to one just never
answers. The switch is under **Privacy & Security › Local Network** in
System Settings, or in Settings on an iPhone or iPad, if you change your
mind.

What your fingers do on an iPhone or iPad, and what to look at when
something does not work, is in [Help and support](SUPPORT.md).

### Windows, Linux and Raspberry Pi

**Windows** is reached with Remote Desktop:

1. On the PC, turn on **Settings › System › Remote Desktop**. It is there
   in Windows Pro, Enterprise and Education; Windows Home cannot be
   connected to this way.
2. In OpenScreens, add the PC as a **Windows PC**: it starts with
   **Connect With** set to Remote Desktop. In Quick Connect, an address
   with port 3389, or an `rdp://` one, is a Remote Desktop one.
3. Sign in with the PC's account. An account on the PC itself is its name;
   one in a domain is `DOMAIN\name` or `name@domain`; a Microsoft account
   is its email address and its password — not the PIN.

The first time, OpenScreens shows the fingerprint of the certificate the
PC made for Remote Desktop, as SSH shows a key.

Linux and Raspberry Pi, and Windows without Remote Desktop, are reached
through a VNC server on the other computer. OpenScreens signs in the way
that server asks: with a VNC password, with a user name and password,
inside TLS, or with RSA-AES, which is what RealVNC and Raspberry Pi OS use.

- **Raspberry Pi OS.** Turn on VNC under **Raspberry Pi Configuration ›
  Interfaces**, or with `sudo raspi-config`. Add the Pi in OpenScreens and
  sign in with your user name and password on the Pi.
- **Linux.** Start a server such as TigerVNC (`vncserver`), x11vnc for the
  screen you are sitting at, or wayvnc on a Wayland desktop. On KDE Plasma,
  Desktop Sharing (krfb) with **Allow unattended access** and a password
  shares the screen you are sitting at; text typed without a keyboard gets
  the Shift a US keyboard needs, so with another layout there a few symbols
  can come out differently. With TigerVNC,
  and wayvnc on a screen of its own, the desktop takes the size of your
  window or screen.
- **Windows Home**, or anything else without Remote Desktop: install a VNC
  server, such as TightVNC, UltraVNC or RealVNC Server.
- **A virtual machine** under QEMU, Proxmox or libvirt: connect to its VNC
  console, the address and port its settings give. Keys reach it by their
  place on the keyboard, and the machine's own keyboard layout decides what
  they type, so set that layout to your keyboard's.

A server that encrypts its connections shows a fingerprint the first time,
as SSH does. Check it against the server's own, and OpenScreens will stop
if that computer ever presents another, or stops presenting one and asks
for your password without.

| Server | Sign-in | Tried against |
|---|---|---|
| TigerVNC | VNC password, user name and password, TLS, RSA-AES | TigerVNC 1.15 |
| wayvnc | as Raspberry Pi OS sets it up, or none | wayvnc 0.9.1 |
| x11vnc | VNC password, with or without TLS | x11vnc 0.9.17 |
| TurboVNC | VNC password, with or without TLS | TurboVNC 3.3.2 |
| KDE's Desktop Sharing (krfb) | VNC password, with unattended access | krfb 25.04 on X11 |
| TightVNC | VNC password | TightVNC 2.8.91 on Windows 11 |
| UltraVNC | VNC password | UltraVNC 1.8.3.2 on Windows 11 |
| QEMU's console | none | QEMU 11.1, with Windows 11 in it |
| RealVNC Server | RSA-AES, as TigerVNC and wayvnc implement it | not yet a RealVNC server itself |

TigerVNC, x11vnc, wayvnc, TurboVNC and KDE's Desktop Sharing are run for
real: [`scripts/compat-lab`](scripts/compat-lab) starts them in fifteen
configurations and tests typing, the pointer, the clipboard, resizing and
encryption against each. TightVNC and UltraVNC were tried by hand against
Windows 11: typing English, Turkish and accented text, the pointer, the
clipboard both ways, and signing in to Windows through TightVNC. QEMU's
console was tried with typing and the pointer. If you run one of the others, or
yours behaves differently, [say how it
went](https://github.com/burakgon/OpenScreens/issues/1).

### From outside your network

Screen sharing is not something to expose to the internet. Two good ways to
reach a computer from elsewhere:

- **Tailscale.** Install it on both ends and connect to the computer's
  tailnet name. Everything travels inside WireGuard.
- **An SSH tunnel.** Turn on **Remote Login** next to Screen Sharing, then in
  the computer's settings switch on **Connect Through SSH**. Nothing but SSH
  has to be reachable. High Performance mode sends its picture over UDP, which
  a tunnel does not carry, so a tunnelled session runs in Standard.

## How a session is protected

| | Sign-in | Keystrokes | Picture, clipboard, sound and files |
|---|---|---|---|
| Mac, High Performance | Encrypted | Encrypted | Encrypted (AES, with SRTP for video and sound) |
| Mac, Standard or Full Quality | Encrypted | Encrypted | **Not encrypted** |
| Any computer through an SSH tunnel | Encrypted | Encrypted | Encrypted |
| Windows, over Remote Desktop | Encrypted | Encrypted | Encrypted (TLS), and the microphone too |
| VNC server with TLS or RSA-AES | Encrypted | Encrypted | Encrypted |
| VNC server with RSA-AES for the sign-in only | Encrypted | Not encrypted | Not encrypted |
| VNC server with a VNC password | Challenge–response | Not encrypted | Not encrypted |

Files here are the ones you send to a Mac over Screen Sharing, and those in
the folders you share with a Windows PC. **Browse Files** goes over SSH, and
is encrypted whatever the mode.

On your own network that is usually fine. Across networks you do not control,
use Tailscale or an SSH tunnel. The statistics overlay always says which of
these a session is.

## Building from source

You need Xcode 27.2 or later on macOS 26 or later.

```sh
git clone https://github.com/burakgon/OpenScreens.git
cd OpenScreens
cp Config/Signing.example.xcconfig Config/Signing.xcconfig   # then set your team
open OpenScreens.xcodeproj
```

Choose the **OpenScreens** scheme for the Mac or **OpenScreens iOS** for
iPhone and iPad, and run. Building for a simulator needs no team at all.

### On your own iPhone or iPad

An app you build yourself has no limit in it and nothing for sale. Any Apple
Account will do for that, one that costs nothing too. In
`Config/Signing.xcconfig` set `DEVELOPMENT_TEAM`, and a bundle identifier of
your own. An account that costs nothing has no iCloud for its apps, so take it
out there as well, with the line that is there for it: your library then stays
on that one device. What such an account signs also runs for seven days only,
and has to be installed from Xcode again after that.

The Xcode project is generated from [`project.yml`](project.yml) with
[XcodeGen](https://github.com/yonaskolb/XcodeGen) and checked in, so you only
need XcodeGen if you change the project's structure.

### Tests

```sh
swift test --package-path Packages/OpenScreensKit
```

runs the unit tests and the end-to-end tests, which connect a real session to
a small screen-sharing server on loopback. The Remote Desktop client is a
package of its own, which builds and tests on Linux too:

```sh
swift test --package-path Packages/RDP
```

Its tests check NTLM against the example in Microsoft's specification, and
the codecs against FreeRDP's own decoder, on bitmaps a Windows 11 server
sent and on ones FreeRDP encoded. The SSH tests start a private,
unprivileged `sshd` and skip themselves where that is not possible. The
interface tests drive the iPhone app with touches and key presses:

```sh
xcodebuild test -project OpenScreens.xcodeproj -scheme "OpenScreens iOS" \
  -destination "platform=iOS Simulator,name=iPhone 18 Pro"
```

No computer to connect to? `swift run --package-path Packages/OpenScreensKit
openscreens-demo-server` shows a drawn desktop on port 5900.

To try a change against real servers, `scripts/compat-lab/lab.sh test` starts
TigerVNC, x11vnc, wayvnc, TurboVNC and KDE's Desktop Sharing in a container
and runs a session against each. `lab.sh speed` counts how often a change
arrives from one that is far away. It needs Docker, and
[its own page](scripts/compat-lab/README.md) says more.

To see what a change does to the picture, `scripts/glass-bench/bench.sh`
measures a session on the display itself: frames shown, refreshes late and
processor use. [Its own page](scripts/glass-bench/README.md) says how.

## How it is put together

```
Apps/                    Thin app targets for macOS and iOS
Packages/OpenScreensKit/
  OpenScreensCore        Library, sync, discovery, SSH, key translation — no UI
  OpenScreensUI          SwiftUI interface, session controller, the two canvases
  RFBTestServer          A tiny screen-sharing server for tests and demos
Packages/RDP             The Remote Desktop client: OpenScreens' own
Vendor/rootshell-vnc     The protocol engine, with local changes as commits
```

[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) walks through it,
[docs/apple-screen-sharing-notes.md](docs/apple-screen-sharing-notes.md)
records what was learned about Apple's protocol along the way, and
[docs/PERFORMANCE.md](docs/PERFORMANCE.md) says how fast it is and how that
is measured.

## Known limits

- A Mac someone else is logged in to offers a session of your own beside
  theirs only in High Performance. In Standard and Full Quality it shares
  their screen.
- In High Performance with the desktop sized to fit, macOS takes the Mac's
  own display offline for the session. Its speakers are silent until the
  session ends, even with the Mac's sound turned off in OpenScreens, and
  with Night Shift on, the display can come back without its tint until
  Night Shift is turned off and on again. macOS does that, not the app.
  With Remote Display, the Mac keeps its display, its sound and its Night
  Shift.
- Emoji and other characters outside Unicode's basic plane cannot be typed
  into a Mac as keystrokes. Paste them instead.
- An SSH server that only offers an RSA host key, or only
  keyboard-interactive sign-in, is not supported.
- A VNC server without the clipboard extension, such as TightVNC, carries
  only the characters of Western European languages on its clipboard:
  others arrive as `?`. Typing them works.
- A QEMU console takes keys, not characters, so what can be typed into one
  is what its keyboard layout has. Text typed from the on-screen keyboard
  goes as the keys of a US keyboard.
- A VNC server that offers TLS only without a certificate (VeNCrypt's
  anonymous types) or only UltraVNC's MS-Logon cannot be signed in to, and
  neither can one that wants a user name and password sent unencrypted.
  Give it a VNC password, or tunnel through SSH.
- iPadOS keeps ⌘Tab, ⌘Space, ⌘Q, ⌘H, ⌘M, ⌥⌘D and the screenshots for
  itself, whatever an app asks for.
  [Use ⌥ as ⌘](#what-it-does) is the way around it.
- Over Remote Desktop there is no second display, no camera and no printer,
  files go through shared folders and not through the clipboard, and the
  picture comes as Windows' bitmaps rather than video: fast
  on a local network, heavier than it could be on a slow one. A server
  that wants Remote Desktop licensing (a Remote Desktop Services host), a
  Remote Desktop Gateway or a Connection Broker's redirection cannot be
  reached yet, and signing in is with a password, not a smart card.

## OpenScreens Pro

This page used to say that OpenScreens is free, and stays free, and so did the
notes of version 1.6.6. For the Mac app, the Linux app and the source nothing
changes: they cost nothing and have no limit. For the iPhone and iPad app from
the App Store that promise no longer holds in full, and this is where it is
taken back. One thing has a limit in that app, and OpenScreens Pro takes the
limit away.

The app itself is a free download. OpenScreens Pro is the one thing for sale
in it. It takes the daily limit off High Performance, and does nothing else.
How it is paid for is up to you:

| | In the United States | |
|---|---|---|
| **Monthly** | $2.99 a month | |
| **Yearly** | $14.99 a year | begins with 14 free days |
| **Lifetime** | $29.99 once | never renews |

Elsewhere it costs what the App Store shows you, with tax where there is one.
It is the same Pro each time, on every iPhone and iPad with your Apple
Account. Monthly and Yearly renew by themselves until you cancel. You can do
that in the app, on the page where you bought it, or in your Apple Account's
settings, and you keep Pro until the end of what you have paid for. If you
want to be reminded before the free days are over, turn that on on the same
page.

| | Free | Pro |
|---|:---:|:---:|
| **High Performance**, on Macs with Apple silicon | 20 minutes a day | no limit |
| Standard and Full Quality | ✓ | ✓ |
| Windows PCs with their sound, Linux and any other VNC server | ✓ | ✓ |
| Files, SSH tunnels, Tailscale, Picture in Picture, the trackpad and the rest | ✓ | ✓ |

**Who does not need it.** Whoever uses the Mac app, the Linux app or an app
built from the source: they have no limit and sell nothing. Whoever has a Mac
with an Intel processor or with macOS 13 or earlier, which has no High
Performance. And whoever gets by with 20 minutes a day: there is nothing else
you are missing.

**What counts** is High Performance that is on your screen or in the Picture
in Picture window. Nothing else does, and nothing is saved up for another day.

**When the minutes are used up**, the session connects again by itself in
Standard, which takes a moment, and goes on where it was. The app says so
five minutes and one minute before. The next day High Performance is back.
Until then a session with a Mac is different in this:

- **There is no sound.** A Mac sends its sound only in High Performance.
- **The desktop is not made to fit.** You see it in the size it has on the
  Mac, to zoom and to move around in: not in HDR, and not as two virtual
  displays.
- **The picture, the clipboard and files you send to the Mac are not
  encrypted**, as [the table above](#how-a-session-is-protected) says. What
  you type is. On a network you do not trust, reach the Mac over Tailscale or
  through an SSH tunnel. Both encrypt all of it, and both are free here.
- **There is no session of your own** on a Mac somebody else is using.
  Standard would show you their screen, so such a session ends instead of
  going on, and says so.

**How it asks.** The page that sells Pro opens by itself four times at most, a
week or more apart, and only after you have closed a session: the first time
once you have seen High Performance for three minutes, and after that on a day
on which at least half of the minutes are used. Not if you have just said no,
and never before a session or over one. Apart from that there is a line above your
computers with what is left today, a button in the notice of the last minute,
in the one that says that they are used up and where a session of your own has
ended, an entry in the menu where the mode of a session is chosen, and one in
Settings. A Mac's own settings say how many minutes there are.

**Why it costs something.** The limit has no technical reason: High
Performance costs this project nothing while you use it. It is there so that
those who use it a lot pay for the work on OpenScreens, and what they pay goes
to [the one who makes it](#who-makes-it). High Performance is not one person's
work. It began with
[rootshellVNC](https://github.com/kitknox/rootshell-vnc) by Kit Knox, who
gave it away under the MIT License. HDR in it came from
[MohammadAG](https://github.com/MohammadAG), the session of your own on a Mac
in use from [zlangbert](https://github.com/zlangbert), and much of how it holds
up on a bad network from [Kh05ifr4nD](https://github.com/Kh05ifr4nD) and
[GuiNah](https://github.com/GuiNah). [The change log](CHANGELOG.md) says who
made what.

The App Store knows who bought it, and
[the privacy policy](PRIVACY.md#if-you-buy-openscreens-pro) says who else is
told, which is RevenueCat, and what. This page also used to say “no
analytics”. The sales are counted now. How you use the app still goes to
nobody. The code that sells it is here with the rest, in
[`Pro`](Packages/OpenScreensKit/Sources/OpenScreensUI/Pro).

## Questions people ask

**Does it work with Windows and Linux?** It controls them: Windows over
Remote Desktop, built into it, and Linux through a VNC server:
[how](#windows-linux-and-raspberry-pi). The app itself runs on Mac, iPhone
and iPad, and on Linux as a preview.

**Will there be a version for Windows, Linux or Android?** Linux has a
start: [a preview](Apps/Linux/README.md) that connects to Windows PCs over
Remote Desktop, with their sound, the microphone and shared folders, built
from the same client code as the other apps. VNC and Macs are not in it
yet. Windows and Android have nothing so far: the
interface is SwiftUI and the picture is decoded with Apple's video
frameworks, so each would be another app. If you want one,
[say which](https://github.com/burakgon/OpenScreens/issues/3): that is how
it gets decided.

**How does High Performance mode hold up on a slow connection?** The remote
Mac lowers the bitrate and then the resolution as the connection gets
worse, the way it does for Apple's own app; the statistics overlay shows
both as it happens. When the connection is slow or drops packets, Standard
is the better choice: it runs over TCP, works through SSH tunnels and VPNs,
and with **Thousands of Colours** sends about half as much.

**Where is the iPhone app?** On its way to the App Store, with version
1.11.0. Not to those of France and mainland China for now, which ask for
papers of their own. Everywhere it can also be
[built from the source](#on-your-own-iphone-or-ipad), which takes a Mac with
Xcode and an Apple Account.

**Is it free?** On the Mac, on Linux and built from the source, all of it.
In the iPhone and iPad app from the App Store, all of it but one thing:
High Performance runs for 20 minutes a day there, and
[OpenScreens Pro](#openscreens-pro) takes that limit away. In the United States
it is $2.99 a month, $14.99 a year, or $29.99 once. What is published here
under the GPL is yours to use, to change and to pass on, and that cannot be
taken back.

**I have an older version. How do I update?** From 1.3.0 on the Mac app
does it itself: a new version is announced at the top of the library, and
one click installs it. Versions 1.2.0 and earlier do not look for updates,
so from one of them it is done by hand, once: download the
[latest release](https://github.com/burakgon/OpenScreens/releases/latest)
and drag it over the copy in Applications. Your library and your saved
passwords are not kept in the app, and stay where they are.

**There are many remote desktop apps. Why trust this one?** You do not
have to take it on trust. The source is all here, under the GPL, and the
Mac app is built from it, signed and notarised. There is no account
and no server of this project's: a session goes from your device to your
computer with nothing of ours in between. Besides the computers you connect
to, the app talks to iCloud, to keep your library the same on your devices;
to GitHub, for updates to the Mac app; and to Tailscale's API, if you give
it a key for that. Each can be turned off. If you buy
[OpenScreens Pro](#openscreens-pro) on an iPhone or iPad, that purchase is
recorded with RevenueCat, which hears nothing of anybody who does not.
Passwords stay in your keychain.
[How a session is protected](#how-a-session-is-protected) says what is
encrypted and what is not, [the security policy](SECURITY.md) says what an
update has to pass, [the privacy policy](PRIVACY.md) says what is kept on
your device and what goes where, and since 1.2.0 the notes of a release say
what was tried and what was not.

## Contributing

Bug reports, ideas and pull requests are welcome — see
[CONTRIBUTING.md](CONTRIBUTING.md). Security problems go through
[SECURITY.md](SECURITY.md), not the issue tracker.

## Who makes it

OpenScreens is made by [Burak Goncu](https://github.com/burakgon), with
[the people who have sent it their work](https://github.com/burakgon/OpenScreens/graphs/contributors).
It asks for no account, and on the Mac and on Linux it costs nothing. On
iPhone and iPad, buying [OpenScreens Pro](#openscreens-pro) helps to pay for
the work on it. Two things help it along as well:

- **A star**, with the button at the top of this page. It is how an
  open-source project gets found.
- **Following along** on [GitHub](https://github.com/burakgon),
  [X](https://x.com/bgnceo) or
  [LinkedIn](https://www.linkedin.com/in/burak-g%C3%B6nc%C3%BC-66a01086),
  where what comes next is said first.

The Mac app asks for the same, once it has been of use: a card at the foot
of the library after a few sessions, at most twice, and a line in what is
new after an update. It counts those sessions on the device and sends
nothing.

## Acknowledgements

OpenScreens stands on [rootshellVNC](https://github.com/kitknox/rootshell-vnc)
by Kit Knox, which implements RFB and Apple's Screen Sharing extensions, and
on [SwiftNIO](https://github.com/apple/swift-nio) and
[SwiftNIO SSH](https://github.com/apple/swift-nio-ssh) from Apple and
[BigInt](https://github.com/attaswift/BigInt) by Károly Lőrentey. The Mac app
updates itself with [Sparkle](https://sparkle-project.org).

## License

OpenScreens is free software, under the
[GNU General Public License, version 3](LICENSE) or (at your option) any
later version. Releases up to 1.6.5 were made under the MIT License; the
parts of OpenScreens still under it are listed in [NOTICE.md](NOTICE.md).

OpenScreens is an independent project. It is not affiliated with, or
endorsed by, Apple or any maker of remote-desktop software. Mac, iPhone,
iPad and macOS are trademarks of Apple Inc.
