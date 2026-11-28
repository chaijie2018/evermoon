// `everos-seekmoon import sessions` — incremental cold-start import from
// SeekMoon's local `.openseek/sessions` logs into EverOS API v2.

///|
async fn default_store() -> String {
  let cwd = @env.current_dir().unwrap_or(".")
  let workspace_store = cwd + "/.openseek/sessions"
  let exists = @fs.exists(workspace_store) catch { _ => false }
  if exists {
    workspace_store
  } else {
    @config.home() + "/.openseek/sessions"
  }
}

///|
async fn import_command(m : @argparse.Matches) -> Int32 {
  guard m.subcommand is Some((name, selected)) else {
    usage("`import` needs a subcommand: sessions")
  }
  match name {
    "sessions" => import_sessions(selected)
    _ => usage("unknown import subcommand: \{name}")
  }
}

///|
fn number_of(m : @argparse.Matches, name : String) -> Int32 raise {
  let text = value_of(m, name)
  if text.trim().is_empty() {
    return 0
  }
  let value : Int32 = @string.from_str(text.trim()) catch {
    _ =>
      raise @api.ApiError({
        kind: "invalid_args",
        message: "--\{name} expects a number, got: \{text}",
        hint: "",
        http_status: 0,
        code: "",
        request_id: "",
      })
  }
  if value < 0 {
    raise @api.ApiError({
      kind: "invalid_args",
      message: "--\{name} must not be negative",
      hint: "",
      http_status: 0,
      code: "",
      request_id: "",
    })
  }
  value
}

///|
async fn import_sessions(selected : @argparse.Matches) -> Int32 {
  let machine = machine_of(selected)
  let paths = @config.Paths::resolve()
  let store = match value_of(selected, "store") {
    "" => default_store()
    store => store
  }
  let dry_run = flag_of(selected, "dry-run")
  let options : @importer.ImportOptions = {
    store,
    state_file: paths.import_state_file(),
    since_days: number_of(selected, "since-days"),
    limit: number_of(selected, "limit"),
    batch_size: match number_of(selected, "batch") {
      0 => 100
      size => size
    },
    dry_run,
    idle_seconds: number_of(selected, "idle-seconds"),
  }
  let client = if dry_run {
    @api.Client::new(resolve_settings(selected))
  } else {
    ready_client(selected)
  }
  let report = @importer.run(options, client)
  let text = StringBuilder()
  text.write_string("everos-seekmoon import sessions\n")
  text.write_string("  store    \{store}\n")
  for session in report.sessions {
    if session.steps > 0 {
      text.write_string(
        "  \{session.steps} steps  \{session.id}  — \{session.state}\n",
      )
    } else {
      text.write_string("           \{session.id}  — \{session.state}\n")
    }
  }
  text.write_string(
    "\n\{if dry_run { "would import" } else { "imported" }} \{report.imported_sessions} session(s), \{report.imported_steps} step(s)\{if dry_run { "" } else { " in \{report.batches} batch(es)" }}\n",
  )
  if report.active_sessions > 0 {
    text.write_string(
      "  \{report.active_sessions} session(s) left a turn unfinished, not imported (rerun after it ends, or pass --idle-seconds)\n",
    )
  }
  if !dry_run && report.imported_steps > 0 {
    text.write_string(
      "Next: indexing catches up over the next minute; `everos-seekmoon mcp test` checks the profile as it is now.\n",
    )
  }
  let data : Json = {
    "store": Json(store),
    "dryRun": Json(dry_run),
    "importedSessions": Json(report.imported_sessions),
    "importedSteps": Json(report.imported_steps),
    "batches": Json(report.batches),
    "activeSessions": Json(report.active_sessions),
    "sessions": Json(
      report.sessions.map(session => {
        "id": Json(session.id),
        "steps": Json(session.steps),
        "state": Json(session.state),
      }),
    ),
  }
  emit(machine, text.to_string(), data)
  0
}
