# Changelog

Notable changes to OpenScreens. Versions follow
[Semantic Versioning](https://semver.org).

## 1.11.0

- **The iPhone and iPad app comes to the App Store, with one thing to buy.**
  It is free to download there, and all of it is free but one thing: High
  Performance, the mode with a Mac's sound and its picture as video, runs
  for 20 minutes a day in it. Then the session goes on in Standard, which has
  no sound, shows the Mac's desktop in its own size instead of one that fits
  the screen, and does not encrypt the picture, the clipboard and files you
  send. A session of your own on a Mac somebody else is using ends instead,
  since Standard would show their screen. OpenScreens Pro takes the limit
  away: by the month, by the year with 14 free days first, or paid once. It is
  there on every iPhone and iPad with the same Apple Account.
  [Why, and what else changes](https://github.com/burakgon/OpenScreens#openscreens-pro).
  <!-- only where Pro is sold -->
- **Nothing is sold in the Mac app.** The iPhone and iPad app comes to the App
  Store as a free download with
  [one thing to buy in it](https://github.com/burakgon/OpenScreens#openscreens-pro).
  The Mac app, the Linux app and an app built from the source have all of it
  and no limit, as before.
  <!-- not where Pro is sold -->
- **The privacy policy has changed for whoever buys it.** The purchase is
  recorded with RevenueCat, which keeps count of sales and subscriptions.
  [The policy](https://github.com/burakgon/OpenScreens/blob/main/PRIVACY.md#if-you-buy-openscreens-pro)
  says what is in that record. Nothing is sent about anybody who buys
  nothing.
  <!-- only where Pro is sold -->
- **Your network is asked for when you look.** An iPhone or iPad asked
  whether OpenScreens may find devices on the local network as soon as the
  app was first opened. It now asks when Nearby is opened, or when you
  connect to a computer there.
- **Sound on iPhone and iPad.** The app lets go of the device's sound once
  you have left it and nothing is playing. With Picture in Picture up the
  sound goes on, and a session that connects again no longer takes it away
  from the window.
- **Your own session stays yours.** On a Mac somebody else is using, High
  Performance gives you a session of your own. Over a network that did not
  carry it, that could turn into Standard by itself, which shows the screen
  of whoever is at the Mac. It stays as it is, or ends and says why.
- **What you have open stays open.** On an iPhone or iPad, a text half
  written in Type Text and files being copied in Browse Files were gone when
  the session had to connect again.
- **Everything in reach on an iPhone.** On most iPhones the red X that ends a
  session was past the end of its controls, which now stand closer together.
  The keyboard covered Cancel and Connect while you signed in to a computer,
  and the card is now above it.
- **Cancel at the lock is an answer.** With the app locked behind Face ID,
  Touch ID or a passcode, Cancel brought the same question straight back.
- **Said once.** In the shortcuts menu for Windows and Linux, Ctrl+Alt+Del
  and Print Screen were written twice, as the name and as the keys.

## 1.10.0

- **A computer to try it on.** Try the Demo Computer opens a small computer
  that the app draws by itself. There is text to write and to copy, something
  to draw on, a tune to hear and a recorder for the microphone, so typing,
  touch, the clipboard, sound and Picture in Picture can be tried with no
  other computer and no network. It is in a library that is still empty, in
  Settings on iPhone and iPad, and in the Help menu on a Mac.
- **See that your microphone is heard, and mute it.** For as long as a
  program on a Windows PC records you, there is a red microphone in the
  session, and in its Picture in Picture window. A press on the one in the
  session mutes it, as ⌃⌥⌘M does on a Mac, and another lets you be heard
  again. While it is muted the microphone is closed, and the program there
  goes on and hears nothing. Not tried yet with a real microphone.
- **Whose work is in the app, and what it does with your data.** Settings
  shows the license of every part of the app in full, and links to the new
  [privacy policy](https://github.com/burakgon/OpenScreens/blob/main/PRIVACY.md).
  In short: OpenScreens collects nothing.
- **Put right on iPhone and iPad.** Settings has a Done button. The fields
  of a computer say what they are for once something is written in them, too.
  Save Image keeps a screenshot of a session among your photos. A menu opened
  in the first seconds of a session no longer closes by itself, and with
  VoiceOver or Switch Control the controls stay. The card that asked for a
  star is gone. What's New leaves out what only the other apps have, and the
  notes of all releases are in Settings.
- **Your keyboards stay yours.** On iPhone and iPad the app looked up which
  keyboards you have, to name a layout to a Windows PC. It goes by the
  languages of your device now, and what you type arrives as before.

## 1.9.0

- **A Windows PC's sound, and your voice there.** Over Remote Desktop, what
  Windows plays now comes out of your Mac, iPhone or iPad, or out of the PC,
  or nowhere, as the PC's settings here say. Turn the microphone on for a
  PC, and Teams, Zoom or whatever else runs there has it as a recording
  device. They hear it while they record and at no other time, and both ways
  work at once. Windows sends the sound compressed, 23 ms at a time, and
  about 60 ms of it wait here, more for a while after the network has
  faltered. Asked for by choodique in #32. Tried with Windows 11 and with
  xrdp by playing tones and recording them, which came through whole, and
  with calls over WebRTC in Edge on Windows 11: both sides could talk at
  once, and a tone was back 0.17 s after it was sent, with no network in
  between. A real microphone, Teams and Zoom have not been tried.
- **Your folders as drives on a Windows PC.** Folders chosen in a PC's
  settings are drives under its This PC, to read and write or only to read,
  and can be added, taken away and made read only while you are connected.
  File Explorer and programs open, copy, rename and delete in them as on any
  disk, and files keep their dates. The PC gets at nothing outside of them:
  no name leads up and out, and no symbolic link is followed. Which folders
  a computer has stays on this device, not in iCloud and not in an exported
  library. Asked for by chris-20 in #34. Tried with File Explorer and
  programs of Windows 11, on copies that were the same afterwards, and with
  xrdp.
- **The same in the app for Linux.** It plays the PC's sound, lends it the
  microphone once you turn that on, and shares folders with it. Sound goes
  through PulseAudio or PipeWire. Tried on Ubuntu 24.04 with a sound card
  and a microphone made of software, against Windows 11.
  <!-- not on iPhone and iPad -->
- **An iPad's keyboard sends its shortcuts there.** ⌘F, ⌥⌘F, ⌘G, ⇧⌘G, ⌘E,
  ⌃⌘S and the ones for spelling went to the menus iPadOS gives every app,
  and now go to the other computer. iPadOS gives no app ⌘Tab, ⌘Space, ⌘Q,
  ⌘H, ⌘M, ⌥⌘D and those for screenshots. For them there is Use ⌥ as ⌘ in a
  computer's settings, which makes the left or the right ⌥ the ⌘ of the
  other computer: ⌥Tab is its app switcher then, and ⌥Q quits. Reported by
  neilio in #49. Found and tried in the Simulator with iPadOS 27.2, not with
  a keyboard on an iPad.
- **Reconnect** starts a session afresh in the same window. It is in the
  session's menus, and ⌃⌥⌘R on a Mac. In High Performance a Mac sends a
  whole picture only as a session begins, so this is what clears a part of
  the screen that lost packets have left wrong, as GuiNah describes in #37.
- **A desktop that fits from the start.** The desktop of a Windows PC, or of
  a VNC server that makes one to fit, had another size than the window until
  the window changed, when its size was only known while the session was
  being connected.

## 1.8.0

- **HDR for High Performance sessions with a Mac.** With HDR turned on in a
  computer's settings, a High Performance session that uses Fit This Display
  and One Display asks the Mac for a ten-bit HDR picture. What is brighter
  than white is shown that way where your display can, in the session, on
  the computer's card and in screenshots. Picture in Picture shows an
  ordinary picture, and a darker one while you are in another app, which was
  not tried on a device. HDR is off until you turn it on. Contributed by
  MohammadAG in #46, who tried it on an iPhone Duo with a Mac. In a window
  on a Mac its brightness was set right with pictures made for that, 100
  nits coming out as white; no Mac that sends HDR was at hand here.
- **High Performance keeps its picture through a bad network.** The picture
  could stop for good, with the session looking well, after more than about
  four seconds of lost pictures, after a gap of some four thousand packets,
  or when the video decoder failed more than once. It is now asked for
  again, and if that does not help the session reconnects. A picture that
  came late can no longer take the place of a newer one, and lost pictures
  are now covered for on Macs whose encoder weighs its predictions, as an M5
  Max's does. From Kh05ifr4nD: a session that had fallen back to Standard
  once can do so again after a reconnect (#43), the picture has the right
  shape when a session goes from Standard to High Performance (#44), packets
  wait for a missing one without being copied (#45), and a loss is reported
  for the frame it was in (#48), which GuiNah had worked out in #37. Tried
  with streams made and recorded for it, not on a network that really fails.
- **Linux and virtual machines over VNC, faster.** TigerVNC, TurboVNC and
  wayvnc, which Raspberry Pi OS uses, are now told once to send what changes
  as it changes, where the app asked for every update and waited for the
  answer. With a computer a tenth of a second away, text that keeps changing
  came 9 times a second from TigerVNC and comes 50 times. A 4K screen in
  full colour is drawn in 3 ms instead of 336, and a busy 4K desktop takes
  18% of a processor core instead of 46%. A session with an idle TurboVNC
  desktop kept a core busy and now takes 2% of one. docs/PERFORMANCE.md says
  how all of this was measured.
- **More VNC servers shown and signed in to as they should be.** wayvnc
  started so that it does not change its size, as with a real display, had
  its picture laid out for a size it had only been asked for. QEMU with
  `lossy=on` came out in wrong colours. A server that offers plain VNC
  authentication inside VeNCrypt was turned away. Each was tried with the
  server itself, except for QEMU's pictures, which were made here.
- **Remote Desktop for long sessions.** A session kept all it had received
  in memory: 892 MB after 400 MB of pictures, where it now holds 2. Windows'
  pictures are decoded in up to 40% less time. A PC that stops answering
  while you connect is given up on instead of being waited for without end,
  Cancel no longer sends the password, and when a PC ends a session you are
  told why. When the window changes size, a text being typed waits and goes
  on, and Caps Lock and held keys are as you left them. A long text pasted
  on the PC no longer stops the picture, and of two texts copied quickly on
  the PC the second arrives. The Linux app, which uses the same client,
  gives back what a session took once its window is closed: after five short
  ones it held 630 MB, and now holds 167. Tried with FreeRDP's own server
  and one made for the tests, not with a real PC.
- **All of a Mac's displays, and clicks where the pointer is.** All Displays
  cut the picture off after the second of three displays. In High
  Performance with Remote Display, a Mac whose main display has another one
  to its left or above it was clicked beside the pointer. Both were found by
  the people behind rootshell-vnc, Kit Knox and Luis Fernandes, and taken
  over from there; Macs arranged like that were not at hand. A button let go
  of after the desktop has shrunk is now let go of inside it, from
  Kh05ifr4nD in #47.
- **Try Again tries again.** After a computer in the library could not be
  reached, Try Again did nothing, and neither did Wake. Both now connect
  afresh, with the address, the settings and the password as they are by
  then, and ask for the password if it has changed.
- **No more keys that stay down.** What you hold is let go of on the other
  computer when a session ends, when the connection is lost and when you
  press Command on top of it. A finger lifted while the session reconnects
  ends its drag, and Shift let go of then is noticed. The app's own
  shortcuts with Control, Option and Command work over a remote screen and
  in full screen again.
- **The Files window copies again.** Upload and Download asked for files and
  then did nothing; only dropping files on the window worked. It also
  connects again after the connection was lost, says which copies failed,
  and copies eight files of a folder at once where the computer allows it:
  200 small files took 7 seconds and take less than one. Closing the window
  or quitting the app in the middle of a copy leaves no partial files
  behind. A file from a Mac that arrives only in part no longer counts as
  downloaded.
- **Your library, safer.** Group tags and Native Touch are no longer lost on
  all your devices when one that still has an older version is updated.
  Putting computers in another order no longer undoes what was changed on
  another device. A setting changed in the library while a session is open
  stays changed. A library that is damaged or cannot be saved is now spoken
  of, one that an iPhone cannot open yet after a restart is left as it is,
  and the daily backup is written every day the app is used. Delete takes
  only the selected computers you can see. Erase All Content and Settings
  takes the automatic backups along.
- **The app's lock covers everything.** With the lock turned on, the app
  switcher of an iPhone or iPad went on showing your library, with the
  names, the addresses and the screens of your computers. Coming back to the
  app with Quick Connect, the settings or a computer's files open showed
  them in front of the lock, ready to be used. Opening a second window on an
  iPad no longer locks the app. Quick Connect reads the clipboard only when
  you press Paste, and the picture of a deleted computer's screen is deleted
  on all your devices.
- **On a Mac.** Keep This Device Awake While Connected, which is on unless
  you turned it off, now keeps a Mac's display awake too, for as long as a
  remote screen can be seen on it. Quitting locks a Mac that is to be locked
  on disconnecting. A Mac's curtain is drawn again after a reconnect. What
  Shortcuts and the MCP server ask for opens with the library's window
  closed.
  <!-- not on iPhone and iPad -->
- **A stricter MCP server.** The address of a computer with a saved password
  can only be changed in the app, so that no program can have the password
  sent elsewhere. Arguments that make no sense are refused with a reason,
  null means the same as leaving a field out, and one request can no longer
  end the app or be waited for without end.
  <!-- not on iPhone and iPad -->
- **Safer with a server that means harm.** Weak numbers in a Mac's key
  exchange are refused, and so is anything sent ahead of the encryption. A
  link in a downloaded folder cannot point out of it. A desktop, a picture,
  a pointer or a clipboard far too large is turned down instead of filling
  the memory, and several numbers that ended the app no longer do. The
  checks of the key exchange and of links come from Kit Knox's
  rootshell-vnc.
- **Connections that end when they should.** A server that says nothing is
  given 20 seconds, one that keeps hanging up is not dialled for ever, and a
  sign-in that failed no longer leaves its connection open. A Mac that ends
  the session is not connected to again. On iPhone and iPad, a link opened
  during a session asks in front of it, and no longer leaves that session
  running out of sight.
- **Less work for your device.** Large libraries, their tags and their
  pictures are drawn with far less work, and Tailscale is asked for its
  devices only while the library can be seen. Cards with tags and cards
  without stand in line.

## 1.7.1

- **High Performance with Fit This Display connects reliably on Macs again.**
  In 1.7.0, sending the virtual display configuration command (`0x1d`) ahead of
  `SetEncodings` caused macOS Screen Sharing (`screensharingd`) to handle the
  display change synchronously before High Performance media negotiation began,
  leaving the session on a black screen labeled Standard and blocking follow-up
  connection attempts while `WindowServer` reconfigured displays. OpenScreens
  now waits for the initial High Performance media stream before requesting the
  virtual display resize, pauses its media startup and reconfiguration watchdogs
  while the remote Mac finishes configuring its replacement audio and video
  streams between Apple media messages 1 and 2, and keeps the toolbar mode
  indicator on High Performance while Apple media negotiation is in progress.

## 1.7.0

- **Runs on macOS 15 (Sequoia) as well.** OpenScreens now runs on macOS 15
  and later while keeping Liquid Glass, toolbar spacers and Observation
  streams on macOS 26 and newer, with frosted materials and
  `withObservationTracking` on macOS 15. Contributed by HaiTang-8 in #42,
  with the remaining macOS 26 glass buttons updated alongside. Built and
  tested against the macOS 15 deployment target; not yet tried on a Mac
  running Sequoia itself.
  <!-- not on iPhone and iPad -->
- **Native touch on Macs running macOS 27.3 or later.** On iPhone and iPad,
  Touch mode in a single-display session with a Mac running macOS 27.3 or
  later now sends finger input directly to the Mac as multitouch reports
  (`0x26`), so swipes and gestures work natively in Mac apps. The toolbar
  icon changes to a pinch hand while native touch is active; older Macs and
  multi-display sessions keep the existing touch controls, and a computer's
  settings have **Use native touch when available** to turn it off.
  Contributed by MohammadAG in #41 and tried on a physical iPhone Duo
  against macOS 27.3.
- **Fitted Mac desktops open at the right size from the start.** In High
  Performance with the desktop sized to fit, OpenScreens now waits briefly
  for the first canvas measurement and sends the virtual display size
  before streaming begins on Macs that support virtual displays, avoiding
  the letterboxed frame and resize just after connecting. Contributed by
  MohammadAG in #39.
- **Better desktop and toolbar layout on iPhone Duo.** Keeps the inner
  desktop and controls steady when the Dynamic Island appears, lets the
  desktop reach the top edge of the upright cover display when the controls
  sit to the side, and keeps the folded landscape toolbar clear of the
  camera while clearing the rounded corners at the camera end. Contributed
  by MohammadAG in #40 and tried on a physical iPhone Duo.
- **High Performance video packets stay in order across overlapping gaps.**
  When two RTP gaps overlapped on a stream, the reorder buffer could
  release a newer pair of packets ahead of an older one even with no packet
  loss, disrupting HEVC decoding and leaving parts of the screen unreadable.
  A single video band now drains in sequence as each gap closes, and
  compound streams keep earlier fragments of a repaired band ahead of its
  repair. Contributed by GuiNah in #38 for #37.
- **Session tabs on the Mac.** OpenScreens enables macOS's native window
  tabs for session windows, so **Window > Merge All Windows**, **Show Tab
  Bar**, dragging tabs between windows and `⌘⇧[` / `⌘⇧]` all work across
  open sessions while leaving the library and file windows on their own.
  Switching tabs keeps every session connected. Turn on **Open New Sessions
  in Tabs** under **Settings > General** to open each new session as a tab
  in an existing session window. This follows chris-20's #36.
  <!-- not on iPhone and iPad -->
- **Tags per group, card and list tags, and more ways to sort.** Groups can
  now own tags (**Group Tags…** in a group's menu, or **Only in [Group]**
  when adding a new tag) that appear only inside that group while global
  tags stay for what spans groups. Tags now appear on each card in the grid
  and in the list view, and can be added or removed from a computer's
  context menu. **View Options** adds sorting by **Address** and
  **Protocol**, drag-and-drop manual reordering in the grid (synced through
  iCloud like the rest of the library), **Group by Tag** with collapsible
  sections, and a **Compact** card size for larger libraries. This follows
  chris-20's #33.
- **An optional local MCP server for the library.** Off by default under
  **Settings > General** on the Mac. Turned on, it listens on `127.0.0.1`
  only (rejecting non-loopback `Host` and `Origin` headers) so local tools
  can list and search computers with their groups and tags, list groups,
  open a session, and add or edit entries. Passwords never leave
  OpenScreens, and requests are refused while the app is locked. This
  follows chris-20's #35.
  <!-- not on iPhone and iPad -->

## 1.6.6

- **⌘Tab and ⌘Space on the remote computer.** Send System Shortcuts sends
  ⌘Q, ⌘W and the like to the remote computer while the pointer is over its
  screen, but ⌘Tab, ⌘Space, Mission Control and the other shortcuts macOS
  keeps for itself stayed on your Mac. On a Mac, a computer's Keyboard
  settings now have Include ⌘Tab and ⌘Space under it. Turned on, those go
  to the remote computer too, on the same terms. Move the pointer off the
  remote screen, or switch to another window or app, and they work on your
  Mac again; if OpenScreens quits, even unexpectedly, your Mac has them
  back. It is off until you turn it on. Tried on macOS 27. An iPad keeps
  these shortcuts for itself. This follows djholt's #27.
  <!-- not on iPhone and iPad -->
- **Full screen is all remote screen.** In full screen a session window
  kept its title and toolbar, and the remote screen lost a strip at the top.
  They now go away with the menu bar and come back when you move the pointer
  to the top of the screen. To keep them, choose View > Always Show Toolbar
  in Full Screen. This follows V55555V's #28.
  <!-- not on iPhone and iPad -->
- **Choose which of a Mac's displays to show.** In Standard and Full
  Quality, One Display showed a Mac's main display, the one with the menu
  bar, and no other. The Display menu (on a Mac, Remote > Display) now lists
  the Mac's displays by where they are, with their sizes — Main Display and
  Bottom Display, say — and shows the one you pick. OpenScreens remembers
  the choice for that computer; if the display is gone, the main one is
  shown. So an iPad can show a MacBook's external display on its own. High
  Performance shows the main display, or a display made for the session, as
  before. This follows Kh05ifr4nD's #29.
- **Fewer paste prompts on iPhone and iPad.** With the clipboard shared,
  OpenScreens read your device's clipboard when it changed and each time you
  came back to the app, and the system can ask before each read of what
  another app copied: coming back to OpenScreens could ask again and again.
  It now reads only when there is something it could send, and after Don't
  Allow it stops asking for the rest of the connection; Send Clipboard asks
  again. To never be asked, set Paste from Other Apps to Allow on
  OpenScreens' page in the Settings app. Kh05ifr4nD reported this in #30,
  where inside LiveContainer the prompt stopped responding.
- **A clean picture on a Mac's other displays in Standard.** Standard could
  show diagonal corruption on a Mac's external display while its built-in
  display stayed clear. When the Mac copied part of the screen from a spot
  between the 8-pixel tiles OpenScreens decodes, a later refresh of that
  copy took its pixels from the wrong place. Kh05ifr4nD found the cause and
  fixed it in #31, with a test that tries every such spot.
- **OpenScreens is now under the GPL.** From this version OpenScreens is
  under the GNU General Public License, version 3 or (at your option) any
  later version, where it was under the MIT License. It stays free and open
  source: anyone can use it, change it and pass it on, and whatever is built
  from it is passed on with its source, under the same terms. Releases up to
  1.6.5 remain under the MIT License, and NOTICE.md lists the parts that
  stay under it.

## 1.6.5

- **Log in at a Mac's lock screen.** Offer to Type the Password at the
  Login Window, on for every Mac unless you turned it off, never offered
  anything: OpenScreens noticed a Mac's login window or lock screen and
  kept it to itself. Now a card comes up over the session. Log In types the
  password you signed in with and presses Return; Not Now puts the card
  away, and so does clicking or typing on the Mac. It comes up when you
  signed in with an account, on a screen of your own: sharing someone
  else's, it would be their password the Mac asks for. A Mac's lock screen
  shows its password field only once it is woken, and until then only its
  clock, so OpenScreens looks again after the first click or key press.
  Tried on a Mac mini with macOS 27 locked with Control-Command-Q, in
  Standard and in High Performance with the desktop sized to fit: the card
  came up and the Mac unlocked, in Standard also once the lock screen had
  gone back to showing only its clock.
- **Waiting for someone to share their screen.** On a Mac someone else is
  using, choosing to share their screen can have the Mac ask them first,
  and OpenScreens now says so while it waits: "Waiting for Ayşe to share
  their screen…". The Mac waits for their answer as long as you do. If they
  say no, the connection ends there, saying so, instead of reconnecting and
  asking them again. What the Mac sends for a no could not be tried: its
  question ignores clicks that come through screen sharing. Its question
  also names your device now, where it said "rootshell": "A guest user
  connecting from address Ayşe's MacBook Pro is requesting permission to
  share your screen." This follows zlangbert's #26.

## 1.6.4

- **KDE's Desktop Sharing.** Text typed into krfb, KDE's VNC server, from
  the iPhone's and iPad's on-screen keyboard, with Type Text or as the saved
  password came out without Shift: "Typed_By" as "typed-by", "%" as "5".
  krfb presses the key a character is on and never Shift, where most servers
  press it themselves; a keyboard's own Shift always went through. For a
  krfb desktop OpenScreens now presses Shift around the typed characters
  that need it on a US keyboard, and around capital letters such as "Ç" and
  "Ü"; keys pressed on a keyboard go as they did. Clipboard text goes to it
  as UTF-8, which is how krfb reads it: "ç" used to arrive as "�". krfb
  25.04 on an X11 desktop is now part of the lab and passes every test there
  but resizing, which it does not do. Text copied on a krfb desktop arrives
  whole only in ASCII, because krfb cuts anything else short; what does
  arrive whole is kept.

## 1.6.3

- **Type Password types the password, and only that.** It used to click
  the middle of the remote screen, select what the field there held and
  delete it, type the password and press Return: the way into a Mac's login
  window, whose password field is there. Anywhere else the click could land
  on another field or behind a dialog, so the password went somewhere else
  or nowhere, and in a document Select All and Delete took the text with
  them. In High Performance with the desktop sized to fit, it also waited
  for a login window, and outside one never typed at all. Now it types the
  password's keys where the cursor is, straight away, and leaves Return to
  you. Tried against every server in the lab that has a password, typing
  into a terminal that takes every key as it comes: the password arrived,
  and nothing else. Reported by djholt in #24.
- **A Mac someone else is using.** From zlangbert, who reported it in #25
  and fixed it in #26: signing in with your own account to a Mac where
  another account is logged in failed in High Performance every time, with
  a protocol error. Such a Mac asks the
  viewer which session it wants, and OpenScreens now answers, putting the
  question to you as Apple's Screen Sharing does: share their screen, or
  log in as yourself in a session of your own beside theirs, which goes on
  undisturbed. The answer holds for the connection's own reconnects. Logging
  out of a session of your own ends the connection as Session Ended instead
  of logging you straight back in. Its author tried it from an iPad against
  a Mac Studio with another account at the console.
- **Screen previews stay inside their cards.** From josepilar's #23: a
  saved screen preview of a different shape from its card, an ultrawide
  display's or one held upright, made the card wider or taller than its
  column and pushed it over its neighbours. The preview is now cropped to
  the card, which keeps its size.
- **Night Shift after a High Performance session sized to fit.** For that
  session macOS takes the Mac's own display offline, and when it comes back
  Night Shift is not applied to it again: seen in the logs of the test Mac,
  and reported as a lost tint by FLX-MH in #9. The read-me's known limits
  say so, with the way round it: Remote Display keeps the Mac's display, and
  its Night Shift and sound with it.

## 1.6.2

- **Windows as you want it, PC by PC.** A Windows PC's settings have a
  Windows Look section: Desktop Wallpaper, Window Contents While Dragging,
  Animations, Visual Styles and Font Smoothing, each on or off on its own
  and all on to begin with, as before. What is left out is not drawn or
  sent: in the first 10 seconds of a session to a 1280 × 800 Windows 11
  desktop, 0.3 MB arrived with all of them off, against 6.7 to 8.2 MB with
  all of them on. Windows Scale sets how large Windows draws text and apps:
  100% to 200%, as Windows offers them, or any percent up to 500%, and a new
  one is taken in the session, without reconnecting. With Fit This Display,
  Full Resolution gives Windows every pixel of the screen and has it draw
  that much larger, so text is drawn sharp instead of scaled up: on an
  iPhone 18 Pro in the Simulator, a 2160 × 4362 desktop at 300%, the same
  size as before. Tried from the Mac app and the iPhone Simulator against a
  Windows 11 virtual machine. Asked for by choodique in #22.
- **An upload outlives a dropped connection.** From anatoly505's #20: a file
  being copied to a Mac when the connection drops waits for the session to
  come back and is copied again from the start, where it used to fail with
  "The connection closed." A file begun before the drop may then be there
  twice, one of them incomplete, and the transfer says so. Messages on a
  High Performance session's encrypted channel are now written in the order
  they were encrypted, one at a time, so a pointer moving while a file is
  copied cannot put them out of order, and one too long for a record is
  split instead of refused. Its author tried it on their Macs. Here, a
  40 MB file copied to the test Mac in High Performance arrived whole; a
  connection dropped in the middle of a copy was tried only by the tests.
- **A download makes only the links it brought with it.** From the same
  pull request: a symbolic link in a downloaded folder is made only if it
  points inside what was downloaded. One to an absolute path, or one that
  climbs out, through another link or not, is left out.
- **⌘V pastes what you just copied.** From anatoly505's #21, on the Mac:
  ⌘V sends this Mac's clipboard ahead of the key, so a copy made a moment
  before, or before the session connected, is the one pasted. ⌘C, ⌘V, ⌘X,
  ⌘A and ⌘Z go to the remote screen even with the pointer outside it or
  system shortcuts not captured, read by the letter the keyboard layout
  types, as the Mac's menus read them, so ⌘K on Dvorak is not taken for
  ⌘V. A copy made on the remote computer and pasted there is not replaced
  by this Mac's older clipboard on the way.
  <!-- not on iPhone and iPad -->
- **A link asks before it connects.** An `openscreens://` link, or any
  other way in from outside the app, names the computer it wants and says
  whether it is in the library, whose saved settings and password are then
  used, before anything is connected to. A link opened while the app is
  locked waits for it to be unlocked, and is forgotten if it is not.
- **Where a Mac's sound goes in High Performance.** With the desktop sized
  to fit, the Mac sends its sound to the device and its own speakers are
  silent until the session ends, even with its sound turned off in the app:
  macOS does that, and refuses the video without a receiver for its sound.
  With Remote Display it keeps its sound. Measured on the test Mac; the
  sound settings and the read-me now say so. Asked about by zwpaper in #19.

## 1.6.1

- **A star, if OpenScreens is useful to you.** The app is free, and a star
  on GitHub is how other people find it. Once a few sessions have been
  worked in, a card at the foot of the library asks for one: at most
  twice, only ever in the library, and never in the way of anything. The
  sessions are counted on the device and nothing is sent; whether a star
  was given is not looked up.
  <!-- not on iPhone and iPad -->
- **Who makes it.** Settings, and the Help menu on the Mac, say who makes
  OpenScreens and where to follow what comes next: GitHub, X and LinkedIn.

## 1.6.0

- **The trackpad is a Mac's trackpad.** The trackpad under the picture,
  the lower half of an iPhone Duo stood up as a laptop, and the phone
  itself with a display on its cable now read every finger in one place,
  the way a Mac's trackpad does, and a gesture stays what it started as.
  Two fingers that start a scroll keep scrolling however far they drift
  apart, the finger that leaves the glass last moves nothing, and a scroll
  let go while moving coasts on the deck under the picture too, where it
  used to stop dead. A pinch is the Mac's own pinch to zoom and two fingers
  turning are its own rotate, sent as Apple's Screen Sharing sends them,
  instead of ⌘+ and ⌘− a step at a time; a three-finger tap is its own Look
  Up. Sent to a Mac with macOS 27.2, a pinch zoomed a picture in Preview
  around the pointer, as far as the fingers had spread, and a three-finger
  tap looked up a word in TextEdit. Mission Control, App Exposé and Spaces
  have no message of their own and are still sent as their keys. Macs with
  other versions of macOS were not tried; one that drops these gestures
  does nothing with a pinch, where it used to get ⌘+.
- **An iPad's trackpad pinches and turns on the Mac too.** With a Magic
  Keyboard, a pinch or a turn on its trackpad goes to the Mac; on the
  screen itself a pinch still zooms the picture. Not tried on an iPad.
- **Two fingers on the picture decide once.** On the screen itself, two
  fingers zoomed the picture as soon as they had spread 7%, before a
  scroll had gone 10 points, so a scroll that drifted turned into a zoom.
  They now do whichever their movement is mostly made of, and keep doing
  it. The last finger of a scroll no longer stops the page coasting or
  moves the pointer.
- **A lost packet no longer holds up the pictures after it.** In 1.5.3 the
  picture standing in for a lost one gave no picture of its own, and the
  pictures after it waited for it, up to a tenth of a second, then came
  together. With one packet in 500 lost on purpose, measured on the
  display: 1.5.3 showed 35 of the Mac's 50 pictures a second, 67 to 82
  pairs a run arriving together; 1.6.0 puts 45 to 46 on the screen, and
  the clumps are gone, 3 to 6 pairs. What 1.5.3 said needs correcting: at
  that rate of loss the moving part of the picture is damaged, in both,
  until the Mac redraws it.
- **The statistics say when a session goes through Tailscale.** A Mac
  saved from the Tailscale list is reached through Tailscale even at home,
  and on an iPhone every packet of the picture then passes through
  Tailscale's network extension. On the same network, the same Mac from
  the Nearby list is reached directly.
- **ProMotion displays refresh at 120 Hz while the picture moves**, and
  slow down again when it stands still. At 60 Hz a Mac's 50 pictures a
  second cannot be shown evenly; at 120 Hz each lands within 8 ms of its
  time. Not measured: there was no iPhone or iPad at hand.

## 1.5.3

- **High Performance keeps moving on Wi-Fi.** A Mac never sends a lost
  packet again, and does not answer a request for a key frame. A packet
  lost on the way made the app wait 300 ms for it and then show a dozen
  pictures at once, so a network that loses one packet in five hundred
  made a moving picture look like a slide show. Worse, the picture the
  packet belonged to was gone, and a Mac's hardware decoder makes nothing
  from a picture made from a missing one: the screen stopped and did not
  move again. A lost picture now has the picture before it stand in for
  it, on a Mac, an iPhone and an iPad, the pictures after it are decoded as
  they come, and a missing packet is waited for 20 ms. With one packet in
  five hundred dropped on purpose, the Mac app showed 26 of the Mac's 30
  pictures a second where it showed none, and one in a hundred still left
  16.

## 1.5.2

- **Capitals typed over Remote Desktop no longer bring up Sticky Keys.**
  Each capital or symbol typed with Shift sent Shift to Windows as well,
  and five of them with nothing but characters between made Windows offer
  to turn Sticky Keys on; its dialog took the keys typed after it. Shift
  and AltGr now go to Windows only with a key or a click that needs them,
  such as Shift and an arrow to select.
- **OpenScreens for Linux, as a preview.** The Remote Desktop client of
  these apps, in a GTK 4 window: Windows PCs, with the desktop made the size
  of the window, the clipboard both ways and the PC's certificate checked
  as the other apps check it. It is a download beside the Mac app's on the
  project's releases. VNC and Macs are not in it yet.
  <!-- not on iPhone and iPad -->

## 1.5.1

- **The console of a virtual machine takes keys by their place.** QEMU's
  own VNC server, which Proxmox, libvirt and virt-manager show as a virtual
  machine's console, now gets each key of a hardware keyboard as a keyboard
  plugged into the machine would send it, and the machine's keyboard layout
  decides what it types. Text typed from the on-screen keyboard keeps its
  symbols: `!` used to arrive as `1`, `@` as `2` and `:` as `;`.
- **Typing into Windows through TightVNC and UltraVNC comes out as typed.**
  Text typed in one go, from the on-screen keyboard's suggestions or Type
  Text, came out with capitals made small and the key after `;` or `.`
  missing, and letters such as `ş` or `ü` took one another's place.
  UltraVNC never got `é`, `ü` or `ß` at all. They now arrive as typed, a
  little more slowly.
- **Copied text with accents survives a VNC server without the clipboard
  extension**, such as TightVNC: `é` used to arrive as `Ã©`. Windows' curly
  quotes, dashes and euro sign come back from TightVNC as themselves, and
  what such a clipboard has no room for becomes `?`.
- **The saved password, typed into a sign-in screen from the session's
  controls,** first selects what the field holds with Control-A on a
  computer that is not a Mac. It pressed the Windows key and A, which opens
  Quick Settings on Windows 11.
- TurboVNC joins TigerVNC, x11vnc and wayvnc in the lab every session is
  tested against, and TightVNC, UltraVNC and QEMU's console were tried
  against Windows 11.

## 1.5.0

- **Windows, over Remote Desktop.** OpenScreens now speaks Remote Desktop,
  the protocol built into Windows, beside VNC, so a Windows PC needs
  nothing installed on it. A Windows PC added to the library starts with
  **Connect With** set to Remote Desktop, a Windows device in your
  tailnet is offered that way, and in Quick Connect an `rdp://` address or
  one with port 3389 is one. Sign-in is with Network Level Authentication,
  as Windows asks, and the certificate the PC made for itself is shown the
  first time, as an SSH key is. The picture comes without loss and the
  pointer with its own shape and shadow; the desktop is made the size of
  the window, phone or tablet, and again whenever that changes; text
  copied on either side can be pasted on the other. What the keyboard
  types arrives as typed whatever the PC's keyboard layout, and shortcuts
  with Ctrl, Alt or the Windows key are keys; **Key Positions** sends every
  key by its place instead. Tested against Windows 11 from the Mac, iPhone
  and iPad apps. Not there yet: sound, a second display, files, and
  servers that want Remote Desktop licensing, a gateway or a broker.
- **A session ended on purpose at the other end says why, and stays
  ended.** Over Remote Desktop, signing out of Windows or another device
  taking the session over is shown as that, and the app no longer
  connects again by itself.

## 1.4.1

- **In Simplified Chinese.** The apps follow the system's language, and
  VNC, SSH, Tailscale and the names of the three modes stay as they are.
- **An iPhone Duo stood up like a laptop is one.** The half lying down is
  a MacBook's keyboard and trackpad, each key held for as long as it is
  touched, so ⌘ under one finger and C under another is ⌘C, and the
  desktop is made for the half standing up. A Duo half open used to get
  the trackpad deck held on its side, like a book, and not stood up.
- **A session in Picture in Picture on iPhone and iPad.** The window shows
  the session's own picture as it is drawn, and opens on demand from the
  session's controls or by itself on leaving the app, as a computer's
  settings say. A session runs on in the background only while its window
  is up.
- **A display plugged into an iPhone or iPad takes the desktop** on
  iOS 27, at the display's size, and the phone becomes its trackpad and
  keyboard.
- **A folding phone can keep its own answers for each way it is held**:
  touch or trackpad, the size of the desktop, and the trackpad deck,
  under Folding in a computer's settings.
- **Three fingers can do on a Mac what they do on its trackpad**: Mission
  Control, App Exposé and Spaces, when Three-Finger Swipes is set to Mac
  Gestures.
- **A mouse wheel scrolls a Mac as far as it would at home.** However fast
  a wheel was turned, a Mac moved a point for each of its clicks, and no
  more than eight for one turn. It is now sent the wheel's own lines and
  points and scrolls as it does for a wheel plugged into it, sideways too
  for a wheel that tilts. On Windows, Linux and Raspberry Pi a button that
  is held stays down while the wheel turns.
- **Signing in to a Mac no longer fails once in a few hundred tries.** One
  of the ways a Mac is signed in to, used when it offers nothing newer,
  refused the right password about one time in 256.
- **On iPad the floating keyboard no longer covers the pointer.** The
  picture slides out from under it, as it already did for the docked one.
- **A quick connection's password stays out of the keychain.** It is kept
  for the session only, so Retry does not ask again, and it is saved only
  if the computer is saved to the library. A saved password the keychain
  will not give up is now said in the sign-in prompt, and no longer looks
  like no password was saved.
- A computer that does not answer is said to be one, and no longer shows
  an error from deep inside the app.
- On iPhone and iPad the keys of the trackpad deck tap when they are
  pressed, and no longer whenever the deck is drawn again.
- A computer's link is right when its user name has a colon in it.
- Tags typed with a Chinese or Japanese comma are separate tags.

## 1.4.0

A release about speed, measured on the glass: which frames the display
shows and when, read off the display itself.
[docs/PERFORMANCE.md](docs/PERFORMANCE.md) has the figures, how they were
got and what was not measured, and the bench that got them is in the
repository for anyone to run.

- **Standard shows whole frames, and nearly all of them.** A Mac sends a
  frame of Standard in pieces, and the picture used to be shown in the
  middle of them. On a still desktop more than a third of what the display
  showed was the top of one frame over the bottom of another, and four
  frames in ten never reached it. A frame is now shown when all of it has
  arrived: 95 to 99% of the frames reach the screen, where Apple's Screen
  Sharing, measured the same way on the same Mac, shows 84 to 94%.
- **Standard takes half the processor it did**, and less: 30% of a core for
  a still desktop of 3440 by 1440 where it was 73%, and 47% for scrolling
  where it was 98%. Only what changed is drawn, and not on the main thread.
  Windows, Linux and Raspberry Pi desktops are drawn the same way.
- **High Performance takes less than half the processor it did**: 19 to 22%
  of a core for that desktop at fifty frames a second, where it was 48 to
  53%. A decoded picture goes to the screen as it is, where it used to be
  drawn twice more on the way.
- **High Performance shows the Mac's own colours.** Everything that was not
  grey came out more vivid than the Mac shows it, and most of all on a
  display that shows more than sRGB. An orange of 200, 100, 50 was shown as
  215, 91, 29, and is now within 2 of what the Mac's own screen shows.
- **The frames a second in the statistics are the pictures shown.** In
  Standard they were the messages a frame arrives in, and read 550.

## 1.3.0

- **The Mac app updates itself.** A new version is announced at the top of
  the library, with what is in it. One click downloads it, checks it and
  installs it, and the app opens again; if a session is open by then, you
  are asked before it closes. Updates come from the project's releases on
  GitHub and from nowhere else, and each is checked against the project's
  signing key before it is opened. **Settings › Updates** has the switches:
  looking for updates by itself, which is on, installing them by itself,
  which is off, and **Check Now**, which the OpenScreens menu has as
  **Check for Updates…**. From 1.2.0 or earlier this one update still has
  to be downloaded by hand.
  <!-- not on iPhone and iPad -->
- **What is new, after an update.** On Mac, iPhone and iPad the first
  launch after an update says what changed.
- **A new icon**, in layers the system lights: light, dark, tinted or clear,
  as the Mac or iPhone is set.
- The disk image the Mac app comes in is signed and notarised, as the app
  in it has always been.
  <!-- not on iPhone and iPad -->
- The About pane shows the app's own icon.

## 1.2.0

A release for computers that are not Macs, after the questions people asked
when the project was passed around: does it work with Linux, with Windows,
with a Raspberry Pi?

- **Raspberry Pi OS as it comes.** Its VNC server asks for your user name
  and password over RSA-AES or TLS, and OpenScreens could do neither, so a
  Pi with VNC simply turned on could not be connected to. It is now signed
  in to the way it asks, which was tried against the same server set up
  the same way and is yet to be tried on a Pi itself. The same
  goes for TigerVNC and x11vnc set up with TLS. RSA-AES is also what
  **RealVNC servers** speak by default; it is implemented here the way
  TigerVNC and wayvnc implement it, and has yet to meet a RealVNC server.
- **A computer that encrypts its own connections is asked about once.** Its
  certificate, or its key, is one nobody has signed, so the first connection
  shows a fingerprint to check, as SSH does. After that OpenScreens stops,
  showing both fingerprints, if the computer presents another. The list is
  under **SSH Keys** in Settings.
- **A VNC server's desktop fits the screen.** TigerVNC, and wayvnc on a
  screen of its own, are asked for a desktop in the shape of your window or
  phone, and again when it is resized or turned. Computers that are not
  Macs now start with **Fit This Display**; **Remote Display** puts the
  desktop back as it was found.
- **A computer known by its certificate or key has to go on presenting
  it.** If something answers in its place and offers a sign-in without one,
  OpenScreens stops before a password is sent, and says why.
- A server that stops waiting while a fingerprint is being checked, as
  x11vnc does after twenty seconds, is connected to again once you agree.
- A server that needs a user name is asked for with a field for one, where
  the prompt used to offer only a password.
- Turning down a computer's certificate or key says so, where it used to
  ask for the password again.
- A VNC server that lists what it offers inside VeNCrypt, as TigerVNC does,
  is signed in to with what it has there.
- The statistics overlay says **TLS**, **AES-128** or **AES-256** for a VNC
  session that is encrypted.

Behind this is a lab of real servers. `scripts/compat-lab` runs TigerVNC,
x11vnc and wayvnc in twelve configurations, and a session is opened to
each to check what was typed, where the pointer went, what reached the
clipboard, the size of the desktop, both reduced and lossless colour, and
every answer to the question about a certificate or key.

## 1.1.1

- **Opening a session no longer freezes the app.** Version 1.1.0 showed the
  status bar wherever a screen had room for it, and what a screen keeps
  clear depends on whether the bar is showing. On an iPhone Duo with iOS
  27.3 the two did not agree: each change undid the other, the interface
  never came to rest, and the system ended the app. The status bar is
  hidden for as long as a session is on the screen, as it was in 1.0, and
  nothing about the layout depends on anything the layout changes.
- Two layouts that keep replacing each other are noticed and stopped,
  whatever sets them off.
- A foldable held at the very angle where the trackpad deck comes out no
  longer has it come and go.

## 1.1.0

A release for iPhone and iPad, after the first use on real devices.

- **A desktop sized for the screen it is shown on.** A phone held upright
  was given a desktop 1024 points wide: text at two fifths of its size and
  about eight megapixels to send, the most a Mac will send at 60 frames a
  second. It now gets one 720 points wide, with about half the pixels and
  text half as large again. "More Space on Small Screens" brings the wider
  desktop back.
- **The picture fills the screen.** It goes down to the bottom edge instead
  of stopping above the home indicator, and starts just below where a
  screen's rounded corners would cut into the Mac's menu bar.
- **Controls that keep out of the way.** They no longer float over the
  Dock. Where a screen has a strip the picture cannot use, down the side of
  an iPhone Duo's cover display or of any iPhone on its side, they stand
  there, always in view. Anywhere else they come out of the top and are put
  away to a small handle as soon as the remote screen is touched. They can
  be moved to the bottom, or kept in view.
- **Typing without losing sight of the screen.** A keyboard or the trackpad
  deck used to shrink the picture to what was left above it. The picture now
  keeps its size and slides up to show where the pointer is.
- The trackpad deck comes out by itself only on a foldable set down like a
  laptop, not whenever it is held with a slight bend, and can be put away
  then too.
- The status bar is shown beside a sensor housing, instead of that space
  being left black.
- iPhone presents frames at the display's full refresh rate.
- The statistics say whether video is decoded in hardware.
- A Mac that will not make a desktop as small as it is asked for is noticed,
  and asked for the size every Mac gives.

## 1.0.0

The first release, for macOS 26, iOS 26 and iPadOS 26.

- Apple Screen Sharing in High Performance, Standard and Full Quality modes,
  with remote sound, a desktop sized to the window or screen, and one, all
  or two virtual displays.
- VNC servers on Windows, Linux and Raspberry Pi.
- Typing that survives a difference in keyboard layouts, with key positions
  as an option for Macs; touch and trackpad modes, gestures, hardware
  keyboards, mice, trackpads and Apple Pencil on iPhone and iPad.
- A library with groups, tags, favourites, recents, previews and search,
  synced through iCloud, with backups.
- Nearby computers through Bonjour and tailnet devices through Tailscale.
- SSH tunnels with password or key sign-in and host key verification.
- Shared clipboard, curtain mode, observe only, lock on disconnect,
  Wake-on-LAN, one-tap shortcuts, Type Text and connection statistics.
- Files copied to and from a Mac by dragging them onto and off its screen,
  and a file browser that copies files and folders both ways over SFTP.
- An app lock, a menu bar item on the Mac, `vnc://` links and Shortcuts
  actions.
