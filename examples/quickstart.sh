#!/usr/bin/env bash
set -euo pipefail

echo "=== 1. Preview importing sample SeekMoon session (--dry-run) ==="
moon run cmd/everos-seekmoon -- import sessions \
  --store examples/sessions \
  --dry-run \
  --format json

echo ""
echo "=== 2. Verify MCP stdio handshake (initialize + tools/list) ==="
printf '%s\n%s\n' \
  '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26"}}' \
  '{"jsonrpc":"2.0","id":2,"method":"tools/list"}' \
  | EVEROS_BASE_URL=http://127.0.0.1:8000 moon run cmd/everos-seekmoon -- mcp serve
