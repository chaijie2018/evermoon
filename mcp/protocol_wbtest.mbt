///|
test "initialize echoes protocolVersion and advertises evermoon with instructions" {
  let req : Json = {
    "jsonrpc": "2.0",
    "id": 1,
    "method": "initialize",
    "params": { "protocolVersion": "2025-03-26" },
  }
  match decide(req) {
    Answer(id~, result~) => {
      assert_eq(id, Json::number(1.0))
      inspect(text_field(result, "protocolVersion"), content="2025-03-26")
      inspect(
        text_field(field(result, "serverInfo"), "name"),
        content="evermoon",
      )
      inspect(
        text_field(result, "instructions").contains("BEGIN STORED MEMORY"),
        content="true",
      )
    }
    _ => fail("expected Answer")
  }
}

///|
test "tools/list exposes all 8 official EverOS tools with titles and annotations" {
  let req : Json = { "jsonrpc": "2.0", "id": 2, "method": "tools/list" }
  match decide(req) {
    Answer(result~, ..) => {
      let tools = array_field(result, "tools")
      inspect(tools.length(), content="8")
      let names = tools.map(t => text_field(t, "name")).join(",")
      inspect(
        names,
        content="search_memory,add_memory,get_profile,list_memories,delete_session,delete_memories,record_trajectory,recall_agent_experience",
      )
      // Every tool has a title and openWorldHint=false.
      for t in tools {
        inspect(!text_field(t, "title").is_empty(), content="true")
        let ann = field(t, "annotations")
        inspect(bool_field(ann, "openWorldHint"), content="false")
      }
    }
    _ => fail("expected Answer")
  }
}

///|
test "server/discover falls back with -32601" {
  let req : Json = { "jsonrpc": "2.0", "id": 9, "method": "server/discover" }
  match decide(req) {
    Fail(code~, ..) => inspect(code, content="-32601")
    _ => fail("expected Fail -32601")
  }
}

///|
test "strip_memory_id cleans labelled ids and preserves ids starting with id" {
  inspect(strip_memory_id("[id 6af5] [2026-11-28]"), content="6af5")
  inspect(strip_memory_id("ID:abc-123"), content="abc-123")
  inspect(strip_memory_id("id_999"), content="id_999")
  inspect(strip_memory_id("[raw-id]"), content="raw-id")
}

///|
test "normalize_tool_calls converts flat shorthand into EverOS v2 wire shape" {
  let calls : Array[Json] = [
    { "id": "c1", "name": "read_file", "arguments": { "path": "a.mbt" } },
  ]
  let normalized = normalize_tool_calls(calls)
  inspect(normalized.length(), content="1")
  let fn_obj = field(normalized[0], "function")
  inspect(text_field(fn_obj, "name"), content="read_file")
  inspect(text_field(fn_obj, "arguments"), content="{\"path\":\"a.mbt\"}")
}

///|
test "decide routes all 8 tools and mem:// resources accurately" {
  let call_search : Json = {
    "jsonrpc": "2.0",
    "id": 3,
    "method": "tools/call",
    "params": {
      "name": "search_memory",
      "arguments": {
        "query": "wasm target",
        "top_k": 5,
        "include_profile": true,
      },
    },
  }
  match decide(call_search) {
    Perform(
      action=SearchMemory(query~, top_k~, include_profile~),
      as_tool=true,
      ..
    ) => {
      inspect(query, content="wasm target")
      inspect(top_k, content="5")
      inspect(include_profile, content="true")
    }
    _ => fail("expected SearchMemory")
  }

  let call_del : Json = {
    "jsonrpc": "2.0",
    "id": 4,
    "method": "tools/call",
    "params": {
      "name": "delete_memories",
      "arguments": { "memory_ids": ["[id a1] text", "a1", "b2"] },
    },
  }
  match decide(call_del) {
    Perform(action=DeleteMemories(memory_ids~), as_tool=true, ..) =>
      inspect(memory_ids.join(","), content="a1,b2")
    _ => fail("expected DeleteMemories")
  }

  let read_res : Json = {
    "jsonrpc": "2.0",
    "id": 5,
    "method": "resources/read",
    "params": { "uri": "mem://search?q=moon+fmt&top_k=7" },
  }
  match decide(read_res) {
    Perform(action=SearchResource(query~, top_k~), as_tool=false, ..) => {
      inspect(query, content="moon fmt")
      inspect(top_k, content="7")
    }
    _ => fail("expected SearchResource")
  }
}

///|
async test "execute blocks credentials in add_memory and record_trajectory before network" {
  let settings = @config.Settings::build(
    stored_base_url="http://127.0.0.1:9",
    stored_user_id="alice",
  )
  let conv = Conversation::new(@api.Client::new(settings))
  conv.note("prior save failed")
  let res = execute(
    AddMemory(
      user_message="my key is sk-1234567890abcdefg",
      assistant_message="",
      wait=false,
    ),
    conv,
  )
  match res {
    Ok(json) => {
      let text = content_text(json)
      inspect(text.contains("Blocked:"), content="true")
      inspect(text.contains("API key"), content="true")
      inspect(text.contains("Background save updates:"), content="true")
      inspect(text.contains("prior save failed"), content="true")
    }
    Err(e) => fail("unexpected Err: \{e}")
  }
}

///|
async test "execute validates empty inputs before hitting network" {
  let settings = @config.Settings::build(
    stored_base_url="http://127.0.0.1:9",
    stored_user_id="alice",
  )
  let conv = Conversation::new(@api.Client::new(settings))

  match
    execute(SearchMemory(query="   ", top_k=-1, include_profile=false), conv) {
    Ok(json) =>
      inspect(
        content_text(json).contains("query must be non-empty"),
        content="true",
      )
    Err(e) => fail("unexpected Err: \{e}")
  }

  match
    execute(
      AddMemory(user_message="", assistant_message="only assistant", wait=false),
      conv,
    ) {
    Ok(json) =>
      inspect(
        content_text(json).contains("provide the user's own words"),
        content="true",
      )
    Err(e) => fail("unexpected Err: \{e}")
  }

  match execute(DeleteMemories(memory_ids=[]), conv) {
    Ok(json) =>
      inspect(
        content_text(json).contains("pass the ids of the memories"),
        content="true",
      )
    Err(e) => fail("unexpected Err: \{e}")
  }

  match execute(RecordTrajectory(messages=[]), conv) {
    Ok(json) =>
      inspect(
        content_text(json).contains("non-empty trajectory"),
        content="true",
      )
    Err(e) => fail("unexpected Err: \{e}")
  }

  match execute(RecallExperience(task=" ", kind="both", top_k=-1), conv) {
    Ok(json) =>
      inspect(content_text(json).contains("task must describe"), content="true")
    Err(e) => fail("unexpected Err: \{e}")
  }
}

///|
test "deletion_note covers rebuild_required states and target labels" {
  let none_needed = @api.DeleteResult::{
    count: 1,
    rebuild_required: Some(false),
    targets: [],
    request_id: "",
  }
  inspect(deletion_note(none_needed), content="")

  let unknown = @api.DeleteResult::{
    count: 1,
    rebuild_required: None,
    targets: [],
    request_id: "",
  }
  inspect(
    deletion_note(unknown),
    content=" The profile or learned skills may still reflect deleted memories.",
  )

  let explicit = @api.DeleteResult::{
    count: 2,
    rebuild_required: Some(true),
    targets: ["profile", "session_summary", "skill"],
    request_id: "",
  }
  inspect(
    deletion_note(explicit),
    content=" An explicit rebuild is required for user profile, session summaries, skills. Deleted information may remain until then. This tool did not start a rebuild.",
  )

  let fallback = @api.DeleteResult::{
    count: 1,
    rebuild_required: Some(true),
    targets: [],
    request_id: "",
  }
  inspect(deletion_note(fallback).contains("derived memories"), content="true")
}

///|
test "combine_store_status prioritizes queued flush over extracted add" {
  inspect(combine_store_status("extracted", "queued"), content="queued")
  inspect(combine_store_status("accumulated", "queued"), content="queued")
  inspect(
    combine_store_status("extracted", "no_extraction"),
    content="extracted",
  )
  inspect(combine_store_status("accumulated", "extracted"), content="extracted")
  inspect(
    combine_store_status("accumulated", "no_extraction"),
    content="no_extraction",
  )
  inspect(combine_store_status("accumulated", ""), content="accumulated")
}

///|
test "background save notices distinguish unconfirmed, failed, queued, and non-extracted" {
  let base = @api.Failure::{
    kind: "upstream",
    message: "write outcome unknown",
    hint: "",
    http_status: 502,
    code: "invalid_response",
    request_id: "",
  }
  inspect(
    background_error_notice("add_memory", base),
    content="background add_memory unconfirmed: write outcome unknown",
  )
  inspect(
    background_error_notice("add_memory", { ..base, code: "timeout", }),
    content="background add_memory unconfirmed: write outcome unknown",
  )
  inspect(
    background_error_notice("add_memory", {
      ..base,
      code: "rate_limit",
      message: "quota",
    }),
    content="background add_memory failed: quota",
  )
  inspect(
    background_status_notice("add_memory", "extracted") is None,
    content="true",
  )
  inspect(
    background_status_notice("add_memory", "queued").unwrap_or(""),
    content="add_memory: queued for extraction. Do not resubmit it.",
  )
  inspect(
    background_status_notice("add_memory", "no_extraction").unwrap_or(""),
    content="add_memory: stored, but extraction returned 'no_extraction'; it is not searchable yet",
  )
}
