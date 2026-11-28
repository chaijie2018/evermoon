// EverOS configuration: endpoint, identity, and business scope.
//
// Identity and scope are server-level configuration, never MCP tool parameters:
// the LLM must not choose whose memory it reads or writes. Environment variables
// (`EVEROS_*`) always win over stored local defaults, and self-hosted EverOS
// deployments require no API key.

///|
/// Managed EverOS Cloud base URL.
pub const DefaultApiBase : String = "https://api.evermind.ai"

///|
/// Default memory owner when `EVEROS_USER_ID` is unset. Matches `everos-mcp` so
/// memories are shared seamlessly with other MCP clients under the same key.
pub const DefaultUserId : String = "default-user"

///|
/// Default `app_id` / `project_id` scope. Matches `everos-mcp`.
pub const DefaultScope : String = "default"

///|
/// Maximum `user_id` length accepted by both cloud and self-hosted EverOS.
/// EverOS caps derived session/sender ids at 128 chars; `"mcp-" + "-" + 12 hex`
/// consumes 17 chars, leaving 100 for `user_id`.
pub const MaxUserId : Int32 = 100

///|
/// The version this build reports in `--version`, `User-Agent`, and MCP handshake.
pub const Version : String = "0.2.0"

///|
/// Resolved, immutable settings for one CLI run or MCP stdio process.
pub(all) struct Settings {
  api_key : String
  base_url : String
  user_id : String
  app_id : String
  project_id : String
  session_id : String
  assistant_sender_id : String
  /// True when `EVEROS_SESSION_ID` pinned the session id explicitly.
  session_pinned : Bool
}

///|
/// Read `name`, trimmed, or `fallback` when unset or blank.
pub fn env_or(name : String, fallback : String) -> String {
  match @env.get_env_var(name) {
    Some(value) =>
      if value.trim().is_empty() {
        fallback
      } else {
        value.trim().to_owned()
      }
    None => fallback
  }
}

///|
/// Whether `value` is a safe EverOS identifier (`[A-Za-z0-9_.@+-]{1,100}`, and
/// not `.` or `..` because self-hosted EverOS uses ids as path segments).
pub fn valid_id(value : String) -> Bool {
  let len = value.length()
  if len < 1 || len > MaxUserId || value == "." || value == ".." {
    return false
  }
  for i in 0..<len {
    match value.get_char(i) {
      Some(ch) => {
        let ok = ch
          is ('a'..<='z'
          | 'A'..<='Z'
          | '0'..<='9'
          | '_'
          | '.'
          | '@'
          | '+'
          | '-')
        if !ok {
          return false
        }
      }
      None => return false
    }
  }
  true
}

///|
/// Extract the lowercase hostname from an `http(s)://` URL, or `""`.
pub fn url_host(url : String) -> String {
  let rest = if url.has_prefix("https://") {
    url[8:].to_owned()
  } else if url.has_prefix("http://") {
    url[7:].to_owned()
  } else {
    return ""
  }
  let authority = match rest.split_once("/") {
    Some((auth, _)) => auth.to_owned()
    None => rest
  }
  let host_port = match authority.rev_split_once("@") {
    Some((_, hp)) => hp.to_owned()
    None => authority
  }
  let raw_host = if host_port.has_prefix("[") {
    match host_port.split_once("]") {
      Some((h, _)) => h[1:].to_owned()
      None => host_port
    }
  } else {
    match host_port.split_once(":") {
      Some((h, _)) => h.to_owned()
      None => host_port
    }
  }
  let out = StringBuilder()
  for ch in raw_host {
    if ch is ('A'..<='Z') {
      out.write_char((ch.to_int() + 32).unsafe_to_char())
    } else {
      out.write_char(ch)
    }
  }
  out.to_string()
}

///|
/// Whether `base_url` points at a hosted `evermind.ai` environment (which
/// requires `EVEROS_API_KEY`). Self-hosted deployments need no key.
pub fn is_evermind_host(base_url : String) -> Bool {
  let host = url_host(base_url)
  host == "evermind.ai" || host.has_suffix(".evermind.ai")
}

///|
/// Whether `base_url` points at a local loopback address (used to add a
/// `everos server start` hint when connection fails).
pub fn is_loopback_host(base_url : String) -> Bool {
  let host = url_host(base_url)
  host == "127.0.0.1" || host == "localhost" || host == "::1"
}

///|
/// Validate and normalize an EverOS base URL: requires `http://` or `https://`,
/// strips trailing slashes, and strips any trailing `/api/v<N>` suffix so the
/// client always posts cleanly to `<base_url>/api/v2/memory/*`.
pub fn normalize_base_url(raw : String) -> String raise {
  let trimmed = raw.trim().to_owned()
  if !(trimmed.has_prefix("https://") || trimmed.has_prefix("http://")) {
    fail(
      "invalid EVEROS_BASE_URL \{raw}: expected an http(s) URL (e.g. https://api.evermind.ai or http://127.0.0.1:8000)",
    )
  }
  let mut base = trimmed
  while base.has_suffix("/") {
    base = base[:base.length() - 1].to_owned()
  }
  match base.find("/api/v") {
    Some(index) => {
      let tail : StringView = base[index + 6:]
      if !tail.is_empty() && tail.all(ch => ch is ('0'..<='9')) {
        return base[:index].to_owned()
      }
      base
    }
    None => base
  }
}

///|
/// Convert raw bytes to lowercase hex.
pub fn to_hex(bytes : Bytes) -> String {
  let digits = "0123456789abcdef"
  let out = StringBuilder()
  for byte in bytes {
    let value = byte.to_int()
    out.write_char(digits.get_char((value >> 4) & 0xF).unwrap_or('0'))
    out.write_char(digits.get_char(value & 0xF).unwrap_or('0'))
  }
  out.to_string()
}

///|
/// Generate a 12-hex-char random suffix for a fresh MCP session id.
pub fn random_hex_12() -> String {
  match @env.rand(6) {
    Some(bytes) => to_hex(bytes)
    None => {
      let now = @env.now().to_string()
      if now.length() >= 12 {
        now[now.length() - 12:].to_owned()
      } else {
        now
      }
    }
  }
}

///|
/// Resolve EverOS base URL from environment, falling back to `stored_base`, then
/// `DefaultApiBase`. Supports both `EVEROS_BASE_URL` and SDK-compatible
/// `EVER_OS_BASE_URL`.
pub fn resolve_base_url(stored_base~ : String = "") -> String raise {
  let env_primary = env_or("EVEROS_BASE_URL", "")
  let raw = if !env_primary.is_empty() {
    env_primary
  } else {
    let env_fallback = env_or("EVER_OS_BASE_URL", "")
    if !env_fallback.is_empty() {
      env_fallback
    } else if !stored_base.trim().is_empty() {
      stored_base.trim().to_owned()
    } else {
      DefaultApiBase
    }
  }
  normalize_base_url(raw)
}

///|
/// Build `Settings` by combining explicit CLI overrides, environment variables
/// (`EVEROS_*`), and stored local defaults. Precedence: override > env > stored > default.
pub fn Settings::build(
  stored_api_key~ : String = "",
  stored_base_url~ : String = "",
  stored_user_id~ : String = "",
  stored_app_id~ : String = "",
  stored_project_id~ : String = "",
  override_api_key~ : String = "",
  override_base_url~ : String = "",
  override_user_id~ : String = "",
  override_app_id~ : String = "",
  override_project_id~ : String = "",
) -> Settings raise {
  let api_key = if !override_api_key.trim().is_empty() {
    override_api_key.trim().to_owned()
  } else {
    let from_env = env_or("EVEROS_API_KEY", "")
    if !from_env.is_empty() {
      from_env
    } else {
      stored_api_key.trim().to_owned()
    }
  }
  let base_url = if !override_base_url.trim().is_empty() {
    normalize_base_url(override_base_url)
  } else {
    resolve_base_url(stored_base=stored_base_url)
  }
  let raw_user = if !override_user_id.trim().is_empty() {
    override_user_id.trim().to_owned()
  } else {
    let from_env = env_or("EVEROS_USER_ID", "")
    if !from_env.is_empty() {
      from_env
    } else if !stored_user_id.trim().is_empty() {
      stored_user_id.trim().to_owned()
    } else {
      DefaultUserId
    }
  }
  if !valid_id(raw_user) {
    fail(
      "EVEROS_USER_ID '\{raw_user}' must be 1-\{MaxUserId} letters, digits, or _ . @ + - (and not '.' or '..')",
    )
  }
  let app_id = if !override_app_id.trim().is_empty() {
    override_app_id.trim().to_owned()
  } else {
    let from_env = env_or("EVEROS_APP_ID", "")
    if !from_env.is_empty() {
      from_env
    } else if !stored_app_id.trim().is_empty() {
      stored_app_id.trim().to_owned()
    } else {
      DefaultScope
    }
  }
  if !valid_id(app_id) {
    fail(
      "EVEROS_APP_ID '\{app_id}' must be 1-\{MaxUserId} letters, digits, or _ . @ + - (and not '.' or '..')",
    )
  }
  let project_id = if !override_project_id.trim().is_empty() {
    override_project_id.trim().to_owned()
  } else {
    let from_env = env_or("EVEROS_PROJECT_ID", "")
    if !from_env.is_empty() {
      from_env
    } else if !stored_project_id.trim().is_empty() {
      stored_project_id.trim().to_owned()
    } else {
      DefaultScope
    }
  }
  if !valid_id(project_id) {
    fail(
      "EVEROS_PROJECT_ID '\{project_id}' must be 1-\{MaxUserId} letters, digits, or _ . @ + - (and not '.' or '..')",
    )
  }
  let pinned_session = env_or("EVEROS_SESSION_ID", "")
  let (session_id, session_pinned) = if !pinned_session.is_empty() {
    if !valid_id(pinned_session) {
      fail(
        "EVEROS_SESSION_ID '\{pinned_session}' must be 1-\{MaxUserId} letters, digits, or _ . @ + -",
      )
    }
    (pinned_session, true)
  } else {
    ("mcp-\{raw_user}-\{random_hex_12()}", false)
  }
  let env_assistant = env_or("EVEROS_ASSISTANT_SENDER_ID", "")
  let assistant_sender_id = if !env_assistant.is_empty() {
    if !valid_id(env_assistant) {
      fail(
        "EVEROS_ASSISTANT_SENDER_ID '\{env_assistant}' must be 1-\{MaxUserId} letters, digits, or _ . @ + -",
      )
    }
    env_assistant
  } else {
    "assistant-\{raw_user}"
  }
  {
    api_key,
    base_url,
    user_id: raw_user,
    app_id,
    project_id,
    session_id,
    assistant_sender_id,
    session_pinned,
  }
}

///|
/// Whether the current settings have everything needed to contact EverOS
/// (self-hosted endpoints need no API key; `evermind.ai` hosts do).
pub fn Settings::needs_api_key(self : Settings) -> Bool {
  self.api_key.is_empty() && is_evermind_host(self.base_url)
}
