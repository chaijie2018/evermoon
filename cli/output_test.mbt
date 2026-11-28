///|
test "machine_format accepts text/auto/json and rejects unknown formats" {
  inspect(@cli.machine_format("text"), content="false")
  inspect(@cli.machine_format("auto"), content="false")
  inspect(@cli.machine_format("json"), content="true")
  let rejected = try {
    ignore(@cli.machine_format("yaml"))
    false
  } catch {
    _ => true
  }
  inspect(rejected, content="true")
}

///|
test "ok_envelope and error_envelope match expected JSON contract" {
  let ok = @cli.ok_envelope({ "count": 2 })
  inspect(ok.stringify(), content="{\"ok\":true,\"data\":{\"count\":2}}")

  let failure : @api.Failure = {
    kind: "auth",
    message: "invalid key",
    hint: "run auth set-key",
    http_status: 401,
    code: "UNAUTHORIZED",
    request_id: "req-1",
  }
  let err = @cli.error_envelope(failure)
  let s = err.stringify()
  inspect(s.contains("\"ok\":false"), content="true")
  inspect(s.contains("\"type\":\"auth\""), content="true")
  inspect(s.contains("\"httpStatus\":401"), content="true")
  inspect(s.contains("\"requestId\":\"req-1\""), content="true")
}

///|
test "render_failure, exit_code, and is_local handle all failure kinds" {
  let f : @api.Failure = {
    kind: "not_logged_in",
    message: "missing api key",
    hint: "set EVEROS_API_KEY",
    http_status: 0,
    code: "",
    request_id: "",
  }
  inspect(
    @cli.render_failure(f),
    content="error: missing api key\nhint: set EVEROS_API_KEY",
  )
  inspect(@cli.exit_code("invalid_args"), content="2")
  inspect(@cli.exit_code("not_logged_in"), content="3")
  inspect(@cli.exit_code("auth"), content="3")
  inspect(@cli.exit_code("network"), content="4")
  inspect(@cli.exit_code("io"), content="5")
  inspect(@cli.exit_code("cancelled"), content="130")
  inspect(@cli.exit_code("server"), content="1")
  inspect(@cli.is_local("not_logged_in"), content="true")
  inspect(@cli.is_local("network"), content="true")
  inspect(@cli.is_local("auth"), content="false")
}
