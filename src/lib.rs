// Angel app — Rust core.
// Copyright (C) 2026 Swirlbase Software and contributors
// SPDX-License-Identifier: GPL-3.0-or-later
// No external crates: builds offline on a stock Debian 13 KDE box.
// Logic that can be Rust is Rust: markdown, approval lifecycle,
// ctl parsing, Rocky command construction, clubhouse payloads,
// store (de)serialisation helpers. Qt/QML is only the face.

use std::collections::BTreeMap;
use std::ffi::{CStr, CString};
use std::os::raw::c_char;

// ---------- small helpers ----------
// Returns the JSON escape.
pub fn json_escape(s: &str) -> String {
    let mut out = String::with_capacity(s.len() + 2);
    for c in s.chars() {
        match c {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            c if (c as u32) < 0x20 => out.push_str(&format!("\\u{:04x}", c as u32)),
            c => out.push(c),
        }
    }
    out
}
// Returns the HTML escape.
pub fn html_escape(s: &str) -> String {
    s.replace('&', "&amp;").replace('<', "&lt;").replace('>', "&gt;")
        .replace('"', "&quot;")
}

/// Markdown-ish -> HTML for chat bubbles: **bold**, *italic*,
/// `code`, ``` fences, - lists, # headings, links [t](url) http(s).
pub fn markdown_html(src: &str) -> String {
    let mut out = String::new();
    let mut in_code = false;
    let mut in_list = false;
    for line in src.lines() {
        if line.trim_start().starts_with("```") {
            if in_list { out.push_str("</ul>"); in_list = false; }
            out.push_str(if in_code { "</pre>" } else { "<pre>" });
            in_code = !in_code;
            continue;
        }
        if in_code {
            out.push_str(&html_escape(line));
            out.push('\n');
            continue;
        }
        let t = line.trim_end();
        if let Some(item) = t.trim_start().strip_prefix("- ").or_else(|| t.trim_start().strip_prefix("* ")) {
            if !in_list { out.push_str("<ul>"); in_list = true; }
            out.push_str(&format!("<li>{}</li>", inline(item)));
            continue;
        }
        if in_list { out.push_str("</ul>"); in_list = false; }
        if t.trim().is_empty() { out.push_str("<br/>"); continue; }
        if let Some(h) = t.strip_prefix("### ") {
            out.push_str(&format!("<h4>{}</h4>", inline(h)));
        } else if let Some(h) = t.strip_prefix("## ") {
            out.push_str(&format!("<h3>{}</h3>", inline(h)));
        } else if let Some(h) = t.strip_prefix("# ") {
            out.push_str(&format!("<h2>{}</h2>", inline(h)));
        } else if let Some(q) = t.trim_start().strip_prefix("> ") {
            out.push_str(&format!("<blockquote>{}</blockquote>", inline(q)));
        } else {
            out.push_str(&format!("<p>{}</p>", inline(t)));
        }
    }
    if in_list { out.push_str("</ul>"); }
    if in_code { out.push_str("</pre>"); }
    out
}
// Returns the inline.
fn inline(s: &str) -> String {
    // Tokenise on `code` first so markup inside code stays literal.
    let mut out = String::new();
    let mut rest = s;
    loop {
        if let Some(i) = rest.find('`') {
            out.push_str(&inline_no_code(&rest[..i]));
            let after = &rest[i + 1..];
            if let Some(j) = after.find('`') {
                out.push_str(&format!("<code>{}</code>", html_escape(&after[..j])));
                rest = &after[j + 1..];
                continue;
            } else {
                out.push_str(&html_escape(&rest[i..]));
                break;
            }
        }
        out.push_str(&inline_no_code(rest));
        break;
    }
    out
}
// Returns the inline no code.
fn inline_no_code(s: &str) -> String {
    let mut out = String::new();
    let mut rest = s;
    loop {
        // link [text](https://...)
        if let Some(i) = rest.find('[') {
            if let Some(close) = rest[i..].find("](") {
                let text = &rest[i + 1..i + close];
                let after = &rest[i + close + 2..];
                if let Some(end) = after.find(')') {
                    let url = &after[..end];
                    out.push_str(&emphasis(&rest[..i]));
                    if url.starts_with("https://") || url.starts_with("http://") {
                        out.push_str(&format!("<a href=\"{}\">{}</a>",
                            html_escape(url), html_escape(text)));
                    } else {
                        // Unsafe scheme: show the label, drop the URL.
                        out.push_str(&html_escape(text));
                    }
                    rest = &after[end + 1..];
                    continue;
                }
            }
        }
        out.push_str(&emphasis(rest));
        break;
    }
    out
}
// Returns the emphasis.
fn emphasis(s: &str) -> String {
    let esc = html_escape(s);
    // **bold** then *italic*, simple non-nested scan.
    let mut out = String::new();
    let mut rest = esc.as_str();
    loop {
        if let Some(i) = rest.find("**") {
            if let Some(j) = rest[i + 2..].find("**") {
                out.push_str(&italic(&rest[..i]));
                out.push_str(&format!("<b>{}</b>", italic(&rest[i + 2..i + 2 + j])));
                rest = &rest[i + 2 + j + 2..];
                continue;
            }
        }
        out.push_str(&italic(rest));
        break;
    }
    out
}
// Returns the italic.
fn italic(s: &str) -> String {
    let mut out = String::new();
    let mut rest = s;
    loop {
        if let Some(i) = rest.find('*') {
            if let Some(j) = rest[i + 1..].find('*') {
                if j > 0 {
                    out.push_str(&rest[..i]);
                    out.push_str(&format!("<i>{}</i>", &rest[i + 1..i + 1 + j]));
                    rest = &rest[i + 1 + j + 1..];
                    continue;
                }
            }
        }
        out.push_str(rest);
        break;
    }
    out
}

// ---------- approvals ----------
// Defines the approval state enumeration.
#[derive(Debug, Clone, PartialEq)]
pub enum ApprovalState { Pending, Approved, Declined, Chosen(String) }
// Defines the approval record.
#[derive(Debug, Clone)]
pub struct Approval {
    pub id: String,
    pub title: String,
    pub body: String,
    pub choices: Vec<String>,
    pub state: ApprovalState,
    pub created_ms: i64,
    pub resolved_ms: Option<i64>,
}
impl Approval {
    // Creates a new instance.
    pub fn new(id: &str, title: &str, body: &str, choices: Vec<String>, now_ms: i64)
        -> Result<Approval, String> {
        if title.trim().is_empty() { return Err("title required".into()); }
        if title.len() > 200 { return Err("title too long".into()); }
        if body.len() > 8000 { return Err("body too long".into()); }
        if choices.len() > 8 { return Err("too many choices".into()); }
        for c in &choices {
            if c.trim().is_empty() || c.len() > 80 { return Err("bad choice".into()); }
        }
        Ok(Approval { id: id.into(), title: title.into(), body: body.into(),
            choices, state: ApprovalState::Pending,
            created_ms: now_ms, resolved_ms: None })
    }
    // Resolves the requested operation.
    pub fn resolve(&mut self, choice: &str, now_ms: i64) -> Result<(), String> {
        if self.state != ApprovalState::Pending {
            return Err("already resolved".into());
        }
        self.state = match choice {
            "approve" => ApprovalState::Approved,
            "decline" => ApprovalState::Declined,
            other => {
                if !self.choices.iter().any(|c| c == other) {
                    return Err(format!("unknown choice: {other}"));
                }
                ApprovalState::Chosen(other.into())
            }
        };
        self.resolved_ms = Some(now_ms);
        Ok(())
    }
    // Returns the state string.
    pub fn state_str(&self) -> String {
        match &self.state {
            ApprovalState::Pending => "pending".into(),
            ApprovalState::Approved => "approved".into(),
            ApprovalState::Declined => "declined".into(),
            ApprovalState::Chosen(c) => format!("chosen:{c}"),
        }
    }
    // Returns the to JSON.
    pub fn to_json(&self) -> String {
        let choices: Vec<String> = self.choices.iter()
            .map(|c| format!("\"{}\"", json_escape(c))).collect();
        format!("{{\"id\":\"{}\",\"title\":\"{}\",\"body\":\"{}\",\"choices\":[{}],\"state\":\"{}\",\"createdMs\":{},\"resolvedMs\":{}}}",
            json_escape(&self.id), json_escape(&self.title),
            json_escape(&self.body), choices.join(","),
            json_escape(&self.state_str()), self.created_ms,
            self.resolved_ms.map(|v| v.to_string()).unwrap_or_else(|| "null".into()))
    }
}
// Returns the pending count.
pub fn pending_count(list: &[Approval]) -> usize {
    list.iter().filter(|a| a.state == ApprovalState::Pending).count()
}

// ---------- Rocky hook command construction (argv, never shell) ----------
// Returns the rocky jiggle argv.
pub fn rocky_jiggle_argv(reason: &str) -> Vec<String> {
    vec!["rocky-dockctl".into(), "jiggle".into(), "angel".into(),
         "--reason".into(), reason.chars().take(120).collect()]
}
// Computes and returns the rocky jiggle fallback argv.
pub fn rocky_jiggle_fallback_argv(reason: &str) -> Vec<String> {
    vec!["rocky-dockctl".into(), "jiggle".into(), "heart".into(),
         "--reason".into(), reason.chars().take(120).collect()]
}
// Returns the rocky badge argv.
pub fn rocky_badge_argv(count: usize) -> Vec<String> {
    vec!["rocky-dockctl".into(), "badge".into(), "angel".into(),
         count.to_string()]
}
// Computes and returns the rocky stop jiggle argv.
pub fn rocky_stop_jiggle_argv() -> Vec<String> {
    vec!["rocky-dockctl".into(), "jiggle".into(), "--stop".into(), "angel".into()]
}
// Returns the rocky clear argv.
pub fn rocky_clear_argv() -> Vec<String> {
    vec!["rocky-dockctl".into(), "clear".into(), "angel".into()]
}

// ---------- angelctl parsing ----------
// Defines the ctl enumeration.
#[derive(Debug, PartialEq)]
pub enum Ctl {
    ApproveRequest { title: String, body: String, choices: Vec<String> },
    List,
    Resolve { id: String, choice: String },
    State,
    Help,
}
// Parses the ctl.
pub fn parse_ctl(args: &[String]) -> Result<Ctl, String> {
    if args.is_empty() { return Ok(Ctl::Help); }
    match args[0].as_str() {
        "approve-request" | "request" => {
            let mut title = String::new();
            let mut body = String::new();
            let mut choices = Vec::new();
            let mut i = 1;
            while i < args.len() {
                match args[i].as_str() {
                    "--title" => { i += 1; title = args.get(i).cloned().ok_or("--title needs a value")?; }
                    "--body" => { i += 1; body = args.get(i).cloned().ok_or("--body needs a value")?; }
                    "--choice" => { i += 1; choices.push(args.get(i).cloned().ok_or("--choice needs a value")?); }
                    other if title.is_empty() && !other.starts_with("--") => title = other.into(),
                    other => return Err(format!("unknown argument: {other}")),
                }
                i += 1;
            }
            if title.trim().is_empty() { return Err("approve-request needs --title".into()); }
            Ok(Ctl::ApproveRequest { title, body, choices })
        }
        "list" => Ok(Ctl::List),
        "state" => Ok(Ctl::State),
        "resolve" => {
            let id = args.get(1).cloned().ok_or("resolve needs an id")?;
            let choice = args.get(2).cloned().ok_or("resolve needs a choice")?;
            Ok(Ctl::Resolve { id, choice })
        }
        "help" | "--help" | "-h" => Ok(Ctl::Help),
        other => Err(format!("unknown command: {other}")),
    }
}
// Returns the ctl request JSON.
pub fn ctl_request_json(c: &Ctl) -> Option<String> {
    match c {
        Ctl::ApproveRequest { title, body, choices } => {
            let ch: Vec<String> = choices.iter()
                .map(|x| format!("\"{}\"", json_escape(x))).collect();
            Some(format!("{{\"title\":\"{}\",\"body\":\"{}\",\"choices\":[{}]}}",
                json_escape(title), json_escape(body), ch.join(",")))
        }
        Ctl::Resolve { id, choice } => Some(format!(
            "{{\"id\":\"{}\",\"choice\":\"{}\"}}",
            json_escape(id), json_escape(choice))),
        _ => None,
    }
}

// ---------- clubhouse payloads ----------
// Returns the clubhouse message JSON.
pub fn clubhouse_message_json(text: &str) -> String {
    format!("{{\"text\":\"{}\"}}", json_escape(text))
}
// Returns the clubhouse rooms path.
pub fn clubhouse_rooms_path() -> &'static str { "/rooms" }
// Returns the clubhouse messages path.
pub fn clubhouse_messages_path(room: &str) -> Option<String> {
    if room.is_empty() || room.len() > 40
        || !room.chars().all(|c| c.is_ascii_alphanumeric() || c == '-' || c == '_') {
        return None;
    }
    Some(format!("/rooms/{room}/messages"))
}
// Returns the valid clubhouse URL.
pub fn valid_clubhouse_url(u: &str) -> bool {
    // https anywhere; http only on loopback / tailnet-ish local names,
    // because the token must never ride plain http to the open internet.
    if let Some(rest) = u.strip_prefix("https://") {
        return !rest.is_empty() && !rest.contains(char::is_whitespace);
    }
    if let Some(rest) = u.strip_prefix("http://") {
        let host = rest.split(['/', ':']).next().unwrap_or("");
        return host == "localhost" || host == "127.0.0.1"
            || host.ends_with(".ts.net") || host.ends_with(".local");
    }
    false
}

// ---------- store: chats/messages/goals/ideas/feed local model ----------
// Defines the chat record.
#[derive(Debug, Clone, PartialEq)]
pub struct Chat { pub id: String, pub title: String, pub kind: String,
    pub updated_ms: i64 }
// Computes and returns the chat title from first message.
pub fn chat_title_from_first_message(text: &str) -> String {
    let t = text.trim().lines().next().unwrap_or("New chat").trim();
    if t.is_empty() { return "New chat".into(); }
    let mut s: String = t.chars().take(48).collect();
    if t.chars().count() > 48 { s.push('…'); }
    s
}
// Searches the matches.
pub fn search_matches(query: &str, title: &str, body: &str) -> bool {
    let q = query.trim().to_lowercase();
    if q.is_empty() { return true; }
    title.to_lowercase().contains(&q) || body.to_lowercase().contains(&q)
}
// Returns the slug ID.
pub fn slug_id(prefix: &str, now_ms: i64, salt: u32) -> String {
    format!("{prefix}-{now_ms:x}-{salt:x}")
}
/// Settings defaults; persisted by the Qt shell as JSON.
pub fn default_settings() -> BTreeMap<String, String> {
    let mut m = BTreeMap::new();
    for (k, v) in [
        ("theme", "bright"), ("fontSize", "14"),
        ("jiggleOnApproval", "true"), ("badgeOnApproval", "true"),
        ("notifications", "true"), ("clubhouseUrl", ""),
        ("clubhouseRoom", "general"),
        ("angelApiRoom", "angel"), ("angelApiTransport", "true"), ("agentName", "Angel"),
        ("agentVibe", ""), ("proactivity", "balanced"),
        ("language", "en"), ("autostart", "false"),
    ] { m.insert(k.into(), v.into()); }
    m
}

// ---------- web pages open in the maintainer's browser ----------
pub const WEB_BASE: &str = "https://muse.ai";
/// Sidebar page entries. Deep paths only where docs verify them
/// (home, /artifacts, /subscriptions, /chrome-extension);
/// everything else opens home honestly rather than inventing a 404.
pub fn page_url(entry: &str, configured: &str) -> String {
    if configured.starts_with("https://") || configured.starts_with("http://localhost") {
        return configured.to_string();
    }
    match entry {
        "library" | "spaces" | "artifacts" => format!("{WEB_BASE}/artifacts"),
        "subscription" => format!("{WEB_BASE}/subscriptions"),
        _ => WEB_BASE.to_string(),
    }
}
// Returns the browser argv.
pub fn browser_argv(choice: &str, override_cmd: &str, url: &str) -> Vec<String> {
    if !override_cmd.trim().is_empty() {
        // Override is a single program name/path, never a shell line.
        let prog = override_cmd.trim().split_whitespace().next().unwrap_or("xdg-open");
        return vec![prog.into(), url.into()];
    }
    match choice {
        "pluto" => vec!["pluto".into(), url.into()],
        "firefox" => vec!["firefox".into(), url.into()],
        _ => vec!["xdg-open".into(), url.into()],
    }
}
// Returns the browser label.
pub fn browser_label(choice: &str, override_cmd: &str) -> String {
    if !override_cmd.trim().is_empty() {
        return override_cmd.trim().split_whitespace().next().unwrap_or("browser").into();
    }
    match choice {
        "pluto" => "Pluto".into(),
        "firefox" => "Firefox".into(),
        _ => "your browser".into(),
    }
}

// ---------- connectors: parsing + redaction ----------
// Returns the redact.
pub fn redact(s: &str) -> String {
    // Never let token-ish values reach UI/logs.
    let mut out = String::new();
    for word in s.split_whitespace() {
        let w = word.trim_matches(|c| c == '"' || c == ',' || c == ':');
        let looks_secret = w.len() >= 24
            && w.chars().all(|c| c.is_ascii_alphanumeric() || "-_./+=".contains(c))
            && w.chars().any(|c| c.is_ascii_digit())
            && w.chars().any(|c| c.is_ascii_alphabetic());
        if looks_secret { out.push_str("[redacted] "); }
        else { out.push_str(word); out.push(' '); }
    }
    out.trim_end().to_string()
}
// Parses the rocky state.
pub fn parse_rocky_state(json: &str) -> String {
    if json.contains("\"badges\"") || json.contains("badge") {
        "backend answering".into()
    } else if json.trim().is_empty() {
        "no answer".into()
    } else { "answering".into() }
}
// Parses the git status porcelain.
pub fn parse_git_status_porcelain(out: &str) -> (usize, bool) {
    let n = out.lines().filter(|l| !l.trim().is_empty()).count();
    (n, n > 0)
}
// Returns the connector status.
pub fn connector_status(present: bool, answering: bool) -> &'static str {
    if !present { "not installed" }
    else if answering { "connected" }
    else { "offline" }
}

// ---------- message/file exchange ----------
/// Parse a file-card line Angel/the maintainer post in clubhouse:
/// "File for Angel: name (123 bytes, sha256 abc...) in ~/AngelExchange/outbox/"
pub fn parse_file_card(text: &str) -> Option<(String, String)> {
    let sha_at = text.find("sha256 ")?;
    let sha: String = text[sha_at + 7..].chars()
        .take_while(|c| c.is_ascii_hexdigit()).collect();
    if sha.len() != 64 { return None; }
    let name_at = text.find("File for Angel: ")? + 16;
    let rest = &text[name_at..];
    let name = rest.split(" (").next()?.trim().to_string();
    if name.is_empty() || name.contains('/') || name.contains("..") {
        return None;
    }
    Some((name, sha))
}
// Defines the outbox record.
#[derive(Debug, Default)]
pub struct Outbox { pub queue: Vec<String> }
impl Outbox {
    // Pushes the requested operation.
    pub fn push(&mut self, msg: String) { self.queue.push(msg); }
    // Returns the peek.
    pub fn peek(&self) -> Option<&str> { self.queue.first().map(|s| s.as_str()) }
    /// Only call after the server accepted the head message.
    pub fn ack_head(&mut self) { if !self.queue.is_empty() { self.queue.remove(0); } }
    // Returns the length.
    pub fn len(&self) -> usize { self.queue.len() }
}
// Returns the safe inbox name.
pub fn safe_inbox_name(name: &str) -> Option<String> {
    let base = name.rsplit('/').next()?.trim();
    if base.is_empty() || base == "." || base == ".." { return None; }
    Some(base.to_string())
}


// ---------- Angel API v1 (local HTTP + clubhouse transport) ----------
pub const API_VERSION: &str = "1";
pub const API_PREFIX: &str = "ANGEL-API v1 ";
// Returns the API error.
pub fn api_error(code: &str, message: &str) -> String {
    format!("{{\"ok\":false,\"api\":\"{API_VERSION}\",\"error\":{{\"code\":\"{}\",\"message\":\"{}\"}}}}",
        json_escape(code), json_escape(message))
}
// Returns the API success.
pub fn api_ok(extra: &str) -> String {
    if extra.is_empty() { format!("{{\"ok\":true,\"api\":\"{API_VERSION}\"}}") }
    else { format!("{{\"ok\":true,\"api\":\"{API_VERSION}\",{extra}}}") }
}
/// Route table: (method, path pattern). `:id` = one path segment.
pub fn api_route(method: &str, path: &str) -> Option<&'static str> {
    let path = path.split('?').next().unwrap_or(path);
    match (method, path) {
        ("GET", "/status") => Some("status"),
        ("POST", "/message") => Some("message.create"),
        ("GET", "/messages") => Some("message.list"),
        ("POST", "/approve-request") | ("POST", "/approvals") => Some("approval.create"),
        ("GET", "/approvals") | ("GET", "/state") => Some("approval.list"),
        ("POST", "/resolve") => Some("approval.resolve"),
        ("POST", "/jiggle") => Some("jiggle"),
        ("POST", "/files/announce") => Some("file.announce"),
        ("GET", "/files") => Some("file.list"),
        _ => {
            // POST /approvals/:id/resolve
            let parts: Vec<&str> = path.trim_matches('/').split('/').collect();
            if method == "POST" && parts.len() == 3 && parts[0] == "approvals"
                && parts[2] == "resolve" && valid_id(parts[1]) {
                Some("approval.resolve")
            } else { None }
        }
    }
}
// Returns the valid ID.
pub fn valid_id(id: &str) -> bool {
    !id.is_empty() && id.len() <= 80
        && id.chars().all(|c| c.is_ascii_alphanumeric() || "-_".contains(c))
}
// Returns the valid jiggle target.
pub fn valid_jiggle_target(t: &str) -> bool {
    // desktop-id-ish: letters, digits, dot, dash, underscore; no path/shell
    !t.is_empty() && t.len() <= 120 && !t.starts_with('-') && !t.contains("..")
        && t.chars().all(|c| c.is_ascii_alphanumeric() || "._-".contains(c))
}
// Jiggles the argv.
pub fn jiggle_argv(target: &str, seconds: u64, reason: &str) -> Result<Vec<String>, String> {
    if !valid_jiggle_target(target) { return Err("bad jiggle target".into()); }
    if seconds > 300 { return Err("seconds over 300 cap".into()); }
    let mut v = vec!["rocky-dockctl".into(), "jiggle".into(), target.into()];
    if seconds > 0 { v.push(seconds.to_string()); }
    if !reason.trim().is_empty() {
        v.push("--reason".into());
        v.push(reason.chars().take(160).collect());
    }
    Ok(v)
}
// Validates the message.
pub fn validate_message(text: &str) -> Result<(), String> {
    if text.trim().is_empty() { return Err("text required".into()); }
    if text.len() > 8000 { return Err("text too long (8000 max)".into()); }
    Ok(())
}
// Validates the file announce.
pub fn validate_file_announce(name: &str, size: u64, sha256: &str) -> Result<(), String> {
    if safe_inbox_name(name).as_deref() != Some(name) {
        return Err("name must be a plain file name".into());
    }
    if size > 200 * 1024 * 1024 { return Err("over 200 MB limit".into()); }
    if sha256.len() != 64 || !sha256.chars().all(|c| c.is_ascii_hexdigit()) {
        return Err("sha256 must be 64 hex chars".into());
    }
    Ok(())
}
// Returns the status JSON.
pub fn status_json(version: &str, pending: usize, messages: usize,
                   rocky: bool, transport_room: &str) -> String {
    api_ok(&format!("\"version\":\"{}\",\"pendingApprovals\":{pending},\"messages\":{messages},\"rocky\":{},\"transportRoom\":\"{}\"",
        json_escape(version), rocky, json_escape(transport_room)))
}
/// Clubhouse transport line: `ANGEL-API v1 {json}` one line, no newlines.
pub fn transport_line(json: &str) -> String {
    format!("{API_PREFIX}{}", json.replace('\n', " "))
}
// Parses the transport line.
pub fn parse_transport_line(text: &str) -> Option<String> {
    let line = text.trim().lines().next()?.trim();
    let rest = line.strip_prefix(API_PREFIX)?.trim();
    if rest.starts_with('{') && rest.ends_with('}') && rest.len() <= 16000 {
        Some(rest.to_string())
    } else { None }
}
// Returns the transport op allowed.
pub fn transport_op_allowed(op: &str) -> bool {
    matches!(op, "message" | "approve-request" | "jiggle" | "status"
        | "files.announce" | "approvals.list")
}

// ---------- FFI for the Qt shell ----------
// Returns the cstr to string.
fn cstr_to_string(p: *const c_char) -> String {
    if p.is_null() { return String::new(); }
    unsafe { CStr::from_ptr(p) }.to_string_lossy().into_owned()
}
// Returns the string to cstr.
fn string_to_cstr(s: String) -> *mut c_char {
    CString::new(s).unwrap_or_else(|_| CString::new("").unwrap()).into_raw()
}
// Returns the angel markdown HTML.
#[no_mangle]
pub extern "C" fn angel_markdown_html(text: *const c_char) -> *mut c_char {
    string_to_cstr(markdown_html(&cstr_to_string(text)))
}
// Returns the angel free string.
#[no_mangle]
pub extern "C" fn angel_free_string(p: *mut c_char) {
    if !p.is_null() { unsafe { drop(CString::from_raw(p)); } }
}
// Returns the angel version.
#[no_mangle]
pub extern "C" fn angel_version() -> *mut c_char {
    string_to_cstr(format!("angel {}", env!("CARGO_PKG_VERSION")))
}
// Computes and returns the angel valid clubhouse URL.
#[no_mangle]
pub extern "C" fn angel_valid_clubhouse_url(u: *const c_char) -> bool {
    valid_clubhouse_url(&cstr_to_string(u))
}
// Returns the angel chat title.
#[no_mangle]
pub extern "C" fn angel_chat_title(text: *const c_char) -> *mut c_char {
    string_to_cstr(chat_title_from_first_message(&cstr_to_string(text)))
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test] fn markdown_basics() {
        let h = markdown_html("# Hi\n**bold** and `a<b` and *it*\n- one\n- two");
        assert!(h.contains("<h2>Hi</h2>"));
        assert!(h.contains("<b>bold</b>"));
        assert!(h.contains("<code>a&lt;b</code>"));
        assert!(h.contains("<i>it</i>"));
        assert!(h.contains("<li>one</li>"));
    }
    #[test] fn markdown_escapes_html_and_bad_links() {
        let h = markdown_html("<script>x</script> [x](javascript:alert(1)) [ok](https://example.com)");
        assert!(!h.contains("<script>"));
        assert!(!h.contains("javascript:"));
        assert!(h.contains("https://example.com"));
    }
    #[test] fn markdown_fence_literal() {
        let h = markdown_html("```\n**not bold** <b>\n```");
        assert!(h.contains("<pre>"));
        assert!(h.contains("**not bold** &lt;b&gt;"));
    }
    #[test] fn approval_lifecycle() {
        let mut a = Approval::new("a1", "Push?", "details", vec!["Later".into()], 10).unwrap();
        assert_eq!(pending_count(&[a.clone()]), 1);
        assert!(a.resolve("Nope", 11).is_err());
        a.resolve("Later", 12).unwrap();
        assert_eq!(a.state_str(), "chosen:Later");
        assert!(a.resolve("approve", 13).is_err());
        let mut b = Approval::new("a2", "T", "", vec![], 1).unwrap();
        b.resolve("approve", 2).unwrap();
        assert_eq!(b.state_str(), "approved");
        assert!(Approval::new("a3", " ", "", vec![], 1).is_err());
    }
    #[test] fn approval_json_escapes() {
        let a = Approval::new("a\"1", "T\n", "b\\", vec!["x".into()], 5).unwrap();
        let j = a.to_json();
        assert!(j.contains("\\\""));
        assert!(j.contains("\\n"));
        assert!(j.contains("\"state\":\"pending\""));
    }
    #[test] fn rocky_argv_safe() {
        let v = rocky_jiggle_argv("Angel needs approval; rm -rf /");
        assert_eq!(v[0], "rocky-dockctl");
        assert_eq!(v[2], "angel");
        // reason is one argv element, never shell-split
        assert_eq!(v.len(), 5);
        assert_eq!(rocky_badge_argv(3)[3], "3");
        assert_eq!(rocky_jiggle_fallback_argv("x")[2], "heart");
        assert!(rocky_stop_jiggle_argv().contains(&"--stop".to_string()));
    }
    #[test] fn ctl_parse() {
        let args: Vec<String> = ["approve-request", "--title", "Push?",
            "--body", "why", "--choice", "Later"].iter().map(|s| s.to_string()).collect();
        match parse_ctl(&args).unwrap() {
            Ctl::ApproveRequest { title, choices, .. } => {
                assert_eq!(title, "Push?");
                assert_eq!(choices, vec!["Later".to_string()]);
            }
            _ => panic!("wrong"),
        }
        assert!(parse_ctl(&["bogus".into()]).is_err());
        assert_eq!(parse_ctl(&["list".into()]).unwrap(), Ctl::List);
        let r = parse_ctl(&["resolve".into(), "a1".into(), "approve".into()]).unwrap();
        assert!(ctl_request_json(&r).unwrap().contains("\"approve\""));
    }
    #[test] fn clubhouse_shapes() {
        assert_eq!(clubhouse_messages_path("general").unwrap(), "/rooms/general/messages");
        assert!(clubhouse_messages_path("../etc").is_none());
        assert!(clubhouse_message_json("hi \"x\"").contains("\\\"x\\\""));
        assert!(valid_clubhouse_url("https://infektedpc.tailf1f652.ts.net"));
        assert!(valid_clubhouse_url("http://127.0.0.1:8766"));
        assert!(!valid_clubhouse_url("http://example.com"));
        assert!(!valid_clubhouse_url("ftp://x"));
    }
    #[test] fn store_helpers() {
        assert_eq!(chat_title_from_first_message("hello world\nmore"), "hello world");
        assert_eq!(chat_title_from_first_message("  "), "New chat");
        assert!(search_matches("rock", "Rocky Dock", ""));
        assert!(!search_matches("zzz", "Rocky", "dock"));
        assert_eq!(default_settings().get("theme").unwrap(), "bright");
    }
    #[test] fn page_urls_honest() {
        assert_eq!(page_url("chat", ""), "https://muse.ai");
        assert_eq!(page_url("library", ""), "https://muse.ai/artifacts");
        assert_eq!(page_url("feed", ""), "https://muse.ai");
        assert_eq!(page_url("feed", "https://muse.ai/feed"), "https://muse.ai/feed");
        assert_eq!(page_url("feed", "javascript:x"), "https://muse.ai");
    }
    #[test] fn browser_argv_safe() {
        assert_eq!(browser_argv("pluto", "", "https://muse.ai"),
            vec!["pluto".to_string(), "https://muse.ai".into()]);
        assert_eq!(browser_argv("default", "", "https://muse.ai")[0], "xdg-open");
        // override with shell junk collapses to one program argv
        let v = browser_argv("default", "firefox; rm -rf /", "https://muse.ai");
        assert_eq!(v, vec!["firefox;".to_string(), "https://muse.ai".into()]);
        assert_eq!(browser_label("pluto", ""), "Pluto");
    }
    #[test] fn connector_parsing_and_redaction() {
        assert_eq!(connector_status(false, false), "not installed");
        assert_eq!(connector_status(true, true), "connected");
        assert_eq!(connector_status(true, false), "offline");
        assert_eq!(parse_git_status_porcelain(" M a\n?? b\n"), (2, true));
        assert_eq!(parse_git_status_porcelain(""), (0, false));
        let r = redact("token abcdef0123456789ABCDEF0123 ok");
        assert!(r.contains("[redacted]"));
        assert!(!r.contains("abcdef0123"));
        assert_eq!(parse_rocky_state(""), "no answer");
    }
    #[test] fn file_card_and_queue() {
        let sha = "a".repeat(64);
        let line = format!("📎 File for Angel: pic.png (123 bytes, sha256 {sha}) in ~/AngelExchange/outbox/");
        let (name, got) = parse_file_card(&line).unwrap();
        assert_eq!(name, "pic.png");
        assert_eq!(got, sha);
        assert!(parse_file_card("hello").is_none());
        assert!(parse_file_card("File for Angel: ../evil (1 bytes, sha256 x)").is_none());
        let mut q = Outbox::default();
        q.push("one".into()); q.push("two".into());
        assert_eq!(q.peek(), Some("one"));
        q.ack_head();
        assert_eq!(q.peek(), Some("two"));
        assert_eq!(safe_inbox_name("../../etc/passwd").unwrap(), "passwd");
        assert!(safe_inbox_name("..").is_none());
    }

    #[test] fn api_routes_and_validation() {
        assert_eq!(api_route("GET", "/status"), Some("status"));
        assert_eq!(api_route("POST", "/message"), Some("message.create"));
        assert_eq!(api_route("GET", "/messages?limit=5"), Some("message.list"));
        assert_eq!(api_route("POST", "/approve-request"), Some("approval.create"));
        assert_eq!(api_route("POST", "/approvals/appr-1/resolve"), Some("approval.resolve"));
        assert_eq!(api_route("POST", "/approvals/../resolve"), None);
        assert_eq!(api_route("DELETE", "/status"), None);
        assert_eq!(api_route("POST", "/jiggle"), Some("jiggle"));
        assert!(validate_message("hi").is_ok());
        assert!(validate_message("  ").is_err());
        assert!(validate_message(&"x".repeat(8001)).is_err());
        let sha = "b".repeat(64);
        assert!(validate_file_announce("pic.png", 10, &sha).is_ok());
        assert!(validate_file_announce("../evil", 10, &sha).is_err());
        assert!(validate_file_announce("pic.png", 10, "xyz").is_err());
        assert!(api_error("bad_token", "no").contains("\"code\":\"bad_token\""));
        assert!(status_json("0.2.0", 1, 2, true, "angel").contains("\"pendingApprovals\":1"));
    }
    #[test] fn api_jiggle_argv_safe() {
        let v = jiggle_argv("org.kde.kate", 60, "Virust flag; rm -rf /").unwrap();
        assert_eq!(v[..4], ["rocky-dockctl", "jiggle", "org.kde.kate", "60"]);
        assert_eq!(v.len(), 6); // reason stays one argv element
        assert!(jiggle_argv("a;rm", 0, "").is_err());
        assert!(jiggle_argv("-rf", 0, "").is_err());
        assert!(jiggle_argv("angel", 301, "").is_err());
        assert!(valid_jiggle_target("heart"));
    }
    #[test] fn api_transport_lines() {
        let line = transport_line("{\"id\":\"r1\",\"op\":\"status\"}");
        assert!(line.starts_with("ANGEL-API v1 {"));
        assert_eq!(parse_transport_line(&line).unwrap(),
            "{\"id\":\"r1\",\"op\":\"status\"}");
        assert!(parse_transport_line("hello").is_none());
        assert!(parse_transport_line("ANGEL-API v1 not-json").is_none());
        assert!(transport_op_allowed("jiggle"));
        assert!(!transport_op_allowed("shell"));
        assert!(!transport_op_allowed("result"));
    }

    #[test] fn qml_no_uppercase_properties_or_duplicate_ids_handlers() {
        // Regression: v0.1.0 failed on-box QML load (property var S).
        let qml = include_str!("../qml/Main.qml");
        let mut ids = std::collections::HashSet::new();
        // Brace-scope stack of handler/assignment names, per object.
        let mut scopes: Vec<std::collections::HashSet<String>> = vec![Default::default()];
        for (n, line) in qml.lines().enumerate() {
            let t = line.trim();
            if let Some(rest) = t.strip_prefix("property ").or_else(|| t.strip_prefix("readonly property ")) {
                let parts: Vec<&str> = rest.split_whitespace().collect();
                if parts.len() >= 2 {
                    let name = parts[1].trim_end_matches(':');
                    assert!(!name.chars().next().unwrap().is_ascii_uppercase(),
                        "line {}: uppercase property {name}", n + 1);
                }
            }
            for (pos, _) in line.match_indices("id:") {
                let prev_ok = pos == 0 || matches!(line.as_bytes()[pos - 1], b' ' | b'{' | b';');
                let rest = line[pos + 3..].trim_start();
                let id: String = rest.chars().take_while(|c| c.is_ascii_alphanumeric() || *c == '_').collect();
                if prev_ok && !id.is_empty() {
                    assert!(ids.insert(id.clone()), "line {}: duplicate id {id}", n + 1);
                }
            }
            // Handler/assignment at line start: name: (not ==, not ternary)
            if let Some(colon) = t.find(':') {
                let name = &t[..colon];
                if !name.is_empty() && name.chars().all(|c| c.is_ascii_alphanumeric() || c == '_' || c == '.')
                    && !t[colon..].starts_with("::") {
                    assert!(scopes.last_mut().unwrap().insert(name.to_string()),
                        "line {}: duplicate {name} in same scope", n + 1);
                }
            }
            for ch in line.chars() {
                match ch {
                    '{' => scopes.push(Default::default()),
                    '}' => { if scopes.len() > 1 { scopes.pop(); } }
                    _ => {}
                }
            }
        }
        assert!(ids.len() >= 20, "expected QML ids, got {}", ids.len());
    }
}