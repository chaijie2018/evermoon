// Pure rendering and marketplace validation for `tools/gen-skill`.

///|
const ServerName : String = "everos-seekmoon"

///|
const SkillDirName : String = "everos-seekmoon"

///|
const SkillFileName : String = "SKILL.md"

///|
const SkillConfigFileName : String = "mcp.json"

///|
const ModuleName : String = "chaijie2018/EverOS-for-SeekMoon"

///|
const PackagePath : String = "cmd/everos-seekmoon"

///|
fn coordinate() -> String {
  ModuleName + "/" + PackagePath + "@" + @config.Version
}

///|
fn server_entry() -> Json {
  {
    "command": Json("moonx"),
    "args": Json::array([Json(coordinate()), Json("mcp"), Json("serve")]),
  }
}

///|
fn skill_config() -> String {
  let servers : Map[String, Json] = Map([(ServerName, server_entry())])
  let document : Json = { "mcpServers": Json::object(servers) }
  document.stringify()
}

///|
fn render_skill(template : String) -> String {
  substitute(
    substitute(
      substitute(template, "{{server}}", ServerName),
      "{{coordinate}}",
      coordinate(),
    ),
    "{{skill}}",
    SkillDirName,
  )
}

///|
fn substitute(text : String, from : String, to : String) -> String {
  let out = StringBuilder()
  let mut rest : StringView = text
  while true {
    match rest.find(from) {
      Some(at) => {
        out.write_string(rest[:at].to_owned())
        out.write_string(to)
        rest = rest[at + from.length():]
      }
      None => {
        out.write_string(rest.to_owned())
        break
      }
    }
  }
  out.to_string()
}

///|
fn skill_readme() -> String {
  let text =
    $|# EverOS memory for SeekMoon
    $|
    $|An agent skill: EverOS long-term memory (API v2 — EverOS Cloud or self-hosted
    $|open-source EverOS) for [SeekMoon](https://github.com/moonbitlang/openseek).
    $|
    $|`SKILL.md` is the usage guide. `mcp.json` registers the `\{ServerName}` MCP
    $|server through `moonx` — no machine-specific paths and no plaintext secrets.
    $|
    $|## Setup
    $|
    $|```bash
    $|# EverOS Cloud (get a key at https://everos.evermind.ai/api-keys)
    $|moonx \{coordinate()} auth set-key --api-key sk-...
    $|
    $|# Or self-hosted EverOS (no API key needed)
    $|moonx \{coordinate()} auth set-key --base-url http://127.0.0.1:8000
    $|```
    $|
    $|Unpack this directory into a skills library (`~/.openseek/skills/`, a
    $|workspace's `.openseek/skills/`, or any `--skills-dir`); run
    $|`moonx \{coordinate()} doctor` to verify connectivity.
    $|
    $|Source and issues: <https://github.com/chaijie2018/EverOS-for-SeekMoon>
    $|
    $|Licensed under Apache-2.0.
  text
}

///|
fn valid_skill_name(name : String) -> Bool {
  let n = name.length()
  if n < 1 || n > 64 {
    return false
  }
  let mut prev_hyphen = false
  let mut i = 0
  while i < n {
    match name.get_char(i) {
      Some(c) => {
        let allowed = (c >= 'a' && c <= 'z') ||
          (c >= '0' && c <= '9') ||
          c == '-'
        if !allowed {
          return false
        }
        if c == '-' && (i == 0 || prev_hyphen) {
          return false
        }
        prev_hyphen = c == '-'
      }
      None => return false
    }
    i += 1
  }
  !prev_hyphen
}

///|
fn description_of(skill : String) -> String? {
  for line in skill.split("\n") {
    let line = line.to_owned()
    if line.has_prefix("description:") {
      return Some(line[12:].trim().to_owned())
    }
  }
  None
}

///|
fn publish_problems(skill : String) -> Array[String] {
  let problems : Array[String] = []
  if !valid_skill_name(SkillDirName) {
    problems.push(
      "name \"\{SkillDirName}\" must be 1-64 lowercase letters, digits and single hyphens",
    )
  }
  match description_of(skill) {
    Some(text) =>
      if text.is_blank() {
        problems.push("description is empty")
      } else if text.length() > 1024 {
        problems.push(
          "description is \{text.length()} characters; the limit is 1024",
        )
      }
    None => problems.push("SKILL.md has no description line in its frontmatter")
  }
  if skill.length() > 262_144 {
    problems.push("SKILL.md is \{skill.length()} bytes; the limit is 256 KiB")
  }
  problems
}
