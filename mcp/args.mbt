// Argument extraction, EverOS v2 message shaping, tool-call normalization,
// and labelled memory-id cleanup.

///|
/// Extraction names each speaker by `sender_name` (falling back to `sender_id`),
/// so setting human names keeps raw user ids out of extracted memories.
pub const UserSenderName : String = "User"

///|
/// Default display name for assistant messages in EverOS v2 wire payloads.
pub const AssistantSenderName : String = "Assistant"

///|
/// `name` of `json` as raw JSON, or `null`.
pub fn field(json : Json, name : String) -> Json {
  match json {
    Object(fields) =>
      match fields.get(name) {
        Some(value) => value
        None => Json::null()
      }
    _ => Json::null()
  }
}

///|
/// `name` of `json` as a string, or `""`.
pub fn text_field(json : Json, name : String) -> String {
  match field(json, name) {
    String(value) => value
    _ => ""
  }
}

///|
/// `name` of `json` as a bool, or `false`.
pub fn bool_field(json : Json, name : String) -> Bool {
  match field(json, name) {
    True => true
    _ => false
  }
}

///|
/// `name` of `json` as an integer, or `fallback`.
pub fn int_field_or(json : Json, name : String, fallback : Int32) -> Int32 {
  match field(json, name) {
    Number(value, ..) => value.to_int()
    _ => fallback
  }
}

///|
/// `name` of `json` as an array of values, or `[]`.
pub fn array_field(json : Json, name : String) -> Array[Json] {
  match field(json, name) {
    Array(values) => values
    _ => []
  }
}

///|
/// Strip display wrapper from a memory id copied from `list_memories` /
/// `search_memory`, e.g. `"[id 6af5] [2026-...]"` or `"ID:6af5"` -> `"6af5"`.
/// Requires `:` or whitespace after `id` so an actual id starting with `id` is
/// preserved verbatim.
pub fn strip_memory_id(raw : String) -> String {
  let s = raw.trim().to_owned()
  if s.is_empty() {
    return ""
  }
  let mut i = 0
  if s.has_prefix("[") {
    i = 1
  }
  while i < s.length() && s.get_char(i).unwrap_or(' ') is (' ' | '\t') {
    i += 1
  }
  if i + 3 <= s.length() {
    let c0 = s.get_char(i).unwrap_or(' ')
    let c1 = s.get_char(i + 1).unwrap_or(' ')
    let c2 = s.get_char(i + 2).unwrap_or(' ')
    let is_id_prefix = (c0 == 'i' || c0 == 'I') &&
      (c1 == 'd' || c1 == 'D') &&
      (c2 == ':' || c2 == ' ' || c2 == '\t')
    if is_id_prefix {
      let mut j = i + 3
      while j < s.length() && s.get_char(j).unwrap_or(' ') is (' ' | '\t') {
        j += 1
      }
      let start = j
      while j < s.length() {
        let ch = s.get_char(j).unwrap_or(' ')
        if ch is (']' | ' ' | '\t' | '\n' | '\r') {
          break
        }
        j += 1
      }
      if j > start {
        return s[start:j].to_owned()
      }
    }
  }
  let mut res = s
  if res.has_prefix("[") {
    res = res[1:].to_owned()
  }
  if res.has_suffix("]") {
    res = res[:res.length() - 1].to_owned()
  }
  res.trim().to_owned()
}

///|
/// Clean and deduplicate `memory_ids`, preserving first-seen order.
pub fn clean_memory_ids(raw : Array[Json]) -> Array[String] {
  let seen : Map[String, Bool] = Map([])
  let out : Array[String] = []
  for item in raw {
    match item {
      String(text) => {
        let id = strip_memory_id(text)
        if !id.is_empty() && !seen.contains(id) {
          seen[id] = true
          out.push(id)
        }
      }
      _ => ()
    }
  }
  out
}

///|
/// Normalize tool calls into EverOS v2's wire shape:
/// `{"id": ..., "type": "function", "function": {"name": ..., "arguments": "<json string>"}}`.
/// Accepts both the wire shape and the flat shorthand `{id, name, arguments}`.
pub fn normalize_tool_calls(tool_calls : Array[Json]) -> Array[Json] {
  let out : Array[Json] = []
  for tc in tool_calls {
    match tc {
      Object(fields) =>
        match fields.get("function") {
          Some(Object(fn_fields)) => {
            let fn_copy : Map[String, Json] = Map([])
            for k, v in fn_fields {
              fn_copy[k] = v
            }
            match fn_fields.get("arguments") {
              Some(String(_)) => ()
              Some(other) => fn_copy["arguments"] = Json(other.stringify())
              None => fn_copy["arguments"] = Json("{}")
            }
            let tc_copy : Map[String, Json] = Map([])
            for k, v in fields {
              tc_copy[k] = v
            }
            tc_copy["function"] = Json::object(fn_copy)
            out.push(Json::object(tc_copy))
          }
          _ => {
            let id = match fields.get("id") {
              Some(String(s)) if !s.is_empty() => s
              _ => "call_\{out.length()}"
            }
            let name = match fields.get("name") {
              Some(String(s)) => s
              _ => ""
            }
            let args = match fields.get("arguments") {
              Some(String(s)) => s
              Some(other) => other.stringify()
              None => "{}"
            }
            out.push({
              "id": Json(id),
              "type": "function",
              "function": { "name": Json(name), "arguments": Json(args) },
            })
          }
        }
      _ => ()
    }
  }
  out
}

///|
/// Build EverOS v2 wire messages for `add_memory`.
pub fn build_add_messages(
  user_message : String,
  assistant_message : String,
  settings : @config.Settings,
  ts_ms : Int64,
) -> Array[Json] {
  let out : Array[Json] = []
  if !user_message.is_empty() {
    out.push({
      "sender_id": Json(settings.user_id),
      "sender_name": Json(UserSenderName),
      "role": "user",
      "timestamp": Json::number(ts_ms.to_double()),
      "content": Json(user_message),
    })
  }
  if !assistant_message.is_empty() {
    out.push({
      "sender_id": Json(settings.assistant_sender_id),
      "sender_name": Json(AssistantSenderName),
      "role": "assistant",
      "timestamp": Json::number((ts_ms + 1L).to_double()),
      "content": Json(assistant_message),
    })
  }
  out
}

///|
/// Validate and shape `record_trajectory` messages into EverOS v2 wire format.
pub fn build_trajectory_messages(
  messages : Array[Json],
  settings : @config.Settings,
  ts_ms : Int64,
) -> Result[Array[Json], String] {
  let wire : Array[Json] = []
  for i in 0..<messages.length() {
    let m = messages[i]
    let role = text_field(m, "role")
    if role != "user" && role != "assistant" && role != "tool" {
      return Err(
        "Error: message \{i} has invalid role '\{role}' (user|assistant|tool).",
      )
    }
    let sender_id = if role == "user" {
      settings.user_id
    } else {
      settings.assistant_sender_id
    }
    let item : Map[String, Json] = Map([])
    item["sender_id"] = Json(sender_id)
    item["role"] = Json(role)
    item["timestamp"] = Json::number((ts_ms + i.to_int64()).to_double())
    item["content"] = Json(text_field(m, "content"))
    if role != "tool" {
      item["sender_name"] = Json(
        if role == "user" {
          UserSenderName
        } else {
          AssistantSenderName
        },
      )
    }
    let raw_calls = match field(m, "tool_calls") {
      Array(arr) => arr
      _ => array_field(m, "toolCalls")
    }
    if !raw_calls.is_empty() {
      item["tool_calls"] = Json::array(normalize_tool_calls(raw_calls))
    }
    if role == "tool" {
      let call_id = {
        let a = text_field(m, "tool_call_id")
        if a.is_empty() {
          text_field(m, "toolCallId")
        } else {
          a
        }
      }
      if call_id.is_empty() {
        return Err("Error: tool message \{i} is missing tool_call_id.")
      }
      item["tool_call_id"] = Json(call_id)
    }
    wire.push(Json::object(item))
  }
  Ok(wire)
}
