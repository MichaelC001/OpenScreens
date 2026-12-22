# Notes on Apple's Screen Sharing protocol

Apple's Screen Sharing is RFB with extensions, version `003.889` on the wire.
It is not documented. What follows was reverse-engineered for
interoperability while building OpenScreens, and every statement was checked
against the Screen Sharing server of macOS 27.2 by sending the messages and
logging what the remote Mac did with them. Other versions may differ.

These notes add to two fuller accounts, which are the place to start:
the engine OpenScreens uses, [rootshellVNC](https://github.com/kitknox/rootshell-vnc),
and the protocol write-up in
[zdesk](https://github.com/andrewtheguy/zdesk/blob/main/docs/apple-vnc-889.md).

All multi-byte fields are big-endian.

## What the server says it understands

`ServerInit` carries a 16-byte bitmap of the client message types the server
accepts, one bit per type, most significant bit first. OpenScreens sends an
Apple message only to a server that lists it.

## The viewer mode message

Apple's viewer sends `SetMode` once it has described itself:

```
0a 00 <mode: u16>         0 observe, 1 control, 2 control with local input inhibited
```

What it is for was not established. On macOS 27.2 a viewer that never sends
it has its key and pointer events accepted all the same, and one that sends
mode 0 — at the start or later — still has them accepted. So "observe only"
cannot be left to the server: a viewer that means to observe must not send
input in the first place. OpenScreens does not send this message.

## Version-2 key events

A plain RFB `KeyEvent` works. Apple's viewer sends something else, input
event type `0x17`:

```
17                        type
00                        flags; bit 0 set means an 8-byte timestamp follows the body
00 16                     size of what follows: 22
00 01                     version
00 0c                     subtype: key and mouse
00                        
<flags: u8>               bit 0: use the key code as given
<16 bytes>                AES-128, one block, ECB
```

The block, before encryption:

| Bytes | |
|---|---|
| 0 | `ff`: a key event |
| 1 | 1 for down, 0 for up |
| 2–5 | X11 keysym |
| 6–9 | unused |
| 10 | `00`; `ff` here makes the block a pointer event instead |
| 11 | button mask (pointer events) |
| 12–13 | keyboard type; 198 is what the server itself uses for a standard ANSI layout |
| 14–15 | macOS virtual key code |

The server checks bytes 0 and 10 after decrypting and logs "decryption
error" if either is anything but `00` or `ff`.

**The key.** The block is encrypted under the 16-byte key the authentication
exchange produced. That holds for a session whose control channel is
otherwise in the clear, which is why typing is protected even in Standard
mode. When the server announces ComCryption keys — at the start of a High
Performance session, and again whenever it renews them — it re-keys this
cipher with the new key at the same moment as the record layer. A viewer
that keeps using the authentication key gets "decryption error" for every
key press from then on.

### What the server does with a keysym

With the key-code flag clear, the server treats the keysym as the character
to produce, not the key to press:

- It finds the key that types the character on the Mac's **current keyboard
  layout** and presses it with whatever Shift and Option that takes, adding
  them for the length of the event. `A` arrives as Shift and the A key; `@`
  on a US layout as Shift and 2.
- If Shift or Option is **held** but would change the character, it cancels
  it. Option held and the keysym `z` types `z`, not `Ω`. Shift held and `a`
  types `a`. So a viewer has to send the finished character — `Ω`, `A` — and
  then the event the Mac posts is the very key press it was locally.
- With **Command** held it leaves the held modifiers alone and only looks up
  the key. Command, Option and `i` is Command-Option-I. With Control but
  not Command, Option is still cancelled, so Control-Option-F has to be sent
  as Control, Option and `ƒ`.
- A character the layout cannot type is **inserted as text**: the event is
  for virtual key 0 with the character as its Unicode string. That works in
  text fields and not for shortcuts, so Command with a Cyrillic letter does
  nothing useful on a US layout.
- Keysyms above `0x0100FFFF` — characters outside the Basic Multilingual
  Plane — are **ignored**, and sending the two halves of a surrogate pair
  produces two replacement characters. Emoji cannot be typed this way.
- X11 dead keysyms (`dead_acute` and so on) are ignored. Combining has to
  happen in the viewer.
- Caps Lock as a keysym does not change the Mac's Caps Lock.

### What the server does with a key code

With the flag set, the server posts the virtual key code as given and ignores
the keysym entirely: the keysym `a` with the key code for B types `b`. The
Mac's layout then decides what the key means, dead keys included, exactly as
for a keyboard plugged into it. Left and right modifiers keep their own key
codes.

Caps Lock is a held key here: the Mac's Caps Lock is on for as long as key
code 57 is reported down.

## Trackpad gestures

Type `0x17` carries a Mac's trackpad gestures too, each as its own subtype.
The layouts are those of Apple's viewer, read with the server's parser, and
were checked by sending them to a Mac and logging, in a window there, what
its apps were handed.

```
17 00 00 20 00 02 00 03   pinch, version 2: size 32, subtype 3
<magnification: f64>      how much larger since the last event, 0.01 is 1%
<x: u16> <y: u16>
<phase: u64>              1 began, 2 changed, 4 ended, 8 cancelled
<mask: u64>               4, what the server itself uses
```

A turn is the same with subtype 5 and the degrees turned, anticlockwise
positive, in place of the magnification. A two-finger double tap, smart
zoom, is subtype 4, and a three-finger tap, Look Up, subtype 7; both are
`00 08 00 01` and the subtype, then x and y, and nothing else.

**A pinch or a turn needs a gesture series around it.** The server posts
each message as it comes and keeps no state, and macOS 27.2 drops a pinch
or a turn posted on its own: the server logged every one, and no app saw
any. Opened with the gesture-begin message (subtype 1) and closed with the
gesture-end one (subtype 2), whose `u32` says what kind of series it is,
they arrive, phases and amounts as sent. The kind has to be 6, which is a
scroll's; 0, 3, 5 and 8, the last three the kinds of a touch, a turn and
a pinch, were all dropped. Smart zoom and Look Up need no series. Look Up arrives as the
Mac's Look Up hot key pressed and let go where the message says.

Subtype 6 is the old three-finger swipe between pages; a two-finger one is
a scroll. Mission Control, App Exposé and switching spaces have no message:
neither the server nor Apple's viewer can make the Dock's own swipe, so
OpenScreens sends the keys for them.

## Keyboard input source

```
1a 00
<size: u16>               size of what follows
00 01                     version
<length: u16>
<identifier>              UTF-8, such as com.apple.keylayout.Turkish-QWERTY-PC
```

The server switches the Mac to that input source for the session, including
one that is not among the account's enabled input sources, and switches back
when the viewer disconnects. Apple's viewer uses it to make both ends read
key codes the same way. The server also reports its own input source to the
viewer.

## State changes, and the clipboard

The server reports several things with one message:

```
14 00
<size: u16>               size of what follows, 4
00 01                     version
<code: u16>
```

| Code | Sent when |
|---|---|
| 1 | The user at the Mac ended this viewer's connection. |
| 2 | The Mac's pasteboard has new contents. |
| 4 | Nothing else was sent for two seconds. |
| 17 | The console went to another user session. |

Others exist; the server passes on codes its agent hands it. Code 4 matters
because of how often it comes. In High Performance mode the picture travels
beside the connection, so the connection itself is quiet and this arrives
every two seconds for as long as the session lasts.

Only code 2 is about the pasteboard, and it carries none of it. A viewer
that wants the new contents asks with `0b 00 00 00 <id: u32>` and is sent
them, compressed, with its id echoed. A viewer that asks on every state
change fetches the whole pasteboard every two seconds and, if it shares the
clipboard, writes it over the local one each time.

## One of several displays

In Standard and Full Quality a Mac with more than one display describes
them in a rectangle of encoding 1105 (DisplayInfo2) or -300
(ServerDisplayInfo): for each, the identifier macOS gives it, its
`CGDirectDisplayID`, and where it is. The main display, the one with the
menu bar, comes first, as `CGGetActiveDisplayList` lists them, wherever
it is, and the positions are moved so that the top-left corner of all of
them together is (0, 0). A Mac mini with a 1920 × 1080 display placed to
the left of its 3440 × 1440 one listed the 3440 × 1440 display first, at
(1920, 0), and the other at (0, 0).

A viewer picks one with

    0d 00 00 00 <display id: u32>

From then on the framebuffer is that display alone, at its size, and the
pointer positions the viewer sends are within it: on that Mac mini, with
the 1920 × 1080 display picked, (960, 540) put the pointer at (-960, 540)
in macOS's own coordinates, the middle of that display, and (1900, 1060)
at (-20, 1060).

## Virtual displays

High Performance mode can replace the Mac's displays with virtual ones the
viewer describes, which is how a desktop follows a window:

```
1d 00
<size: u16>               size of what follows
00 01                     version
<display count: u16>      1 or 2
00 00 00 00               flags
```

then one record per display, each a fixed 156 bytes followed by its modes:

```
<record size: u16>        156 + 28 for each mode
<name>                    120 bytes, UTF-8, zero padded
<flags: u32>              bit 0: resolution may change later; bit 1: keep the refresh rate as given
<attributes: u32>
<width: f32> <height: f32>            physical size in millimetres
<maximum width: u32> <maximum height: u32>   in pixels
<current mode: u16>       index into the modes that follow
<preferred mode: u16>     index into the modes that follow
<identifier: u32>
<mode count: u16>
```

and each mode:

```
<pixel width: u32> <pixel height: u32>
<point width: u32> <point height: u32>
<refresh rate: f64>
<flags: u32>              bit 0: HDR
```

A display is HiDPI when its pixel size is exactly twice its point size.

With the HDR bit set in the mode of a single display, the Mac makes an HDR
display and says so in the next message 1 of its media negotiation: bit 1
of the flags that come with the first video port. To a viewer whose offer
asks for them it then sends ten bits a colour in PQ, with the white of its
desktop at 100 nits. This comes from
[#46](https://github.com/burakgon/OpenScreens/pull/46), whose author tried it
with one Mac. Two HDR displays were not tried.

The two mode indexes are easy to take for a position, and with one display
it makes no difference, since both are zero either way. With two it does:
the server checks each index against the mode count, and when one is out
of range it logs `N is not a valid current display mode index`, creates no
display at all, stops the video it was sending and says nothing to the
viewer. Nothing in the message places a display. The server puts the second
to the right of the first and reports where both are in the display
information that follows, then offers a second video stream for it.

The name is what the Mac shows for the display in its Displays settings.

## When someone else is at the console

A viewer that signs in as an account other than the one at the console can
be asked which session it wants, if it asks to be: bit `0x40` of its
one-byte ClientInit. With `0xc1` the Mac asked; with `0x81` it logged `do
NOT send session select info to viewer` and shared the console straight
away. ServerInit says when the question is coming, with bit `0x04` of its
flags: a Mac with another user at the console sent `0x56` to a viewer that
set `0x40`, and `0x52` to one that didn't, as did a Mac nobody else was
using. Straight after ServerInit, before anything else, the server sends:

```
<size: u16>               74, the size of what follows
00 01                     version
<actions: u32>            bit 0: ask the user at the console; bit 1: share the console;
                          bit 2: a separate session for the viewer
00 00 00 00
<user>                    64 bytes, UTF-8, zero padded: who is at the console
```

and waits for the answer, for minutes if need be, so a viewer can put the
question to its user:

```
00 48                     size, 72
00 01                     version
00 00 00 00
<action: u8>
00
<viewer>                  64 bytes, UTF-8, zero padded: the viewer's name
```

The server replies with `<size: u16>`, a version and a status byte, zero for
success, padded to the size.

Action 0 has the Mac ask whoever is at it, in a window titled Share Screen
Request: "A guest user connecting from address `<viewer>` is requesting
permission to share your screen." The viewer's name is all that window says
about who is asking. The server logs `maxtime 45`, but it waits as long as
the viewer does: more than 80 seconds, unanswered, on macOS 27. When the
viewer goes, the window goes with it. The window ignores clicks that come
through screen sharing, even from a second viewer signed in as the person at
the console, so the reply to a refusal was not seen. OpenScreens takes any
status but zero, after asking, as a no. A viewer that reads past the question instead
takes it for a framebuffer update: the user's name lands where a rectangle's
encoding goes ("Agen" for `Agent`) and the next byte is taken for a message
type.

Action 2 in this form, 74 bytes in all, logs in the account the viewer
signed in as, on a virtual display beside the console's session, which
keeps the console. If that account is already logged in that way, the
viewer joins its session. The server's own log, `log stream --process
screensharingd`, narrates the exchange: `cmdPtr->cmd 2`, then `connect
virtual display`.

Logging out of that session ends the connection with nothing sent first.
The server logs `SESSION LOGOUT` and `DisconnectViewersSilently`, and the
viewer reads the end of the stream, not a reset. A viewer that then
reconnects by itself and answers 2 again logs the account straight back in,
in a new session.

Apple's viewer sends a longer form of the answer: version 2, size 200 and
202 bytes in all, with a user name and a password of 64 bytes each,
encrypted with the session's key, 74 and 138 bytes from its start. That is
what `screensharingd` reads from it; the form itself was not seen on the
wire. The server logs the user in without them, so it was not needed and
was not tried.

## Direct touch (macOS 27.3 and later)

macOS 27.3 advertises client command `0x26` (`RFBSendHIDReport`) in the
`ServerInit` capability bitmap. Unlike ordinary RFB messages, its framing
fields are little-endian:

```
26 00                     type and padding
<size: u16 LE>            report length + 16
01 00                     version (1)
<8 zero bytes>            reserved
<displayID: u32 LE>       target display identifier
<reportLength: u16 LE>    58 for digitizer report 9
<report>                  UniversalHID digitizer report 9 (58 bytes)
```

Report 9 carries up to five contacts (`[9, count, 5]` followed by five
5-byte contact slots with normalized 16-bit little-endian coordinates and a
trailing cancellation bitmap). Wire layout was cross-checked against
Marionette's protocol notes and verified against macOS 27.3 on a physical
iPhone Duo in #41.

## What this means for a viewer

Sending characters makes typing independent of the two layouts and costs
nothing when they match, because the server maps a character straight back
to its key. Sending key codes is faithful to the keyboard and puts the
remote layout in charge. OpenScreens does the first by default and offers
the second.
