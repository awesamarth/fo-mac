# Fo Mac

A native macOS 15+ client for Fo (Wajo), matching the Fo web app's layout and workflows and adding Mac features.

## Build and run

```sh
bash scripts/build-mac-app.sh     # builds build/Fo Mac.app (debug); pass `release` for a release build
open "build/Fo Mac.app"
```

The build script embeds LiveKit's WebRTC frameworks and the bundled Inter font. It signs with a local
"Fo Mac Local Signing" identity when present, otherwise ad hoc.

## What works (verified live)

- **Sign-in:** Wajo's hosted login through the system browser (`ASWebAuthenticationSession`, PKCE), then
  native session redeem/refresh/sign-out. Debug builds keep the session in a private file
  (`~/Library/Application Support/Fo Mac/native-session.json`, mode 0600, not backed up), because Keychain
  access granted to a build without an Apple Team ID doesn't carry over to the next rebuild. Release builds
  use the Keychain.
- **Chats:** recent, pinned, and archived lists; full history; send and receive; stop; rename, pin, archive,
  and delete; server-generated titles; Chat history search (⇧⌘K) and New chat (⇧⌘O).
- **Transcript:** Fo web's bubbles, colors, and Inter 16/24 type. Call-recording cards (signed MP3
  playback, speed, download, transcript) and generated-file cards (download to ~/Downloads). Replies Fo sent
  over SMS or email appear with a "Sent via" note. Internal notes, tool chatter, and system-injected events
  are hidden.
- **Progress:** Fo's progress line ("agentActivity") shows in the typing bubble. `reset` frames discard
  partial text. An interrupted run is marked and never retried automatically.
- **Attachments:** attach with + or drag-and-drop. Files upload before the run, and a failed upload sends
  nothing and keeps the draft.
- **Home (new chat):** greeting, Fo avatar, composer, suggestion cards with Wajo's doodles (sent with
  `acceptedSuggestionId`), and the Need your input / On radar / Last Activity tabs.
- **Sidebar:** New chat, Chat history, Discover, five Recents + View all, Archived, Getting started, and the
  account footer with Fo web's menu (Profile, Settings, Connections, Leave feedback, Log Out).
- **Header:** Invite button with remaining invites, and the Fo panel (Fo's email, your line to Fo, Made by Fo).
- **Profile page:** name, @tag, joined month, links, following/followers, Fo impact, Story (Fo type), Prompts,
  Fo Friends.
- **Settings:** all ten tabs. Edits save to Wajo (verified: a change made on the Mac appeared on wajo.ai).
- **Discover:** live prompt feed with search; "Try it" starts a chat.
- **Dictation:** mic button in the composer (and hold Right ⌥ Option, changeable in Settings › Keyboard).
  Same as web: a Wajo-minted token, then audio streams to Deepgram nova-3 and words appear as you speak.
- **Microphone choice:** Settings › Keyboard, or right-click the mic or Live Voice buttons. Automatic avoids
  Bluetooth headset mics so headphones keep full-quality audio. Live Voice also keeps ducking of other audio low.
- **Sidebar:** collapses to an icon rail like web (⌘B). Scroll views use a thin overlay scrollbar.
- **Refresh:** ⌘R, on every switch back to Fo Mac, and every 90 seconds for home.
- **Mac extras:** Quick Compose (⌃⌥Space from anywhere) and a menu-bar menu.

## Built, needs a live test

- **Voice conversations:** the waveform button in the composer. Uses `POST /v1/voice:startAppCall` →
  LiveKit room, the microphone, captions from `lk.transcription`, mute, and hang-up; after the call, the
  conversation opens if Wajo saved it as a chat. Needs microphone permission on first use.

## Development aids (debug builds only)

- `--local-preview`: offline workspace with sample data.
- `--dump-shapes <dir>`: saves *redacted* shapes of history, artifact, and run payloads (keys and short
  identifiers kept; text replaced with `<N chars>`).
- `--attach-draft <file>`: puts one file in the new-chat draft (nothing is sent automatically).
