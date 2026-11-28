// `everos-seekmoon auth set-key / status / logout` — minimal 0600 local
// credential and defaults store so `mcp.json` never carries plaintext keys.

///|
async fn auth_command(m : @argparse.Matches) -> Int32 {
  guard m.subcommand is Some((name, selected)) else {
    usage("`auth` needs a subcommand: set-key, status, or logout")
  }
  match name {
    "set-key" => auth_set_key(selected)
    "status" => auth_status(selected)
    "logout" => auth_logout(selected)
    _ => usage("unknown auth subcommand: \{name}")
  }
}

///|
/// Describe where the effective API key came from.
fn key_source(
  stored : @creds.Credentials,
  effective : @config.Settings,
) -> String {
  if !@config.env_or("EVEROS_API_KEY", "").is_empty() {
    "env (EVEROS_API_KEY)"
  } else if stored.has_api_key() {
    "credentials.json"
  } else if !@config.is_evermind_host(effective.base_url) {
    "not required (self-hosted)"
  } else {
    "missing"
  }
}

///|
async fn auth_set_key(selected : @argparse.Matches) -> Int32 {
  let machine = machine_of(selected)
  let paths = @config.Paths::resolve()
  let cred_path = paths.credentials_file()
  let creds = @creds.Credentials::load(cred_path)
  let raw_key = value_of(selected, "api-key").trim().to_owned()
  let raw_base = value_of(selected, "base-url").trim().to_owned()
  let raw_user = value_of(selected, "user-id").trim().to_owned()
  let raw_app = value_of(selected, "app-id").trim().to_owned()
  let raw_project = value_of(selected, "project-id").trim().to_owned()
  if !raw_key.is_empty() {
    creds.api_key = raw_key
  }
  if !raw_base.is_empty() {
    let normalized = @config.normalize_base_url(raw_base) catch {
      error => usage("\{error}")
    }
    creds.base_url = normalized
  }
  if !raw_user.is_empty() {
    if !@config.valid_id(raw_user) {
      usage("invalid --user-id '\{raw_user}'")
    }
    creds.user_id = raw_user
  }
  if !raw_app.is_empty() {
    if !@config.valid_id(raw_app) {
      usage("invalid --app-id '\{raw_app}'")
    }
    creds.app_id = raw_app
  }
  if !raw_project.is_empty() {
    if !@config.valid_id(raw_project) {
      usage("invalid --project-id '\{raw_project}'")
    }
    creds.project_id = raw_project
  }
  let effective = @config.Settings::build(
    stored_api_key=creds.api_key,
    stored_base_url=creds.base_url,
    stored_user_id=creds.user_id,
    stored_app_id=creds.app_id,
    stored_project_id=creds.project_id,
  ) catch {
    error => usage("\{error}")
  }
  if effective.needs_api_key() {
    usage(
      "pass --api-key <key> for EverOS Cloud (\{effective.base_url}), or pass --base-url http://127.0.0.1:8000 for self-hosted EverOS",
    )
  }
  creds.save(cred_path) catch {
    error =>
      raise @api.ApiError({
        kind: "io",
        message: "cannot write \{cred_path}: \{error}",
        hint: "check permissions on that directory",
        http_status: 0,
        code: "",
        request_id: "",
      })
  }
  let no_verify = flag_of(selected, "no-verify")
  let verified = if no_verify {
    false
  } else {
    let client = @api.Client::new(effective)
    let _ = client.get(memory_type="profile", page_size=1)
    true
  }
  let text = StringBuilder()
  text.write_string("everos-seekmoon auth set-key\n")
  text.write_string("  saved    \{cred_path} (0600)\n")
  text.write_string("  base-url \{effective.base_url}\n")
  text.write_string(
    "  api-key  \{if effective.api_key.is_empty() { "none (self-hosted)" } else { @redact.mask_one(effective.api_key) }}\n",
  )
  text.write_string("  user-id  \{effective.user_id}\n")
  text.write_string("  scope    \{effective.app_id}/\{effective.project_id}\n")
  if verified {
    text.write_string("  check    ok (EverOS API v2 reachable)\n")
  }
  let data : Json = {
    "path": Json(cred_path),
    "baseUrl": Json(effective.base_url),
    "apiKey": Json(@redact.mask_one(effective.api_key)),
    "userId": Json(effective.user_id),
    "appId": Json(effective.app_id),
    "projectId": Json(effective.project_id),
    "verified": Json(verified),
  }
  emit(machine, text.to_string(), data)
  0
}

///|
async fn auth_status(selected : @argparse.Matches) -> Int32 {
  let machine = machine_of(selected)
  let paths = @config.Paths::resolve()
  let cred_path = paths.credentials_file()
  let stored = @creds.Credentials::load(cred_path)
  let effective = resolve_settings(selected)
  let source = key_source(stored, effective)
  let masked = if effective.api_key.is_empty() {
    "none"
  } else {
    @redact.mask_one(effective.api_key)
  }
  let text = StringBuilder()
  text.write_string("everos-seekmoon auth status\n")
  text.write_string("  store    \{cred_path}\n")
  text.write_string("  base-url \{effective.base_url}\n")
  text.write_string("  api-key  \{masked} (\{source})\n")
  text.write_string("  user-id  \{effective.user_id}\n")
  text.write_string("  scope    \{effective.app_id}/\{effective.project_id}\n")
  text.write_string("  agent-id \{effective.assistant_sender_id}\n")
  let data : Json = {
    "store": Json(cred_path),
    "baseUrl": Json(effective.base_url),
    "apiKey": Json(masked),
    "keySource": Json(source),
    "userId": Json(effective.user_id),
    "appId": Json(effective.app_id),
    "projectId": Json(effective.project_id),
    "assistantSenderId": Json(effective.assistant_sender_id),
    "ready": Json(!effective.needs_api_key()),
  }
  emit(machine, text.to_string(), data)
  0
}

///|
async fn auth_logout(selected : @argparse.Matches) -> Int32 {
  let machine = machine_of(selected)
  let paths = @config.Paths::resolve()
  let cred_path = paths.credentials_file()
  let existed = @fs.exists(cred_path) catch { _ => false }
  if existed {
    @fs.remove(cred_path) catch {
      error =>
        raise @api.ApiError({
          kind: "io",
          message: "cannot remove \{cred_path}: \{error}",
          hint: "remove the file manually",
          http_status: 0,
          code: "",
          request_id: "",
        })
    }
  }
  let text = if existed {
    "Removed \{cred_path}."
  } else {
    "No local credential file at \{cred_path}."
  }
  emit(machine, text, { "path": Json(cred_path), "removed": Json(existed) })
  0
}
