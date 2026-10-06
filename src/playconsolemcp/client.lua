-- Every Play API call goes through here: fixed API roots, escaped path
-- segments, the bearer header, and Google's error body turned into one line.
local json = require("dkjson")
local http = require("playconsolemcp.http")
local auth = require("playconsolemcp.auth")
local util = require("playconsolemcp.util")

local M = {}

local function root(name, default)
  local v = os.getenv(name)
  if v == nil or v == "" then return default end
  if not v:match("^https://[%w.-]+$") then
    error(name .. " must be an https:// origin with no path", 0)
  end
  return v
end

M.PUBLISHER = root("PLAYCONSOLE_API_ROOT", "https://androidpublisher.googleapis.com")
M.REPORTING = root("PLAYCONSOLE_REPORTING_ROOT", "https://playdeveloperreporting.googleapis.com")

local PREFIX = {
  publisher = function() return M.PUBLISHER .. "/androidpublisher/v3/" end,
  upload = function() return M.PUBLISHER .. "/upload/androidpublisher/v3/" end,
  reporting = function() return M.REPORTING .. "/v1beta1/" end,
}

-- format a path; every argument is escaped as one segment, so a caller value
-- can never add a segment or a query
function M.path(fmt, ...)
  local args = table.pack(...)
  for i = 1, args.n do args[i] = http.escape(args[i]) end
  return fmt:format(table.unpack(args, 1, args.n))
end

function M.url(api, path, query)
  local prefix = assert(PREFIX[api], "unknown api " .. tostring(api))()
  local qs = query and http.encode_query(query) or ""
  return prefix .. path .. (qs ~= "" and ("?" .. qs) or "")
end

-- "Play API 403 PERMISSION_DENIED: message" from a Google error body
function M.describe_error(res, what)
  local data = json.decode(res.body or "", 1, json.null)
  local e = type(data) == "table" and data.error or nil
  local reason, message
  if type(e) == "table" then
    reason = e.status
    if type(e.errors) == "table" and type(e.errors[1]) == "table" and e.errors[1].reason then
      reason = (reason and (reason .. "/") or "") .. e.errors[1].reason
    end
    message = e.message
  elseif type(e) == "string" then
    reason, message = e, type(data) == "table" and data.error_description or nil
  end
  if not message then
    message = util.truncate((res.body or ""):gsub("%s+", " "), 300)
    if message == "" then message = "no details" end
  end
  return ("Play API %s%s%s: %s"):format(tostring(res.status), reason and (" " .. reason) or "",
    what and (" (" .. what .. ")") or "", message)
end

-- req: { api, method, path, query?, body? (table), file?, mime? }
-- returns the decoded JSON body, or nil for an empty one
function M.send(profile, req)
  local method = req.method or "GET"
  local headers = { authorization = "Bearer " .. auth.token(profile), accept = "application/json" }
  local body
  if req.file then
    headers["content-type"] = req.mime or "application/octet-stream"
  elseif req.body ~= nil then
    body = json.encode(req.body)
    headers["content-type"] = "application/json"
  end
  local res, err = http.request{
    method = method,
    url = M.url(req.api or "publisher", req.path, req.query),
    headers = headers,
    body = body,
    file = req.file,
  }
  local what = method .. " " .. req.path
  if not res then error(("Play API request failed (%s): %s"):format(what, tostring(err)), 0) end
  if type(res.status) ~= "number" or res.status >= 300 then error(M.describe_error(res, what), 0) end
  if res.body == nil or res.body:match("^%s*$") then return nil end
  local data = json.decode(res.body, 1, json.null)
  if data == nil then error(("Play API returned a body that is not JSON (%s)"):format(what), 0) end
  return data
end

-- A session for one tool call. send() always goes out (reads, and opening or
-- discarding an edit, which change nothing); write() is recorded instead of
-- sent on a dry run. On a dry run, recorded paths show a temporary edit's id
-- as {edit_id}, since a real run opens its own.
function M.session(profile, dry_run)
  local s = { dry_run = dry_run == true, planned = util.array(), aliases = {} }

  function s:send(req) return M.send(profile, req) end

  function s:write(req)
    if not self.dry_run then return M.send(profile, req) end
    local path = req.path
    for real, alias in pairs(self.aliases) do
      path = path:gsub(real:gsub("%p", "%%%0"), alias)
    end
    self.planned[#self.planned + 1] = {
      method = req.method,
      url = M.url(req.api or "publisher", path, req.query),
      body = req.body,
      file = req.file,
    }
    return nil
  end

  -- the result shape for a dry run
  function s:plan(extra)
    local out = { dry_run = true, requests = self.planned }
    for k, v in pairs(extra or {}) do out[k] = v end
    return out
  end

  return s
end

return M
