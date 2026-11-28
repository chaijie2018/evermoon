// Shared helpers for CLI commands: option reading, Settings resolution
// (flags > env > 0600 store > defaults), and text/JSON output.

///|
fn value_of(m : @argparse.Matches, name : String) -> String {
  match m.values.get(name) {
    Some([value, ..]) => value
    _ => ""
  }
}

///|
fn flag_of(m : @argparse.Matches, name : String) -> Bool {
  match m.flags.get(name) {
    Some(value) => value
    None => false
  }
}

///|
fn machine_of(m : @argparse.Matches) -> Bool raise {
  @cli.machine_format(value_of(m, "format"))
}

///|
/// Resolve effective EverOS settings: CLI flags > `EVEROS_*` env > stored
/// `credentials.json` > defaults.
async fn resolve_settings(m : @argparse.Matches) -> @config.Settings {
  let paths = @config.Paths::resolve()
  let stored = @creds.Credentials::load(paths.credentials_file())
  @config.Settings::build(
    stored_api_key=stored.api_key,
    stored_base_url=stored.base_url,
    stored_user_id=stored.user_id,
    stored_app_id=stored.app_id,
    stored_project_id=stored.project_id,
    override_base_url=value_of(m, "base-url"),
    override_user_id=value_of(m, "user-id"),
    override_app_id=value_of(m, "app-id"),
    override_project_id=value_of(m, "project-id"),
  ) catch {
    error => usage("\{error}")
  }
}

///|
/// Build an EverOS API v2 client ready for live calls, failing fast when
/// pointing at EverMind Cloud without an API key.
async fn ready_client(m : @argparse.Matches) -> @api.Client {
  let settings = resolve_settings(m)
  if settings.needs_api_key() {
    not_logged_in(
      "EVEROS_API_KEY is not set for \{settings.base_url}",
      "get a key at https://everos.evermind.ai/api-keys and run `everos-seekmoon auth set-key --api-key <key>` (or set EVEROS_API_KEY; self-hosted EverOS needs no key via EVEROS_BASE_URL)",
    )
  }
  @api.Client::new(settings)
}

///|
fn emit(machine : Bool, text : String, data : Json) -> Unit {
  if machine {
    println(@cli.ok_envelope(data).stringify())
  } else {
    println(text)
  }
}

///|
async fn write_stderr(text : String) -> Unit {
  @stdio.stderr.text.write(text) catch {
    _ => ()
  }
}

///|
fn[T] usage(message : String) -> T raise {
  raise @api.ApiError({
    kind: "invalid_args",
    message,
    hint: "run `everos-seekmoon --help` for usage",
    http_status: 0,
    code: "",
    request_id: "",
  })
}

///|
fn[T] not_logged_in(message : String, hint : String) -> T raise {
  raise @api.ApiError({
    kind: "not_logged_in",
    message,
    hint,
    http_status: 0,
    code: "",
    request_id: "",
  })
}
