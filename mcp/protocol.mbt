// Pure JSON-RPC / MCP method dispatcher: takes one decoded JSON message and
// returns a `Decision` without performing any IO.

///|
/// Backend work with arguments already normalized.
pub(all) enum Action {
  /// `search_memory`
  SearchMemory(query~ : String, top_k~ : Int32, include_profile~ : Bool)
  /// `add_memory`
  AddMemory(user_message~ : String, assistant_message~ : String, wait~ : Bool)
  /// `get_profile`
  GetProfile
  /// `list_memories`
  ListMemories(memory_type~ : String, page~ : Int32, page_size~ : Int32)
  /// `delete_session`
  DeleteSession
  /// `delete_memories`
  DeleteMemories(memory_ids~ : Array[String])
  /// `record_trajectory`
  RecordTrajectory(messages~ : Array[Json])
  /// `recall_agent_experience`
  RecallExperience(task~ : String, kind~ : String, top_k~ : Int32)
  /// `mem://profile` resource
  ProfileResource
  /// `mem://search?…` resource
  SearchResource(query~ : String, top_k~ : Int32)
}

///|
/// What to do with one JSON-RPC message.
pub(all) enum Decision {
  Nothing
  Answer(id~ : Json, result~ : Json)
  Fail(id~ : Json, code~ : Int32, message~ : String)
  Perform(id~ : Json, action~ : Action, as_tool~ : Bool)
}

///|
/// JSON-RPC error code for an unknown method (`-32601`).
pub const CodeMethodNotFound : Int32 = -32601

///|
/// JSON-RPC error code for invalid parameters (`-32602`).
pub const CodeInvalidParams : Int32 = -32602

///|
/// JSON-RPC error code for an internal server error (`-32603`).
pub const CodeInternal : Int32 = -32603

///|
/// JSON-RPC error code for invalid JSON payloads (`-32700`).
pub const CodeParseError : Int32 = -32700

///|
/// Build a successful MCP `tools/call` text content result.
pub fn tool_text(text : String) -> Json {
  { "content": Json::array([{ "type": "text", "text": Json(text) }]) }
}

///|
/// Build an MCP `tools/call` error result (`isError: true`).
pub fn tool_error(text : String) -> Json {
  {
    "content": Json::array([{ "type": "text", "text": Json(text) }]),
    "isError": true,
  }
}

///|
/// Build an MCP `resources/read` markdown content result for `uri`.
pub fn resource_text(uri : String, text : String) -> Json {
  {
    "contents": Json::array([
      { "uri": Json(uri), "mimeType": "text/markdown", "text": Json(text) },
    ]),
  }
}

///|
/// Wrap `result` in a JSON-RPC 2.0 success response envelope for `id`.
pub fn reply(id : Json, result : Json) -> Json {
  { "jsonrpc": "2.0", "id": id, "result": result }
}

///|
/// Build a JSON-RPC 2.0 error response envelope for `id`.
pub fn error_reply(id : Json, code : Int32, message : String) -> Json {
  {
    "jsonrpc": "2.0",
    "id": id,
    "error": { "code": Json(code), "message": Json(message) },
  }
}

///|
/// Build a JSON-RPC 2.0 parse error response (`-32700`) with a `null` id.
pub fn parse_error_reply(message : String) -> Json {
  error_reply(Json::null(), CodeParseError, message)
}

///|
fn initialize_result(params : Json) -> Json {
  let requested = text_field(params, "protocolVersion")
  let version = if requested.is_empty() { "2024-11-05" } else { requested }
  {
    "protocolVersion": Json(version),
    "capabilities": {
      "tools": Json::empty_object(),
      "resources": Json::empty_object(),
    },
    "serverInfo": { "name": "evermoon", "version": Json(@config.Version) },
    "instructions": Json(instructions()),
  }
}

///|
fn decide_tool_call(id : Json, params : Json) -> Decision {
  let name = text_field(params, "name")
  let arguments = match field(params, "arguments") {
    Object(_) => field(params, "arguments")
    _ => Json::empty_object()
  }
  match name {
    "" => Answer(id~, result=tool_error("tools/call requires a tool `name`"))
    "search_memory" => {
      let query = @api.clamp_query(text_field(arguments, "query"))
      let top_k = @api.top_k_field(arguments, "top_k")
      let include_profile = bool_field(arguments, "include_profile")
      Perform(
        id~,
        action=SearchMemory(query~, top_k~, include_profile~),
        as_tool=true,
      )
    }
    "add_memory" => {
      let user_message = text_field(arguments, "user_message")
      let assistant_message = text_field(arguments, "assistant_message")
      let wait = bool_field(arguments, "wait")
      Perform(
        id~,
        action=AddMemory(user_message~, assistant_message~, wait~),
        as_tool=true,
      )
    }
    "get_profile" => Perform(id~, action=GetProfile, as_tool=true)
    "list_memories" => {
      let raw_type = text_field(arguments, "memory_type")
      let memory_type = if raw_type == "profile" {
        "profile"
      } else {
        "episode"
      }
      let page = int_field_or(arguments, "page", 1)
      let page_size = int_field_or(arguments, "page_size", 20)
      Perform(
        id~,
        action=ListMemories(memory_type~, page~, page_size~),
        as_tool=true,
      )
    }
    "delete_session" => Perform(id~, action=DeleteSession, as_tool=true)
    "delete_memories" => {
      let ids = clean_memory_ids(array_field(arguments, "memory_ids"))
      Perform(id~, action=DeleteMemories(memory_ids=ids), as_tool=true)
    }
    "record_trajectory" => {
      let messages = array_field(arguments, "messages")
      Perform(id~, action=RecordTrajectory(messages~), as_tool=true)
    }
    "recall_agent_experience" => {
      let task = @api.clamp_query(text_field(arguments, "task"))
      let raw_kind = text_field(arguments, "kind")
      let kind = match raw_kind {
        "case" | "skill" | "both" => raw_kind
        _ => "both"
      }
      let top_k = @api.top_k_field(arguments, "top_k")
      Perform(id~, action=RecallExperience(task~, kind~, top_k~), as_tool=true)
    }
    other => Answer(id~, result=tool_error("unknown tool: \{other}"))
  }
}

///|
fn decide_resource_read(id : Json, params : Json) -> Decision {
  let uri = text_field(params, "uri")
  if uri == "mem://profile" {
    return Perform(id~, action=ProfileResource, as_tool=false)
  }
  match parse_search_uri(uri) {
    Some(search) =>
      if search.query.is_empty() {
        Fail(
          id~,
          code=CodeInvalidParams,
          message="mem://search requires a non-empty 'q' parameter; got URI: \{uri}",
        )
      } else {
        Perform(
          id~,
          action=SearchResource(query=search.query, top_k=search.top_k),
          as_tool=false,
        )
      }
    None =>
      Fail(
        id~,
        code=CodeInvalidParams,
        message="unknown resource uri: \{uri} (supported: mem://profile, mem://search?q=…)",
      )
  }
}

///|
/// Decide how to handle one JSON-RPC message.
pub fn decide(message : Json) -> Decision {
  let verb = text_field(message, "method")
  if verb.is_empty() || verb.has_prefix("notifications/") {
    return Nothing
  }
  let id = field(message, "id")
  let params = field(message, "params")
  match verb {
    "initialize" => Answer(id~, result=initialize_result(params))
    "ping" => Answer(id~, result=Json::empty_object())
    "tools/list" => Answer(id~, result={ "tools": Json::array(tool_schemas()) })
    "tools/call" => decide_tool_call(id, params)
    "resources/list" =>
      Answer(id~, result={ "resources": Json::array([profile_resource()]) })
    "resources/templates/list" =>
      Answer(id~, result={
        "resourceTemplates": Json::array([search_template()]),
      })
    "resources/read" => decide_resource_read(id, params)
    // Includes `server/discover`: -32601 makes stateless-aware clients fall back
    // cleanly to `initialize`.
    other =>
      Fail(id~, code=CodeMethodNotFound, message="Method not found: \{other}")
  }
}
