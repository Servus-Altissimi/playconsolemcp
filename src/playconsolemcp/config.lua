-- Profiles: which service account, app and developer account a call acts for.
-- $XDG_CONFIG_HOME/playconsolemcp/config.json (else ~/.config/playconsolemcp):
--   { "default_profile": "main",
--     "profiles": { "main": { "credentials": "~/sa.json", "package": "com.x",
--                             "developer_id": "123" } } }
-- Fields a profile leaves out fall back to PLAYCONSOLE_CREDENTIALS (else
-- GOOGLE_APPLICATION_CREDENTIALS), PLAYCONSOLE_PACKAGE and
-- PLAYCONSOLE_DEVELOPER_ID. The profile is the tool's `profile` argument, else
-- $PLAYCONSOLE_PROFILE, else the file's default_profile, else "default".
local json = require("dkjson")

local M = {}

M.VERSION = "0.1.0"
M.DEFAULT_PROFILE = "default"

-- tests swap this for a fixed environment
M.getenv = os.getenv

local function env(name)
  local v = M.getenv(name)
  if v and v ~= "" then return v end
  return nil
end

function M.base()
  local xdg = env("XDG_CONFIG_HOME")
  if xdg then return xdg .. "/playconsolemcp" end
  return (env("HOME") or ".") .. "/.config/playconsolemcp"
end

function M.path()
  return env("PLAYCONSOLE_CONFIG") or (M.base() .. "/config.json")
end

function M.read_file(path)
  local f, err = io.open(path, "rb")
  if not f then return nil, err end
  local s = f:read("a")
  f:close()
  return s
end

function M.exists(path)
  local f = io.open(path, "rb")
  if f then f:close() return true end
  return false
end

function M.expand(path)
  if type(path) ~= "string" then return path end
  local home = env("HOME")
  if home and path:sub(1, 2) == "~/" then return home .. path:sub(2) end
  return path
end

function M.valid_profile(name)
  return type(name) == "string" and name:match("^[%w][%w._-]*$") ~= nil
end

function M.valid_package(name)
  return type(name) == "string" and #name <= 255
    and name:match("^[%a][%w_]*%.[%a][%w_.]*$") ~= nil and not name:find("..", 1, true)
    and name:sub(-1) ~= "."
end

-- the parsed config file, or an empty one when there is none
function M.load()
  local path = M.path()
  local raw = M.read_file(path)
  if not raw then return { profiles = {} }, path end
  local data, _, err = json.decode(raw)
  if type(data) ~= "table" then
    error(("Config %s is not valid JSON (%s)"):format(path, tostring(err or "not an object")), 0)
  end
  if data.profiles ~= nil and type(data.profiles) ~= "table" then
    error(("Config %s: profiles must be an object"):format(path), 0)
  end
  data.profiles = data.profiles or {}
  return data, path
end

-- { name, credentials, package, developer_id } for a profile name (or nil
-- for the default one). Unknown explicit names fail; nothing is read from
-- the credentials file here.
function M.resolve(name)
  local data, path = M.load()
  local explicit = name ~= nil
  name = name or env("PLAYCONSOLE_PROFILE") or data.default_profile or M.DEFAULT_PROFILE
  if not M.valid_profile(name) then
    error("profile must be a plain name such as main", 0)
  end
  local p = data.profiles[name]
  if p ~= nil and type(p) ~= "table" then
    error(("Config %s: profile %s must be an object"):format(path, name), 0)
  end
  if p == nil and (explicit or next(data.profiles) ~= nil) and name ~= M.DEFAULT_PROFILE then
    error(("Unknown profile %s; the profiles tool lists them"):format(name), 0)
  end
  p = p or {}
  return {
    name = name,
    credentials = M.expand(p.credentials or env("PLAYCONSOLE_CREDENTIALS") or env("GOOGLE_APPLICATION_CREDENTIALS")),
    package = p.package or env("PLAYCONSOLE_PACKAGE"),
    developer_id = p.developer_id and tostring(p.developer_id) or env("PLAYCONSOLE_DEVELOPER_ID"),
  }
end

-- every configured profile, sorted, with the default flagged; paths only
function M.list()
  local data, path = M.load()
  local default = env("PLAYCONSOLE_PROFILE") or data.default_profile or M.DEFAULT_PROFILE
  local names = {}
  for name in pairs(data.profiles) do names[#names + 1] = name end
  if #names == 0 then names[1] = M.DEFAULT_PROFILE end
  table.sort(names)
  local out = {}
  for i, name in ipairs(names) do
    local ok, p = pcall(M.resolve, name)
    out[i] = ok and {
      name = name,
      default = name == default,
      credentials = p.credentials,
      credentials_found = p.credentials ~= nil and M.exists(p.credentials),
      package = p.package,
      developer_id = p.developer_id,
    } or { name = name, error = tostring(p) }
  end
  return { config = path, profiles = out }
end

return M
