// Portions of this file are derived from EverMind-AI/EverOS (plugins/mcp),
// which is MIT licensed: Copyright (c) 2026 EverMind AI. The MIT text and the
// per-file inventory are in THIRD_PARTY_NOTICES.md at the repository root, and
// both must travel with every copy of this software.
//
// Per-conversation runtime state for the stdio EverOS MCP server.
//
// Ported from `EverMind-AI/EverOS/plugins/mcp/src/everos_mcp/conversation.py`:
//   - Serializes `add(sync=true) -> flush` under a single mutex so every store
//     is extracted as its own unit and a failed flush leaves `unflushed=true`
//     to be flushed alone before the next store.
//   - Runs background saves inside the server's TaskGroup and records any
//     failure or non-`"extracted"` status as a notice delivered on the next
//     tool reply (outside the stored-data fence).
//   - Drains in-flight saves before `delete_session` and on stdio shutdown.

///|
const MaxNotices : Int32 = 20

///|
const MaxPending : Int32 = 16

///|
/// Stateful runtime for one stdio MCP connection.
pub(all) struct Conversation {
  client : @api.Client
  session_id : String
  notices : Array[String]
  lock : @async.Mutex
  mut unflushed : Bool
  mut pending_count : Int32
  pending_tasks : Array[@async.Task[Unit]]
  mut last_trajectory_ms : Int64
}

///|
/// Create a fresh conversation bound to `client`.
pub fn Conversation::new(client : @api.Client) -> Conversation {
  {
    client,
    session_id: client.settings.session_id,
    notices: [],
    lock: Mutex(),
    unflushed: false,
    pending_count: 0,
    pending_tasks: [],
    last_trajectory_ms: 0L,
  }
}

///|
/// Whether too many background writes are already in flight.
pub fn Conversation::saturated(self : Conversation) -> Bool {
  self.pending_count >= MaxPending
}

///|
/// Record a failure receipt to surface on the next tool reply (bounded to 20).
pub fn Conversation::note(self : Conversation, text : String) -> Unit {
  self.notices.push(text)
  while self.notices.length() > MaxNotices {
    ignore(self.notices.remove(0))
  }
}

///|
/// Append any pending background save updates (outside any stored-data
/// fence) and clear the queue.
pub fn Conversation::reply(self : Conversation, text : String) -> String {
  if self.notices.is_empty() {
    return text
  }
  let lines = self.notices.map(n => "- \{n}").join("\n")
  self.notices.clear()
  "\{text}\n\nBackground save updates:\n\{lines}"
}

///|
fn combine_store_status(added : String, flushed : String) -> String {
  // A concurrent writer can create a backlog after an inline add.
  // A closed cell does not confirm extraction of the queued tail.
  if flushed == "queued" {
    flushed
  } else if added == "extracted" || flushed == "extracted" {
    "extracted"
  } else if !flushed.is_empty() {
    flushed
  } else {
    added
  }
}

///|
fn background_error_notice(label : String, failure : @api.Failure) -> String {
  let outcome = if failure.code == "invalid_response" ||
    failure.code == "timeout" {
    "unconfirmed"
  } else {
    "failed"
  }
  "background \{label} \{outcome}: \{failure.message}"
}

///|
fn background_status_notice(label : String, status : String) -> String? {
  match status {
    "extracted" => None
    "queued" => Some("\{label}: queued for extraction. Do not resubmit it.")
    s =>
      Some(
        "\{label}: stored, but extraction returned '\{s}'; it is not searchable yet",
      )
  }
}

///|
/// Serialized `add(sync=true) -> flush` unit with residue retry.
/// Returns `"queued"` when the flush is queued, `"extracted"` if either step
/// reported extraction, else the last reported status string.
pub async fn Conversation::store(
  self : Conversation,
  messages : Array[Json],
) -> String raise @api.ApiError {
  self.lock.acquire()
  defer self.lock.release()
  if self.unflushed {
    // Previous store failed after `add`: flush its residue alone first so it
    // never merges with this store's messages.
    ignore(self.client.flush(session_id=self.session_id))
    self.unflushed = false
  }
  self.unflushed = true
  let (added_data, _) = self.client.add(
    messages,
    session_id=self.session_id,
    sync=true,
  )
  let added = @api.string_field(added_data, "status")
  let (flushed_data, _) = self.client.flush(session_id=self.session_id)
  let flushed = @api.string_field(flushed_data, "status")
  self.unflushed = false
  combine_store_status(added, flushed)
}

///|
/// Background write wrapper: turns errors and non-`"extracted"` statuses into
/// notices delivered on the next tool call.
pub async fn Conversation::store_in_background(
  self : Conversation,
  messages : Array[Json],
  label~ : String,
) -> Unit {
  let status : Result[String, String] = Ok(self.store(messages)) catch {
    ApiError(failure) => Err(background_error_notice(label, failure))
  }
  match status {
    Ok(s) =>
      if background_status_notice(label, s) is Some(msg) {
        self.note(msg)
      }
    Err(msg) => self.note(msg)
  }
}

///|
/// Spawn a background write inside `group`, tracking pending tasks so `drain`
/// can wait for them on `delete_session` and shutdown.
pub fn Conversation::spawn_store(
  self : Conversation,
  group : @async.TaskGroup,
  messages : Array[Json],
  label~ : String,
) -> Unit {
  self.pending_count += 1
  let task = group.spawn(allow_failure=true, () => {
    defer {
      self.pending_count -= 1
    }
    self.store_in_background(messages, label~)
  })
  self.pending_tasks.push(task)
}

///|
/// Wait for all currently spawned background writes to finish (bounded by
/// `timeout_ms` when positive).
pub async fn Conversation::drain(
  self : Conversation,
  timeout_ms~ : Int32 = 30_000,
) -> Unit noraise {
  if self.pending_tasks.is_empty() {
    return
  }
  let snapshot : Array[@async.Task[Unit]] = []
  for t in self.pending_tasks {
    snapshot.push(t)
  }
  self.pending_tasks.clear()
  let wait_all = async fn() {
    for t in snapshot {
      t.wait() catch {
        _ => ()
      }
    }
  }
  if timeout_ms > 0 {
    ignore(@async.with_timeout_opt(timeout_ms, wait_all) catch { _ => None })
  } else {
    wait_all() catch {
      _ => ()
    }
  }
}

///|
/// Drain pending writes, acquire the save lock, and delete everything under
/// this conversation's session id (`owner=false` covers user + agent cases).
pub async fn Conversation::delete_all(
  self : Conversation,
) -> @api.DeleteResult raise @api.ApiError {
  self.drain(timeout_ms=30_000)
  self.lock.acquire()
  defer self.lock.release()
  let result = self.client.delete_session(
    session_id=self.session_id,
    owner=false,
  )
  // A confirmed session deletion clears the buffer even if it counted no memories.
  self.unflushed = false
  result
}
