# Fo for Mac

A native macOS client for [Fo](https://wajo.ai), written in Swift and SwiftUI. It follows the Fo web app's
screens and workflows and adds Mac features: Quick Compose from anywhere, a menu bar menu, keyboard
shortcuts, notifications, dictation and Live Voice.

This is an independent project, shared with the Wajo team's blessing. It is not Wajo's official app.
Fo, Wajo, and the Fo artwork bundled here (avatar, doodles, chime, icon) belong to Wajo.

## Requirements

- macOS 15 or later
- Xcode 26 or a Swift 6.2 toolchain, to build
- A Fo account

## Download

Get `Fo.dmg` from [Releases](https://github.com/awesamarth/fo-mac/releases), open it, and drag Fo to
Applications. The download is built for Apple silicon Macs; on an Intel Mac, build it yourself. See
[First launch](#first-launch) for opening it the first time.

## Build and run

```sh
git clone https://github.com/awesamarth/fo-mac.git
cd fo-mac
bash scripts/build-mac-app.sh release
open build/Fo.app
```

Use `release` for everyday use. The script also builds a debug build when run without an argument (see
[Debug builds](#debug-builds)). It signs with a code-signing identity named in `FO_SIGNING_IDENTITY`
(default "Fo Local Signing") when that identity is in your keychain, and ad hoc otherwise.

To keep it around, move `build/Fo.app` to `/Applications`.

## What's in it

- **Sign-in:** Wajo's own login page in the system browser sheet (PKCE). The session is kept in the Keychain.
- **Chats:** recents, pinned and archived chats, full history, rename, pin, archive, delete, and Chat history
  search (⇧⌘K). Fo's progress line while it works, Stop, and messages sent while Fo is still replying join
  that reply, as on web. Interrupted sends are flagged, never retried silently.
- **Composer:** attachments (button or drag and drop), drafts kept per chat, and Enter to send.
- **Fo asking you something:** when Fo needs a code or an answer, the chat shows web's input card, and you get
  a "Fo needs your input" notification.
- **Things Fo makes:** call recordings with playback and transcript, published pages (open in the browser),
  images shown inline, voice memos that play in place, and other files that open in their Mac app or save to
  Downloads.
- **Home:** greeting, suggestion cards, and the Need your input / On radar / Last Activity tabs.
- **Discover:** the prompt feed with Feed, Suggestions, My prompts and Saved, sorting, and bookmarks.
- **Profile, Settings and Connections:** your profile, Fo panel, account settings, connections, and Fo MCP setup.
- **Live Voice:** talk with Fo hands-free over LiveKit, with a call bar while you keep working. Headphones stay
  in full-quality audio.
- **Dictation:** the mic button, or hold Right ⌥ Option (changeable in Settings › Keyboard).
- **Mac extras:** Quick Compose (⌃⌥Space from any app, or ⌃⌥F if another app holds it), a menu bar menu, notifications with Fo's chime, and
  shortcuts (⇧⌘O new chat, ⌘B sidebar, ⌘1–3 pages, ⌘R refresh).

Some web features have no native counterpart yet. For example, saving keys for key-based connections still
goes through a chat with Fo.

## First launch

The app isn't notarized by Apple. If you download a built copy instead of building it yourself, macOS blocks
the first launch: open System Settings › Privacy & Security and click **Open Anyway** next to Fo.

macOS asks for microphone access the first time you use Live Voice or dictation, and for notifications when
you sign in.

## Debug builds

Debug builds (`bash scripts/build-mac-app.sh`) are for working on the app:

- **Your session is stored in a plain file**, not the Keychain:
  `~/Library/Application Support/Fo/native-session.json` (readable only by your user, excluded from backups).
  The Keychain re-prompts after every rebuild of an app without an Apple Team ID, which makes development
  painful. Anything that can read files as your user can read that session, so use a release build for
  everyday use, and sign out (or delete the file) when you're done.
- Developer flags: `--local-preview` (offline sample data), `--dump-shapes <dir>` (saves redacted payload
  shapes; text replaced with its length), `--attach-draft <file>`, and `--test-notification-sound <name>`.

## Project layout

- `src/FoCore`: networking, models, and the chat and account stores.
- `src/FoMac`: the SwiftUI app.
- `src/Resources`: icon, Inter font (SIL OFL), Fo artwork and chime.
- `scripts/build-mac-app.sh`: builds and signs `build/Fo.app`.

## License

The code is MIT licensed (see [LICENSE](LICENSE)). Inter is under the SIL Open Font License. Fo and Wajo names
and artwork belong to Wajo.
