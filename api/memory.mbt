// The six EverOS Memory API v2 endpoints:
//   POST /api/v2/memory/add
//   POST /api/v2/memory/flush
//   POST /api/v2/memory/search
//   POST /api/v2/memory/get
//   POST /api/v2/memory/delete
//   POST /api/v2/memory/delete_by_ids
//
// Wire contract matches `EverMind-AI/EverOS-MCP/src/everos_mcp/client.py`.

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
  self.request("/api/v2/memory/add", Json::object(payload), write=true)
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
  self.request("/api/v2/memory/flush", Json::object(payload), write=true)
}

///|
/// `POST /api/v2/memory/search` — search user memories (`agent=false`) or
/// distilled agent experience (`agent=true`).
pub async fn Client::search(
  self : Client,
  query~ : String,
  top_k~ : Int32 = TopKDefault,
  method_~ : String = "hybrid",
  include_profile~ : Bool = false,
  agent~ : Bool = false,
) -> SearchResult raise ApiError {
  let payload : Map[String, Json] = Map([])
  put_scope(payload, self.settings)
  put_owner(payload, self.settings, agent)
  payload["query"] = Json(clamp_query(query))
  payload["method"] = Json(method_)
  payload["top_k"] = Json(normalize_top_k(top_k))
  payload["include_profile"] = Json(include_profile)
  let (data, request_id) = self.request(
    "/api/v2/memory/search",
    Json::object(payload),
    write=false,
  )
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
/// this session's trajectories. Returns `(count, request_id)`.
pub async fn Client::delete_session(
  self : Client,
  session_id~ : String,
  owner~ : Bool = true,
) -> (Int32, String) raise ApiError {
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
  (int_field(data, "count"), request_id)
}

///|
/// `POST /api/v2/memory/delete_by_ids` — delete specific episodes by id, scoped
/// to this user/app/project. Returns `(deleted_count, request_id)`.
pub async fn Client::delete_by_ids(
  self : Client,
  memory_ids : Array[String],
) -> (Int32, String) raise ApiError {
  let payload : Map[String, Json] = Map([])
  put_scope(payload, self.settings)
  payload["memory_type"] = Json("episode")
  payload["memory_ids"] = Json::array(memory_ids.map(id => Json(id)))
  payload["user_id"] = Json(self.settings.user_id)
  let (data, request_id) = self.request(
    "/api/v2/memory/delete_by_ids",
    Json::object(payload),
    write=true,
  )
  (int_field(data, "deleted"), request_id)
}
