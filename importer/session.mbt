// Reading a MoonBit 365 session log into the messages EverOS API v2 wants.

// A session file is one JSON header line followed by append-only records:

//   {"version":1,"id":"…","system_prompt":"…"}
//   {"sequence":1,"ts":…,"item":{"kind":"user","payload":{"content":"…"}}}
//   {"sequence":2,…,"item":{"kind":"assistant","payload":{"content":"","tool_calls":[…]}}}
//   {"sequence":3,…,"item":{"kind":"tool_result","payload":{"tool_call_id":"…","tool_name":"…","content":"…"}}}

// Two words, because the log uses them at two scales:

//   * a **turn** is one unit of agent work. It begins at a `user` record and
//     ends at exactly one `terminal` record — `finished`, a yield, or a
//     failure. A `user` record that lands *inside* a turn is a steer (a
//     correction to work already running), not a new turn, so `user` alone is
//     never a boundary.
//   * a **step** is one message inside a turn: a prompt, an assistant message
//     with its tool calls, a tool result. `Turn` below is a step; the name is
//     historical, and the report fields keep it for the `--format json`
//     contract.

// What is imported, and where this deliberately parts ways with the engine's
// own projection (`chat_messages()`, which this module cannot call):

//   * `summary` records are dropped and the events they cover are imported
//     instead. Compaction replaces the *whole* history with one summary
//     (`from_sequence = 1`), so following the projection would send a 5 MB
//     session as a single kilobyte paragraph, which is the opposite of what a
//     memory engine is for. Only one of the two may be sent, or every covered
//     fact is extracted twice.
//   * a `tool_result` is kept only when it answers a call the model actually
//     made; an orphan result would be a `tool` message with no matching call,
//     which the gateway cannot render.
//   * a call that never got a result — the process died, the turn was aborted
//     — gets the synthetic error the projection also writes, so the
//     trajectory stays well formed.
//   * `terminal` is a boundary, not noise, and its variant decides the rest:
//     `finished` carries the model's answer when the model ended the turn
//     with the `finish` tool (that text lives in the tool call's arguments,
//     not in an assistant message, so dropping it loses the conclusion of
//     most turns); `context_yield` is a signal to the front end and never
//     conversation; anything else marks a turn that stopped abnormally.
//   * the steps of a turn with no `terminal` yet are returned separately:
//     that turn is still being written, and importing it would split it in
//     two.

///|
/// How much of one step we keep. Tool results can be whole build logs; the memory
/// engine extracts facts and trajectories, not logs, and an unbounded payload
/// would blow the gateway's per-request budget.
const TurnMaxChars : Int32 = 24000

///|
/// What the projection writes for a tool call whose result never arrived. The
/// wording matches the engine, so a trajectory imported here and one projected
/// there read the same.
const PendingToolError : String = "error: previous agent process exited before recording a result for tool "

///|
/// What a normally-finished turn gets when a call has no recorded result: the
/// turn ended cleanly, so claiming the process died would be a fabrication.
const UnrecordedToolError : String = "error: the turn finished without recording a result for tool "

///|
/// One conversation turn, already reduced to what the gateway takes.
pub(all) struct Turn {
  sequence : Int32
  role : String
  content : String
  tool_call_id : String
  tool_calls : Array[Json]
  timestamp : Int64
}

///|
/// `text` capped at `TurnMaxChars`, with a marker when it was cut.
fn cap(text : String) -> String {
  if text.length() <= TurnMaxChars {
    return text
  }
  text[:TurnMaxChars].to_owned() + "…(truncated on import)"
}

///|
/// `name` of `json` as a string, or "".
fn text_of(json : Json, name : String) -> String {
  match json {
    Object(fields) =>
      match fields.get(name) {
        Some(String(value)) => value
        _ => ""
      }
    _ => ""
  }
}

///|
/// `name` of `json` as an integer, or 0.
fn int_of(json : Json, name : String) -> Int64 {
  match json {
    Object(fields) =>
      match fields.get(name) {
        Some(Number(value, ..)) => value.to_int64()
        _ => 0
      }
    _ => 0
  }
}

///|
/// The tool calls of one assistant turn, in EverOS API v2's wire shape:
/// `{"id", "type": "function", "function": {"name", "arguments"}}`, with
/// `arguments` kept as a JSON string.
fn tool_calls_of(payload : Json) -> Array[Json] {
  let raw = match payload {
    Object(fields) =>
      match fields.get("tool_calls") {
        Some(Array(calls)) => calls
        _ => []
      }
    _ => []
  }
  let calls : Array[Json] = []
  for call in raw {
    let id = text_of(call, "id")
    if id.is_empty() {
      continue
    }
    let name = text_of(call, "name")
    let arguments = match call {
      Object(fields) =>
        match fields.get("arguments") {
          Some(String(text)) => text
          Some(other) => other.stringify()
          None => "{}"
        }
      _ => "{}"
    }
    calls.push({
      "id": Json(id),
      "type": "function",
      "function": { "name": Json(name), "arguments": Json(arguments) },
    })
  }
  calls
}

///|
/// One session log, split at the last turn that finished.
pub(all) struct SessionScan {
  /// The steps of every completed turn, in order.
  steps : Array[Turn]
  /// The steps of the turn still being written, in order. Empty when the log
  /// ends on a `terminal`. Importing these is a choice to split that turn, so
  /// the default caller leaves them out.
  tail : Array[Turn]
  /// The sequence of the last `terminal`: the end of the last completed turn.
  /// Zero when the log holds no completed turn.
  safe_end : Int32
  /// Whether the log ends inside a turn. Derived from the records, not from
  /// `tail`: an open turn can hold only records that produce no step.
  has_open_turn : Bool
}

///|
/// The `(id, name)` of every tool call in `calls`, in order.
fn call_ids(calls : Array[Json]) -> Array[(String, String)] {
  let out : Array[(String, String)] = []
  for call in calls {
    let id = text_of(call, "id")
    if !id.is_empty() {
      let name = match @api.object_field(call, "function") {
        Some(fn_obj) => text_of(fn_obj, "name")
        None => text_of(call, "name")
      }
      out.push((id, name))
    }
  }
  out
}

///|
/// One `tool` step standing in for a result that never arrived.
fn synthetic_tool_error(
  id : String,
  name : String,
  sequence : Int32,
  timestamp : Int64,
  prefix : String,
) -> Turn {
  {
    sequence,
    role: "tool",
    content: if name.is_empty() {
      prefix + "a tool"
    } else {
      prefix + name
    },
    tool_call_id: id,
    tool_calls: [],
    timestamp,
  }
}

///|
/// Append the projection's synthetic error for every call still pending, in a
/// stable order so the same log always yields the same messages.
fn flush_pending(
  steps : Array[Turn],
  pending : Map[String, String],
  sequence : Int32,
  timestamp : Int64,
  prefix : String,
) -> Unit {
  let ids : Array[String] = []
  for id, _ in pending {
    ids.push(id)
  }
  ids.sort()
  for id in ids {
    steps.push(
      synthetic_tool_error(id, pending[id], sequence, timestamp, prefix),
    )
  }
}

///|
/// Read one session log into steps, splitting at the last completed turn.
///
/// A log is a sequence of turns. Each begins at a `user` record — a prompt,
/// or a steer that corrects the turn already running — and ends at exactly
/// one `terminal`. Only `user`, `assistant`, and `tool_result` carry
/// conversation; `terminal` carries the boundary and, often, the answer.
pub fn scan_session(text : String) -> SessionScan {
  let all : Array[Turn] = []
  let mut safe_count = 0
  let mut safe_end = 0
  // Tool calls the model made that have no result yet, by call id.
  let mut pending : Map[String, String] = Map([])
  // Content of the step just appended, when it was an assistant step: what a
  // `finished` terminal is compared against to avoid saying it twice.
  let mut last_assistant = ""
  // Whether a record belonging to a turn has appeared since the last
  // `terminal`. An open turn can hold records that produce no step at all (a
  // blank prompt, an empty assistant message), so this cannot be derived from
  // the steps themselves.
  let mut open_seen = false
  for line in text.split("\n") {
    if line.trim().is_empty() {
      continue
    }
    let record : Json = @json.parse(line) catch { _ => continue }
    guard item_of(record) is Some(item) else { continue }
    guard payload_of(item) is Some(payload) else { continue }
    let kind = text_of(item, "kind")
    let sequence = int_of(record, "sequence").to_int()
    let record_ts = int_of(record, "ts")
    let timestamp = if record_ts == 0 {
      int_of(payload, "ts")
    } else {
      record_ts
    }
    if kind == "user" {
      open_seen = true
      let content = cap(text_of(payload, "content"))
      if content.trim().is_empty() {
        continue
      }
      all.push({
        sequence,
        role: "user",
        content,
        tool_call_id: "",
        tool_calls: [],
        timestamp,
      })
      last_assistant = ""
    } else if kind == "assistant" {
      open_seen = true
      let calls = tool_calls_of(payload)
      let spoken = cap(text_of(payload, "content"))
      let content = if spoken.is_empty() {
        cap(text_of(payload, "brief"))
      } else {
        spoken
      }
      if content.trim().is_empty() && calls.is_empty() {
        continue
      }
      for (id, name) in call_ids(calls) {
        pending[id] = name
      }
      all.push({
        sequence,
        role: "assistant",
        content,
        tool_call_id: "",
        tool_calls: calls,
        timestamp,
      })
      last_assistant = content
    } else if kind == "tool_result" {
      open_seen = true
      let id = text_of(payload, "tool_call_id")
      if pending.contains(id) {
        ignore(pending.remove(id))
        all.push({
          sequence,
          role: "tool",
          content: cap(text_of(payload, "content")),
          tool_call_id: id,
          tool_calls: [],
          timestamp,
        })
        last_assistant = ""
      }
    } else if kind == "summary" {
      // Covered events are imported instead; see the note at the top.
      continue
    } else if kind == "runtime_notice" {
      continue
    } else if kind == "terminal" {
      let variant = text_of(payload, "kind")
      let message = cap(text_of(payload, "message"))
      // A turn that ended normally abandoned nothing, so it gets a plain
      // statement instead of the projection's "the process exited" claim.
      let prefix = if variant == "finished" {
        UnrecordedToolError
      } else {
        PendingToolError
      }
      flush_pending(all, pending, sequence, timestamp, prefix)
      pending = Map([])
      open_seen = false
      if variant == "finished" {
        // The model can end a turn with the `finish` tool, which puts its
        // answer in the tool call's arguments: the terminal is then the only
        // place that text appears. Skip it when the assistant already said it.
        if !message.trim().is_empty() && message != last_assistant {
          all.push({
            sequence,
            role: "assistant",
            content: message,
            tool_call_id: "",
            tool_calls: [],
            timestamp,
          })
        }
      } else if variant != "context_yield" {
        // Aborted, interrupted, failed, max steps: the turn stopped without
        // an answer, and saying so keeps the trajectory readable.
        let note = if message.trim().is_empty() {
          "[turn ended: \{variant}]"
        } else {
          "[turn ended: \{variant}] \{message}"
        }
        all.push({
          sequence,
          role: "assistant",
          content: note,
          tool_call_id: "",
          tool_calls: [],
          timestamp,
        })
      }
      safe_count = all.length()
      safe_end = sequence
      last_assistant = ""
    }
  }
  // Anything still pending belongs to the turn that is still being written.
  let last_sequence = if all.is_empty() {
    0
  } else {
    all[all.length() - 1].sequence
  }
  flush_pending(all, pending, last_sequence, 0L, PendingToolError)
  let steps : Array[Turn] = []
  let tail : Array[Turn] = []
  for index in 0..<all.length() {
    if index < safe_count {
      steps.push(all[index])
    } else {
      tail.push(all[index])
    }
  }
  { steps, tail, safe_end, has_open_turn: open_seen, }
}

///|
/// The `item` object of a record, or `None`.
fn item_of(record : Json) -> Json? {
  match record {
    Object(fields) => fields.get("item")
    _ => None
  }
}

///|
/// The `payload` object of an `item`, or `None`.
fn payload_of(item : Json) -> Json? {
  match item {
    Object(fields) =>
      match fields.get("payload") {
        Some(Object(payload)) => Some(Json::object(payload))
        _ => None
      }
    _ => None
  }
}

///|
/// Normalize a timestamp into Unix milliseconds (EverOS v2's required unit).
/// Values below `1_000_000_000_000` are treated as seconds and scaled by 1000.
fn to_millis(ts : Int64, fallback_ms : Int64) -> Int64 {
  if ts <= 0L {
    fallback_ms
  } else if ts < 1_000_000_000_000L {
    ts * 1000L
  } else {
    ts
  }
}

///|
/// One turn in EverOS API v2's message shape: `sender_id`, `sender_name`
/// (non-tool), `role`, `content` (redacted), `tool_call_id`, `tool_calls`, and
/// millisecond `timestamp`.
pub fn message_of(
  turn : Turn,
  user_id~ : String = @config.DefaultUserId,
  assistant_sender_id~ : String = "assistant-\{@config.DefaultUserId}",
  fallback_ts_ms~ : Int64 = 0L,
) -> Json {
  let fields : Map[String, Json] = Map([])
  let sender_id = if turn.role == "user" {
    user_id
  } else {
    assistant_sender_id
  }
  fields["sender_id"] = Json(sender_id)
  if turn.role != "tool" {
    fields["sender_name"] = Json(
      if turn.role == "user" {
        "User"
      } else {
        "Assistant"
      },
    )
  }
  fields["role"] = Json(turn.role)
  fields["content"] = Json(@redact.mask(turn.content))
  if !turn.tool_call_id.is_empty() {
    fields["tool_call_id"] = Json(turn.tool_call_id)
  }
  if !turn.tool_calls.is_empty() {
    fields["tool_calls"] = Json::array(turn.tool_calls)
  }
  let ts = to_millis(turn.timestamp, fallback_ts_ms)
  if ts > 0L {
    fields["timestamp"] = Json::number(ts.to_double())
  }
  Json::object(fields)
}

///|
/// Sanitize a session id into EverOS's path-safe charset `[A-Za-z0-9_.@+-]`.
fn sanitize_session_segment(id : String) -> String {
  let out = StringBuilder()
  for ch in id {
    if ch
      is ('a'..<='z' | 'A'..<='Z' | '0'..<='9' | '_' | '.' | '@' | '+' | '-') {
      out.write_char(ch)
    } else {
      out.write_char('-')
    }
  }
  let res = out.to_string()
  if res.length() > 100 {
    res[:100].to_owned()
  } else {
    res
  }
}

///|
/// The EverOS session id a MoonBit 365 session maps to: stable, namespaced, and
/// path-safe (`[A-Za-z0-9_.@+-]`) for self-hosted EverOS.
pub fn conversation_id(session_id : String) -> String {
  "openseek-\{sanitize_session_segment(session_id)}"
}

///|
/// The turns at or after `next_sequence` (0 means "everything").
pub fn since(turns : Array[Turn], next_sequence : Int32) -> Array[Turn] {
  if next_sequence <= 0 {
    return turns
  }
  let out : Array[Turn] = []
  for turn in turns {
    if turn.sequence >= next_sequence {
      out.push(turn)
    }
  }
  out
}

///|
/// The highest sequence in `turns`, or `fallback` when there is none — the cursor
/// to store after a successful import.
pub fn last_sequence(turns : Array[Turn], fallback : Int32) -> Int32 {
  let mut last = fallback
  for turn in turns {
    if turn.sequence > last {
      last = turn.sequence
    }
  }
  last
}

///|
/// Where a batch may end. `end` advances until the batch does not stop between
/// a tool call and its result, and does not stop inside the steps one record
/// produced. A request that ends on an unanswered call, or starts with a bare
/// tool result, is not a conversation the gateway can render; a cursor written
/// between two steps that share a sequence would skip the rest of them.
pub fn safe_cut(turns : Array[Turn], end : Int32) -> Int32 {
  let mut cut = end.clamp(min=0, max=turns.length())
  if cut <= 0 {
    return cut
  }
  while cut < turns.length() {
    let previous = turns[cut - 1]
    let shared = turns[cut].sequence == previous.sequence
    let opens_call = previous.role == "assistant" &&
      !previous.tool_calls.is_empty()
    if !shared && !opens_call {
      break
    }
    cut = cut + 1
  }
  cut
}

///|
/// The cursor to store after a batch: one past its last sequence.
pub fn next_cursor(batch : Array[Turn]) -> Int32 {
  last_sequence(batch, 0) + 1
}
