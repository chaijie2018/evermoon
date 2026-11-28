// `everos-seekmoon` — the EverOS CLI and MCP server for SeekMoon.
// Connects SeekMoon to EverOS Memory API v2 (EverOS Cloud or self-hosted OSS).

///|
fn global_options() -> Array[@argparse.OptionArg] {
  [
    @argparse.OptionArg(
      "format",
      long="format",
      default_values=["text"],
      global=true,
      about="Output format: text or json.",
    ),
    @argparse.OptionArg(
      "base-url",
      long="base-url",
      default_values=[""],
      global=true,
      about="EverOS API base URL (default: EVEROS_BASE_URL, stored config, or https://api.evermind.ai).",
    ),
    @argparse.OptionArg(
      "user-id",
      long="user-id",
      default_values=[""],
      global=true,
      about="EverOS user id (default: EVEROS_USER_ID, stored config, or default-user).",
    ),
    @argparse.OptionArg(
      "app-id",
      long="app-id",
      default_values=[""],
      global=true,
      about="EverOS app scope (default: EVEROS_APP_ID, stored config, or default).",
    ),
    @argparse.OptionArg(
      "project-id",
      long="project-id",
      default_values=[""],
      global=true,
      about="EverOS project scope (default: EVEROS_PROJECT_ID, stored config, or default).",
    ),
  ]
}

///|
fn root_command() -> @argparse.Command {
  Command(
    "everos-seekmoon",
    about="EverOS long-term memory (API v2) for SeekMoon — Cloud or self-hosted.",
    subcommand_required=true,
    disable_help_subcommand=true,
    options=global_options(),
    subcommands=[
      Command("version", about="Print the version."),
      Command(
        "auth",
        about="Store, inspect, or remove this machine's local EverOS credentials and defaults.",
        subcommand_required=true,
        disable_help_subcommand=true,
        subcommands=[
          Command(
            "set-key",
            about="Store an EverOS API key (and/or self-hosted base URL & scope) in 0600 credentials.json.",
            options=[
              @argparse.OptionArg(
                "api-key",
                long="api-key",
                default_values=[""],
                about="EverOS API key from https://everos.evermind.ai/api-keys (omit when configuring self-hosted EverOS).",
              ),
            ],
            flags=[
              @argparse.FlagArg(
                "no-verify",
                long="no-verify",
                about="Skip the live connectivity check after saving.",
              ),
            ],
          ),
          Command(
            "status",
            about="Show the effective EverOS configuration (env overrides + masked local store).",
          ),
          Command(
            "logout",
            about="Delete the local credentials.json file (environment variables are unaffected).",
          ),
        ],
      ),
      Command(
        "import",
        about="Bring existing SeekMoon history into EverOS.",
        subcommand_required=true,
        disable_help_subcommand=true,
        subcommands=[
          Command(
            "sessions",
            about="Import this machine's SeekMoon sessions incrementally into EverOS API v2.",
            options=[
              @argparse.OptionArg(
                "store",
                long="store",
                default_values=[""],
                about="Session store to read (default: this workspace's .openseek/sessions, else $HOME/.openseek/sessions).",
              ),
              @argparse.OptionArg(
                "since-days",
                long="since-days",
                default_values=[""],
                about="Only sessions modified within this many days (default: all).",
              ),
              @argparse.OptionArg(
                "limit",
                long="limit",
                default_values=[""],
                about="Import at most this many sessions (default: all).",
              ),
              @argparse.OptionArg(
                "batch",
                long="batch",
                default_values=[""],
                about="Steps per request (default 100; EverOS caps a request at 500). A batch never stops between a tool call and its result.",
              ),
              @argparse.OptionArg(
                "idle-seconds",
                long="idle-seconds",
                default_values=[""],
                about="Also import a turn that is still being written once its log has been this quiet (default 0: never).",
              ),
            ],
            flags=[
              @argparse.FlagArg(
                "dry-run",
                long="dry-run",
                about="Report what would be sent; write nothing and reach no backend.",
              ),
            ],
          ),
        ],
      ),
      Command(
        "mcp",
        about="Serve EverOS memory over MCP (stdio), or self-check it.",
        subcommand_required=true,
        disable_help_subcommand=true,
        subcommands=[
          Command(
            "serve",
            about="Speak MCP on stdin/stdout — the command SeekMoon launches.",
          ),
          Command(
            "test",
            about="Self-check: verify the 8-tool MCP handshake and one live get_profile call.",
          ),
        ],
      ),
      Command(
        "doctor",
        about="Check EverOS configuration, API v2 connectivity, and local session import cursor lag.",
      ),
    ],
  )
}

///|
async fn main {
  let status = dispatch() catch {
    @api.ApiError(failure) => {
      write_stderr(@cli.render_failure(failure) + "\n")
      @cli.exit_code(failure.kind)
    }
    error => {
      write_stderr("error: \{error}\n")
      1
    }
  }
  @sys.exit(status)
}

///|
async fn dispatch() -> Int32 {
  let matches = @argparse.parse(root_command(), env=@env.get_env_vars())
  guard matches.subcommand is Some((name, selected)) else {
    usage("missing subcommand")
  }
  let machine = machine_of(selected)
  let outcome : Result[Int32, @api.Failure] = Ok(run_command(name, selected)) catch {
    @api.ApiError(failure) => Err(failure)
    error => raise error
  }
  match outcome {
    Ok(status) => status
    Err(failure) =>
      if machine {
        println(@cli.error_envelope(failure).stringify())
        @cli.exit_code(failure.kind)
      } else {
        write_stderr(@cli.render_failure(failure) + "\n")
        @cli.exit_code(failure.kind)
      }
  }
}

///|
async fn run_command(name : String, m : @argparse.Matches) -> Int32 {
  match name {
    "version" => command_version(m)
    "auth" => auth_command(m)
    "import" => import_command(m)
    "mcp" => mcp_command(m)
    "doctor" => doctor_command(m)
    _ => usage("unknown subcommand: \{name}")
  }
}

///|
async fn command_version(m : @argparse.Matches) -> Int32 {
  let machine = machine_of(m)
  let settings = resolve_settings(m)
  if machine {
    emit(true, "", {
      "name": "everos-seekmoon",
      "version": Json(@config.Version),
      "baseUrl": Json(settings.base_url),
      "userId": Json(settings.user_id),
      "appId": Json(settings.app_id),
      "projectId": Json(settings.project_id),
    })
  } else {
    println(
      "everos-seekmoon \{@config.Version} (EverOS API v2 memory for SeekMoon)",
    )
  }
  0
}
