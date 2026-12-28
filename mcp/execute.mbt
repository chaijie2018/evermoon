// Execute one MCP `Action` against EverOS API v2 via `Conversation`.
//
// Security & reliability guarantees aligned with `EverOS-MCP`:
//   - Pre-write credential guard (`@redact.find_secret_in`) on both write paths.
//   - Random-nonce stored-data fence (`@render.fence`) on all read outputs.
//   - Background failure receipts (`conv.reply`) appended OUTSIDE the fence.
//   - Friendly errors for old self-hosted servers (404/405), SESSION_BUSY, and
//     invalid delete ids.

///|
fn describe_failure(failure : @api.Failure) -> String {
  let req = if failure.request_id.is_empty() {
    ""
  } else {
    " (request_id=\{failure.request_id})"
  }
  "\{failure.kind}: \{failure.message}\{req}"
}

///|
fn route_missing(failure : @api.Failure) -> Bool {
  failure.code == "404" || failure.code == "405"
}

///|
fn too_old_message(route : String, tool_name : String) -> String {
  "This EverOS server is too old to delete memories: it has no POST /api/v2/memory/\{route}. Upgrade it to EverOS \{@api.MinDeleteVersion} or later, then call \{tool_name} again. Nothing was deleted."
}

///|
fn deletion_note(result : @api.DeleteResult) -> String {
  match result.rebuild_required {
    Some(false) => ""
    None => " The profile or learned skills may still reflect deleted memories."
    Some(true) => {
      let names : Array[String] = []
      if result.targets.contains("profile") {
        names.push("user profile")
      }
      if result.targets.contains("session_summary") {
        names.push("session summaries")
      }
      if result.targets.contains("skill") {
        names.push("skills")
      }
      let affected = if names.is_empty() {
        "derived memories"
      } else {
        names.join(", ")
      }
      " An explicit rebuild is required for \{affected}. Deleted information may remain until then. This tool did not start a rebuild."
    }
  }
}

///|
async fn search_fenced(
  conv : Conversation,
  query : String,
  top_k : Int32,
  include_profile : Bool,
) -> Result[String, String] {
  let result = conv.client.search(query~, top_k~, include_profile~, agent=false) catch {
    ApiError(failure) => return Err(describe_failure(failure))
  }
  let body = @render.render_search(result)
  if body.is_empty() {
    Ok(
      "No relevant memories found. Note: memories saved in the last minute may not be indexed yet — list_memories shows them sooner.",
    )
  } else {
    Ok(@render.fence(body))
  }
}

///|
/// Run one MCP action. Pass `group=Some(g)` from `serve()` to enable background
/// writes; `group=None` runs writes in the foreground (e.g. `mcp test`).
pub async fn execute(
  action : Action,
  conv : Conversation,
  group~ : @async.TaskGroup? = None,
) -> Result[Json, String] {
  match action {
    SearchMemory(query~, top_k~, include_profile~) => {
      if query.trim().is_empty() {
        return Ok(
          tool_text(conv.reply("Error: query must be non-empty keywords.")),
        )
      }
      match search_fenced(conv, query, top_k, include_profile) {
        Ok(text) => Ok(tool_text(conv.reply(text)))
        Err(message) => Err(message)
      }
    }
    AddMemory(user_message~, assistant_message~, wait~) => {
      if user_message.trim().is_empty() {
        return Ok(
          tool_text(
            conv.reply(
              "Error: provide the user's own words in user_message. An assistant reply alone cannot create a personal memory.",
            ),
          ),
        )
      }
      match
        @redact.find_secret_in(
          Json::array([Json(user_message), Json(assistant_message)]),
        ) {
        Some(finding) =>
          return Ok(tool_text(conv.reply(@redact.refusal(finding))))
        None => ()
      }
      let messages = build_add_messages(
        user_message,
        assistant_message,
        conv.client.settings,
        @api.now_ms(),
      )
      match group {
        Some(g) if !wait && !conv.saturated() => {
          conv.spawn_store(g, messages, label="add_memory")
          Ok(
            tool_text(
              conv.reply("Saving in the background. Do not resubmit it."),
            ),
          )
        }
        _ => {
          let status = conv.store(messages) catch {
            ApiError(failure) => return Err(describe_failure(failure))
          }
          if status == "queued" {
            Ok(
              tool_text(
                conv.reply("Memory queued for extraction. Do not resubmit it."),
              ),
            )
          } else if status == "extracted" {
            Ok(
              tool_text(
                conv.reply(
                  "Stored and extracted. Memories saved in the last minute may not be indexed yet; list_memories shows them sooner.",
                ),
              ),
            )
          } else {
            Ok(
              tool_text(
                conv.reply(
                  "Stored, but extraction did not run (status '\{status}'). The memory is NOT searchable yet — do not tell the user it was remembered.",
                ),
              ),
            )
          }
        }
      }
    }
    GetProfile => {
      let res = conv.client.get(memory_type="profile", page_size=10) catch {
        ApiError(failure) => return Err(describe_failure(failure))
      }
      let body = @render.render_profiles(res.profiles)
      let text = if body.is_empty() {
        "No profile yet — it is synthesized after enough memories accumulate."
      } else {
        @render.fence(body)
      }
      Ok(tool_text(conv.reply(text)))
    }
    ListMemories(memory_type~, page~, page_size~) => {
      let safe_page = if page < 1 { 1 } else { page }
      let safe_size = if page_size < 1 {
        1
      } else if page_size > 100 {
        100
      } else {
        page_size
      }
      let res = conv.client.get(
        memory_type~,
        page=safe_page,
        page_size=safe_size,
      ) catch {
        ApiError(failure) => return Err(describe_failure(failure))
      }
      let items = if memory_type == "profile" {
        res.profiles.map(@render.format_profile)
      } else {
        res.episodes.map(@render.format_episode)
      }
      if items.is_empty() {
        let empty_msg = if safe_page > 1 {
          "No memories on page \{safe_page} (\{res.total_count} total)."
        } else {
          "No memories stored yet."
        }
        return Ok(tool_text(conv.reply(empty_msg)))
      }
      let body = "\{res.total_count} total, page \{safe_page}:\n" +
        @render.fence(items.join("\n"))
      Ok(tool_text(conv.reply(body)))
    }
    DeleteSession => {
      let outcome : Result[@api.DeleteResult, @api.Failure] = Ok(
        conv.delete_all(),
      ) catch {
        ApiError(failure) => Err(failure)
      }
      match outcome {
        Err(failure) =>
          if route_missing(failure) {
            Ok(
              tool_text(conv.reply(too_old_message("delete", "delete_session"))),
            )
          } else if failure.code == "SESSION_BUSY" {
            Ok(
              tool_text(
                conv.reply(
                  "EverOS is still processing this conversation's latest saves. Nothing was deleted; call delete_session again in a minute.",
                ),
              ),
            )
          } else {
            Err(describe_failure(failure))
          }
        Ok(result) => {
          let pending_cases = if conv.last_trajectory_ms > 0L &&
            @api.now_ms() - conv.last_trajectory_ms < 600_000L {
            " A trajectory recorded in the last few minutes may still be distilling into a case that appears after this delete; call delete_session again in a few minutes to remove it."
          } else {
            ""
          }
          let base = if conv.client.settings.session_pinned {
            "Deleted \{result.count} stored item(s) under the fixed session '\{conv.session_id}' (EVEROS_SESSION_ID). That includes anything earlier runs stored under the same id."
          } else {
            "Deleted \{result.count} stored item(s) saved through this connection. Memories from earlier connections are untouched."
          }
          Ok(
            tool_text(conv.reply(base + deletion_note(result) + pending_cases)),
          )
        }
      }
    }
    DeleteMemories(memory_ids~) => {
      if memory_ids.is_empty() {
        return Ok(
          tool_text(
            conv.reply("Error: pass the ids of the memories to delete."),
          ),
        )
      }
      if memory_ids.length() > @api.MaxDeleteIds {
        return Ok(
          tool_text(
            conv.reply(
              "Error: at most \{@api.MaxDeleteIds} memories per call; got \{memory_ids.length()}. Nothing was deleted.",
            ),
          ),
        )
      }
      let outcome : Result[@api.DeleteResult, @api.Failure] = Ok(
        conv.client.delete_by_ids(memory_ids),
      ) catch {
        ApiError(failure) => Err(failure)
      }
      match outcome {
        Err(failure) =>
          if route_missing(failure) {
            Ok(
              tool_text(
                conv.reply(too_old_message("delete_by_ids", "delete_memories")),
              ),
            )
          } else if failure.code == "invalid_argument" ||
            failure.code == "INVALID_INPUT" {
            Ok(
              tool_text(
                conv.reply(
                  "Nothing was deleted: \{failure.message}. Pass each id as list_memories or search_memory show it inside [id ...].",
                ),
              ),
            )
          } else {
            Err(describe_failure(failure))
          }
        Ok(result) => {
          let missing = "already deleted, not this user's, outside the configured app and project, or not a memory id from list_memories/search_memory"
          if result.count <= 0 {
            let note = if result.rebuild_required is Some(true) {
              deletion_note(result)
            } else {
              ""
            }
            return Ok(
              tool_text(
                conv.reply(
                  "Nothing was deleted: no such memory (\{missing})." + note,
                ),
              ),
            )
          }
          let mut msg = "Deleted \{result.count} of \{memory_ids.length()} memory(ies)."
          if result.count < memory_ids.length() {
            msg = "\{msg} The rest were not found (\{missing})."
          }
          Ok(tool_text(conv.reply(msg + deletion_note(result))))
        }
      }
    }
    RecordTrajectory(messages~) => {
      if messages.is_empty() {
        return Ok(
          tool_text(
            conv.reply("Error: messages must be a non-empty trajectory."),
          ),
        )
      }
      if messages.length() > @api.MaxTrajectoryMessages {
        return Ok(
          tool_text(
            conv.reply(
              "Error: a trajectory holds at most \{@api.MaxTrajectoryMessages} messages; got \{messages.length()}. Record the essential steps only.",
            ),
          ),
        )
      }
      match @redact.find_secret_in(Json::array(messages)) {
        Some(finding) =>
          return Ok(tool_text(conv.reply(@redact.refusal(finding))))
        None => ()
      }
      let wire = match
        build_trajectory_messages(messages, conv.client.settings, @api.now_ms()) {
        Ok(w) => w
        Err(msg) => return Ok(tool_text(conv.reply(msg)))
      }
      conv.last_trajectory_ms = @api.now_ms()
      match group {
        Some(g) if !conv.saturated() => {
          conv.spawn_store(g, wire, label="record_trajectory")
          Ok(
            tool_text(
              conv.reply(
                "Trajectory recording in the background. Distilled cases become available via recall_agent_experience within minutes; skills evolve over time.",
              ),
            ),
          )
        }
        _ => {
          let status = conv.store(wire) catch {
            ApiError(failure) => return Err(describe_failure(failure))
          }
          if status == "queued" {
            Ok(
              tool_text(
                conv.reply(
                  "Trajectory queued for extraction. Do not resubmit it.",
                ),
              ),
            )
          } else if status != "extracted" {
            Ok(
              tool_text(
                conv.reply(
                  "Trajectory stored, but extraction returned '\{status}'.",
                ),
              ),
            )
          } else {
            Ok(
              tool_text(
                conv.reply(
                  "Trajectory recorded. Distilled cases become available within minutes.",
                ),
              ),
            )
          }
        }
      }
    }
    RecallExperience(task~, kind~, top_k~) => {
      if task.trim().is_empty() {
        return Ok(
          tool_text(
            conv.reply(
              "Error: task must describe the task at hand in a few keywords.",
            ),
          ),
        )
      }
      let res = conv.client.search(
        query=task,
        top_k~,
        agent=true,
        agent_kind=kind,
      ) catch {
        ApiError(failure) => return Err(describe_failure(failure))
      }
      let body = @render.render_experience(res, kind)
      let text = if body.is_empty() {
        "No relevant experience recorded yet. Record solved tasks with record_trajectory to build it up."
      } else {
        @render.fence(body)
      }
      Ok(tool_text(conv.reply(text)))
    }
    ProfileResource => {
      let res = conv.client.get(memory_type="profile", page_size=10) catch {
        ApiError(failure) => return Err(describe_failure(failure))
      }
      let body = @render.render_profiles(res.profiles)
      let text = if body.is_empty() {
        "_(no profile available)_"
      } else {
        @render.fence(body)
      }
      Ok(resource_text("mem://profile", text))
    }
    SearchResource(query~, top_k~) =>
      match search_fenced(conv, query, top_k, false) {
        Ok(text) =>
          Ok(resource_text("mem://search?q=\{query}&top_k=\{top_k}", text))
        Err(message) => Err(message)
      }
  }
}
