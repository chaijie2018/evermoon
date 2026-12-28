# Publishing `evermoon`

Shipping this skill is two releases in order:

1. **The MoonBit module** (`chaijie2018/evermoon`) to mooncakes,
   so `moonx` can resolve `chaijie2018/evermoon/cmd/evermoon@<version>`.
2. **The skill directory** (`SKILL.md` + `mcp.json` + `README.md`) to the
   MoonBit skills marketplace.

## 1. Check versions and tests

Keep `moon.mod` (`version`) and `config/settings.mbt` (`Version`) aligned, then
refresh `docs/SKILL.md` and run the full check:

```bash
moon run tools/gen-skill
moon check
moon fmt --check
moon test
```

## 2. Publish the MoonBit module first

```bash
moon publish
```

## 3. Build and publish the skill archive

```bash
moon run tools/gen-skill -- --out _build/publish/evermoon
```

Verify `_build/publish/evermoon/` contains `SKILL.md`, `mcp.json` (with
the `moonx` coordinate and zero secrets), and `README.md`, then publish via the
skills CLI:

```bash
moon install moonbit-community/skills
skills publish _build/publish/evermoon --version 0.2.2
```

`skills` reads `credentials.json` from the Moon home directory and does not
always find it on its own — it then says "Moon credentials are required".
Point it at the directory `moon login` wrote to:

```bash
skills --moon-home ~/.moon publish --version 0.2.1 _build/publish/evermoon
```

The published version is immutable, so verify the bundle first:
`skills download OWNER/NAME@VERSION --extract DIR` returns exactly what the
registry serves.
