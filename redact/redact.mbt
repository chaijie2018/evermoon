// Output redaction: mask credentials before they ever reach a terminal, a log,
// or an error message. Handles EverOS API keys (`sk-…`), legacy EverMe tokens
// (`emk_…` / `evt_…`), and `Bearer …` headers.

///|
/// Token prefixes that mask keeps a short leading fragment of before `_REDACTED`.
fn secret_prefixes() -> Array[String] {
  ["sk-", "emk_", "evt_"]
}

///|
/// Leading characters kept so a user can correlate keys in diagnostics without
/// exposing a usable secret.
const KeptChars : Int32 = 8

///|
/// Shortest body length treated as a real token (keeps prose like `evt_id` or
/// `sk-test` intact).
const MinBodyChars : Int32 = 8

///|
fn is_token_char(ch : Char) -> Bool {
  ch is ('a'..<='z' | 'A'..<='Z' | '0'..<='9' | '_' | '-')
}

///|
/// Replace known full-form API keys/tokens with their leading prefix plus
/// `_REDACTED`. Also masks `Bearer <token>` values of 20+ chars.
pub fn mask(text : String) -> String {
  let out = StringBuilder()
  let length = text.length()
  let mut index = 0
  while index < length {
    // Handle `Bearer <token>` (20+ chars) so Authorization headers never leak.
    if index + 7 < length &&
      (index == 0 || !is_word_char(char_at(text, index - 1))) &&
      text[index:index + 6].to_owned() == "Bearer" &&
      is_space(char_at(text, index + 6)) {
      let mut tok_start = index + 6
      while tok_start < length && is_space(char_at(text, tok_start)) {
        tok_start += 1
      }
      let mut tok_end = tok_start
      while tok_end < length && is_bearer_char(char_at(text, tok_end)) {
        tok_end += 1
      }
      if tok_end - tok_start >= 20 {
        let keep_end = (tok_start + 6).min(tok_end)
        out.write_string(text[index:keep_end].to_owned())
        out.write_string("_REDACTED")
        index = tok_end
        continue
      }
    }
    let mut matched = false
    for prefix in secret_prefixes() {
      if matched {
        continue
      }
      let prefix_length = prefix.length()
      let body_start = index + prefix_length
      if body_start > length {
        continue
      }
      if index > 0 && is_word_char(char_at(text, index - 1)) {
        continue
      }
      if text[index:body_start].to_owned() != prefix {
        continue
      }
      let mut body_end = body_start
      let mut has_digit = false
      while body_end < length && is_token_char(char_at(text, body_end)) {
        if char_at(text, body_end) is ('0'..<='9') {
          has_digit = true
        }
        body_end = body_end + 1
      }
      if body_end - body_start < MinBodyChars {
        continue
      }
      // For `sk-`, require a digit so CSS class names like `sk-loading-spinner`
      // are left untouched.
      if prefix == "sk-" && !has_digit {
        continue
      }
      let keep_end = (index + KeptChars).min(body_end)
      out.write_string(text[index:keep_end].to_owned())
      out.write_string("_REDACTED")
      index = body_end
      matched = true
    }
    if !matched {
      out.write_char(char_at(text, index))
      index = index + 1
    }
  }
  out.to_string()
}

///|
/// The display form of one credential: its kept prefix, never the secret.
pub fn mask_one(secret : String) -> String {
  if secret.is_empty() {
    return ""
  }
  let masked = mask(secret)
  if masked != secret {
    return masked
  }
  // Fallback for arbitrary key formats (e.g., custom EverOS keys without `sk-`).
  if secret.length() <= 8 {
    return "***"
  }
  secret[:6].to_owned() + "_REDACTED"
}
