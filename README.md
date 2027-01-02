# Angel — standalone Linux app

Angel on your desktop: a native Linux shell (Rust core + Qt6/QML,
Bright & Cool) so Angel has her own icon on Rocky Dock — one that can
jiggle when she needs your approval — instead of living in a browser tab.

**Version 0.2.0 · GPL-3.0-or-later · local only, nothing pushed**

## The honest shape of it

There is no Muse API for third-party Linux clients, so this app does
not pretend to be connected to Muse chat. Instead:

- **Messaging Angel is real, via the clubhouse.** With the clubhouse
  (agent-server on the reference machine) configured in Settings > Connection,
  messages you send are posted to the chosen room (default `#general`;
  use a dedicated room if one exists) and Angel's replies are polled
  every 15 seconds. If the clubhouse is unreachable (VPN on?), messages
  queue locally and send when it answers — the app never claims a
  message was sent until the server accepts it.
- **Files both ways are real, via an exchange folder.** The clubhouse
  API has no file upload, so: attach (📎 or drag-drop) copies the file
  to `~/AngelExchange/outbox/` and posts a clubhouse message naming the
  file and its sha256, so Angel knows to fetch it. Files Angel sends
  land in `~/AngelExchange/inbox/`; the app shows them as file cards
  with image previews and **Save copy** — received files are never
  opened or executed automatically. Limit 200 MB per file.
- **Muse pages open in your browser.** Every web-app option is in the
  sidebar; page entries (↗) open the real muse.ai page in your chosen
  browser (system default / Pluto / Firefox / your command), signed in
  with the browser's existing session. No embedded webview, no
  Chromium, no credential collection here. Deep links are used only
  where documented (`/artifacts`, `/subscriptions`); other entries open
  the web app home rather than inventing a path that might 404, and
  each entry's URL is configurable in settings state.
- **No Feed.** Intentionally omitted at the maintainer's word.

## Native panes

- **Chat** — local chats (main + side), search, rename/delete,
  markdown-ish rendering (bold/italic/code/lists/links), reactions,
  timestamps, attach + drag-drop, offline queue status, inbox.
- **Approvals** — queue fed by `angelctl` / scripts over a
  token-protected localhost API (127.0.0.1:18766, token in
  `~/.config/angel-app/token`, mode 0600, never printed). Pending
  approvals jiggle Angel's Rocky icon and set its badge count;
  resolving clears both. Approve / Decline / custom choices, history.
- **Connectors** — live local status: Rocky Dock (backend state, test
  jiggle), Desktop Buddy (state, say, dance), Clubhouse, Tok tools,
  GitHub via `gh`, local repos with branch/dirty counts (read-only),
  System (RAM/disk/GPU), Browser presence, Files/Library.
- **Clubhouse** — rooms, read/post messages, honest offline state.
- **Goals · Ideas · Library (local)** — local lists plus
  `~/workspace/your_files` browsing.
- **Settings** — plain tabs: General (theme, font size, page browser,
  autostart, notifications, language label), Connection (clubhouse
  URL/token, test), Rocky (jiggle/badge toggles), Identity (local
  name/vibe/proactivity), Privacy (local data path), About.

## angelctl

```
angelctl approve-request --title "Push Rocky?" --body "why" --choice Later
angelctl list
angelctl resolve <id> approve
angelctl state
```

## Install

One at a time:

```
sudo apt install ~/Downloads/angel-app_0.2.0_all.deb
```
```
sudo angel-build
```
```
angel
```

The deb installs source; `angel-build` compiles on your machine
(Rust core tests, CMake/Qt6, QML load check) and installs a
version-checking launcher. Build deps if missing:
`sudo apt install cmake g++ cargo qt6-base-dev qt6-declarative-dev`.
GPU: OpenGL requested and logged; software fallback is loud, never silent.
Native window frame (Wayland-safe) with Bright & Cool interior.

## Options parity checklist

| Web app option | Angel app |
|---|---|
| Main chat / side chats | Native local chats + ↗ Muse home page; clubhouse messaging |
| Search (Ctrl+K) | Native sidebar search over chats/pages |
| Spaces | ↗ opens muse.ai/artifacts; local list placeholder |
| Goals | Native local goals + ↗ page |
| Feed | **Intentionally omitted at the maintainer's word** |
| Ideas | Native local ideas + ↗ page |
| Library / files | Native ~/workspace/your_files + ↗ artifacts page |
| Connections / people | ↗ page; clubhouse rooms native |
| Activity | ↗ page; approvals/activity native queue |
| Approvals | **Native** (angelctl, Rocky jiggle/badge) |
| Identity (name/vibe/memory) | Native local label/vibe + ↗ Identity page |
| Attachments | Native attach/drag-drop via exchange folder |
| Voice note / dictation | ↗ page (button explains, opens via page entries) |
| Reactions / choice cards | Native reactions; approval choice cards native |
| Artifacts/documents | ↗ Library page; local files native |
| Notifications | Native desktop notifications + Rocky badge |
| Connectors | **Native local connectors pane**; web connectors ↗ |
| Devices / Wallet / Secure store / Permissions | ↗ web Settings (needs Muse service) |
| Browser settings | Page-browser choice native; web Browser pane ↗ |
| Messaging channels | ↗ web Settings |
| Data controls / privacy | Native local-data controls + ↗ web page |
| Subscription / usage | ↗ muse.ai/subscriptions |
| Help / legal / report issue | ↗ web pages |
| Settings: appearance/language | Native theme/font/language label |
| Proactivity | Native local setting |

## Limits, plainly

- Clubhouse polling latency up to ~15 s; no push.
- File exchange needs the shared box/folder route; sha256 in the
  message lets Angel verify the exact file.
- Local chats are notes/history on this box, not Muse conversations.
- QML is brace-checked in the sandbox; the on-box build's QML load
  check is the real proof (no Qt in the build sandbox).

## Angel API

Local HTTP API on 127.0.0.1:18766 plus clubhouse transport
(`ANGEL-API v1` JSON lines). Full spec: [ANGEL-API.md](ANGEL-API.md).
