// Parsing a session log. The fixtures below use the real record shapes, so
// these tests pin what actually gets sent: which records count as
// conversation, where a turn ends, and what a cursor means.

///|
/// One completed turn that carries every record kind which matters.
fn sample_log() -> String {
  let text =
    #|{"version":1,"id":"s1","system_prompt":"…"}
    #|{"sequence":1,"ts":1700000000000,"item":{"kind":"user","payload":{"content":"How do I fix the TOML parser?","submission_id":"sub_1"}}}
    #|{"sequence":2,"ts":1700000001000,"item":{"kind":"assistant","payload":{"content":"","brief":"checking","tool_calls":[{"id":"call_1","name":"mbtx","arguments":"{\"source\":\"x\"}"}]}}}
    #|{"sequence":3,"ts":1700000002000,"item":{"kind":"tool_result","payload":{"tool_call_id":"call_1","tool_name":"mbtx","content":"it worked","is_error":false}}}
    #|{"sequence":4,"ts":1700000003000,"item":{"kind":"assistant","payload":{"content":"Use quotes.","brief":""}}}
    #|{"sequence":5,"ts":1700000004000,"item":{"kind":"runtime_notice","payload":{"kind":"x","message":"harness noise"}}}
    #|{"sequence":6,"ts":1700000005000,"item":{"kind":"terminal","payload":{"kind":"finished","message":""}}}
  text
}

///|
/// A log whose last turn is still being written: no `terminal` after 5.
fn open_turn_log() -> String {
  let text =
    #|{"version":1,"id":"s1","system_prompt":"…"}
    #|{"sequence":1,"ts":1700000000000,"item":{"kind":"user","payload":{"content":"first"}}}
    #|{"sequence":2,"ts":1700000001000,"item":{"kind":"assistant","payload":{"content":"done","brief":""}}}
    #|{"sequence":3,"ts":1700000002000,"item":{"kind":"terminal","payload":{"kind":"finished","message":""}}}
    #|{"sequence":4,"ts":1700000003000,"item":{"kind":"user","payload":{"content":"second"}}}
    #|{"sequence":5,"ts":1700000004000,"item":{"kind":"assistant","payload":{"content":"still working","brief":""}}}
  text
}

///|
/// Records in order, as a log with a header.
fn log_of(records : Array[String]) -> String {
  let lines : Array[String] = [
    "{\"version\":1,\"id\":\"s\",\"system_prompt\":\"\"}",
  ]
  for record in records {
    lines.push(record)
  }
  lines.join("\n")
}

///|
test "a completed turn yields its steps, and the cursor stops at its terminal" {
  let scan = @importer.scan_session(sample_log())
  assert_eq(scan.steps.length(), 4)
  assert_eq(scan.steps[0].role, "user")
  assert_eq(scan.steps[0].content, "How do I fix the TOML parser?")
  assert_eq(scan.steps[1].role, "assistant")
  assert_eq(scan.steps[2].role, "tool")
  assert_eq(scan.steps[3].role, "assistant")
  assert_eq(scan.safe_end, 6)
  assert_eq(scan.tail.length(), 0)
}

///|
test "a tool call is reshaped into EverOS v2's function call" {
  let steps = @importer.scan_session(sample_log()).steps
  assert_eq(steps[1].tool_calls.length(), 1)
  let call = steps[1].tool_calls[0]
  assert_eq(@api.string_field(call, "id"), "call_1")
  assert_eq(@api.string_field(call, "type"), "function")
  guard @api.object_field(call, "function") is Some(fn_obj) else {
    fail("expected nested function object")
  }
  assert_eq(@api.string_field(fn_obj, "name"), "mbtx")
  assert_eq(@api.string_field(fn_obj, "arguments"), "{\"source\":\"x\"}")
}

///|
test "an assistant step with only tool calls keeps its brief text" {
  let steps = @importer.scan_session(sample_log()).steps
  assert_eq(steps[1].content, "checking")
}

///|
test "a tool result keeps its call id" {
  let steps = @importer.scan_session(sample_log()).steps
  assert_eq(steps[2].tool_call_id, "call_1")
  assert_eq(steps[2].content, "it worked")
}

///|
test "a whitespace-only prompt is dropped" {
  let scan = @importer.scan_session(
    log_of([
      "{\"sequence\":1,\"ts\":1,\"item\":{\"kind\":\"user\",\"payload\":{\"content\":\"   \"}}}",
      "{\"sequence\":2,\"ts\":2,\"item\":{\"kind\":\"user\",\"payload\":{\"content\":\"real\"}}}",
      "{\"sequence\":3,\"ts\":3,\"item\":{\"kind\":\"terminal\",\"payload\":{\"kind\":\"finished\",\"message\":\"\"}}}",
    ]),
  )
  assert_eq(scan.steps.length(), 1)
  assert_eq(scan.steps[0].content, "real")
}

///|
test "sequence and timestamp survive" {
  let steps = @importer.scan_session(sample_log()).steps
  assert_eq(steps[0].sequence, 1)
  assert_eq(steps[3].sequence, 4)
  assert_eq(steps[0].timestamp, 1700000000000L)
}

///|
test "a message carries EverOS v2 fields (sender_id, sender_name, tool_calls, tool_call_id)" {
  let steps = @importer.scan_session(sample_log()).steps
  let user = @importer.message_of(
    steps[0],
    user_id="alice",
    assistant_sender_id="assistant-alice",
  )
  assert_eq(@api.string_field(user, "role"), "user")
  assert_eq(@api.string_field(user, "sender_id"), "alice")
  assert_eq(@api.string_field(user, "sender_name"), "User")
  assert_eq(@api.string_field(user, "content"), "How do I fix the TOML parser?")
  assert_eq(@api.string_field(user, "tool_call_id"), "")
  let assistant = @importer.message_of(
    steps[1],
    user_id="alice",
    assistant_sender_id="assistant-alice",
  )
  assert_eq(@api.string_field(assistant, "sender_id"), "assistant-alice")
  assert_eq(@api.string_field(assistant, "sender_name"), "Assistant")
  assert_eq(@api.array_field(assistant, "tool_calls").length(), 1)
  let tool = @importer.message_of(
    steps[2],
    user_id="alice",
    assistant_sender_id="assistant-alice",
  )
  assert_eq(@api.string_field(tool, "tool_call_id"), "call_1")
  assert_eq(@api.string_field(tool, "sender_name"), "")
}

///|
test "a conversation id is namespaced and path-safe for self-hosted EverOS" {
  assert_eq(@importer.conversation_id("abc"), "openseek-abc")
  assert_eq(@importer.conversation_id("a:b/c"), "openseek-a-b-c")
}

///|
test "the cursor selects steps at or after it" {
  let steps = @importer.scan_session(sample_log()).steps
  assert_eq(@importer.since(steps, 0).length(), 4)
  assert_eq(@importer.since(steps, 3).length(), 2)
  assert_eq(@importer.since(steps, 9).length(), 0)
}

///|
test "the cursor advances to the last sequence seen" {
  let steps = @importer.scan_session(sample_log()).steps
  assert_eq(@importer.last_sequence(steps, 0), 4)
  assert_eq(@importer.last_sequence(steps, 10), 10)
  assert_eq(@importer.last_sequence([], 7), 7)
}

///|
test "a header-only or unreadable log yields nothing" {
  let header =
    #|{"version":1,"id":"s"}
  assert_eq(@importer.scan_session(header).steps.length(), 0)
  assert_eq(@importer.scan_session(header).safe_end, 0)
  let junk = @importer.scan_session("not json\n{}\n")
  assert_eq(junk.steps.length(), 0)
  assert_eq(junk.tail.length(), 0)
}

///|
test "an oversized step is cut and marked" {
  let long = String::make(30000, 'x')
  let log = "{\"sequence\":1,\"ts\":1,\"item\":{\"kind\":\"user\",\"payload\":{\"content\":\"\{long}\"}}}"
  let steps = @importer.scan_session(log).steps
  // No terminal in that log: the prompt is still being written.
  assert_eq(steps.length(), 0)
  let scan = @importer.scan_session(
    log +
    "\n{\"sequence\":2,\"ts\":2,\"item\":{\"kind\":\"terminal\",\"payload\":{\"kind\":\"finished\",\"message\":\"\"}}}",
  )
  let text = scan.steps[0].content
  assert_true(text.has_suffix("…(truncated on import)"))
  assert_true(text.length() < 30000)
}

///|
test "the answer of a turn that ended with the finish tool comes from the terminal" {
  // The model said nothing in `content`: its answer travelled in the tool
  // call, so the terminal is the only place that text appears.
  let scan = @importer.scan_session(
    log_of([
      "{\"sequence\":1,\"ts\":1,\"item\":{\"kind\":\"user\",\"payload\":{\"content\":\"list the files\"}}}",
      "{\"sequence\":2,\"ts\":2,\"item\":{\"kind\":\"assistant\",\"payload\":{\"content\":\"\",\"tool_calls\":[{\"id\":\"call_f\",\"name\":\"finish\",\"arguments\":\"{\\\"answer\\\":\\\"three files\\\"}\"}]}}}",
      "{\"sequence\":3,\"ts\":3,\"item\":{\"kind\":\"tool_result\",\"payload\":{\"tool_call_id\":\"call_f\",\"tool_name\":\"finish\",\"content\":\"ok\"}}}",
      "{\"sequence\":4,\"ts\":4,\"item\":{\"kind\":\"terminal\",\"payload\":{\"kind\":\"finished\",\"message\":\"three files\"}}}",
    ]),
  )
  assert_eq(scan.steps.length(), 4)
  assert_eq(scan.steps[3].role, "assistant")
  assert_eq(scan.steps[3].content, "three files")
  assert_eq(scan.safe_end, 4)
}

///|
test "a finished answer the assistant already said is not repeated" {
  let scan = @importer.scan_session(
    log_of([
      "{\"sequence\":1,\"ts\":1,\"item\":{\"kind\":\"user\",\"payload\":{\"content\":\"q\"}}}",
      "{\"sequence\":2,\"ts\":2,\"item\":{\"kind\":\"assistant\",\"payload\":{\"content\":\"Same text\",\"brief\":\"\"}}}",
      "{\"sequence\":3,\"ts\":3,\"item\":{\"kind\":\"terminal\",\"payload\":{\"kind\":\"finished\",\"message\":\"Same text\"}}}",
    ]),
  )
  assert_eq(scan.steps.length(), 2)
  let repeated = scan.steps.filter(step => step.content == "Same text")
  assert_eq(repeated.length(), 1)
}

///|
test "a steer inside a turn does not split it" {
  // The engine puts a mid-turn correction in the log as another `user`
  // record. Only a `terminal` ends the turn.
  let scan = @importer.scan_session(
    log_of([
      "{\"sequence\":1,\"ts\":1,\"item\":{\"kind\":\"user\",\"payload\":{\"content\":\"do A\"}}}",
      "{\"sequence\":2,\"ts\":2,\"item\":{\"kind\":\"assistant\",\"payload\":{\"content\":\"doing A\",\"brief\":\"\"}}}",
      "{\"sequence\":3,\"ts\":3,\"item\":{\"kind\":\"user\",\"payload\":{\"content\":\"also do B\"}}}",
      "{\"sequence\":4,\"ts\":4,\"item\":{\"kind\":\"assistant\",\"payload\":{\"content\":\"doing A and B\",\"brief\":\"\"}}}",
      "{\"sequence\":5,\"ts\":5,\"item\":{\"kind\":\"terminal\",\"payload\":{\"kind\":\"finished\",\"message\":\"\"}}}",
    ]),
  )
  assert_eq(scan.steps.length(), 4)
  assert_eq(scan.steps[2].role, "user")
  assert_eq(scan.steps[2].content, "also do B")
  assert_eq(scan.safe_end, 5)
  assert_eq(scan.tail.length(), 0)
}

///|
test "a context yield closes the turn without becoming conversation" {
  let scan = @importer.scan_session(
    log_of([
      "{\"sequence\":1,\"ts\":1,\"item\":{\"kind\":\"user\",\"payload\":{\"content\":\"q\"}}}",
      "{\"sequence\":2,\"ts\":2,\"item\":{\"kind\":\"assistant\",\"payload\":{\"content\":\"a\",\"brief\":\"\"}}}",
      "{\"sequence\":3,\"ts\":3,\"item\":{\"kind\":\"terminal\",\"payload\":{\"kind\":\"context_yield\",\"message\":\"[context ceiling] checkpointed\"}}}",
    ]),
  )
  assert_eq(scan.steps.length(), 2)
  assert_eq(scan.safe_end, 3)
  for step in scan.steps {
    assert_false(step.content.contains("[context ceiling]"))
  }
}

///|
test "a turn that stopped abnormally says so" {
  let scan = @importer.scan_session(
    log_of([
      "{\"sequence\":1,\"ts\":1,\"item\":{\"kind\":\"user\",\"payload\":{\"content\":\"q\"}}}",
      "{\"sequence\":2,\"ts\":2,\"item\":{\"kind\":\"terminal\",\"payload\":{\"kind\":\"aborted\",\"message\":\"user cancelled\"}}}",
    ]),
  )
  assert_eq(scan.steps.length(), 2)
  let note = scan.steps[1].content
  assert_true(note.has_prefix("[turn ended: aborted]"))
  assert_true(note.contains("user cancelled"))
}

///|
test "a tool result with no matching call is dropped" {
  let scan = @importer.scan_session(
    log_of([
      "{\"sequence\":1,\"ts\":1,\"item\":{\"kind\":\"user\",\"payload\":{\"content\":\"q\"}}}",
      "{\"sequence\":2,\"ts\":2,\"item\":{\"kind\":\"tool_result\",\"payload\":{\"tool_call_id\":\"call_ghost\",\"tool_name\":\"x\",\"content\":\"orphan\"}}}",
      "{\"sequence\":3,\"ts\":3,\"item\":{\"kind\":\"terminal\",\"payload\":{\"kind\":\"finished\",\"message\":\"\"}}}",
    ]),
  )
  assert_eq(scan.steps.length(), 1)
  assert_eq(scan.steps[0].role, "user")
}

///|
test "a call whose result never arrived gets the projection's synthetic error" {
  let scan = @importer.scan_session(
    log_of([
      "{\"sequence\":1,\"ts\":1,\"item\":{\"kind\":\"user\",\"payload\":{\"content\":\"q\"}}}",
      "{\"sequence\":2,\"ts\":2,\"item\":{\"kind\":\"assistant\",\"payload\":{\"content\":\"\",\"tool_calls\":[{\"id\":\"call_9\",\"name\":\"mbtx\",\"arguments\":\"{}\"}]}}}",
      "{\"sequence\":3,\"ts\":3,\"item\":{\"kind\":\"terminal\",\"payload\":{\"kind\":\"interrupted\",\"message\":\"\"}}}",
    ]),
  )
  let tools = scan.steps.filter(step => step.role == "tool")
  assert_eq(tools.length(), 1)
  assert_eq(tools[0].tool_call_id, "call_9")
  assert_true(tools[0].content.contains("previous agent process exited"))
  assert_true(tools[0].content.has_suffix("mbtx"))
}

///|
test "a summary is dropped and the events it covers are kept" {
  let scan = @importer.scan_session(
    log_of([
      "{\"sequence\":1,\"ts\":1,\"item\":{\"kind\":\"user\",\"payload\":{\"content\":\"q\"}}}",
      "{\"sequence\":2,\"ts\":2,\"item\":{\"kind\":\"assistant\",\"payload\":{\"content\":\"a\",\"brief\":\"\"}}}",
      "{\"sequence\":3,\"ts\":3,\"item\":{\"kind\":\"summary\",\"payload\":{\"content\":\"COMPRESSED PARAGRAPH\",\"from_sequence\":1,\"to_sequence\":2}}}",
      "{\"sequence\":4,\"ts\":4,\"item\":{\"kind\":\"user\",\"payload\":{\"content\":\"next\"}}}",
      "{\"sequence\":5,\"ts\":5,\"item\":{\"kind\":\"terminal\",\"payload\":{\"kind\":\"finished\",\"message\":\"\"}}}",
    ]),
  )
  assert_eq(scan.steps.length(), 3)
  assert_eq(scan.steps[1].content, "a")
  for step in scan.steps {
    assert_false(step.content.contains("COMPRESSED PARAGRAPH"))
  }
}

///|
test "the steps of a turn still being written are kept out of steps" {
  let scan = @importer.scan_session(open_turn_log())
  assert_eq(scan.safe_end, 3)
  assert_eq(scan.steps.length(), 2)
  assert_eq(scan.steps[1].content, "done")
  assert_eq(scan.tail.length(), 2)
  assert_eq(scan.tail[0].role, "user")
  assert_eq(scan.tail[0].content, "second")
  assert_eq(scan.tail[1].content, "still working")
}

///|
test "an unfinished turn contributes no cursor position" {
  let scan = @importer.scan_session(open_turn_log())
  assert_eq(@importer.last_sequence(scan.steps, 0), 2)
  assert_true(scan.safe_end < 5)
}

///|
test "a batch may not stop between a tool call and its result" {
  let steps = @importer.scan_session(sample_log()).steps
  // Stopping after the assistant step would leave its call unanswered.
  assert_eq(@importer.safe_cut(steps, 2), 3)
  // Stopping at the tool result is fine.
  assert_eq(@importer.safe_cut(steps, 3), 3)
  // A cut at the end stays there.
  assert_eq(@importer.safe_cut(steps, 4), 4)
  assert_eq(@importer.safe_cut(steps, 0), 0)
}

///|
test "a batch may not stop inside the steps one record produced" {
  let scan = @importer.scan_session(
    log_of([
      "{\"sequence\":1,\"ts\":1,\"item\":{\"kind\":\"user\",\"payload\":{\"content\":\"q\"}}}",
      "{\"sequence\":2,\"ts\":2,\"item\":{\"kind\":\"assistant\",\"payload\":{\"content\":\"\",\"tool_calls\":[{\"id\":\"c1\",\"name\":\"t\",\"arguments\":\"{}\"}]}}}",
      "{\"sequence\":3,\"ts\":3,\"item\":{\"kind\":\"terminal\",\"payload\":{\"kind\":\"interrupted\",\"message\":\"\"}}}",
    ]),
  )
  // The synthetic tool error and the turn note both carry sequence 3, so a
  // cut between them would persist a cursor that skips the note for good.
  assert_eq(scan.steps[2].sequence, 3)
  assert_eq(scan.steps[3].sequence, 3)
  assert_eq(@importer.safe_cut(scan.steps, 3), 4)
}

///|
test "a turn being written is reported even when it produced no step yet" {
  let scan = @importer.scan_session(
    log_of([
      "{\"sequence\":1,\"ts\":1,\"item\":{\"kind\":\"user\",\"payload\":{\"content\":\"q\"}}}",
      "{\"sequence\":2,\"ts\":2,\"item\":{\"kind\":\"terminal\",\"payload\":{\"kind\":\"finished\",\"message\":\"\"}}}",
      "{\"sequence\":3,\"ts\":3,\"item\":{\"kind\":\"user\",\"payload\":{\"content\":\"   \"}}}",
    ]),
  )
  assert_eq(scan.tail.length(), 0)
  assert_true(scan.has_open_turn)
}

///|
test "a finished turn does not claim its pending call died with the process" {
  let scan = @importer.scan_session(
    log_of([
      "{\"sequence\":1,\"ts\":1,\"item\":{\"kind\":\"user\",\"payload\":{\"content\":\"q\"}}}",
      "{\"sequence\":2,\"ts\":2,\"item\":{\"kind\":\"assistant\",\"payload\":{\"content\":\"\",\"tool_calls\":[{\"id\":\"call_fin\",\"name\":\"finish\",\"arguments\":\"{}\"}]}}}",
      "{\"sequence\":3,\"ts\":3,\"item\":{\"kind\":\"terminal\",\"payload\":{\"kind\":\"finished\",\"message\":\"done\"}}}",
    ]),
  )
  let tools = scan.steps.filter(step => step.role == "tool")
  assert_eq(tools.length(), 1)
  assert_true(tools[0].content.contains("finished without recording a result"))
  assert_false(tools[0].content.contains("process exited"))
}

///|
test "the cursor after a batch is one past its last sequence" {
  let steps = @importer.scan_session(sample_log()).steps
  assert_eq(@importer.next_cursor(steps), 5)
  assert_eq(@importer.next_cursor([]), 1)
}
