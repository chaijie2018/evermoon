// Whitebox tests for `doctor`'s local import-cursor lag check.

///|
async fn purge_tree(dir : String) -> Unit {
  let entries = @fs.readdir(dir) catch { _ => return }
  for entry in entries {
    let path = dir + "/" + entry
    let kind = @fs.kind(path) catch { _ => Unknown }
    if kind is Directory {
      purge_tree(path)
    }
    @fs.remove(path) catch {
      _ => ()
    }
  }
  @fs.remove(dir) catch {
    _ => ()
  }
}

///|
fn dummy_settings() -> @config.Settings raise {
  @config.Settings::build(
    stored_base_url="http://127.0.0.1:8000",
    stored_user_id="test-user",
  )
}

///|
async test "doctor skips the import check when no session store exists" {
  let dir = @fs.tmpdir(prefix="everos-seekmoon-doctor-")
  defer @async.protect_from_cancel(() => purge_tree(dir))
  let (check, status) = import_cursor_check(
    dir + "/missing-sessions",
    dir + "/import-state.json",
    dummy_settings(),
  )
  assert_eq(check.state, "skip")
  assert_false(check.failed_())
  assert_eq(status.pending_sessions, 0)
  assert_eq(status.pending_steps, 0)
}

///|
async test "doctor reports pending steps without failing when behind the cursor" {
  let dir = @fs.tmpdir(prefix="everos-seekmoon-doctor-")
  defer @async.protect_from_cancel(() => purge_tree(dir))
  let store = dir + "/sessions"
  let session_dir = store + "/s1"
  @fs.mkdir(session_dir, recursive=true)
  let log =
    #|{"version":1,"id":"s1","system_prompt":""}
    #|{"sequence":1,"ts":1000,"item":{"kind":"user","payload":{"content":"hello"}}}
    #|{"sequence":2,"ts":2000,"item":{"kind":"assistant","payload":{"content":"hi"}}}
    #|{"sequence":3,"ts":3000,"item":{"kind":"terminal","payload":{"kind":"finished","message":""}}}
    #|
  @fs.write_text(session_dir + "/openseek_session-s1.jsonl", log)
  let state_file = dir + "/import-state.json"

  let (behind, behind_status) = import_cursor_check(
    store,
    state_file,
    dummy_settings(),
  )
  assert_eq(behind.state, "ok")
  assert_false(behind.failed_())
  assert_eq(behind_status.pending_sessions, 1)
  assert_eq(behind_status.pending_steps, 2)
  assert_true(behind.detail.contains("1 session(s), 2 step(s) pending"))
  assert_true(behind.detail.contains("everos-seekmoon import sessions"))

  @fs.write_text(state_file, "{\"sessions\":{\"s1\":3}}")
  let (caught_up, caught_up_status) = import_cursor_check(
    store,
    state_file,
    dummy_settings(),
  )
  assert_eq(caught_up.state, "ok")
  assert_eq(caught_up_status.pending_sessions, 0)
  assert_eq(caught_up_status.pending_steps, 0)
  assert_true(caught_up.detail.contains("up to date"))
}

///|
async test "doctor reports a turn still being written rather than pending work" {
  let dir = @fs.tmpdir(prefix="everos-seekmoon-doctor-")
  defer @async.protect_from_cancel(() => purge_tree(dir))
  let store = dir + "/sessions"
  let session_dir = store + "/s1"
  @fs.mkdir(session_dir, recursive=true)
  let log =
    #|{"version":1,"id":"s1","system_prompt":""}
    #|{"sequence":1,"ts":1000,"item":{"kind":"user","payload":{"content":"hello"}}}
    #|{"sequence":2,"ts":2000,"item":{"kind":"assistant","payload":{"content":"hi"}}}
    #|
  @fs.write_text(session_dir + "/openseek_session-s1.jsonl", log)
  let (check, status) = import_cursor_check(
    store,
    dir + "/import-state.json",
    dummy_settings(),
  )
  assert_eq(check.state, "ok")
  assert_false(check.failed_())
  assert_eq(status.pending_sessions, 0)
  assert_eq(status.pending_steps, 0)
  assert_eq(status.active_sessions, 1)
  assert_true(
    check.detail.contains("1 session(s) with a turn still being written"),
  )
}
