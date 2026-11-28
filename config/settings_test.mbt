///|
test "normalize_base_url strips trailing slashes and version suffixes" {
  inspect(
    @config.normalize_base_url("https://api.evermind.ai/"),
    content="https://api.evermind.ai",
  )
  inspect(
    @config.normalize_base_url("https://api.evermind.ai/api/v2/"),
    content="https://api.evermind.ai",
  )
  inspect(
    @config.normalize_base_url("http://127.0.0.1:8000"),
    content="http://127.0.0.1:8000",
  )
  let bad = try @config.normalize_base_url("api.evermind.ai") catch {
    _ => "rejected"
  } noraise {
    v => v
  }
  inspect(bad, content="rejected")
}

///|
test "is_evermind_host and is_loopback_host classify endpoints accurately" {
  inspect(@config.is_evermind_host("https://api.evermind.ai"), content="true")
  inspect(@config.is_evermind_host("https://evermind.ai"), content="true")
  inspect(
    @config.is_evermind_host("https://api.evermind.ai.evil.example"),
    content="false",
  )
  inspect(@config.is_evermind_host("http://127.0.0.1:8000"), content="false")
  inspect(@config.is_loopback_host("http://127.0.0.1:8000"), content="true")
  inspect(@config.is_loopback_host("http://localhost:8000"), content="true")
  inspect(@config.is_loopback_host("https://api.evermind.ai"), content="false")
}

///|
test "valid_id enforces path-safe EverOS charset and length" {
  inspect(@config.valid_id("alice@example.com"), content="true")
  inspect(@config.valid_id("default-user"), content="true")
  inspect(@config.valid_id("team_proj+1.0"), content="true")
  inspect(@config.valid_id("."), content="false")
  inspect(@config.valid_id(".."), content="false")
  inspect(@config.valid_id("../etc"), content="false")
  inspect(@config.valid_id("a/b"), content="false")
  inspect(@config.valid_id(""), content="false")
}
