// Thin async HTTP client for the EverOS Memory API v2 (Cloud & self-hosted).
//
// Reads answer well under a second (30s timeout); synchronous add/flush waits
// for LLM extraction server-side and can legitimately take tens of seconds
// (180s timeout). Write timeouts deliberately tell callers NOT to retry.

///|
/// Deadline for read requests (`search`, `get`).
pub const ReadTimeoutMs : Int32 = 30_000

///|
/// Deadline for write/delete requests (`add`, `flush`, `delete`, `delete_by_ids`).
pub const WriteTimeoutMs : Int32 = 180_000

///|
/// User-Agent sent on every request.
const UserAgent : String = "evermoon/0.2.2 (moonbit365)"

///|
/// Unix time in milliseconds — the timestamp unit EverOS v2 requires.
pub fn now_ms() -> Int64 {
  @env.now().reinterpret_as_int64()
}

///|
/// An EverOS API v2 client bound to one immutable `@config.Settings`.
pub(all) struct Client {
  settings : @config.Settings
  read_timeout_ms : Int32
  write_timeout_ms : Int32
}

///|
/// Construct a client from resolved EverOS settings.
pub fn Client::new(settings : @config.Settings) -> Client {
  {
    settings,
    read_timeout_ms: ReadTimeoutMs,
    write_timeout_ms: WriteTimeoutMs,
  }
}

///|
/// Override both timeouts (used by bulk session import if needed).
pub fn Client::with_write_timeout(
  self : Client,
  write_timeout_ms : Int32,
) -> Client {
  {
    settings: self.settings,
    read_timeout_ms: self.read_timeout_ms,
    write_timeout_ms,
  }
}

///|
/// The base URL this client posts to.
pub fn Client::base(self : Client) -> String {
  self.settings.base_url
}

///|
/// POST `body` to `path` (e.g. `/api/v2/memory/search`), returning `(http_status, text)`.
async fn raw_post(
  client : Client,
  path : String,
  body : Json,
  write~ : Bool,
) -> (Int32, String) raise ApiError {
  let headers : @http.Headers = {
    "Content-Type": "application/json",
    "Accept": "application/json",
    "User-Agent": UserAgent,
  }
  if !client.settings.api_key.is_empty() {
    headers["Authorization"] = "Bearer \{client.settings.api_key}"
  }
  let url = client.settings.base_url + path
  let payload = body.stringify()
  let timeout_ms = if write {
    client.write_timeout_ms
  } else {
    client.read_timeout_ms
  }
  let attempt = () => @http.post_text(url, payload, headers~)
  let outcome = @async.with_timeout_opt(timeout_ms, attempt) catch {
    error =>
      raise ApiError(
        network_failure(
          "could not reach EverOS at \{client.settings.base_url}: \{error}",
          base_url=client.settings.base_url,
        ),
      )
  }
  match outcome {
    Some((response, body_text)) => {
      let text = body_text.text() catch {
        error =>
          if write {
            raise ApiError(
              write_unconfirmed_failure(
                "EverOS lost the response to a write. The outcome is unknown; please do not retry before checking it.",
              ),
            )
          } else {
            raise ApiError(
              network_failure(
                "could not read EverOS response from \{client.settings.base_url}: \{error}",
                base_url=client.settings.base_url,
              ),
            )
          }
      }
      (response.code, text)
    }
    None =>
      if write {
        raise ApiError(
          write_timeout_failure(client.settings.base_url, timeout_ms / 1000),
        )
      } else {
        raise ApiError(
          network_failure(
            "EverOS at \{client.settings.base_url} timed out after \{timeout_ms / 1000}s",
            base_url=client.settings.base_url,
          ),
        )
      }
  }
}

///|
/// One raw exchange, decoded without raising on API-level 4xx/5xx responses.
pub async fn Client::attempt(
  self : Client,
  path : String,
  body : Json,
  write~ : Bool = false,
) -> Exchange raise ApiError {
  let (http_status, text) = raw_post(self, path, body, write~)
  let envelope = decode_envelope(text, http_status, write~)
  { http_status, envelope, }
}

///|
/// One exchange that must succeed: returns `envelope.data` or raises `ApiError`.
pub async fn Client::request(
  self : Client,
  path : String,
  body : Json,
  write~ : Bool = false,
) -> (Json, String) raise ApiError {
  let exchange = self.attempt(path, body, write~)
  if exchange.http_status >= 400 || !exchange.envelope.is_ok() {
    raise ApiError(failure_of(exchange))
  }
  (exchange.envelope.data, exchange.envelope.request_id)
}
