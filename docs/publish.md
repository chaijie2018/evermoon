# Publishing `everos-seekmoon`

Shipping this skill is two releases in order:

1. **The MoonBit module** (`chaijie2018/EverOS-for-SeekMoon`) to mooncakes,
   so `moonx` can resolve `chaijie2018/EverOS-for-SeekMoon/cmd/everos-seekmoon@<version>`.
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
moon run tools/gen-skill -- --out _build/publish/everos-seekmoon
```

Verify `_build/publish/everos-seekmoon/` contains `SKILL.md`, `mcp.json` (with
the `moonx` coordinate and zero secrets), and `README.md`, then publish via the
skills CLI:

```bash
moon install moonbit-community/skills
skills publish _build/publish/everos-seekmoon --version 0.2.0
```
