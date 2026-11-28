///|
test "decode_envelope parses EverOS v2 success and error envelopes" {
  let ok = @api.decode_envelope(
    "{\"request_id\":\"req-1\",\"data\":{\"status\":\"extracted\"}}", 200,
  )
  inspect(ok.is_ok(), content="true")
  inspect(ok.request_id, content="req-1")
  inspect(@api.string_field(ok.data, "status"), content="extracted")

  let err = @api.decode_envelope(
    "{\"request_id\":\"req-2\",\"error\":{\"code\":\"quota_exceeded\",\"message\":\"MCU exhausted\"}}",
    429,
  )
  inspect(err.is_ok(), content="false")
  inspect(err.error_code, content="quota_exceeded")
  let f = @api.failure_of({ http_status: 429, envelope: err, })
  inspect(f.kind, content="rate_limit")
  inspect(f.message.contains("MCU"), content="true")
  inspect(f.message.contains("do not retry"), content="true")
}

///|
test "decode_envelope rejects non-JSON 200 HTML and maps bare 404/405 for route detection" {
  let non_json_200 = try
    @api.decode_envelope("<html>maintenance</html>", 200)
  catch {
    @api.ApiError(f) => f.kind
  } noraise {
    _ => "unexpected_ok"
  }
  inspect(non_json_200, content="upstream")

  let bare_404 = @api.decode_envelope("Not Found", 404)
  inspect(bare_404.is_ok(), content="false")
  inspect(bare_404.error_code, content="404")
}

///|
test "normalize_top_k and clamp_query enforce EverOS v2 bounds" {
  inspect(@api.normalize_top_k(-1), content="-1")
  inspect(@api.normalize_top_k(0), content="1")
  inspect(@api.normalize_top_k(5), content="5")
  inspect(@api.normalize_top_k(500), content="100")
  inspect(@api.clamp_query("  hello world  "), content="hello world")
}
