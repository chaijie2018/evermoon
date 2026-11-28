// `everos-seekmoon mcp serve` & `mcp test`.

///|
async fn mcp_command(m : @argparse.Matches) -> Int32 {
  guard m.subcommand is Some((name, selected)) else {
    usage("`mcp` needs a subcommand: serve or test")
  }
  match name {
    "serve" => mcp_serve(selected)
    "test" => mcp_test(selected)
    _ => usage("unknown mcp subcommand: \{name}")
  }
}

///|
async fn mcp_serve(selected : @argparse.Matches) -> Int32 {
  let client = ready_client(selected)
  if client.settings.user_id == @config.DefaultUserId {
    write_stderr(
      "everos-seekmoon: storing memories as user '\{client.settings.user_id}' (set EVEROS_USER_ID to separate people under one key)\n",
    )
  }
  @mcp.serve(client)
  0
}

///|
async fn mcp_test(selected : @argparse.Matches) -> Int32 {
  let machine = machine_of(selected)
  let client = ready_client(selected)
  let conv = @mcp.Conversation::new(client)
  let initialize : Json = {
    "jsonrpc": "2.0",
    "id": 1,
    "method": "initialize",
    "params": { "protocolVersion": "2024-11-05" },
  }
  let tools : Json = { "jsonrpc": "2.0", "id": 2, "method": "tools/list" }
  let resources : Json = {
    "jsonrpc": "2.0",
    "id": 3,
    "method": "resources/list",
  }
  let profile_request : Json = {
    "jsonrpc": "2.0",
    "id": 4,
    "method": "resources/read",
    "params": { "uri": "mem://profile" },
  }
  let recalled = match @mcp.execute(@mcp.Action::GetProfile, conv) {
    Ok(result) => result
    Err(message) =>
      return fail_with_generic("EverOS refused the profile read: \{message}")
  }
  let preview = @mcp.content_text(recalled)
  let cut = preview.length().min(400)
  let names = @mcp.tool_names()
  let text = StringBuilder()
  text.write_string("everos-seekmoon mcp test\n")
  text.write_string("  base-url      \{client.base()}\n")
  text.write_string(
    "  initialize    → \{@mcp.describe_decision(initialize)}\n",
  )
  text.write_string(
    "  tools/list    → \{@mcp.describe_decision(tools)}  (\{names.join(", ")})\n",
  )
  text.write_string(
    "  resources/list→ \{@mcp.describe_decision(resources)}\n",
  )
  text.write_string(
    "  resources/read→ \{@mcp.describe_decision(profile_request)}\n",
  )
  text.write_string(
    "  get_profile   → \{if preview.is_empty() { "empty" } else { "\{preview.length()} chars" }}\n",
  )
  if !preview.is_empty() {
    text.write_string("\n--- first \{cut} chars ---\n\{preview[:cut]}\n")
  }
  let data : Json = {
    "baseUrl": Json(client.base()),
    "tools": Json(names),
    "profileChars": Json(preview.length()),
    "profilePreview": Json(preview[:cut].to_owned()),
  }
  emit(machine, text.to_string(), data)
  0
}

///|
fn[T] fail_with_generic(message : String) -> T raise {
  raise @api.ApiError({
    kind: "io",
    message,
    hint: "",
    http_status: 0,
    code: "",
    request_id: "",
  })
}
