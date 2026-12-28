// The stdio loop: one NDJSON message per line in, one per line out.
// Stdout carries protocol frames only; diagnostics go to stderr when
// `EVEROS_DEBUG=1`. Background writes run inside `@async.with_task_group`
// and are drained (up to 30s) when stdin closes.

///|
const DebugEnv : String = "EVEROS_DEBUG"

///|
/// JSON-RPC parse error reply returned when a stdin line is not valid JSON.
pub fn parse_failure() -> Json {
  parse_error_reply("the request was not valid JSON")
}

///|
fn debugging() -> Bool {
  match @env.get_env_var(DebugEnv) {
    Some(value) => !value.trim().is_empty() && value.trim() != "0"
    None => false
  }
}

///|
async fn log(text : String) -> Unit {
  if debugging() {
    @stdio.stderr.text.write("[evermoon-mcp] \{text}\n") catch {
      _ => ()
    }
  }
}

///|
async fn write_json(value : Json) -> Unit {
  let line = value.stringify() + "\n"
  @stdio.stdout.text.write(line) catch {
    _ => ()
  }
}

///|
async fn handle(
  message : Json,
  conv : Conversation,
  group : @async.TaskGroup,
) -> Unit {
  match decide(message) {
    Nothing => log("notification")
    Answer(id~, result~) => write_json(reply(id, result))
    Fail(id~, code~, message~) => write_json(error_reply(id, code, message))
    Perform(id~, action~, as_tool~) =>
      match execute(action, conv, group=Some(group)) {
        Ok(result) => write_json(reply(id, result))
        Err(message) =>
          if as_tool {
            write_json(reply(id, tool_error(message)))
          } else {
            write_json(error_reply(id, CodeInternal, message))
          }
      }
  }
}

///|
async fn read_stdin_line() -> String? {
  @stdio.stdin.text.read_until("\n") catch {
    err => {
      log("stdin read error: \{Repr(err)}")
      None
    }
  }
}

///|
/// Serve EverOS MCP over stdin/stdout until EOF, then drain in-flight saves.
pub async fn serve(client : @api.Client) -> Unit {
  let conv = Conversation::new(client)
  log("serving session=\{conv.session_id}")
  @async.with_task_group(group => {
    while read_stdin_line() is Some(line) {
      let text = line.trim(chars="\r\n")
      if text.is_empty() {
        continue
      }
      let parsed : Json? = Some(@json.parse(text)) catch { _ => None }
      match parsed {
        None => write_json(parse_failure())
        Some(message) => handle(message, conv, group)
      }
    }
    log("stdin closed; draining background saves")
    conv.drain(timeout_ms=30_000)
  })
}
