# evermoon

`evermoon` — a pure MoonBit CLI and MCP server that connects
[MoonBit 365](https://github.com/moonbitlang/openseek) to
[EverOS](https://docs.evermind.ai/cloud/mcp) (**EverOS Memory API v2** —
supporting both **EverOS Cloud** and **self-hosted open-source EverOS**).

It is two things in one zero-dependency wasm/native binary:

- **an MCP server** (`evermoon mcp serve`) over stdio implementing all
  eight official [`everos-mcp`](https://github.com/EverMind-AI/EverOS/tree/main/plugins/mcp) tools
  (`search_memory`, `add_memory`, `get_profile`, `list_memories`,
  `delete_session`, `delete_memories`, `record_trajectory`,
  `recall_agent_experience`) plus resources (`mem://profile`,
  `mem://search?q=…&top_k=…`), with:
  - 11-pattern two-pass **pre-write credential guard** (no bypass flag),
  - **random-nonce stored-data fence** on all read results,
  - serialized `add(async_mode=false) -> flush` with residue retry and
    **background write failure receipts**;
- **a CLI** that manages local `0600` credentials/defaults (`auth set-key`),
  checks connectivity and import lag (`doctor`), and incrementally imports
  MoonBit 365 `.openseek/sessions` logs (`import sessions`).

## Quick start

**Prerequisites:** [MoonBit toolchain](https://www.moonbitlang.com/download/) (`moon` / `moonx`).

```bash
# Option A: EverOS Cloud (get a key at https://everos.evermind.ai/api-keys)
moon run cmd/evermoon -- auth set-key --api-key sk-...

# Option B: Self-hosted open-source EverOS (no API key required)
moon run cmd/evermoon -- auth set-key --base-url http://127.0.0.1:8000

# Optional: import existing MoonBit 365 sessions (preview first)
moon run cmd/evermoon -- import sessions --dry-run
moon run cmd/evermoon -- import sessions

# Verify config, API v2 connectivity, and MCP handshake
moon run cmd/evermoon -- doctor
moon run cmd/evermoon -- mcp test
```

### Install into MoonBit 365

Generate a ready-to-use MoonBit 365 skill bundle (`SKILL.md` + `mcp.json` + `README.md`) directly into your MoonBit 365 skills folder:

```bash
moon run tools/gen-skill -- --out ~/.openseek/skills/evermoon
```

### Runnable minimal example

Try the offline quickstart without an API key (previews importing [examples/sessions](examples/sessions/demo-session-1/openseek_session-demo-session-1.jsonl) and checks the MCP `initialize` + `tools/list` handshake):

```bash
bash examples/quickstart.sh
```

Environment variables (`EVEROS_API_KEY`, `EVEROS_BASE_URL` / `EVER_OS_BASE_URL`,
`EVEROS_USER_ID`, `EVEROS_APP_ID`, `EVEROS_PROJECT_ID`, `EVEROS_SESSION_ID`,
`EVEROS_ASSISTANT_SENDER_ID`, `EVEROS_DEBUG`) always take precedence over
`~/.local/share/evermoon/credentials.json`.

## Build targets

`moon.mod` sets `preferred_target = "wasm"` so hosts run it directly via `moonx`
with zero Python/Node runtime dependencies. Native builds stay supported
(`+native +wasm` in every package):

```bash
moon build cmd/evermoon                  # wasm (default for moonx)
moon run cmd/evermoon -- doctor          # wasm under moonrun
moon build --target native cmd/evermoon  # optional native binary
```

## Skill generation & publishing

`docs/SKILL.template.md` is the source of truth for the MoonBit 365 skill:

```bash
moon run tools/gen-skill                        # refresh docs/SKILL.md
moon run tools/gen-skill -- --check             # verify docs/SKILL.md is current
moon run tools/gen-skill -- --out <dir>         # build SKILL.md + mcp.json + README.md
```

See [docs/publish.md](docs/publish.md) for the release steps.

## Commands

| Command | What it does |
|---|---|
| `auth set-key` | Save API key and/or `--base-url`, `--user-id`, `--app-id`, `--project-id` to `0600` `credentials.json` (verifies API v2 unless `--no-verify`) |
| `auth status` / `logout` | Show effective config (masked key + source) / delete local `credentials.json` |
| `doctor` | Check config, live EverOS API v2 reachability (`POST /api/v2/memory/get`), and local session import cursor lag |
| `mcp serve` / `mcp test` | Run the 8-tool stdio MCP server / self-check handshake + live `get_profile` |
| `import sessions` | Incrementally import `.openseek/sessions` into EverOS API v2 (`--dry-run`, `--since-days`, `--limit`, `--batch`, `--store`, `--idle-seconds`) |

`--format json` switches stdout to `{"ok":true,"data":…}` / `{"ok":false,"error":{…}}` envelopes.

## What it writes

| Path | Contents |
|---|---|
| `~/.local/share/evermoon/credentials.json` | `0600`: optional local `apiKey`, `baseUrl`, `userId`, `appId`, `projectId` |
| `~/.local/share/evermoon/import-state.json` | Per-session incremental import cursor |

`mcp.json` never contains secrets or machine-specific paths.

## License & Acknowledgments

Licensed under [Apache-2.0](LICENSE).

Parts of the MCP surface come from [`EverMind-AI/EverOS` (`plugins/mcp`)](https://github.com/EverMind-AI/EverOS/tree/main/plugins/mcp), which is MIT licensed: the server-level `instructions` text (`mcp/schema.mbt`), the pre-write credential guard (`redact/guard.mbt`), the stored-data fence (`render/fence.mbt`), and the per-conversation runtime (`mcp/conversation.mbt`). Those files keep their upstream copyright and permission notice; the full MIT text and the per-file inventory are in [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md), which ships with every copy of this software.
