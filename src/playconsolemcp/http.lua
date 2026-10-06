-- The only module that does socket IO. Tests replace M.request.
local https = require("ssl.https")
local ltn12 = require("ltn12")

local M = {}

M.TIMEOUT = tonumber(os.getenv("PLAYCONSOLE_HTTP_TIMEOUT")) or 60
M.UPLOAD_TIMEOUT = tonumber(os.getenv("PLAYCONSOLE_UPLOAD_TIMEOUT")) or 900

local CA_FILES = {
  "/etc/ssl/certs/ca-certificates.crt",
  "/etc/ssl/cert.pem",
  "/etc/pki/tls/certs/ca-bundle.crt",
}

local cafile
local function ca()
  if cafile == nil then
    cafile = os.getenv("SSL_CERT_FILE") or false
    if not cafile then
      for _, p in ipairs(CA_FILES) do
        local f = io.open(p, "rb")
        if f then f:close() cafile = p break end
      end
    end
  end
  return cafile or nil
end

-- req: { method?, url, headers?, body? (string), file? (path streamed as the body), timeout? }
-- returns { status, headers, body } or nil, err. No retries: a timed-out
-- write may already have been applied.
function M.request(req)
  https.TIMEOUT = req.timeout or (req.file and M.UPLOAD_TIMEOUT) or M.TIMEOUT
  local headers = {}
  for k, v in pairs(req.headers or {}) do headers[k:lower()] = tostring(v) end
  local source
  if req.file then
    local f, err = io.open(req.file, "rb")
    if not f then return nil, "cannot open " .. req.file .. ": " .. tostring(err) end
    headers["content-length"] = tostring(f:seek("end"))
    f:seek("set")
    source = ltn12.source.file(f)
  elseif req.body then
    source = ltn12.source.string(req.body)
    headers["content-length"] = tostring(#req.body)
  elseif req.method and req.method ~= "GET" and req.method ~= "DELETE" then
    headers["content-length"] = "0"
  end
  local chunks = {}
  local ok, status, rheaders = https.request{
    url = req.url,
    method = req.method or "GET",
    headers = headers,
    source = source,
    sink = ltn12.sink.table(chunks),
    verify = "peer",
    cafile = ca(),
    capath = os.getenv("SSL_CERT_DIR"),
  }
  if not ok then return nil, tostring(status) end
  return { status = status, headers = rheaders or {}, body = table.concat(chunks) }
end

function M.escape(s)
  return (tostring(s):gsub("[^%w%-%._~]", function(c)
    return string.format("%%%02X", c:byte())
  end))
end

function M.unescape(s)
  return (s:gsub("%+", " "):gsub("%%(%x%x)", function(h)
    return string.char(tonumber(h, 16))
  end))
end

-- sorted, stable; an array value repeats its key (Google's multi-value form)
function M.encode_query(params)
  local keys = {}
  for k, v in pairs(params or {}) do
    if v ~= nil then keys[#keys + 1] = k end
  end
  table.sort(keys)
  local parts = {}
  for _, k in ipairs(keys) do
    local v = params[k]
    if type(v) == "table" then
      for _, x in ipairs(v) do parts[#parts + 1] = M.escape(k) .. "=" .. M.escape(tostring(x)) end
    else
      parts[#parts + 1] = M.escape(k) .. "=" .. M.escape(tostring(v))
    end
  end
  return table.concat(parts, "&")
end

-- repeated keys collect into an array
function M.decode_query(qs)
  local out = {}
  for pair in (qs or ""):gmatch("[^&]+") do
    local k, v = pair:match("^([^=]*)=?(.*)$")
    k, v = M.unescape(k), M.unescape(v)
    if out[k] == nil then
      out[k] = v
    elseif type(out[k]) == "table" then
      table.insert(out[k], v)
    else
      out[k] = { out[k], v }
    end
  end
  return out
end

return M
