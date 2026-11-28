///|
test "mask redacts sk-, emk_, evt_, and Bearer tokens while sparing short/prose forms" {
  let sk = "sk-" + "abc1234567890xyz999"
  inspect(@redact.mask("key=" + sk), content="key=sk-abc12_REDACTED")
  inspect(@redact.mask("emk_507dabcdef123456"), content="emk_507d_REDACTED")
  inspect(@redact.mask("evt_1234567890abcdef"), content="evt_1234_REDACTED")
  // Short prefixes and CSS names pass through untouched.
  inspect(
    @redact.mask("sk-loading-spinner-wrapper evt_id emk_507d"),
    content="sk-loading-spinner-wrapper evt_id emk_507d",
  )
  // Bearer header masked.
  inspect(
    @redact.mask("Authorization: Bearer abcdefghij1234567890klmn"),
    content="Authorization: Bearer abcdef_REDACTED",
  )
}

///|
test "find_secret catches all 11 high-confidence credential classes" {
  assert_eq(
    @redact.find_secret("use sk-1234567890abcdefg here"),
    Some("API key"),
  )
  assert_eq(@redact.find_secret("sk-loading-spinner-wrapper"), None)
  assert_eq(
    @redact.find_secret("key sk_live_1234567890abcdef"),
    Some("Stripe key"),
  )
  assert_eq(
    @redact.find_secret("aws AKIAIOSFODNN7EXAMPLE"),
    Some("AWS access key"),
  )
  assert_eq(
    @redact.find_secret("ghp_1234567890abcdefghij"),
    Some("GitHub token"),
  )
  assert_eq(@redact.find_secret("xoxb-1234567890-abcdef"), Some("Slack token"))
  assert_eq(
    @redact.find_secret("AIzaSyDaGmWKa4JsXZ-HjGw7ISLn_3namBGqeQE"),
    Some("Google API key"),
  )
  assert_eq(
    @redact.find_secret("-----BEGIN RSA PRIVATE KEY-----"),
    Some("private key"),
  )
  assert_eq(
    @redact.find_secret(
      "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3In0.SflKxwRJSMeKKF2QT4fwpMeJf36POk6yJV_adQssw5c",
    ),
    Some("JWT"),
  )
  assert_eq(
    @redact.find_secret("Bearer abcdefghij1234567890"),
    Some("bearer token"),
  )
  assert_eq(
    @redact.find_secret("postgres://admin:s3cr3tPass@db.internal:5432/app"),
    Some("URL with embedded password"),
  )
  assert_eq(@redact.find_secret("http://localhost:5173/@vite/client"), None)
  assert_eq(
    @redact.find_secret("password=hunter2x99"),
    Some("secret assignment"),
  )
  // References and env vars must pass so users can store references.
  assert_eq(@redact.find_secret("password: the one in 1Password"), None)
  assert_eq(
    @redact.find_secret("password=$DB_PASSWORD secret_name=prod-db-12345"),
    None,
  )
}

///|
test "find_secret_in catches nested JSON object assignments and tool-call args" {
  let payload : Json = {
    "role": "assistant",
    "tool_calls": [
      { "id": "c1", "name": "http", "arguments": { "api_key": "abc12345def" } },
    ],
  }
  assert_eq(@redact.find_secret_in(payload), Some("secret assignment"))
  let safe : Json = {
    "role": "user",
    "content": "I prefer concise Chinese replies.",
  }
  assert_eq(@redact.find_secret_in(safe), None)
}
