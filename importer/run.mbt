// Importing session logs: discover, filter by the cursor, send, remember.
//
// The cursor is what makes this safe to run repeatedly: it records, per session,
// the next sequence to send, so a second run imports only what was appended since.
// A session that was rewritten shorter simply has nothing new.
//
// The cursor never passes the last `terminal` of a session. A turn with no
// `terminal` yet is still being written — MoonBit 365 appends to that file while
// the agent works — and importing it would split one turn across two runs, so
// its steps wait. `idle_seconds` is the one way to take them anyway, for a
// session nobody is going to come back to. See `session.mbt` for what a turn
// is and why `terminal` carries content.

///|
/// What to import, and from where.
pub(all) struct ImportOptions {
  /// A session store: `…/.openseek/sessions`.
  store : String
  /// Where the per-session cursor lives.
  state_file : String
  /// Skip sessions whose file has not changed in this many days (0 = all).
  since_days : Int32
  /// Import at most this many sessions (0 = all).
  limit : Int32
  /// Turns per request. Below the gateway's 500 cap on purpose: a batch of long
  /// turns is megabytes, and a request that times out would lose the whole
  /// session's progress without a per-batch cursor.
  batch_size : Int32
  /// Count only.
  dry_run : Bool
  /// Take a turn that is still being written once its file has been quiet for
  /// this many seconds. 0 (the default) never does: the turn is imported by a
  /// later run, whole.
  idle_seconds : Int32
}

///|
/// One session's outcome.
pub(all) struct SessionReport {
  id : String
  steps : Int32
  state : String
}

///|
/// The whole run.
pub(all) struct ImportReport {
  store : String
  sessions : Array[SessionReport]
  imported_sessions : Int32
  imported_steps : Int32
  batches : Int32
  /// Sessions whose last turn had not ended yet; its steps were left out.
  active_sessions : Int32
}

///|
/// The `sessions` object of a state document, as plain numbers.
fn sessions_of(json : Json) -> Array[(String, Int32)] {
  let out : Array[(String, Int32)] = []
  match json {
    Object(fields) =>
      match fields.get("sessions") {
        Some(Object(sessions)) =>
          for id, value in sessions {
            if value is Number(count, ..) {
              out.push((id, count.to_int()))
            }
          }
        _ => ()
      }
    _ => ()
  }
  out
}

///|
/// The next-sequence cursor per session id.
async fn load_state(path : String) -> Map[String, Int32] {
  let state : Map[String, Int32] = Map([])
  let text = @fs.read_text(path) catch { _ => return state }
  let json : Json = @json.parse(text) catch { _ => return state }
  for entry in sessions_of(json) {
    let (id, next) = entry
    state[id] = next
  }
  state
}

///|
/// Persist the cursor.
async fn save_state(path : String, state : Map[String, Int32]) -> Unit {
  let sessions : Map[String, Json] = Map([])
  for id, next in state {
    sessions[id] = Json(next)
  }
  let document : Json = { "sessions": Json::object(sessions) }
  let parent = match path.rev_split_once("/") {
    Some((dir, _)) => if dir.is_empty() { "/" } else { dir.to_owned() }
    None => "."
  }
  @fs.mkdir(parent, recursive=true) catch {
    _ => ()
  }
  @fs.write_text(path, document.stringify()) catch {
    error =>
      raise @api.ApiError({
        kind: "io",
        message: "cannot write the import cursor at \{path}: \{error}",
        hint: "check permissions on that directory",
        http_status: 0,
        code: "",
        request_id: "",
      })
  }
}

///|
/// The session log path inside a session directory, or `None` when this directory
/// is not one (the store also holds scratch directories).
async fn log_of(store : String, id : String) -> String? {
  let path = store + "/" + id + "/openseek_session-" + id + ".jsonl"
  let exists = @fs.exists(path) catch { _ => false }
  if exists {
    Some(path)
  } else {
    None
  }
}

///|
/// Whether `path` was modified within `since_days` (always true for 0).
async fn recently_modified(path : String, since_days : Int32) -> Bool {
  if since_days <= 0 {
    return true
  }
  let modified = @fs.mtime(path) catch { _ => return true }
  let now : Int64 = @env.now().reinterpret_as_int64()
  let age_ms = now - modified.msec()
  age_ms <= since_days.to_int64() * 86_400_000
}

///|
/// Whether `path` has not been written for at least `seconds`.
async fn quiet_for(path : String, seconds : Int32) -> Bool {
  if seconds <= 0 {
    return false
  }
  let modified = @fs.mtime(path) catch { _ => return false }
  let now : Int64 = @env.now().reinterpret_as_int64()
  now - modified.msec() >= seconds.to_int64() * 1000
}

///|
/// Import every session with something new. Returns what each session came to, so
/// a dry run and a real run read the same.
pub async fn run(options : ImportOptions, client : @api.Client) -> ImportReport {
  let state = load_state(options.state_file)
  let ids = @fs.readdir(options.store, sort=true) catch { _ => [] }
  let reports : Array[SessionReport] = []
  let mut imported_sessions = 0
  let mut imported_steps = 0
  let mut batches = 0
  let mut active_sessions = 0
  for id in ids {
    if options.limit > 0 && imported_sessions >= options.limit {
      break
    }
    guard log_of(options.store, id) is Some(path) else { continue }
    if !recently_modified(path, options.since_days) {
      reports.push({ id, steps: 0, state: "skipped (not modified recently)", })
      continue
    }
    let text = @fs.read_text(path) catch {
      error => {
        reports.push({ id, steps: 0, state: "skipped (unreadable: \{error})", })
        continue
      }
    }
    let scan = scan_session(text)
    // A turn with no `terminal` yet is still being written. Its steps wait for a
    // later run, unless the file has been quiet long enough to call the writer
    // gone.
    let open_turn = scan.has_open_turn
    let take_open_turn = open_turn && quiet_for(path, options.idle_seconds)
    let mut steps = scan.steps
    if take_open_turn {
      let extended : Array[Turn] = []
      for step in scan.steps {
        extended.push(step)
      }
      for step in scan.tail {
        extended.push(step)
      }
      steps = extended
    }
    if open_turn && !take_open_turn {
      active_sessions = active_sessions + 1
    }
    let cursor = state.get(id).unwrap_or(0)
    let fresh = since(steps, cursor)
    if fresh.is_empty() {
      let note = if open_turn && !take_open_turn {
        "up to date (1 turn in progress)"
      } else {
        "up to date"
      }
      reports.push({ id, steps: 0, state: note, })
      continue
    }
    if options.dry_run {
      let note = if open_turn && !take_open_turn {
        "would import (1 turn in progress)"
      } else {
        "would import"
      }
      reports.push({ id, steps: fresh.length(), state: note, })
      imported_sessions = imported_sessions + 1
      imported_steps = imported_steps + fresh.length()
      continue
    }
    // One batch at a time, advancing the cursor after each: a long session makes
    // visible progress, and a failure at batch N keeps 1..N-1 imported.
    let session_id = conversation_id(id)
    let fallback_ts = @api.now_ms()
    let mut index = 0
    while index < fresh.length() {
      // Stop the batch at a step that closes a tool call and at a sequence no
      // other step shares: a request never ends on an unanswered call, and a
      // cursor never lands inside one record's steps.
      let end = safe_cut(
        fresh,
        (index + options.batch_size).min(fresh.length()),
      )
      let chunk : Array[Turn] = []
      let messages : Array[Json] = []
      for position in index..<end {
        let step = fresh[position]
        chunk.push(step)
        messages.push(
          message_of(
            step,
            user_id=client.settings.user_id,
            assistant_sender_id=client.settings.assistant_sender_id,
            fallback_ts_ms=fallback_ts + position.to_int64(),
          ),
        )
      }
      // Write synchronously to EverOS v2 so the buffer lands before flush runs.
      // Only flush on the last batch of this session so extraction sees every
      // completed turn together.
      let is_last = end == fresh.length()
      let _ = client.add(messages, session_id~, sync=true) catch {
        @api.ApiError(failure) =>
          raise @api.ApiError({
            kind: failure.kind,
            message: "importing \{id} failed at step \{fresh[index].sequence}: \{failure.message}",
            hint: failure.hint,
            http_status: failure.http_status,
            code: failure.code,
            request_id: failure.request_id,
          })
      }
      if is_last {
        let _ = client.flush(session_id~) catch {
          @api.ApiError(failure) =>
            raise @api.ApiError({
              kind: failure.kind,
              message: "flushing \{id} failed after step \{fresh[end - 1].sequence}: \{failure.message}",
              hint: failure.hint,
              http_status: failure.http_status,
              code: failure.code,
              request_id: failure.request_id,
            })
        }
      }
      batches = batches + 1
      state[id] = next_cursor(chunk)
      save_state(options.state_file, state)
      index = end
    }
    imported_sessions = imported_sessions + 1
    imported_steps = imported_steps + fresh.length()
    let note = if open_turn && !take_open_turn {
      "imported (1 turn in progress)"
    } else {
      "imported"
    }
    reports.push({ id, steps: fresh.length(), state: note, })
  }
  {
    store: options.store,
    sessions: reports,
    imported_sessions,
    imported_steps,
    batches,
    active_sessions,
  }
}
