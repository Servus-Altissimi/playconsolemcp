local json = require("dkjson")
local config = require("playconsolemcp.config")

local H = {}

-- feed one message table, return array of decoded out-messages
function H.rpc(session, msg)
  local outs = session:feed(json.encode(msg))
  local decoded = {}
  for i, line in ipairs(outs) do decoded[i] = json.decode(line, 1, json.null) end
  return decoded
end

function H.init(session)
  local r = H.rpc(session, {
    jsonrpc = "2.0", id = 1, method = "initialize",
    params = {
      protocolVersion = "2025-06-18",
      capabilities = setmetatable({}, { __jsontype = "object" }),
      clientInfo = { name = "test", version = "0" },
    },
  })
  H.rpc(session, { jsonrpc = "2.0", method = "notifications/initialized" })
  return r[1].result
end

-- raw response and the decoded tool result (or its error text)
function H.call(session, id, name, args)
  local r = H.rpc(session, { jsonrpc = "2.0", id = id, method = "tools/call",
    params = { name = name, arguments = args or setmetatable({}, { __jsontype = "object" }) } })[1]
  local text = r.result and r.result.content[1].text
  if r.result and r.result.isError then return r, text end
  return r, text and json.decode(text, 1, json.null) or text
end

function H.tmpfile(content, suffix)
  local path = os.tmpname() .. (suffix or "")
  local f = assert(io.open(path, "wb"))
  f:write(content or "")
  f:close()
  return path
end

-- a fixed environment: the given variables and nothing else
function H.use_env(vars)
  config.getenv = function(name) return vars[name] end
end

-- write `data` as the config file (nil: no file) and point config at it
local made = {}
function H.use_config(data)
  local path = H.tmpfile(data and json.encode(data) or nil)
  made[#made + 1] = path
  if data == nil then os.remove(path) end
  config.path = function() return path end
  return path
end

-- remove only the temp configs use_config made, never config.path()
function H.drop_configs()
  for _, p in ipairs(made) do os.remove(p) end
  made = {}
end

-- Replace http.request with a scripted fake. `script` is a list of responses
-- or functions(rec) -> response. Returns the recorded requests.
function H.fake_http(script)
  local http = require("playconsolemcp.http")
  local calls, n = {}, 0
  http.request = function(req)
    n = n + 1
    local rec = { method = req.method or "GET", url = req.url, headers = req.headers, body = req.body,
      file = req.file }
    calls[#calls + 1] = rec
    local step = script[n]
    if step == nil then error("unexpected http call #" .. n .. " " .. rec.method .. " " .. req.url) end
    if type(step) == "function" then step = step(rec) end
    if step.err then return nil, step.err end
    return step
  end
  return calls
end

function H.ok(body, status)
  return { status = status or 200, headers = {}, body = body ~= nil and json.encode(body) or "" }
end

function H.google_error(status, message, reason)
  return { status = status, headers = {}, body = json.encode({
    error = { code = status, message = message, status = reason } }) }
end

-- { method, path (after the API root, no query), query (decoded), body (decoded) }
function H.shape(rec)
  local http = require("playconsolemcp.http")
  local url, qs = rec.url:match("^([^?]*)%??(.*)$")
  local path = url:gsub("^https://[^/]+/", "")
  return { method = rec.method, path = path, query = http.decode_query(qs),
    body = rec.body and rec.body ~= "" and json.decode(rec.body, 1, json.null) or nil }
end

-- Inside a describe, given its before_each and after_each: a fresh MCP
-- session per test with a config naming one profile, a fake access token and
-- no environment. Returns call(name, args) -> response, decoded result.
function H.tools(before_each, after_each, profile)
  local auth = require("playconsolemcp.auth")
  local http = require("playconsolemcp.http")
  local e, saved
  before_each(function()
    saved = { auth.token, http.request, config.path, config.getenv }
    auth.token = function() return "tok" end
    H.use_env({})
    H.use_config({ default_profile = "main", profiles = { main = profile or {
      credentials = "/nonexistent/sa.json", package = "com.example.app", developer_id = "42" } } })
    e = require("playconsolemcp").server():engine()
    H.init(e)
  end)
  after_each(function()
    H.drop_configs()
    auth.token, http.request, config.path, config.getenv = table.unpack(saved)
  end)
  local n = 100
  return function(name, args)
    n = n + 1
    return H.call(e, n, name, args)
  end
end

return H
