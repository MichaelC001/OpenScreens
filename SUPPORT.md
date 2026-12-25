# Help and support

## Trying the app without another computer

There is a small computer in the app itself: **Try the Demo Computer**, in a
library that is still empty, in **Settings** on iPhone and iPad, and in the
**Help** menu on a Mac. OpenScreens draws it on your device and connects to
nothing. It has text to write and to copy, something to draw on, a tune to
hear and a recorder for the microphone, so typing, touch, the clipboard,
sound and Picture in Picture can all be tried on it.

## Getting your computer ready

| To control | Turn on there |
|---|---|
| A Mac | **Screen Sharing**, in System Settings › General › Sharing |
| A Windows PC | **Remote Desktop**, in Settings › System. Windows Home does not have it, and needs a VNC server |
| Linux | A VNC server, such as TigerVNC, x11vnc, wayvnc or KDE's Desktop Sharing |
| A Raspberry Pi | **VNC**, in Raspberry Pi Configuration › Interfaces |

Then pick the computer from **Nearby** in OpenScreens, or choose
**Add Computer** and type its name or address. Sign in with your account on
that computer. [Getting started](README.md#getting-started) goes through it
step by step, and says how to reach a computer from outside your network.

## With your fingers

The first button of a session's controls changes between **Touch**, where you
touch what you want to click, and **Trackpad**, where the whole screen moves
the pointer.

| To | On iPhone and iPad |
|---|---|
| Click | Tap. In Trackpad the click is where the pointer is |
| Move the pointer | Drag with one finger |
| Right-click | Tap with two fingers |
| Scroll | Drag with two fingers |
| Drag something | Touch and hold, then drag |
| Zoom the picture | Spread or pinch two fingers |
| Move a zoomed picture | Drag with three fingers |

The controls go away when you touch the picture. The small handle at the edge
of it brings them back.

## When it does not work

- **The computer does not answer.** Is it awake, and on the same network or
  tailnet? Your device has to let OpenScreens onto the local network too:
  **Privacy & Security › Local Network**, in the Settings app on iPhone and
  iPad and in System Settings on a Mac.
- **The password is refused.** It is the one of your account on that
  computer. For a Microsoft account it is that account's password, not the
  PIN. A VNC server may have a password of its own.
- **There is no sound.** A Mac sends it in High Performance mode, with the
  desktop sized to fit. A Windows PC sends it over Remote Desktop. A VNC
  server has none.
- **The microphone is not heard.** It is turned on for each Windows PC in
  that computer's settings, and your device has to let OpenScreens use it.
  A red sign in the session says when it is heard, and pressing that mutes it.

More is in the README: [known limits](README.md#known-limits) and
[questions people ask](README.md#questions-people-ask).

## Asking

- **Something is wrong:** [report a problem](https://github.com/burakgon/OpenScreens/issues/new/choose).
  Everyone can read what is written there, so leave out passwords and
  addresses.
- **A question or an idea:** [Discussions](https://github.com/burakgon/OpenScreens/discussions).
- **In the TestFlight beta:** take a screenshot in the app and share it as
  feedback, or choose **Send Beta Feedback** in TestFlight. Only the developer
  and Apple get to see it.
- **A security problem:** [privately, please](SECURITY.md).

What OpenScreens does with your data, which is little, is in the
[privacy policy](PRIVACY.md).
