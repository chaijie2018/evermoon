// EverOS Memory API v2 wire types, response envelope decoding, and error taxonomy.
//
// Envelope contract:
//   success: {"request_id": "...", "data": {...}}
//   error:   {"request_id": "...", "error": {"code": "...", "message": "..."}}

///|
/// A structured failure shaped for both `--format json` envelopes and MCP tool
/// responses. `code` is the EverOS string error code (e.g. "SESSION_BUSY",
/// "quota_exceeded", "404", "timeout", "unavailable").
pub(all) struct Failure {
  kind : String
  message : String
  hint : String
  http_status : Int32
  code : String
  request_id : String
}

///|
/// A request that did not succeed, either at transport level or at the API layer.
pub(all) suberror ApiError {
  ApiError(Failure)
}

///|
/// Decoded EverOS v2 envelope.
pub(all) struct Envelope {
  request_id : String
  data : Json
  has_error : Bool
  error_code : String
  error_message : String
}

///|
/// Whether the envelope carried no error.
pub fn Envelope::is_ok(self : Envelope) -> Bool {
  !self.has_error
}

///|
/// One raw HTTP exchange with its decoded envelope.
pub(all) struct Exchange {
  http_status : Int32
  envelope : Envelope
}

///|
/// Read a string field of a JSON object, or `""` when absent or not a string.
pub fn string_field(json : Json, field : String) -> String {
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
/// Read an integer field of a JSON object, or `0`.
pub fn int_field(json : Json, field : String) -> Int32 {
  match json {
    Object(fields) =>
      match fields.get(field) {
        Some(Number(value, ..)) => value.to_int()
        _ => 0
      }
    _ => 0
  }
}

///|
/// Read a floating-point field of a JSON object, or `None`.
pub fn number_field(json : Json, field : String) -> Double? {
  match json {
    Object(fields) =>
      match fields.get(field) {
        Some(Number(value, ..)) => Some(value)
        _ => None
      }
    _ => None
  }
}

///|
/// Read a bool field of a JSON object, or `false`.
pub fn bool_field(json : Json, field : String) -> Bool {
  match json {
    Object(fields) =>
      match fields.get(field) {
        Some(True) => true
        _ => false
      }
    _ => false
  }
}

///|
/// Read an array field as JSON values, or `[]`.
pub fn array_field(json : Json, field : String) -> Array[Json] {
  match json {
    Object(fields) =>
      match fields.get(field) {
        Some(Array(values)) => values
        _ => []
      }
    _ => []
  }
}

///|
/// Read an object field as JSON, or `None`.
pub fn object_field(json : Json, field : String) -> Json? {
  match json {
    Object(fields) =>
      match fields.get(field) {
        Some(Object(inner)) => Some(Json::object(inner))
        _ => None
      }
    _ => None
  }
}

///|
fn unexpected_response_error(http_status : Int32, write : Bool) -> Failure {
  let base = "Unexpected EverOS response (HTTP \{http_status}). Check EVEROS_BASE_URL."
  let message = if write {
    base +
    " The write outcome is unknown. Please do not retry before checking it."
  } else {
    base
  }
  {
    kind: "upstream",
    message,
    hint: if write {
      "wait a minute and check with list_memories instead of retrying"
    } else {
      "check EVEROS_BASE_URL and that the EverOS server is healthy"
    },
    http_status,
    code: "invalid_response",
    request_id: "",
  }
}

///|
/// Decode an EverOS v2 JSON body.
///
/// Unlike a thin client that silently turns a 200 HTML maintenance page into
/// `{}`, a non-JSON or missing-`data` 2xx response raises `invalid_response`
/// immediately. On `write=true`, a non-enveloped 5xx also raises
/// `invalid_response` warning callers not to retry an unconfirmed write. A
/// non-JSON 4xx (such as a bare HTTP 404/405 from an older EverOS server)
/// becomes an error envelope with `error_code = "<http_status>"` so callers can
/// detect missing routes reliably.
pub fn decode_envelope(
  text : String,
  http_status : Int32,
  write~ : Bool = false,
) -> Envelope raise ApiError {
  let json = @json.parse(text) catch {
    _ => {
      let cut = text.length().min(300)
      let excerpt = @redact.mask(text[:cut].to_owned())
      if http_status < 400 || (write && http_status >= 500) {
        raise ApiError(unexpected_response_error(http_status, write))
      }
      return {
        request_id: "",
        data: Json::empty_object(),
        has_error: true,
        error_code: "\{http_status}",
        error_message: excerpt,
      }
    }
  }
  let request_id = string_field(json, "request_id")
  match object_field(json, "error") {
    Some(err) => {
      let code = string_field(err, "code")
      let message = string_field(err, "message")
      {
        request_id,
        data: Json::empty_object(),
        has_error: true,
        error_code: if code.is_empty() {
          "\{http_status}"
        } else {
          code
        },
        error_message: message,
      }
    }
    None =>
      if http_status < 400 {
        match object_field(json, "data") {
          Some(data) =>
            {
              request_id,
              data,
              has_error: false,
              error_code: "",
              error_message: "",
            }
          None => raise ApiError(unexpected_response_error(http_status, write))
        }
      } else if write && http_status >= 500 {
        raise ApiError(unexpected_response_error(http_status, true))
      } else {
        let fallback_msg = string_field(json, "detail")
        let msg = if fallback_msg.is_empty() {
          let cut = text.length().min(300)
          text[:cut].to_owned()
        } else {
          fallback_msg
        }
        {
          request_id,
          data: Json::empty_object(),
          has_error: true,
          error_code: "\{http_status}",
          error_message: msg,
        }
      }
  }
}

///|
/// Classify an HTTP status into the CLI `error.type` taxonomy.
pub fn classify(http_status : Int32) -> String {
  if http_status == 401 || http_status == 403 {
    "auth"
  } else if http_status == 404 || http_status == 405 {
    "not_found"
  } else if http_status == 409 {
    "conflict"
  } else if http_status == 429 {
    "rate_limit"
  } else if http_status >= 500 {
    "upstream"
  } else if http_status >= 400 {
    "invalid_args"
  } else {
    "upstream"
  }
}

///|
/// Actionable hint per failure kind.
pub fn hint_for(kind : String) -> String {
  match kind {
    "auth" =>
      "set EVEROS_API_KEY or run `evermoon auth set-key --api-key <key>`"
    "not_logged_in" =>
      "set EVEROS_API_KEY, run `evermoon auth set-key`, or point EVEROS_BASE_URL to a self-hosted EverOS server"
    "rate_limit" => "check EverOS account quota (MCU) or wait before retrying"
    "network" => "check connectivity and EVEROS_BASE_URL"
    "invalid_args" =>
      "the EverOS server rejected a field; see the message above"
    "not_found" => "the endpoint or resource does not exist"
    "conflict" => "the session is busy or the resource changed; retry shortly"
    _ => "see the message above"
  }
}

///|
/// Convert a failed HTTP exchange into a redacted, actionable `Failure`.
pub fn failure_of(exchange : Exchange) -> Failure {
  let envelope = exchange.envelope
  let http_status = exchange.http_status
  let code = if envelope.error_code.is_empty() {
    "\{http_status}"
  } else {
    envelope.error_code
  }
  let kind = if http_status >= 400 { classify(http_status) } else { "upstream" }
  let raw_message = if http_status == 429 &&
    (code == "resource_exhausted" || code == "quota_exceeded") {
    "the EverOS account's usage quota (MCU) is exhausted; writing/reading memory will keep failing until the plan is upgraded — do not retry"
  } else if http_status == 401 {
    "authentication failed: the API key is invalid or belongs to a different environment than the configured base URL"
  } else if envelope.error_message.is_empty() {
    "EverOS returned error \{code} (HTTP \{http_status})"
  } else {
    envelope.error_message
  }
  {
    kind,
    message: @redact.mask(raw_message),
    hint: hint_for(kind),
    http_status,
    code,
    request_id: envelope.request_id,
  }
}

///|
/// A transport-level failure (DNS, connection refused, TLS).
pub fn network_failure(message : String, base_url~ : String = "") -> Failure {
  let local_hint = if !base_url.is_empty() && @config.is_loopback_host(base_url) {
    " — is the local server running? Start it with `everos server start`"
  } else {
    ""
  }
  {
    kind: "network",
    message: @redact.mask(message + local_hint),
    hint: hint_for("network"),
    http_status: 0,
    code: "unavailable",
    request_id: "",
  }
}

///|
/// A write timeout: the request may already have landed on EverOS.
pub fn write_timeout_failure(base_url : String, timeout_sec : Int32) -> Failure {
  {
    kind: "network",
    message: "EverOS at \{base_url} did not answer within \{timeout_sec}s. The write outcome is unknown. Please do NOT retry before checking it.",
    hint: "wait a minute and check with list_memories instead of retrying",
    http_status: 0,
    code: "timeout",
    request_id: "",
  }
}

///|
/// An unconfirmed write or delete response where retrying could duplicate work.
fn write_unconfirmed_failure(message : String) -> Failure {
  {
    kind: "upstream",
    message: @redact.mask(message),
    hint: "wait a minute and check with list_memories instead of retrying",
    http_status: 0,
    code: "invalid_response",
    request_id: "",
  }
}
