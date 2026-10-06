#!/bin/sh
# Opt-in live check: read-only calls against the real account of the default
# profile (or $PLAYCONSOLE_PROFILE). Sends no change. Exits non-zero on any error.
set -e
cd "$(dirname "$0")/.."
calls='status {}
apps {}
app_details {"action":"get"}
listings {"action":"list"}
tracks {"action":"list"}
bundles {"action":"list","limit":3}
reviews {"action":"list","limit":3}
vitals {"action":"overview"}
products {"action":"list"}
subscriptions {"action":"list"}'
{
  printf '%s\n' '{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"live","version":"0"}}}' \
    '{"jsonrpc":"2.0","method":"notifications/initialized"}'
  i=1
  printf '%s\n' "$calls" | while read -r name args; do
    printf '{"jsonrpc":"2.0","id":%d,"method":"tools/call","params":{"name":"%s","arguments":%s}}\n' "$i" "$name" "$args"
    i=$((i + 1))
  done
} | bin/playconsolemcp | lua5.4 -e '
  package.path = "./.rocks/share/lua/5.4/?.lua;" .. package.path
  local json = require("dkjson")
  local names, failed = {}, 0
  for line in io.lines() do
    local m = json.decode(line)
    if m.id and m.id > 0 then
      local r = m.result or {}
      local text = r.content and r.content[1].text or json.encode(m.error)
      local bad = r.isError or m.error
      if not bad and m.id == 1 then bad = not json.decode(text).ok end
      if bad then failed = failed + 1 end
      print((bad and "FAIL " or "ok   ") .. m.id .. "  " .. text:sub(1, 160):gsub("\n", " "))
    end
  end
  os.exit(failed == 0 and 0 or 1)'
