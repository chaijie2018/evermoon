# Third-Party Notices

`evermoon` as a whole is released under Apache-2.0 (see [`LICENSE`](LICENSE)).
That license does not reach material that came from somewhere else: the files in
section 1 contain code or text derived from **EverMind-AI/EverOS-MCP**, which is
MIT licensed, and those portions stay under MIT.

MIT requires the upstream copyright notice and its permission notice to
accompany every copy or substantial portion of the software. Both are reproduced
in full in this file, which ships with the source tree, the packaged CLI, and any
generated skill bundle. A link in `README.md` is not a substitute for this file.

## 1. EverMind-AI/EverOS (`plugins/mcp`)

| | |
| --- | --- |
| Upstream | <https://github.com/EverMind-AI/EverOS/tree/main/plugins/mcp> |
| License | MIT (OSI-approved) |
| Copyright | Copyright (c) 2026 EverMind AI |
| Verified against | upstream `main` commit `2ba8d91`; `LICENSE` blob `4861362913ceab769096973d9db632f661b142a9`, 1068 bytes |

### 1.1 Files that carry upstream material

These are distributed under the MIT terms in section 2, and each names its
upstream source in its own header comment.

| File here | What came from upstream | Upstream source |
| --- | --- | --- |
| `mcp/schema.mbt` | the server-level usage protocol returned in the MCP `initialize` response, reproduced as upstream wrote it, plus the eight-tool surface and its annotations | `src/everos_mcp/server.py` (`INSTRUCTIONS`) |
| `redact/guard.mbt` | the pre-write credential guard: its credential patterns and its refuse-the-write behaviour | `src/everos_mcp/guard.py` |
| `mcp/conversation.mbt` | the per-conversation runtime: `add(sync=true) -> flush` serialised under one mutex, background saves in a task group, notice delivery on the next tool reply, draining on `delete_session` and shutdown | `src/everos_mcp/conversation.py` |
| `render/fence.mbt` | the stored-data fence and its fresh random nonce tag | `src/everos_mcp/server.py` (`_data`) |

Anyone redistributing this project, in source or compiled form, must keep this
file and the MIT text below with it.

### 1.2 Files written independently, listed so the boundary is visible

These implement the same public HTTP/MCP contract but contain no copied code or
text, and are Apache-2.0 like the rest of the project. They are named here so a
reviewer does not have to work the boundary out from scratch.

| File here | What it follows |
| --- | --- |
| `api/client.mbt`, `api/memory.mbt`, `api/types.mbt` | the documented request and response shapes of the EverOS API |
| `mcp/execute.mbt`, `mcp/inspect.mbt`, `mcp/protocol.mbt`, `mcp/serve.mbt` | the documented tool semantics and the MCP wire protocol |
| `render/markdown.mbt` | upstream's record formatting, deliberately identical in output shape: `_fmt_episode`, `_fmt_profile`, `_fmt_case`, `_fmt_skill` |
| `config/settings.mbt` | the default `userId` / `appId` / `projectId` values upstream uses |
| `docs/SKILL.template.md`, `docs/SKILL.md` | the skill's description of the eight official tools |

## 2. The MIT License, as distributed by EverMind-AI/EverOS-MCP

```text
MIT License

Copyright (c) 2026 EverMind AI

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## 3. Build-time dependencies

MoonBit packages named in `moon.mod` — `moonbitlang/x`, the core library, and the
`moonbitlang/openseek` host whose session format the importer reads — are
resolved by `moon` at build time and are not vendored here. Their own licenses
apply to them. Nothing under `_build/` or `.mooncakes/` is distributed.
