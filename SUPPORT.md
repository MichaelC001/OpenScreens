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

Then pick a Mac or a VNC server from **Nearby** in OpenScreens, or choose
**Add Computer** and type its name or address, as for every Windows PC. Sign in
with your account on that computer. [Getting started](README.md#getting-started) goes through it
step by step, and says how to reach a computer from outside your network.

## With your fingers

The hand among a session's controls changes between **Touch**, where you touch
what you want to click, and **Trackpad**, where the whole screen moves the
pointer.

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
- **The session went from High Performance to Standard.** Today's
  [High Performance](#openscreens-pro) was used up, or the connection could
  not carry it. **Show Connection Statistics** says which mode a session is in.
- **The microphone is not heard.** It is turned on for each Windows PC in
  that computer's settings, and your device has to let OpenScreens use it.
  A red sign in the session says when it is heard, and pressing that mutes it.

More is in the README: [known limits](README.md#known-limits) and
[questions people ask](README.md#questions-people-ask).

## OpenScreens Pro

In the iPhone and iPad app from the App Store, High Performance runs for 20
minutes a day. OpenScreens Pro, in the app's settings, takes that limit away.
You can pay for it by the month, by the year, or once. Everything else is there
without it, and the apps for the Mac and for Linux have no limit.

- **When the 20 minutes are used up**, the session goes on in Standard. It has
  no sound then, the Mac's desktop keeps its own size instead of fitting your
  screen, and the picture, the clipboard and files you send to the Mac are not
  encrypted: over Tailscale or through an SSH tunnel they are. A session of your own on a Mac somebody
  else is using ends, since Standard would show you their screen.
- **The next day** there are 20 minutes again. A session you had left open
  goes back to High Performance when you come back to the app. You can also
  choose High Performance in the session's menu, under **Mode**.
- **Only High Performance on your screen counts**, and in the Picture in
  Picture window. Standard, Full Quality, Windows PCs and the demo computer
  never do.
- **It is bought, and not there?** Choose **Restore Purchases** in Settings ›
  OpenScreens Pro, with the Apple Account it was bought with. Pro is there on
  every iPhone and iPad with that account.
- **To cancel a subscription**, open Settings › OpenScreens Pro and choose
  **Manage or Cancel**. It is also in your device's Settings, under your name,
  **Subscriptions**. You keep Pro until the end of what you have paid for.
  Deleting the app does not cancel it.
- **The free days.** A year begins with 14 of them, once for each Apple
  Account. The same page says when they end and what is charged then, and can
  remind you two days before. If you cancel at least a day before they end,
  nothing is charged.
- **The payment did not go through.** The App Store tries again by itself. The
  same page says so, and leads to where you can change how you pay.
- **You subscribe, and would rather pay once.** The same page offers
  Lifetime. Cancel your subscription after that: nobody can do it for you, and
  it renews until you do.
- **It is waiting for approval.** Whoever approves purchases in your family
  gets the request on their own device. Pro comes on by itself once they have
  agreed. If they turn it down, you can ask again.
- **To give it back**, ask Apple for a refund at
  [reportaproblem.apple.com](https://reportaproblem.apple.com). The developer
  cannot do that for you.
- **It does nothing for** a Mac with an Intel processor or with macOS 13 or
  earlier, which have no High Performance, for Windows, Linux and a
  Raspberry Pi, or for a session through an SSH tunnel.

## Asking

- **Something is wrong:** [report a problem](https://github.com/burakgon/OpenScreens/issues/new/choose).
  Everyone can read what is written there, so leave out passwords and
  addresses.
- **A question or an idea:** [Discussions](https://github.com/burakgon/OpenScreens/discussions).
- **Not in public, or without a GitHub account:** write to
  [contact@bgnresearch.com](mailto:contact@bgnresearch.com).
- **In the TestFlight beta:** take a screenshot in the app and share it as
  feedback, or choose **Send Beta Feedback** in TestFlight. Only the developer
  and Apple get to see it.
- **A security problem:** [privately, please](SECURITY.md).

What OpenScreens does with your data, which is little, is in the
[privacy policy](PRIVACY.md).
