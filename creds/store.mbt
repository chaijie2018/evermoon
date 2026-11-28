// Local 0600 credential & config store for EverOS.
//
// Storing the EverOS API key here (atomic tmp + rename, mode 0600 under a 0700
// directory) keeps secrets out of `mcp.json` and shell profiles. Environment
// variables (`EVEROS_API_KEY`, `EVEROS_BASE_URL`, etc.) always override values
// stored in this file.

///|
/// File mode `0600`: owner read/write only.
const ModePrivateFile : Int32 = 384

///|
/// Directory mode `0700`: owner only.
const ModePrivateDir : Int32 = 448

///|
/// Stored local EverOS credentials and defaults. Empty strings mean "unset".
pub(all) struct Credentials {
  mut api_key : String
  mut base_url : String
  mut user_id : String
  mut app_id : String
  mut project_id : String
}

///|
/// Empty credentials.
pub fn Credentials::empty() -> Credentials {
  { api_key: "", base_url: "", user_id: "", app_id: "", project_id: "", }
}

///|
/// Whether an API key is stored locally.
pub fn Credentials::has_api_key(self : Credentials) -> Bool {
  !self.api_key.is_empty()
}

///|
/// The directory part of `path`, or `.` when it has none.
pub fn dirname(path : String) -> String {
  match path.rev_split_once("/") {
    Some((dir, _)) => if dir.is_empty() { "/" } else { dir.to_owned() }
    None => "."
  }
}

///|
fn string_field(json : Json, field : String) -> String {
  match json {
    Object(fields) =>
      match fields.get(field) {
        Some(String(value)) => value
        _ => ""
      }
    _ => ""
  }
}

///|
/// Load the store, tolerating an absent or unreadable file.
pub async fn Credentials::load(path : String) -> Credentials {
  let text = @fs.read_text(path) catch { _ => return Credentials::empty() }
  let json = @json.parse(text) catch { _ => return Credentials::empty() }
  {
    api_key: string_field(json, "apiKey"),
    base_url: string_field(json, "baseUrl"),
    user_id: string_field(json, "userId"),
    app_id: string_field(json, "appId"),
    project_id: string_field(json, "projectId"),
  }
}

///|
/// Write the store atomically with mode `0600`.
pub async fn Credentials::save(self : Credentials, path : String) -> Unit {
  let dir = dirname(path)
  @fs.mkdir(dir, recursive=true, permission=ModePrivateDir) catch {
    _ => ()
  }
  ignore(@fs.chmod(dir, ModePrivateDir) catch { _ => () })
  let body : Json = {
    "apiKey": Json(self.api_key),
    "baseUrl": Json(self.base_url),
    "userId": Json(self.user_id),
    "appId": Json(self.app_id),
    "projectId": Json(self.project_id),
  }
  let temp = path + ".tmp"
  @fs.write_text(temp, body.stringify(), permission=ModePrivateFile)
  @fs.rename(temp, path, replace=true)
  ignore(@fs.chmod(path, ModePrivateFile) catch { _ => () })
}

///|
/// Masked one-line summary safe for terminal display.
pub fn Credentials::summary(self : Credentials) -> String {
  let key = if self.api_key.is_empty() {
    "none"
  } else {
    @redact.mask_one(self.api_key)
  }
  let base = if self.base_url.is_empty() { "default" } else { self.base_url }
  let user = if self.user_id.is_empty() { "default" } else { self.user_id }
  let app = if self.app_id.is_empty() { "default" } else { self.app_id }
  let project = if self.project_id.is_empty() {
    "default"
  } else {
    self.project_id
  }
  "api-key=\{key}  base-url=\{base}  user-id=\{user}  scope=\{app}/\{project}"
}
