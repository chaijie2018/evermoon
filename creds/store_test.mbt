///|
/// Remove a scratch directory whatever it holds, so a failed assertion does not
/// leave one behind.
async fn purge(dir : String) -> Unit {
  @fs.remove(dir, recursive=true, allow_missing=true) catch {
    _ => ()
  }
}

///|
async test "credentials save and load round-trip with masked summary" {
  // A fresh directory per run: the test writes a real file, and a fixed path
  // would collide with a concurrent run and with any sandbox that does not
  // allow writes under /tmp.
  let dir = @fs.tmpdir(prefix="evermoon-creds-")
  defer @async.protect_from_cancel(() => purge(dir))
  let path = dir + "/credentials.json"
  let creds : @creds.Credentials = {
    api_key: "sk-1234567890abcdef9999",
    base_url: "https://api.evermind.ai",
    user_id: "alice",
    app_id: "moonbit365",
    project_id: "repo1",
  }
  creds.save(path)
  let loaded = @creds.Credentials::load(path)
  inspect(loaded.api_key, content="sk-1234567890abcdef9999")
  inspect(loaded.base_url, content="https://api.evermind.ai")
  inspect(loaded.user_id, content="alice")
  inspect(loaded.app_id, content="moonbit365")
  inspect(loaded.project_id, content="repo1")
  inspect(
    loaded.summary(),
    content="api-key=sk-12345_REDACTED  base-url=https://api.evermind.ai  user-id=alice  scope=moonbit365/repo1",
  )
}

///|
async test "missing credentials file loads as empty" {
  let dir = @fs.tmpdir(prefix="evermoon-creds-")
  defer @async.protect_from_cancel(() => purge(dir))
  let loaded = @creds.Credentials::load(dir + "/absent.json")
  inspect(loaded.has_api_key(), content="false")
  inspect(loaded.user_id, content="")
}
