// Portions of this file are derived from EverMind-AI/EverOS-MCP, which is MIT
// licensed: Copyright (c) 2026 EverMind AI. The MIT text and the per-file
// inventory are in THIRD_PARTY_NOTICES.md at the repository root, and both must
// travel with every copy of this software.
//
// Pre-write credential guard, ported from EverOS-MCP (`src/everos_mcp/guard.py`).
//
// Long-term memory is a terrible place for secrets: they outlive the
// conversation, replicate into search indexes, and surface in future prompts.
// Every write path scans for high-confidence credential formats and refuses the
// write — there is deliberately no bypass flag. Store a reference instead.

///|
fn char_at(text : String, index : Int32) -> Char {
  text.get_char(index).unwrap_or(' ')
}

///|
fn is_lower(ch : Char) -> Bool {
  ch is ('a'..<='z')
}

///|
fn is_upper(ch : Char) -> Bool {
  ch is ('A'..<='Z')
}

///|
fn is_digit(ch : Char) -> Bool {
  ch is ('0'..<='9')
}

///|
fn is_alpha(ch : Char) -> Bool {
  is_lower(ch) || is_upper(ch)
}

///|
fn is_alnum(ch : Char) -> Bool {
  is_alpha(ch) || is_digit(ch)
}

///|
fn is_word_char(ch : Char) -> Bool {
  is_alnum(ch) || ch == '_'
}

///|
fn is_space(ch : Char) -> Bool {
  ch is (' ' | '\t' | '\n' | '\r')
}

///|
fn is_bearer_char(ch : Char) -> Bool {
  is_alnum(ch) || ch is ('.' | '_' | '~' | '+' | '/' | '=' | '-')
}

///|
fn to_lower_ascii(ch : Char) -> Char {
  if is_upper(ch) {
    (ch.to_int() + 32).unsafe_to_char()
  } else {
    ch
  }
}

///|
fn word_boundary_before(text : String, index : Int32) -> Bool {
  index == 0 || !is_word_char(char_at(text, index - 1))
}

///|
fn word_boundary_after(text : String, index : Int32) -> Bool {
  index >= text.length() || !is_word_char(char_at(text, index))
}

///|
fn starts_with_at(text : String, index : Int32, prefix : String) -> Bool {
  let end = index + prefix.length()
  if end > text.length() {
    return false
  }
  text[index:end].to_owned() == prefix
}

///|
/// 1. API key: `\bsk-(?=[A-Za-z0-9_-]*\d)[A-Za-z0-9_-]{16,}`
fn match_api_key(text : String, i : Int32) -> Bool {
  if !word_boundary_before(text, i) || !starts_with_at(text, i, "sk-") {
    return false
  }
  let mut j = i + 3
  let mut has_digit = false
  while j < text.length() {
    let ch = char_at(text, j)
    if is_alnum(ch) || ch == '_' || ch == '-' {
      if is_digit(ch) {
        has_digit = true
      }
      j += 1
    } else {
      break
    }
  }
  j - (i + 3) >= 16 && has_digit
}

///|
/// 2. Stripe key: `\b[sr]k_(?:live|test)_[A-Za-z0-9]{16,}`
fn match_stripe_key(text : String, i : Int32) -> Bool {
  if !word_boundary_before(text, i) {
    return false
  }
  let prefix_len = if starts_with_at(text, i, "sk_live_") ||
    starts_with_at(text, i, "sk_test_") ||
    starts_with_at(text, i, "rk_live_") ||
    starts_with_at(text, i, "rk_test_") {
    8
  } else {
    return false
  }
  let mut j = i + prefix_len
  while j < text.length() && is_alnum(char_at(text, j)) {
    j += 1
  }
  j - (i + prefix_len) >= 16
}

///|
/// 3. AWS access key: `\b(?:AKIA|ASIA)[0-9A-Z]{16}\b`
fn match_aws_key(text : String, i : Int32) -> Bool {
  if !word_boundary_before(text, i) {
    return false
  }
  if !(starts_with_at(text, i, "AKIA") || starts_with_at(text, i, "ASIA")) {
    return false
  }
  let end = i + 20
  if end > text.length() || !word_boundary_after(text, end) {
    return false
  }
  for k in (i + 4)..<end {
    let ch = char_at(text, k)
    if !(is_digit(ch) || is_upper(ch)) {
      return false
    }
  }
  true
}

///|
/// 4. GitHub token: `\b(?:gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,})`
fn match_github_token(text : String, i : Int32) -> Bool {
  if !word_boundary_before(text, i) {
    return false
  }
  if starts_with_at(text, i, "github_pat_") {
    let mut j = i + 11
    while j < text.length() && is_word_char(char_at(text, j)) {
      j += 1
    }
    return j - (i + 11) >= 20
  }
  if i + 4 <= text.length() &&
    starts_with_at(text, i, "gh") &&
    char_at(text, i + 2) is ('p' | 'o' | 'u' | 's' | 'r') &&
    char_at(text, i + 3) == '_' {
    let mut j = i + 4
    while j < text.length() && is_alnum(char_at(text, j)) {
      j += 1
    }
    return j - (i + 4) >= 20
  }
  false
}

///|
/// 5. Slack token: `\bxox[bpoas]-[A-Za-z0-9-]{10,}`
fn match_slack_token(text : String, i : Int32) -> Bool {
  if !word_boundary_before(text, i) || i + 5 > text.length() {
    return false
  }
  if !starts_with_at(text, i, "xox") ||
    !(char_at(text, i + 3) is ('b' | 'p' | 'o' | 'a' | 's')) ||
    char_at(text, i + 4) != '-' {
    return false
  }
  let mut j = i + 5
  while j < text.length() {
    let ch = char_at(text, j)
    if is_alnum(ch) || ch == '-' {
      j += 1
    } else {
      break
    }
  }
  j - (i + 5) >= 10
}

///|
/// 6. Google API key: `\bAIza[0-9A-Za-z_-]{35}\b`
fn match_google_api_key(text : String, i : Int32) -> Bool {
  if !word_boundary_before(text, i) || !starts_with_at(text, i, "AIza") {
    return false
  }
  let end = i + 39
  if end > text.length() || !word_boundary_after(text, end) {
    return false
  }
  for k in (i + 4)..<end {
    let ch = char_at(text, k)
    if !(is_alnum(ch) || ch == '_' || ch == '-') {
      return false
    }
  }
  true
}

///|
/// 7. Private key: `-----BEGIN [A-Z ]*PRIVATE KEY-----`
fn match_private_key(text : String, i : Int32) -> Bool {
  if !starts_with_at(text, i, "-----BEGIN ") {
    return false
  }
  let mut j = i + 11
  while j < text.length() {
    if starts_with_at(text, j, "PRIVATE KEY-----") {
      return true
    }
    let ch = char_at(text, j)
    if is_upper(ch) || ch == ' ' {
      j += 1
    } else {
      return false
    }
  }
  false
}

///|
/// 8. JWT: `\beyJ[A-Za-z0-9_-]{10,}\.eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\b`
fn match_jwt(text : String, i : Int32) -> Bool {
  if !word_boundary_before(text, i) || !starts_with_at(text, i, "eyJ") {
    return false
  }
  let len = text.length()
  let mut j = i + 3
  while j < len &&
        (is_alnum(char_at(text, j)) || char_at(text, j) is ('_' | '-')) {
    j += 1
  }
  if j - (i + 3) < 10 || j >= len || char_at(text, j) != '.' {
    return false
  }
  j += 1
  if !starts_with_at(text, j, "eyJ") {
    return false
  }
  let seg2_start = j + 3
  j = seg2_start
  while j < len &&
        (is_alnum(char_at(text, j)) || char_at(text, j) is ('_' | '-')) {
    j += 1
  }
  if j - seg2_start < 10 || j >= len || char_at(text, j) != '.' {
    return false
  }
  j += 1
  let seg3_start = j
  while j < len &&
        (is_alnum(char_at(text, j)) || char_at(text, j) is ('_' | '-')) {
    j += 1
  }
  j - seg3_start >= 10 && word_boundary_after(text, j)
}

///|
/// 9. Bearer token: `\bBearer\s+[A-Za-z0-9._~+/=-]{20,}`
fn match_bearer_token(text : String, i : Int32) -> Bool {
  if !word_boundary_before(text, i) || !starts_with_at(text, i, "Bearer") {
    return false
  }
  let mut j = i + 6
  if j >= text.length() || !is_space(char_at(text, j)) {
    return false
  }
  while j < text.length() && is_space(char_at(text, j)) {
    j += 1
  }
  let tok_start = j
  while j < text.length() && is_bearer_char(char_at(text, j)) {
    j += 1
  }
  j - tok_start >= 20
}

///|
/// 10. URL with embedded password:
/// `\b[a-z][a-z0-9+.-]*://[^/?#\s:@]{1,64}:[^/?#@\s]{1,256}@`
fn match_url_password(text : String, i : Int32) -> Bool {
  if !word_boundary_before(text, i) || !is_lower(char_at(text, i)) {
    return false
  }
  let len = text.length()
  let mut j = i + 1
  while j < len {
    let ch = char_at(text, j)
    if is_lower(ch) || is_digit(ch) || ch is ('+' | '.' | '-') {
      j += 1
    } else {
      break
    }
  }
  if !starts_with_at(text, j, "://") {
    return false
  }
  j += 3
  let user_start = j
  while j < len && j - user_start < 64 {
    let ch = char_at(text, j)
    if ch is ('/' | '?' | '#' | ':' | '@') || is_space(ch) {
      break
    }
    j += 1
  }
  if j == user_start || j >= len || char_at(text, j) != ':' {
    return false
  }
  j += 1
  let pass_start = j
  while j < len && j - pass_start < 256 {
    let ch = char_at(text, j)
    if ch is ('/' | '?' | '#' | '@') || is_space(ch) {
      break
    }
    j += 1
  }
  j > pass_start && j < len && char_at(text, j) == '@'
}

///|
/// Suffixes that qualify a key name as holding a secret.
fn secret_key_suffixes() -> Array[String] {
  [
    "password", "passwd", "secret", "api_key", "apikey", "access_key", "accesskey",
    "secret_key", "secretkey", "private_key", "privatekey", "token",
  ]
}

///|
/// 11. Secret assignment (case-insensitive):
/// `\b[a-z0-9_]*(?:password|passwd|secret|(?:api|access|secret|private)_?key|token)["']?\s*[:=]\s*["']?(?=[^\s"'$]*\d)(?=[^\s"'$]*[A-Za-z])[^\s"'${}<>]{8,}`
fn match_secret_assignment(text : String, i : Int32) -> Bool {
  if !word_boundary_before(text, i) {
    return false
  }
  let len = text.length()
  let mut j = i
  let key_buf = StringBuilder()
  while j < len && is_word_char(char_at(text, j)) {
    key_buf.write_char(to_lower_ascii(char_at(text, j)))
    j += 1
  }
  if j == i {
    return false
  }
  let key = key_buf.to_string()
  let mut key_matches = false
  for suffix in secret_key_suffixes() {
    if key.has_suffix(suffix) {
      key_matches = true
      break
    }
  }
  if !key_matches {
    return false
  }
  if j < len && char_at(text, j) is ('"' | '\'') {
    j += 1
  }
  while j < len && is_space(char_at(text, j)) {
    j += 1
  }
  if j >= len || !(char_at(text, j) is (':' | '=')) {
    return false
  }
  j += 1
  while j < len && is_space(char_at(text, j)) {
    j += 1
  }
  if j < len && char_at(text, j) is ('"' | '\'') {
    j += 1
  }
  let val_start = j
  let mut has_digit = false
  let mut has_alpha = false
  while j < len {
    let ch = char_at(text, j)
    if is_space(ch) || ch is ('"' | '\'' | '$' | '{' | '}' | '<' | '>') {
      break
    }
    if is_digit(ch) {
      has_digit = true
    } else if is_alpha(ch) {
      has_alpha = true
    }
    j += 1
  }
  j - val_start >= 8 && has_digit && has_alpha
}

///|
/// Scan `text` for any of the 11 high-confidence credential formats. Returns
/// the kind name only (e.g. `"API key"`), never echoing the secret itself.
pub fn find_secret(text : String) -> String? {
  let len = text.length()
  for i in 0..<len {
    if match_api_key(text, i) {
      return Some("API key")
    }
    if match_stripe_key(text, i) {
      return Some("Stripe key")
    }
    if match_aws_key(text, i) {
      return Some("AWS access key")
    }
    if match_github_token(text, i) {
      return Some("GitHub token")
    }
    if match_slack_token(text, i) {
      return Some("Slack token")
    }
    if match_google_api_key(text, i) {
      return Some("Google API key")
    }
    if match_private_key(text, i) {
      return Some("private key")
    }
    if match_jwt(text, i) {
      return Some("JWT")
    }
    if match_bearer_token(text, i) {
      return Some("bearer token")
    }
    if match_url_password(text, i) {
      return Some("URL with embedded password")
    }
    if match_secret_assignment(text, i) {
      return Some("secret assignment")
    }
  }
  None
}

///|
/// Pass 2 only: scan serialized JSON for `secret assignment` so `{"password":"…"}`
/// reads as an assignment without letting escaped `\n` join lines for other rules.
fn find_assignment(text : String) -> String? {
  let len = text.length()
  for i in 0..<len {
    if match_secret_assignment(text, i) {
      return Some("secret assignment")
    }
  }
  None
}

///|
fn collect_strings(value : Json, out : Array[String]) -> Unit {
  match value {
    String(s) => out.push(s)
    Array(items) =>
      for item in items {
        collect_strings(item, out)
      }
    Object(fields) =>
      for key, item in fields {
        out.push(key)
        collect_strings(item, out)
      }
    _ => ()
  }
}

///|
/// Two-pass recursive scan over any JSON value (messages, tool calls, tool
/// results). Matches `EverOS-MCP/src/everos_mcp/guard.py`.
pub fn find_secret_in(value : Json) -> String? {
  let strings : Array[String] = []
  collect_strings(value, strings)
  match find_secret(strings.join("\n")) {
    Some(kind) => Some(kind)
    None => find_assignment(value.stringify())
  }
}

///|
/// The refusal text returned to the model when a write contains a credential.
pub fn refusal(finding : String) -> String {
  "Blocked: the content appears to contain a credential — \{finding}. Long-term memory is not a safe place for secrets; they would persist and resurface in future sessions. Store a reference instead (e.g. 'the deploy key lives in 1Password under X') or redact the value and retry."
}
