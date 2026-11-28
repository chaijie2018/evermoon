// `everos-seekmoon doctor` — check effective EverOS configuration, API v2
// reachability, and local session import cursor lag.

///|
struct Check {
  label : String
  state : String
  http_status : Int32
  code : String
  detail : String
  error : String
  request_id : String
}

///|
fn Check::ok(label : String, http_status : Int32, detail : String) -> Check {
  {
    label,
    state: "ok",
    http_status,
    code: "",
    detail,
    error: "",
    request_id: "",
  }
}

///|
fn Check::failed(
  label : String,
  failure : @api.Failure,
  detail : String,
) -> Check {
  {
    label,
    state: "fail",
    http_status: failure.http_status,
    code: failure.code,
    detail,
    error: failure.message,
    request_id: failure.request_id,
  }
}

///|
fn Check::skipped(label : String, detail : String) -> Check {
  {
    label,
    state: "skip",
    http_status: 0,
    code: "",
    detail,
    error: "",
    request_id: "",
  }
}

///|
fn Check::failed_(self : Check) -> Bool {
  self.state == "fail"
}

///|
fn Check::render(self : Check, index : Int32, total : Int32) -> String {
  let http : String = if self.http_status == 0 {
    ""
  } else {
    "HTTP \{self.http_status}  "
  }
  let code : String = if self.code.is_empty() {
    ""
  } else {
    "code=\{self.code}  "
  }
  let error : String = if self.error.is_empty() {
    ""
  } else {
    "error=\"\{self.error}\"  "
  }
  let request : String = if self.request_id.is_empty() {
    ""
  } else {
    "request_id=\{self.request_id}  "
  }
  "[\{index}/\{total}] \{self.label}  \{self.state}  \{http}\{code}\{error}\{request}\{self.detail}"
}

///|
fn Check::json(self : Check) -> Json {
  {
    "label": Json(self.label),
    "state": Json(self.state),
    "httpStatus": Json(self.http_status),
    "code": Json(self.code),
    "detail": Json(self.detail),
    "error": Json(self.error),
    "requestId": Json(self.request_id),
  }
}

///|
struct ImportCursorStatus {
  store : String
  state_file : String
  pending_sessions : Int32
  pending_steps : Int32
  active_sessions : Int32
}

///|
async fn import_cursor_check(
  store : String,
  state_file : String,
  settings : @config.Settings,
) -> (Check, ImportCursorStatus) {
  let exists = @fs.exists(store) catch { _ => false }
  if !exists {
    return (
      Check::skipped("import", "no session store at \{store}"),
      {
        store,
        state_file,
        pending_sessions: 0,
        pending_steps: 0,
        active_sessions: 0,
      },
    )
  }
  let report : @importer.ImportReport = @importer.run(
    {
      store,
      state_file,
      since_days: 0,
      limit: 0,
      batch_size: 100,
      dry_run: true,
      idle_seconds: 0,
    },
    @api.Client::new(settings),
  ) catch {
    error =>
      return (
        Check::skipped("import", "cannot inspect \{store}: \{error}"),
        {
          store,
          state_file,
          pending_sessions: 0,
          pending_steps: 0,
          active_sessions: 0,
        },
      )
  }
  let status : ImportCursorStatus = {
    store,
    state_file,
    pending_sessions: report.imported_sessions,
    pending_steps: report.imported_steps,
    active_sessions: report.active_sessions,
  }
  let check = if report.imported_sessions > 0 {
    let open = if report.active_sessions > 0 {
      ", \{report.active_sessions} session(s) with a turn still being written"
    } else {
      ""
    }
    Check::ok(
      "import",
      0,
      "\{report.imported_sessions} session(s), \{report.imported_steps} step(s) pending in \{store}\{open}; run `everos-seekmoon import sessions`",
    )
  } else if report.active_sessions > 0 {
    Check::ok(
      "import",
      0,
      "nothing to import yet in \{store} (\{report.active_sessions} session(s) with a turn still being written)",
    )
  } else {
    Check::ok("import", 0, "up to date (\{store})")
  }
  (check, status)
}

///|
async fn doctor_command(m : @argparse.Matches) -> Int32 {
  let paths = @config.Paths::resolve()
  let machine = machine_of(m)
  let stored = @creds.Credentials::load(paths.credentials_file())
  let settings = resolve_settings(m)
  let checks : Array[Check] = []

  // 1. Configuration & credential presence.
  let source = key_source(stored, settings)
  if settings.needs_api_key() {
    checks.push(
      Check::skipped(
        "config",
        "no API key for \{settings.base_url} (set EVEROS_API_KEY, run `everos-seekmoon auth set-key --api-key <key>`, or point EVEROS_BASE_URL to self-hosted EverOS)",
      ),
    )
  } else {
    let masked = if settings.api_key.is_empty() {
      "no-key (self-hosted)"
    } else {
      "\{@redact.mask_one(settings.api_key)} (\{source})"
    }
    checks.push(
      Check::ok(
        "config",
        0,
        "\{settings.base_url}  user=\{settings.user_id}  scope=\{settings.app_id}/\{settings.project_id}  key=\{masked}",
      ),
    )
  }

  // 2. EverOS API v2 connectivity & auth check (`POST /api/v2/memory/get`).
  if settings.needs_api_key() {
    checks.push(Check::skipped("everos", "needs EVEROS_API_KEY for cloud host"))
  } else {
    let client = @api.Client::new(settings)
    let res : Result[@api.GetResult, @api.Failure] = Ok(
      client.get(memory_type="profile", page_size=1),
    ) catch {
      @api.ApiError(failure) => Err(failure)
    }
    match res {
      Ok(got) =>
        checks.push(
          Check::ok(
            "everos",
            200,
            "API v2 reachable (profiles=\{got.profiles.length()}, total=\{got.total_count})",
          ),
        )
      Err(failure) => checks.push(Check::failed("everos", failure, ""))
    }
  }

  // 3. Local session import cursor lag.
  let store = default_store()
  let state_file = paths.import_state_file()
  let (import_check, import_status) = import_cursor_check(
    store, state_file, settings,
  )
  checks.push(import_check)

  let total = checks.length()
  let text = StringBuilder()
  text.write_string("everos-seekmoon doctor\n")
  text.write_string("  base-url \{settings.base_url}\n")
  text.write_string("  user-id  \{settings.user_id}\n")
  text.write_string("  scope    \{settings.app_id}/\{settings.project_id}\n")
  for i in 0..<total {
    text.write_string("  " + checks[i].render(i + 1, total) + "\n")
  }
  let any_failed = checks.any(c => c.failed_())
  let data : Json = {
    "baseUrl": Json(settings.base_url),
    "userId": Json(settings.user_id),
    "appId": Json(settings.app_id),
    "projectId": Json(settings.project_id),
    "ok": Json(!any_failed),
    "import": {
      "store": Json(import_status.store),
      "stateFile": Json(import_status.state_file),
      "pendingSessions": Json(import_status.pending_sessions),
      "pendingSteps": Json(import_status.pending_steps),
      "activeSessions": Json(import_status.active_sessions),
    },
    "checks": Json(checks.map(c => c.json())),
  }
  emit(machine, text.to_string(), data)
  if any_failed {
    1
  } else {
    0
  }
}
