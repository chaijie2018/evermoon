///|
test "validate_flush_data normalizes Cloud queued flag and rejects invalid statuses" {
  let normalized = validate_flush_data({
    "status": "no_extraction",
    "queued": true,
  })
  inspect(string_field(normalized, "status"), content="queued")

  let plain = validate_flush_data({ "status": "extracted", "queued": false })
  inspect(string_field(plain, "status"), content="extracted")

  let bad_flag = try
    validate_flush_data({ "status": "no_extraction", "queued": "yes" })
  catch {
    ApiError(f) => f.code
  } noraise {
    _ => "unexpected_ok"
  }
  inspect(bad_flag, content="invalid_response")

  let bad_status = try validate_flush_data({ "status": "mystery" }) catch {
    ApiError(f) => f.code
  } noraise {
    _ => "unexpected_ok"
  }
  inspect(bad_status, content="invalid_response")
}

///|
test "parse_delete_result validates count bounds and extracts rebuild metadata" {
  let ok = parse_delete_result(
    {
      "success": true,
      "deleted": 2,
      "rebuild_required": true,
      "targets": ["profile", "skill"],
    },
    "deleted",
    "req-9",
    limit=3,
  )
  inspect(ok.count, content="2")
  inspect(ok.rebuild_required == Some(true), content="true")
  inspect(ok.targets.join(","), content="profile,skill")

  let failed_flag = try
    parse_delete_result({ "success": false, "count": 0 }, "count", "req-10")
  catch {
    ApiError(f) => f.code
  } noraise {
    _ => "unexpected_ok"
  }
  inspect(failed_flag, content="invalid_response")

  let over_limit = try
    parse_delete_result({ "deleted": 5 }, "deleted", "req-11", limit=2)
  catch {
    ApiError(f) => f.code
  } noraise {
    _ => "unexpected_ok"
  }
  inspect(over_limit, content="invalid_response")

  let negative = try
    parse_delete_result({ "count": -1 }, "count", "req-12")
  catch {
    ApiError(f) => f.code
  } noraise {
    _ => "unexpected_ok"
  }
  inspect(negative, content="invalid_response")
}

///|
test "should_fallback_agent_search retries only on legacy agent_memory_type rejection" {
  let matching = Failure::{
    kind: "invalid_args",
    message: "unknown field: agent_memory_type",
    hint: "",
    http_status: 400,
    code: "INVALID_INPUT",
    request_id: "",
  }
  inspect(should_fallback_agent_search(matching), content="true")

  let cloud_matching = Failure::{ ..matching, code: "invalid_argument", }
  inspect(should_fallback_agent_search(cloud_matching), content="true")

  let other_field = Failure::{ ..matching, message: "invalid top_k", }
  inspect(should_fallback_agent_search(other_field), content="false")

  let other_code = Failure::{ ..matching, code: "rate_limit", }
  inspect(should_fallback_agent_search(other_code), content="false")
}
