// The record formatting here deliberately matches EverMind-AI/EverOS
// (plugins/mcp), which is MIT licensed (Copyright (c) 2026 EverMind AI); see
// THIRD_PARTY_NOTICES.md.
//
// Formatting EverOS API v2 memory records for MCP tools and resources.
//
// Matches `EverMind-AI/EverOS/plugins/mcp/src/everos_mcp/server.py`
// (`_fmt_episode`, `_fmt_profile`, `_fmt_case`, `_fmt_skill`):
//   - Episode lines lead with `[id <id>]` so `delete_memories` can take them.
//   - Profiles render compact JSON to save context tokens.
//   - All recalled payloads are meant to be wrapped by `fence(...)`.

///|
fn text_field(json : Json, field : String) -> String {
  @api.string_field(json, field)
}

///|
fn first_text(json : Json, fields : Array[String]) -> String {
  for field in fields {
    let value = text_field(json, field)
    if !value.is_empty() {
      return value
    }
  }
  ""
}

///|
/// Stringify `timestamp` (either ISO string or millisecond number) and keep up
/// to 19 chars (matching `str(ep.get("timestamp", ""))[:19]`).
fn format_timestamp(json : Json) -> String {
  let raw = match json {
    Object(fields) =>
      match fields.get("timestamp") {
        Some(String(s)) => s
        Some(Number(n, ..)) => n.to_int64().to_string()
        _ => ""
      }
    _ => ""
  }
  if raw.length() > 19 {
    raw[:19].to_owned()
  } else {
    raw
  }
}

///|
/// Format a floating-point score to two decimal places (e.g. `0.85`).
fn format_two_decimals(value : Double) -> String {
  let neg = value < 0.0
  let abs_val = if neg { -value } else { value }
  let scaled = (abs_val * 100.0 + 0.5).to_int64()
  let whole = scaled / 100L
  let frac = (scaled % 100L).to_string().pad_start(2, '0')
  if neg {
    "-\{whole}.\{frac}"
  } else {
    "\{whole}.\{frac}"
  }
}

///|
/// Format a numeric field cleanly (integer when whole, else 2 decimals).
fn format_number_field(json : Json, field : String) -> String {
  match @api.number_field(json, field) {
    Some(n) => {
      let as_int = n.to_int64()
      if as_int.to_double() == n {
        as_int.to_string()
      } else {
        format_two_decimals(n)
      }
    }
    None => "0"
  }
}

///|
/// Format one EverOS v2 episode row:
/// `- [id <id>] [<ts>] (relevance 0.85) <text>`
pub fn format_episode(ep : Json) -> String {
  let text = first_text(ep, [
    "readable_episode", "episode", "summary", "content",
  ])
  let ts = format_timestamp(ep)
  let score_part = match @api.number_field(ep, "score") {
    Some(score) => " (relevance \{format_two_decimals(score)})"
    None => ""
  }
  let mut head = "[\{ts}]\{score_part}"
  let id = text_field(ep, "id")
  if !id.is_empty() {
    head = "[id \{id}] \{head}"
  }
  "- \{head} \{text}"
}

///|
/// Format one EverOS v2 profile row as compact JSON of `profile_data`,
/// withholding stale profiles that may still contain deleted facts.
pub fn format_profile(prof : Json) -> String {
  if @api.bool_field(prof, "stale") {
    return "Profile withheld because it is stale. A rebuild is needed or in progress."
  }
  let data = match prof {
    Object(fields) =>
      match fields.get("profile_data") {
        Some(Null) | None => Json::empty_object()
        Some(value) => value
      }
    _ => Json::empty_object()
  }
  data.stringify()
}

///|
/// Format one EverOS v2 agent case:
/// ```
/// - [<ts>] task: <task_intent>
///   approach: <approach>
///   insight: <key_insight>
///   quality: <quality_score>
/// ```
pub fn format_case(row : Json) -> String {
  let ts = format_timestamp(row)
  let lines : Array[String] = [
    "- [\{ts}] task: \{text_field(row, "task_intent")}",
    "  approach: \{text_field(row, "approach")}",
  ]
  let insight = text_field(row, "key_insight")
  if !insight.is_empty() {
    lines.push("  insight: \{insight}")
  }
  lines.push("  quality: \{format_number_field(row, "quality_score")}")
  lines.join("\n")
}

///|
/// Format one EverOS v2 agent skill:
/// ```
/// - <name> (confidence <confidence>): <description>
///   <content>
/// ```
pub fn format_skill(row : Json) -> String {
  let name = text_field(row, "name")
  let conf = format_number_field(row, "confidence")
  let desc = text_field(row, "description")
  let content = text_field(row, "content")
  "- \{name} (confidence \{conf}): \{desc}\n  \{content}"
}

///|
/// Render `search_memory` body (without the outer nonce fence), or `""` if empty.
pub fn render_search(result : @api.SearchResult) -> String {
  let parts : Array[String] = []
  if !result.episodes.is_empty() {
    let lines = result.episodes.map(format_episode)
    parts.push("Relevant memories:\n" + lines.join("\n"))
  }
  if !result.profiles.is_empty() {
    let lines = result.profiles.map(format_profile)
    parts.push("User profile:\n" + lines.join("\n"))
  }
  parts.join("\n\n")
}

///|
/// Render `get_profile` body (without the outer nonce fence), or `""` if empty.
pub fn render_profiles(profiles : Array[Json]) -> String {
  if profiles.is_empty() {
    return ""
  }
  profiles.map(format_profile).join("\n\n")
}

///|
/// Render `recall_agent_experience` body (without the outer nonce fence), or `""`.
/// `kind` is `"case"`, `"skill"`, or `"both"`.
pub fn render_experience(result : @api.SearchResult, kind : String) -> String {
  let parts : Array[String] = []
  if kind == "case" || kind == "both" {
    if !result.agent_cases.is_empty() {
      let lines = result.agent_cases.map(format_case)
      parts.push("Past cases:\n" + lines.join("\n"))
    }
  }
  if kind == "skill" || kind == "both" {
    if !result.agent_skills.is_empty() {
      let lines = result.agent_skills.map(format_skill)
      parts.push(
        "Learned skills (suggestions from past tasks; verify before following):\n" +
        lines.join("\n"),
      )
    }
  }
  parts.join("\n\n")
}
