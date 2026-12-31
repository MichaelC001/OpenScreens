# Privacy policy

*For OpenScreens on iPhone, iPad, Mac and Linux. In effect since 1 January
2027, and changed for version 1.11.0, the first that has something to buy.*

**OpenScreens collects nothing about you, unless you buy something in it.**
It has no account, no advertising and no tracking, it tells nobody how you use
it, and there is no server of this project's for it to send anything to. What
you do in it goes between your device and the computers you connect to.

The one thing there is to buy is OpenScreens Pro, in the iPhone and iPad app
from the App Store. If you buy it, a record of that purchase goes to
RevenueCat, which keeps the developer's books:
[what is in it, and what becomes of it](#if-you-buy-openscreens-pro). If you
do not, RevenueCat never hears of you.

This page says what is kept, where it goes, and who else is part of it.
OpenScreens is made by [Burak Goncu](https://github.com/burakgon), who is
“the developer” below.

## What stays on your device

- **Your library**: the names, addresses, user names, notes and settings of
  the computers you add, and the last ten automatic backups of it, which have
  no passwords in them. OpenScreens also remembers which Macs turned out to
  have no High Performance, and on which you last had a session of your own.
  Shortcuts and Siri on your device can see the names and addresses, so that
  they can connect to one for you.
- **Passwords, SSH keys and Tailscale keys**, in the system's keychain. The
  preview for Linux does not keep passwords.
- **The keys and certificates** of computers you chose to trust, which
  folders you share with a computer, and your preferences.
- **Previews**: a small picture of each computer's screen, from your last
  session with it. The app's settings turn them off and clear them, under
  **Privacy**, or **Privacy & Backup** on iPhone and iPad. Nothing else of
  what a computer shows is kept, but for the screenshots you take of it.
- **How much you use the app**, as far as it needs to know that itself: on a
  Mac to ask you for a star after a while, and on an iPhone or iPad to have
  the App Store ask you for a rating. The app from the App Store also counts
  today's minutes of High Performance, unless you have OpenScreens Pro, and
  whether you have seen what Pro is, so that it does not show you that again
  and again. That is a few numbers and dates, with nothing in them about your
  computers.
- **That you have OpenScreens Pro**, if you bought it, until when it is paid
  for, and the App Store's number of the purchase, so that a record of it is
  sent once and not at every launch.
- **A reminder**, if you ask for one before the free days of a subscription
  end. Your device makes it and shows it, and nobody else hears of it. It is
  the only notification the app has.
- **Whether a Mac is at its login window**: to offer your password there,
  OpenScreens looks for the words of one in the picture, and does that on
  your device. The offer can be turned off in the computer's settings.

**Erase All Content and Settings**, in the same place, deletes this, all but
how much you use the app and that you have Pro: today's minutes would begin
again otherwise, and the purchase would be recorded once more. It asks whether
to do so on this device only, which leaves your keychain and iCloud as they
are, or on all your devices, which deletes the passwords and the copy in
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
- **Apple's App Store**, in the iPhone and iPad app that comes from there: to
  ask what OpenScreens Pro costs, to buy it, and to find out whether you have.
- **RevenueCat**, only once you have bought OpenScreens Pro. See below.

These have privacy policies of their own:
[Apple](https://www.apple.com/legal/privacy/),
[Tailscale](https://tailscale.com/privacy-policy),
[GitHub](https://docs.github.com/site-policy/privacy-policies/github-privacy-statement)
and [RevenueCat](https://www.revenuecat.com/privacy/).

Nothing about you is sold, and nothing is given to anybody else.

## If you buy OpenScreens Pro

Apple takes the payment. The developer never gets your name, your email
address, your Apple Account or how you paid.

- **What is recorded.** The app sends
  [RevenueCat](https://www.revenuecat.com) the App Store's own signed record
  of the purchase. It says what was bought, when, for how much and in which
  country's App Store. It has the App Store's numbers for the purchase and for
  your having the app, and a value by which the app can see, on your device,
  that the record belongs there. It tells nobody else which device that is.
  Your name and your Apple Account are not in the record. From the internet
  address it is sent from, RevenueCat works out the country, as any server
  can. What becomes of the purchase it hears from Apple, and not from the
  app: whether a subscription was renewed, changed, cancelled or not paid for,
  and whether money was given back.
- **When.** Once from each device on which the app finds the purchase, and
  once more if you delete the app there and install it again. It is the same
  purchase each time, and is counted once.
- **What for.** To know how many people buy Pro, how they pay for it, how
  many go on, and how many give it back. It is used for nothing else, not for
  advertising and not to follow anybody from one app to another.
- **Who gets it.** RevenueCat, and the companies it runs its service with.
  Nobody else. It keeps the record for the developer, on the developer's
  instructions, and may not sell it.
  [Its agreement with the developers it works
  for](https://www.revenuecat.com/dpa/) binds it to protect the record as this
  page says. RevenueCat is a company in the United States. What it gets from
  Europe goes there under the European Union's standard contractual clauses.
- **For how long.** For as long as OpenScreens Pro is sold, or until you ask
  for it to be deleted. If the developer leaves RevenueCat, RevenueCat deletes
  it within three months, and from its backups generally within three more.
- **To have it deleted**, or to see it, [ask the
  developer](#questions-and-changes-to-this-page), with the order number from
  the receipt Apple sent you. Ask privately: that number is nobody else's
  business. You keep OpenScreens Pro. Whether you have it is between your
  device and the App Store. If you install the app again after that, or on
  another device, it sends the record once more: then ask again.

Pro does not depend on this record. It works whether or not the record
arrives, and stays yours if you have it deleted. The developer keeps it
because whoever sells something has to know what was sold and what was given
back.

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

Buying OpenScreens Pro in a beta costs nothing. The record of it goes to
RevenueCat like any other, marked as a test.

What Apple shows is used to find out what is wrong with OpenScreens and to
answer you, for nothing else, and nobody else gets it. Apple keeps feedback
for one year, and crash reports and the rest until what is wrong is put right,
as its page on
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

OpenScreens is not made for children, and knows nothing of anybody's age. What
a child buys with a parent's approval is recorded as above, with nothing in it
that says who it was.

## Questions, and changes to this page

Ask in the [Discussions](https://github.com/burakgon/OpenScreens/discussions),
or, if others are not to read it, by email at
[contact@bgnresearch.com](mailto:contact@bgnresearch.com) or
[privately on GitHub](https://github.com/burakgon/OpenScreens/security/advisories/new).
What you write is used to answer you, and for nothing else.
What was changed here, and when, is in
[the history of this page](https://github.com/burakgon/OpenScreens/commits/main/PRIVACY.md).
You need not take its word for any of this: OpenScreens is open source, and
everything it does is [there to read](https://github.com/burakgon/OpenScreens).
