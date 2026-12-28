// The six EverOS Memory API v2 endpoints:
//   POST /api/v2/memory/add
//   POST /api/v2/memory/flush
//   POST /api/v2/memory/search
//   POST /api/v2/memory/get
//   POST /api/v2/memory/delete
//   POST /api/v2/memory/delete_by_ids
//
// Wire contract matches `EverMind-AI/EverOS/plugins/mcp/src/everos_mcp/client.py`.

///|
/// Maximum query characters sent to `/api/v2/memory/search`.
pub const QueryMaxChars : Int32 = 1024

///|
/// Default `top_k`: `-1` lets EverOS choose how many results to return.
pub const TopKDefault : Int32 = -1

///|
/// Upper bound on explicit `top_k` values (1..=100).
pub const TopKMax : Int32 = 100

///|
/// EverOS `/api/v2/memory/add` per-request message cap.
pub const MaxTrajectoryMessages : Int32 = 500

///|
/// EverOS `/api/v2/memory/delete_by_ids` per-request id cap.
pub const MaxDeleteIds : Int32 = 50

///|
/// First self-hosted EverOS release with delete endpoints.
pub const MinDeleteVersion : String = "1.6.0"

///|
/// Decoded response from `POST /api/v2/memory/search`.
pub(all) struct SearchResult {
  episodes : Array[Json]
  profiles : Array[Json]
  agent_cases : Array[Json]
  agent_skills : Array[Json]
  request_id : String
}

///|
/// Decoded response from `POST /api/v2/memory/get`.
pub(all) struct GetResult {
  total_count : Int32
  episodes : Array[Json]
  profiles : Array[Json]
  request_id : String
}

///|
/// Decoded response from `POST /api/v2/memory/delete` or `delete_by_ids`.
pub(all) struct DeleteResult {
  count : Int32
  rebuild_required : Bool?
  targets : Array[String]
  request_id : String
}

///|
/// Trim `text` and cap it at `QueryMaxChars`.
pub fn clamp_query(text : String) -> String {
  let trimmed = text.trim()
  if trimmed.length() > QueryMaxChars {
    trimmed[:QueryMaxChars].to_owned()
  } else {
    trimmed.to_owned()
  }
}

///|
/// EverOS search range: `-1` lets the engine choose, else clamped to `1..=100`.
pub fn normalize_top_k(value : Int32) -> Int32 {
  if value == -1 {
    -1
  } else if value < 1 {
    1
  } else if value > TopKMax {
    TopKMax
  } else {
    value
  }
}

///|
/// Read `name` of `arguments` as a `top_k`, defaulting to `-1` when absent.
pub fn top_k_field(arguments : Json, name : String) -> Int32 {
  match arguments {
    Object(fields) =>
      match fields.get(name) {
        Some(Number(value, ..)) => normalize_top_k(value.to_int())
        _ => TopKDefault
      }
    _ => TopKDefault
  }
}

///|
/// Populate `app_id` and `project_id` on `payload`.
fn put_scope(payload : Map[String, Json], settings : @config.Settings) -> Unit {
  payload["app_id"] = Json(settings.app_id)
  payload["project_id"] = Json(settings.project_id)
}

///|
/// Populate either `agent_id` (when `agent == true`) or `user_id` on `payload`.
/// EverOS v2 requires exactly one owner field.
fn put_owner(
  payload : Map[String, Json],
  settings : @config.Settings,
  agent : Bool,
) -> Unit {
  if agent {
    payload["agent_id"] = Json(settings.assistant_sender_id)
  } else {
    payload["user_id"] = Json(settings.user_id)
  }
}

///|
/// Validate that `data.status` is one of the recognized write statuses.
fn check_write_status(
  data : Json,
  operation : String,
  allowed : Array[String],
) -> Unit raise ApiError {
  let status = string_field(data, "status")
  if !allowed.contains(status) {
    raise ApiError(
      write_unconfirmed_failure(
        "EverOS did not confirm the \{operation} status. The write outcome is unknown. Please do not retry before checking it.",
      ),
    )
  }
}

///|
/// Validate `flush` status and normalize Cloud's `queued: true` flag onto
/// `status = "queued"` so callers handle Cloud and self-hosted uniformly.
fn validate_flush_data(data : Json) -> Json raise ApiError {
  check_write_status(data, "flush", ["extracted", "no_extraction", "queued"])
  match data {
    Object(fields) =>
      match fields.get("queued") {
        None | Some(Null) | Some(False) => data
        Some(True) => {
          let copy = fields.copy()
          copy["status"] = Json("queued")
          Json::object(copy)
        }
        Some(_) =>
          raise ApiError(
            write_unconfirmed_failure(
              "Invalid flush queue flag. The write outcome is unknown. Please do not retry before checking it.",
            ),
          )
      }
    _ =>
      raise ApiError(
        write_unconfirmed_failure(
          "EverOS did not confirm the flush status. The write outcome is unknown. Please do not retry before checking it.",
        ),
      )
  }
}

///|
/// Validate a delete response (`success`, non-negative integer count, optional
/// upper bound) and extract `rebuild_required` / `targets` metadata.
fn parse_delete_result(
  data : Json,
  field : String,
  request_id : String,
  limit? : Int32,
) -> DeleteResult raise ApiError {
  let unconfirmed = "EverOS did not confirm the deletion. Please do not retry before checking it."
  guard data is Object(fields) else {
    raise ApiError(write_unconfirmed_failure(unconfirmed))
  }
  match fields.get("success") {
    None | Some(True) => ()
    Some(_) => raise ApiError(write_unconfirmed_failure(unconfirmed))
  }
  let count : Int32 = match fields.get(field) {
    Some(Number(n, ..)) => {
      let as_int = n.to_int()
      if n < 0.0 || as_int.to_double() != n {
        raise ApiError(write_unconfirmed_failure(unconfirmed))
      }
      match limit {
        Some(max_count) if as_int > max_count =>
          raise ApiError(write_unconfirmed_failure(unconfirmed))
        _ => as_int
      }
    }
    _ => raise ApiError(write_unconfirmed_failure(unconfirmed))
  }
  let rebuild_required : Bool? = match fields.get("rebuild_required") {
    Some(True) => Some(true)
    Some(False) => Some(false)
    _ => None
  }
  let targets : Array[String] = []
  for item in array_field(data, "targets") {
    if item is String(s) {
      targets.push(s)
    }
  }
  { count, rebuild_required, targets, request_id, }
}

///|
/// `POST /api/v2/memory/add` — append messages to a session buffer.
/// When `sync == true`, sends `async_mode: false` so the buffer write lands
/// before an immediate `flush`.
pub async fn Client::add(
  self : Client,
  messages : Array[Json],
  session_id~ : String,
  sync~ : Bool = false,
) -> (Json, String) raise ApiError {
  let payload : Map[String, Json] = Map([])
  put_scope(payload, self.settings)
  payload["session_id"] = Json(session_id)
  payload["messages"] = Json::array(messages)
  if sync {
    payload["async_mode"] = Json(false)
  }
  let (data, request_id) = self.request(
    "/api/v2/memory/add",
    Json::object(payload),
    write=true,
  )
  check_write_status(data, "add", ["accumulated", "extracted", "queued"])
  (data, request_id)
}

///|
/// `POST /api/v2/memory/flush` — close the session buffer and run extraction.
pub async fn Client::flush(
  self : Client,
  session_id~ : String,
) -> (Json, String) raise ApiError {
  let payload : Map[String, Json] = Map([])
  put_scope(payload, self.settings)
  payload["session_id"] = Json(session_id)
  let (data, request_id) = self.request(
    "/api/v2/memory/flush",
    Json::object(payload),
    write=true,
  )
  (validate_flush_data(data), request_id)
}

///|
fn should_fallback_agent_search(failure : Failure) -> Bool {
  let invalid_input = failure.code == "INVALID_INPUT" ||
    failure.code == "invalid_argument"
  invalid_input && failure.message.contains("agent_memory_type")
}

///|
/// `POST /api/v2/memory/search` — search user memories (`agent=false`) or
/// distilled agent experience (`agent=true`). When `agent=true` and
/// `agent_kind` is `"case"` or `"skill"`, sends `agent_memory_type` and falls
/// back to the unscoped payload if an older v2 server rejects that field.
pub async fn Client::search(
  self : Client,
  query~ : String,
  top_k~ : Int32 = TopKDefault,
  method_~ : String = "hybrid",
  include_profile~ : Bool = false,
  agent~ : Bool = false,
  agent_kind~ : String = "both",
) -> SearchResult raise ApiError {
  let payload : Map[String, Json] = Map([])
  put_scope(payload, self.settings)
  put_owner(payload, self.settings, agent)
  payload["query"] = Json(clamp_query(query))
  payload["method"] = Json(method_)
  payload["top_k"] = Json(normalize_top_k(top_k))
  payload["include_profile"] = Json(include_profile)
  let (data, request_id) = if agent && agent_kind != "both" {
    let scoped = payload.copy()
    scoped["agent_memory_type"] = Json("agent_\{agent_kind}")
    self.request("/api/v2/memory/search", Json::object(scoped), write=false) catch {
      ApiError(failure) =>
        if should_fallback_agent_search(failure) {
          self.request(
            "/api/v2/memory/search",
            Json::object(payload),
            write=false,
          )
        } else {
          raise ApiError(failure)
        }
    }
  } else {
    self.request("/api/v2/memory/search", Json::object(payload), write=false)
  }
  {
    episodes: array_field(data, "episodes"),
    profiles: array_field(data, "profiles"),
    agent_cases: array_field(data, "agent_cases"),
    agent_skills: array_field(data, "agent_skills"),
    request_id,
  }
}

///|
/// `POST /api/v2/memory/get` — list episodes or profiles chronologically.
pub async fn Client::get(
  self : Client,
  memory_type~ : String,
  page~ : Int32 = 1,
  page_size~ : Int32 = 20,
  agent~ : Bool = false,
) -> GetResult raise ApiError {
  let safe_page = if page < 1 { 1 } else { page }
  let safe_size = if page_size < 1 {
    1
  } else if page_size > 100 {
    100
  } else {
    page_size
  }
  let payload : Map[String, Json] = Map([])
  put_scope(payload, self.settings)
  put_owner(payload, self.settings, agent)
  payload["memory_type"] = Json(memory_type)
  payload["page"] = Json(safe_page)
  payload["page_size"] = Json(safe_size)
  let (data, request_id) = self.request(
    "/api/v2/memory/get",
    Json::object(payload),
    write=false,
  )
  {
    total_count: int_field(data, "total_count"),
    episodes: array_field(data, "episodes"),
    profiles: array_field(data, "profiles"),
    request_id,
  }
}

///|
/// `POST /api/v2/memory/delete` — delete everything stored under `session_id`.
/// With `owner=false`, covers both user memories and agent cases distilled from
/// this session's trajectories.
pub async fn Client::delete_session(
  self : Client,
  session_id~ : String,
  owner~ : Bool = true,
) -> DeleteResult raise ApiError {
  let payload : Map[String, Json] = Map([])
  put_scope(payload, self.settings)
  payload["session_id"] = Json(session_id)
  if owner {
    put_owner(payload, self.settings, false)
  }
  let (data, request_id) = self.request(
    "/api/v2/memory/delete",
    Json::object(payload),
    write=true,
  )
  parse_delete_result(data, "count", request_id)
}

///|
/// `POST /api/v2/memory/delete_by_ids` — delete specific episodes by id, scoped
/// to this user/app/project.
pub async fn Client::delete_by_ids(
  self : Client,
  memory_ids : Array[String],
) -> DeleteResult raise ApiError {
  let payload : Map[String, Json] = Map([])
  put_scope(payload, self.settings)
  payload["memory_type"] = Json("episode")
  payload["memory_ids"] = Json::array(memory_ids.map(id => Json(id)))
  payload["user_id"] = Json(self.settings.user_id)
  let unique : Map[String, Bool] = Map([])
  for id in memory_ids {
    unique[id] = true
  }
  let (data, request_id) = self.request(
    "/api/v2/memory/delete_by_ids",
    Json::object(payload),
    write=true,
  )
  parse_delete_result(data, "deleted", request_id, limit=unique.length())
}
