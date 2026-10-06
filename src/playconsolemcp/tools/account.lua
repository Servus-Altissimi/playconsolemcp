-- Profiles, status, apps, users and grants.
local auth = require("playconsolemcp.auth")
local client = require("playconsolemcp.client")
local config = require("playconsolemcp.config")
local edits = require("playconsolemcp.edits")
local tool = require("playconsolemcp.tool")
local util = require("playconsolemcp.util")

local M = {}

M.MAX_APPS = 1000

-- every app the service account can see, following page tokens
function M.apps(s)
  local out, token = {}, nil
  repeat
    local page = s:send{ api = "reporting", path = "apps:search",
      query = { pageSize = 100, pageToken = token } } or {}
    for _, a in ipairs(page.apps or {}) do
      if #out >= M.MAX_APPS then break end
      out[#out + 1] = { package = a.packageName, display_name = a.displayName }
    end
    token = page.nextPageToken
  until not token or token == "" or #out >= M.MAX_APPS
  return out
end

local function status(args, env)
  local p = env.profile
  local checks = util.array()
  local function check(name, fn)
    local ok, msg = pcall(fn)
    checks[#checks + 1] = { check = name, status = ok and "pass" or "fail", message = tostring(msg) }
    return ok
  end
  local s = env.session()
  check("Profile", function()
    return ("%s (config %s)"):format(p.name, config.path())
  end)
  local creds = check("Credentials", function()
    local id = auth.identity(p)
    return ("%s, project %s"):format(id.client_email, tostring(id.project_id))
  end)
  local token = creds and check("Access token", function()
    auth.token(p)
    return "service account accepted"
  end)
  if token then
    check("Reporting API", function()
      return ("%d app(s) visible"):format(#M.apps(s))
    end)
    local ok, pkg = pcall(env.package)
    if ok then
      check("Publisher API", function()
        local d = edits.run(s, pkg, {}, function(id)
          return s:send{ path = edits.base(pkg, id) .. "/details" }
        end)
        return ("%s reachable, default language %s"):format(pkg, tostring(d and d.defaultLanguage))
      end)
    else
      checks[#checks + 1] = { check = "Publisher API", status = "skip", message = tostring(pkg) }
    end
  end
  local passed, failed = 0, 0
  for _, c in ipairs(checks) do
    if c.status == "pass" then passed = passed + 1 elseif c.status == "fail" then failed = failed + 1 end
  end
  return { profile = p.name, ok = failed == 0, passed = passed, failed = failed, checks = checks }
end

function M.register(srv)
  tool.define(srv, {
    name = "profiles",
    title = "List profiles",
    description = "List the configured profiles: credentials file path (never its contents), whether it " ..
      "exists, default package and developer id. Config: $XDG_CONFIG_HOME/playconsolemcp/config.json.",
    no_package = true,
    read_only = true,
    open_world = false,
    handler = function() return config.list() end,
  })

  tool.define(srv, {
    name = "status",
    title = "Check setup",
    description = "Check a profile end to end: config, credentials file, token exchange, Reporting API " ..
      "(lists apps) and Publisher API (opens and discards an edit on the package). Never fails; each check " ..
      "reports pass, fail or skip with the reason. Call this first.",
    read_only = true,
    handler = status,
  })

  tool.define(srv, {
    name = "apps",
    title = "List apps",
    description = "List the apps this service account can see (package and display name), via the " ..
      "Reporting API. Capped at 1000.",
    no_package = true,
    read_only = true,
    handler = function(_, env)
      local apps = M.apps(env.session())
      return { count = #apps, apps = util.array(apps) }
    end,
  })
end

return M
