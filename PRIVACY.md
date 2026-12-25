# Privacy policy

*For OpenScreens on iPhone, iPad, Mac and Linux. In effect since 25 December
2026.*

**OpenScreens collects nothing about you.** It has no account, no
advertising, no analytics and no tracking, and there is no server of this
project's for it to send anything to. What you do in it goes between your
device and the computers you connect to.

This page says what is kept, where it goes, and who else is part of it.
OpenScreens is made by [Burak Goncu](https://github.com/burakgon), who is
“the developer” below.

## What stays on your device

- **Your library**: the names, addresses, user names, notes and settings of
  the computers you add, and the last ten automatic backups of it, which have
  no passwords in them. Shortcuts and Siri on your device can see the names and
  addresses, so that they can connect to one for you.
- **Passwords, SSH keys and Tailscale keys**, in the system's keychain. The
  preview for Linux does not keep passwords.
- **The keys and certificates** of computers you chose to trust, which
  folders you share with a computer, and your preferences.
- **Previews**: a small picture of each computer's screen, from your last
  session with it. The app's settings turn them off and clear them, under
  **Privacy**, or **Privacy & Backup** on iPhone and iPad. Nothing else of
  what a computer shows is kept, but for the screenshots you take of it.
- **Whether a Mac is at its login window**: to offer your password there,
  OpenScreens looks for the words of one in the picture, and does that on
  your device. The offer can be turned off in the computer's settings.

**Erase All Content and Settings**, in the same place, deletes this. It asks
whether to do so on this device only, which leaves your keychain and iCloud as
they are, or on all your devices, which deletes the passwords and the copy in
iCloud as well. Deleting the app alone does not: the keychain and iCloud are
the system's, and keep what is in them.

A Mac can also let programs on that same Mac, such as an assistant, read and
change the library. That is off until you turn it on, never includes
passwords, and cannot be reached from another computer.

## What goes to the computers you connect to

Controlling a computer means sending it things. That computer gets, and
nobody else does:

- your user name and password for it, or a proof that you know the password;
- the keys you press, where you point and what you scroll;
- what you copy, while **Share Clipboard** is on for it. On iPhone and iPad
  the system asks you before OpenScreens may read what another app copied;
- the files you send it, and what is in the folders you share with it;
- your microphone, if you turn it on for that computer, and then only while a
  program there is recording. On Mac, iPhone and iPad a sign in the session
  says so for as long as it lasts, and pressing it mutes the microphone. The
  Picture in Picture window has the sign too. OpenScreens keeps no recording;
- what it needs to know of your device: a name for it, the size of its screen
  and its keyboard layout. On iPhone and iPad the name is only “iPhone” or
  “iPad”. A Mac in High Performance mode is also told the model of your
  device and the version numbers of its system and of OpenScreens.

It goes there directly, or the way you chose: over Tailscale, or through an
SSH tunnel. Not every kind of session is encrypted, and
[the README says which are](README.md#how-a-session-is-protected). What
becomes of it on the other computer is up to whoever runs that computer.

The **demo computer** is not a computer. OpenScreens draws it, and what you
write, draw or say there stays in the memory of your device until you close
it.

## What goes to others

- **Apple's iCloud.** While **Sync Library with iCloud** is on, which it is
  until you turn it off in the app's settings, your library is kept in your
  own iCloud account, so that it is the same on all your devices.
  Passwords are not part of it. They, and your SSH and Tailscale keys, go to
  your other devices through iCloud Keychain if you use that. The developer
  cannot see any of it. **Erase on All My Devices** removes it from iCloud.
- **Tailscale.** If you give OpenScreens an access token or an OAuth client,
  it uses that to ask Tailscale for the list of your devices, and for nothing
  else. It stops when you take that out or turn Tailscale off in the app's
  settings. Without either, a Mac asks the Tailscale app on that Mac, if there
  is one, and nothing leaves it.
- **GitHub.** The Mac app looks once a day, at this project's releases there,
  for a new version, and downloads it from there. GitHub sees the address you
  connect from and which version you have, as any website does.
  **Settings › Updates** turns it off. On iPhone and iPad, and on Linux, the
  app does not do this.

These have privacy policies of their own:
[Apple](https://www.apple.com/legal/privacy/),
[Tailscale](https://tailscale.com/privacy-policy) and
[GitHub](https://docs.github.com/site-policy/privacy-policies/github-privacy-statement).

Nothing is sold, and nothing is given to anybody else.

## If you test a beta with TestFlight

Apple then collects some things about the beta and shows them to the
developer: how often it was opened and crashed, crash reports, when you
installed it, which version you have, and the model, system and language of
your device. It is TestFlight that does this, not the app, and Apple does not
let testers opt out of it.

- **Your name and email address** are not shown to the developer if you join
  with a public link. If you were invited by email, they are.
- **Feedback you send** comes with what you wrote, the screenshot you chose,
  and your email address if you gave one. A screenshot can show what was on
  the computer you were connected to, so look at it before you send it.

It is used to find out what is wrong with OpenScreens and to answer you, for
nothing else, and nobody else gets it. Apple keeps feedback for one year, and
crash reports and the rest until what is wrong is put right, as its page on
[TestFlight and privacy](https://www.apple.com/legal/privacy/data/en/test-flight/)
says. To see what there is about you, or to have it deleted, ask the
developer. Deleting the beta stops it.

If you let your iPhone or iPad **share analytics with app developers**, which
is in its own settings, Apple passes on crash reports of the released app too,
without saying who you are.

## Permissions

- **Local network**: to find the computers near you, and to connect to them.
- **Microphone**: for the computers you turn it on for, and the recorder of
  the demo computer.
- **Photos**, on iPhone and iPad: when you choose **Save Image** for a
  screenshot of a session. OpenScreens can then add that picture, and cannot
  see any you have.
- **Face ID or Touch ID**: only if you lock the app with it. The system does
  the checking, and tells OpenScreens yes or no.

You can take each of them back in the system's settings, at any time.

## Children

OpenScreens is not made for children, and collects nothing from them either.

## Questions, and changes to this page

Ask in the [Discussions](https://github.com/burakgon/OpenScreens/discussions),
or, if others are not to read it,
[privately](https://github.com/burakgon/OpenScreens/security/advisories/new).
What was changed here, and when, is in
[the history of this page](https://github.com/burakgon/OpenScreens/commits/main/PRIVACY.md).
You need not take its word for any of this: OpenScreens is open source, and
everything it does is [there to read](https://github.com/burakgon/OpenScreens).
