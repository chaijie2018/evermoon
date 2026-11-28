///|
async test "credentials save and load round-trip with masked summary" {
  let dir = "/tmp/everos-seekmoon-creds-test"
  let path = dir + "/credentials.json"
  let creds : @creds.Credentials = {
    api_key: "sk-1234567890abcdef9999",
    base_url: "https://api.evermind.ai",
    user_id: "alice",
    app_id: "seekmoon",
    project_id: "repo1",
  }
  creds.save(path)
  let loaded = @creds.Credentials::load(path)
  inspect(loaded.api_key, content="sk-1234567890abcdef9999")
  inspect(loaded.base_url, content="https://api.evermind.ai")
  inspect(loaded.user_id, content="alice")
  inspect(loaded.app_id, content="seekmoon")
  inspect(loaded.project_id, content="repo1")
  inspect(
    loaded.summary(),
    content="api-key=sk-12345_REDACTED  base-url=https://api.evermind.ai  user-id=alice  scope=seekmoon/repo1",
  )
  @fs.remove(path) catch {
    _ => ()
  }
}

///|
async test "missing credentials file loads as empty" {
  let loaded = @creds.Credentials::load(
    "/tmp/everos-seekmoon-nonexistent-9999.json",
  )
  inspect(loaded.has_api_key(), content="false")
  inspect(loaded.user_id, content="")
}
