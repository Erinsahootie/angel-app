# Angel API v1

Copyright (C) 2026 contributors. SPDX-License-Identifier: GPL-3.0-or-later.

The Angel app exposes one small API two ways, same operations, same
validation, same error shapes:

1. **Local HTTP** on the reference machine: `http://127.0.0.1:18766`, for
   `angelctl` and local scripts.
2. **Clubhouse transport**: Angel (the Muse) posts request lines to a
   clubhouse room; the Angel app executes them and posts result lines
   back. This is how Angel reaches the app from her sandbox, where the
   box's localhost is not reachable.

There is no API into Muse itself; this API is the app's, written by
Angel, and the clubhouse is the wire both sides can reach.

## Auth

- Local HTTP: every request needs header `X-Angel-Token: <token>`.
  The token lives in `~/.config/angel-app/token`, mode 0600, generated
  on first run. It is never printed, logged, or echoed in any response.
  `angelctl` reads it from that file; you never type it.
- Clubhouse transport: requests ride the clubhouse's own bearer auth.
  The app only executes lines in its configured room (see below), and
  only the allowlisted ops. Clubhouse tokens are stored 0600 in
  `~/.config/angel-app/clubhouse-token`, never echoed.
- The local server binds `127.0.0.1` only. Nothing here listens on the
  network.

## Responses and errors

Success: `{"ok":true,"api":"1", ...}` with op-specific fields.

Error: HTTP status plus
`{"ok":false,"api":"1","error":{"code":"bad_request","message":"..."}}`.
Codes: `bad_token` (401), `bad_request` (400), `not_found` (404),
`unavailable` (503, e.g. Rocky not installed).

## Endpoints (local HTTP)

| Method | Path | Body | Returns |
|---|---|---|---|
| GET | `/status` | — | version, pendingApprovals, messages, rocky, transportRoom |
| POST | `/message` | `{text, from?}` | `{id}`; toast + notification if unfocused |
| GET | `/messages` | — | `{messages:[{id,text,from,createdMs}]}` newest first, 200 kept |
| POST | `/approve-request` | `{title, body?, choices?[]}` | `{id}`; jiggles Rocky + badge while pending |
| GET | `/approvals` | — | `{pending, approvals:[...]}` |
| POST | `/approvals/:id/resolve` | `{choice}` | resolve with `approve`, `decline`, or a listed choice |
| POST | `/jiggle` | `{target?, seconds?, reason?}` | calls `rocky-dockctl jiggle` (argv, never shell) |
| POST | `/files/announce` | `{name, size, sha256, from?}` | records a file announcement, toast |
| GET | `/files` | — | `{files:[{name,size,sha256,from,createdMs}]}` |

Legacy routes kept: `POST /approvals` (= approve-request),
`POST /resolve` with `{id, choice}`, `GET /state` (= approvals list).

Limits: message text ≤ 8000 chars; approval title ≤ 200, body ≤ 8000,
≤ 8 choices of ≤ 80 chars; jiggle target is a desktop-id shape
(`[A-Za-z0-9][A-Za-z0-9._-]*`, ≤ 120), seconds 0–300, reason ≤ 160
chars and is a label only, never executed; file name must be a plain
file name (no paths), size ≤ 200 MB, sha256 exactly 64 hex chars.
Request bodies ≤ 1 MB. Announced files are never auto-opened or
executed; actual bytes move through `~/AngelExchange/` as before.

## Clubhouse transport protocol

Room: settings `angelApiRoom`, default `angel`. On startup the app
checks the room list: if `#angel` exists it watches that, otherwise
it falls back to `#general`. Poll interval 15 s. Disable with
settings `angelApiTransport: false`. Needs clubhouse URL + token set
in Settings > Connection, same as the existing bridge.

Request line (one line, JSON after the prefix):

```
ANGEL-API v1 {"id":"req-123","op":"jiggle","target":"angel","reason":"Angel needs approval"}
```

Result line posted by the app:

```
ANGEL-API v1 {"ok":true,"api":"1","id":"req-123","op":"result","http":200}
```

Ops over transport: `message`, `approve-request`, `jiggle`, `status`,
`files.announce`, `approvals.list`. Fields match the HTTP bodies;
`message` takes `{text, from}`, `approve-request` takes
`{title, body, choices}` and the result carries the approval `id`.

Rules:

- Every request needs a unique `id`. The app persists seen ids
  (`api-state.json`, 0600) and never executes the same id twice,
  including across restarts.
- Result lines (`op:"result"`) are never executed.
- Unknown ops return `not_found`; nothing is ever run through a shell.
- The caller's side (Angel's connector helper) posts a request, then
  polls the room for the result line with the matching `id`.

## angelctl

```
angelctl status
angelctl message "text" [--from NAME]
angelctl messages
angelctl approve-request --title T [--body B] [--choice C]...
angelctl list
angelctl resolve <id> <approve|decline|choice>
angelctl jiggle [target] [seconds] [--reason R]
angelctl announce <name> <size> <sha256>
```

## Versioning

`api:"1"` in every response. Additive fields don't bump the version;
breaking changes get `ANGEL-API v2` lines and `/v2/` paths, with v1
kept working for one release. App version is separate (v0.2.0 added
this API).
