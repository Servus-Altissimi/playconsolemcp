-- Service-account auth: mint an RS256 JWT, trade it for an access token, keep
-- the token in memory until shortly before it expires. Nothing is written to
-- disk, and no field of the key file except client_email ever leaves here.
local json = require("dkjson")
local http = require("playconsolemcp.http")
local config = require("playconsolemcp.config")

local M = {}

M.SCOPES = {
  "https://www.googleapis.com/auth/androidpublisher",
  "https://www.googleapis.com/auth/playdeveloperreporting",
}
M.NOW = os.time
M.LIFETIME = 3600

local cache = {}

local B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_"

function M.base64url(s)
  local out = {}
  for i = 1, #s, 3 do
    local a, b, c = s:byte(i, i + 2)
    local n = (a << 16) | ((b or 0) << 8) | (c or 0)
    local chars = 2 + (b and 1 or 0) + (c and 1 or 0)
    for j = 1, chars do
      local idx = (n >> (18 - 6 * (j - 1))) & 63
      out[#out + 1] = B64:sub(idx + 1, idx + 1)
    end
  end
  return table.concat(out)
end

-- RS256 signature over data with a PEM private key
function M.sign(pem, data)
  local pkey = require("openssl.pkey")
  local digest = require("openssl.digest")
  local ok, key = pcall(pkey.new, pem, "PEM", "private")
  if not ok then error("The service-account private_key could not be loaded", 0) end
  local d = digest.new("sha256")
  d:update(data)
  return key:sign(d)
end

-- the parts of a service-account file this module needs; fails naming the
-- path and the problem, never the contents
function M.load(path)
  if not path then
    error("No service-account credentials: set credentials in the profile, or PLAYCONSOLE_CREDENTIALS", 0)
  end
  local raw, err = config.read_file(path)
  if not raw then error(("Cannot read credentials %s (%s)"):format(path, tostring(err)), 0) end
  local data = json.decode(raw)
  if type(data) ~= "table" then error(("Credentials %s are not valid JSON"):format(path), 0) end
  if data.type ~= "service_account" then
    error(("Credentials %s are not a service-account key (type %s)"):format(path, tostring(data.type)), 0)
  end
  if type(data.client_email) ~= "string" or type(data.private_key) ~= "string" then
    error(("Credentials %s lack client_email or private_key"):format(path), 0)
  end
  local token_uri = data.token_uri or "https://oauth2.googleapis.com/token"
  if type(token_uri) ~= "string" or not token_uri:match("^https://[%w.-]+%.googleapis%.com/") then
    error(("Credentials %s name an unexpected token_uri"):format(path), 0)
  end
  return { client_email = data.client_email, private_key = data.private_key, token_uri = token_uri,
    project_id = data.project_id }
end

function M.assertion(sa, now)
  local header = M.base64url(json.encode({ alg = "RS256", typ = "JWT" }))
  local claims = M.base64url(json.encode({
    iss = sa.client_email,
    scope = table.concat(M.SCOPES, " "),
    aud = sa.token_uri,
    iat = now,
    exp = now + M.LIFETIME,
  }))
  local signing_input = header .. "." .. claims
  return signing_input .. "." .. M.base64url(M.sign(sa.private_key, signing_input))
end

local function exchange(sa)
  local now = M.NOW()
  local res, err = http.request{
    method = "POST",
    url = sa.token_uri,
    headers = { ["content-type"] = "application/x-www-form-urlencoded" },
    body = http.encode_query{
      grant_type = "urn:ietf:params:oauth:grant-type:jwt-bearer",
      assertion = M.assertion(sa, now),
    },
  }
  if not res then error("Token request failed: " .. tostring(err), 0) end
  local data = json.decode(res.body or "")
  if res.status ~= 200 or type(data) ~= "table" or type(data.access_token) ~= "string" then
    local why = type(data) == "table" and (data.error_description or data.error) or "unreadable response"
    error(("Token request rejected (HTTP %s): %s"):format(tostring(res.status), tostring(why)), 0)
  end
  return { access_token = data.access_token, expires_at = now + (tonumber(data.expires_in) or 3600) }
end

-- a valid bearer token for the profile, from cache when it has more than 60s left
function M.token(profile)
  local path = profile.credentials
  local hit = path and cache[path]
  if hit and hit.expires_at - 60 > M.NOW() then return hit.access_token end
  local tok = exchange(M.load(path))
  cache[path] = tok
  return tok.access_token
end

function M.identity(profile)
  local sa = M.load(profile.credentials)
  return { client_email = sa.client_email, project_id = sa.project_id }
end

function M.forget()
  cache = {}
end

return M
