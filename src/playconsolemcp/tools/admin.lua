-- Account administration: users and their app grants, device tier configs,
-- app recovery actions.
local mcp = require("rocksmcp")
local client = require("playconsolemcp.client")
local tool = require("playconsolemcp.tool")
local util = require("playconsolemcp.util")

local S = mcp.schema
local M = {}

M.MAX_USERS = 1000

local function users_path(env, email, suffix)
  if email then return client.path("developers/%s/users/%s", env.developer(), email) .. (suffix or "") end
  return client.path("developers/%s/users", env.developer())
end

local function email(args)
  local e = util.str(args, "email", true)
  if not e:match("^[^@%s]+@[^@%s]+%.[^@%s]+$") then util.fail("email must be an email address") end
  return e
end

local function user_shape(u)
  local grants = util.array()
  for _, g in ipairs(u.grants or {}) do
    grants[#grants + 1] = { package = g.packageName, permissions = g.appLevelPermissions or util.array() }
  end
  return { email = u.email, access_state = u.accessState, permissions = u.developerAccountPermissions or util.array(),
    expires = u.expirationTime, partial = u.partial, grants = grants }
end

local function write(args, env, req, guard, done)
  util.need_confirm(args, guard)
  local s = env.session(args.dry_run == true)
  local r = s:write(req)
  if s.dry_run then return s:plan() end
  return done(r)
end

local USER_ACTIONS = {
  list = function(args, env)
    local s = env.session()
    local out, token = util.array(), nil
    repeat
      -- Play rejects any page size but -1 (all users) on this endpoint
      local page = s:send{ path = users_path(env), query = { pageSize = -1, pageToken = token } } or {}
      for _, u in ipairs(page.users or {}) do
        if #out < M.MAX_USERS then out[#out + 1] = user_shape(u) end
      end
      token = page.nextPageToken
    until not token or token == "" or #out >= M.MAX_USERS
    return { count = #out, users = out }
  end,
  create = function(args, env)
    local e = email(args)
    local body = { email = e, developerAccountPermissions = util.array(util.copy(util.strings(args, "permissions") or {})),
      expirationTime = util.str(args, "expiration_time") }
    return write(args, env, { method = "POST", path = users_path(env), body = body },
      "Inviting " .. e .. " to the developer account", function(r) return { created = user_shape(r or body) } end)
  end,
  update = function(args, env)
    local e = email(args)
    local body, fields = {}, {}
    local perms = util.strings(args, "permissions")
    if perms then body.developerAccountPermissions = util.array(util.copy(perms)); fields[#fields + 1] = "developerAccountPermissions" end
    local exp = util.str(args, "expiration_time")
    if exp then body.expirationTime = exp; fields[#fields + 1] = "expirationTime" end
    if #fields == 0 then util.fail("give permissions or expiration_time") end
    return write(args, env, { method = "PATCH", path = users_path(env, e), body = body,
      query = { updateMask = table.concat(fields, ",") } },
      "Changing " .. e .. "'s account permissions", function(r) return { updated = user_shape(r or body) } end)
  end,
  delete = function(args, env)
    local e = email(args)
    return write(args, env, { method = "DELETE", path = users_path(env, e) },
      "Removing " .. e .. " from the developer account", function() return { email = e, removed = true } end)
  end,
  grant = function(args, env)
    local e = email(args)
    local perms = util.strings(args, "permissions", true)
    local body = { packageName = env.package(), appLevelPermissions = util.array(util.copy(perms)) }
    return write(args, env, { method = "POST", path = users_path(env, e, "/grants"), body = body },
      ("Granting %s access to %s"):format(e, env.package()), function(r)
        return { email = e, package = env.package(), permissions = (r or body).appLevelPermissions }
      end)
  end,
  update_grant = function(args, env)
    local e = email(args)
    local perms = util.strings(args, "permissions", true)
    return write(args, env, { method = "PATCH", path = users_path(env, e, client.path("/grants/%s", env.package())),
      body = { appLevelPermissions = util.array(util.copy(perms)) }, query = { updateMask = "appLevelPermissions" } },
      ("Changing %s's access to %s"):format(e, env.package()), function(r)
        return { email = e, package = env.package(), permissions = r and r.appLevelPermissions or perms }
      end)
  end,
  revoke = function(args, env)
    local e = email(args)
    return write(args, env, { method = "DELETE", path = users_path(env, e, client.path("/grants/%s", env.package())) },
      ("Revoking %s's access to %s"):format(e, env.package()), function()
        return { email = e, package = env.package(), revoked = true }
      end)
  end,
}

-- device tiers --------------------------------------------------------------

local function tiers_path(env, id)
  if id then return client.path("applications/%s/deviceTierConfigs/%s", env.package(), id) end
  return client.path("applications/%s/deviceTierConfigs", env.package())
end

local TIER_ACTIONS = {
  list = function(args, env)
    local r = env.session():send{ path = tiers_path(env), query = {
      pageSize = util.clamp(util.int(args, "limit"), 1, 100, 20), pageToken = util.str(args, "page_token") } } or {}
    local out = util.array()
    for _, c in ipairs(r.deviceTierConfigs or {}) do
      local groups = util.array()
      for _, g in ipairs(c.deviceGroups or {}) do groups[#groups + 1] = g.name end
      out[#out + 1] = { id = c.deviceTierConfigId, groups = groups,
        tiers = c.deviceTierSet and c.deviceTierSet.deviceTiers and #c.deviceTierSet.deviceTiers or 0 }
    end
    return { count = #out, configs = out, next_page_token = r.nextPageToken }
  end,
  get = function(args, env)
    return { config = env.session():send{ path = tiers_path(env, util.str(args, "config_id", true)) } }
  end,
  create = function(args, env)
    local cfg = util.copy(util.record(args, "config", true))
    local s = env.session(args.dry_run == true)
    local r = s:write{ method = "POST", path = tiers_path(env), body = cfg,
      query = { allowUnknownDevices = args.allow_unknown_devices == true and "true" or nil } }
    if s.dry_run then return s:plan() end
    return { created = r and r.deviceTierConfigId, config = r }
  end,
}

-- app recovery --------------------------------------------------------------

local function recovery_path(env, id, verb)
  if id then return client.path("applications/%s/appRecoveries/%s:" .. verb, env.package(), id) end
  return client.path("applications/%s/appRecoveries", env.package())
end

local function recovery_shape(a)
  return { id = a.appRecoveryId, status = a.status, created = a.createTime, deployed = a.deployTime,
    cancelled = a.cancelTime, targeting = a.targeting, remote_in_app_update = a.remoteInAppUpdateData }
end

local function recovery_id(args)
  local id = util.str(args, "recovery_id", true)
  if not id:match("^%d+$") then util.fail("recovery_id must be the numeric id from recovery list") end
  return id
end

local RECOVERY_ACTIONS = {
  list = function(args, env)
    local r = env.session():send{ path = recovery_path(env), query = { versionCode = util.int(args, "version_code", true) } } or {}
    local out = util.array()
    for _, a in ipairs(r.recoveryActions or {}) do out[#out + 1] = recovery_shape(a) end
    return { count = #out, actions = out }
  end,
  create = function(args, env)
    local body = {
      targeting = util.copy(util.record(args, "targeting", true)),
      remoteInAppUpdate = { isRemoteInAppUpdateRequested = true },
    }
    local s = env.session(args.dry_run == true)
    local r = s:write{ method = "POST", path = recovery_path(env), body = body }
    if s.dry_run then return s:plan() end
    return { created = r and recovery_shape(r), note = "A draft: deploy it to make it reach users" }
  end,
  add_targeting = function(args, env)
    local id = recovery_id(args)
    local update = util.copy(util.record(args, "targeting_update", true))
    return write(args, env, { method = "POST", path = recovery_path(env, id, "addTargeting"),
      body = { targetingUpdate = update } }, "Widening a recovery action (a deployed one reaches more users at once)",
      function() return { id = id, targeting_added = true } end)
  end,
  deploy = function(args, env)
    local id = recovery_id(args)
    return write(args, env, { method = "POST", path = recovery_path(env, id, "deploy"), body = util.object() },
      "Deploying a recovery action (it prompts real users to update)", function() return { id = id, deployed = true } end)
  end,
  cancel = function(args, env)
    local id = recovery_id(args)
    return write(args, env, { method = "POST", path = recovery_path(env, id, "cancel"), body = util.object() },
      "Cancelling a recovery action", function() return { id = id, cancelled = true } end)
  end,
}

function M.register(srv)
  tool.define(srv, {
    name = "users",
    title = "Users and access",
    description = "People with access to the developer account (needs the profile's developer_id). list: " ..
      "everyone with account permissions and per-app grants. create / update / delete: account-level " ..
      "users, permissions[] like CAN_VIEW_FINANCIAL_DATA_GLOBAL. grant / update_grant / revoke: app-level " ..
      "permissions[] (e.g. CAN_REPLY_TO_REVIEWS, CAN_MANAGE_TRACK_APKS) on package. Every write needs " ..
      "confirm=true.",
    action_order = { "list", "create", "update", "delete", "grant", "update_grant", "revoke" },
    actions = USER_ACTIONS,
    destructive = true,
    props = {
      email = S.str("User email"),
      permissions = S.arr(S.str(), "Account permissions (create, update) or app permissions (grant, update_grant)"),
      expiration_time = S.str("Access expiry, RFC 3339"),
      dry_run = tool.DRY_RUN,
      confirm = tool.CONFIRM,
    },
  })

  tool.define(srv, {
    name = "device_tiers",
    title = "Device tiers",
    description = "Device tier configurations for tiered asset delivery. list, get (config_id), create " ..
      "(config{deviceGroups, deviceTierSet, userCountrySets} in the API's shape; configs cannot be edited " ..
      "or deleted once made).",
    action_order = { "list", "get", "create" },
    actions = TIER_ACTIONS,
    props = {
      config_id = S.str("Config id (get)"),
      config = S.obj({}, nil, "Config in the API's shape (create)"),
      allow_unknown_devices = S.bool("Allow device models Play does not know (create)"),
      limit = S.int("List size (default 20, max 100)"),
      page_token = S.str("Continue from next_page_token"),
      dry_run = tool.DRY_RUN,
    },
  })

  tool.define(srv, {
    name = "recovery",
    title = "App recovery",
    description = "App recovery actions: prompt users on a broken version to update. list (required " ..
      "version_code), create a draft (targeting{versionList{versionCodes}, regions, androidSdks} in the API's " ..
      "shape), add_targeting (targeting_update, confirm=true), deploy (confirm=true), cancel (confirm=true).",
    action_order = { "list", "create", "add_targeting", "deploy", "cancel" },
    actions = RECOVERY_ACTIONS,
    destructive = true,
    props = {
      recovery_id = S.str("Recovery action id"),
      version_code = S.int("Actions for this version code (list; required by Play)"),
      targeting = S.obj({}, nil, "Targeting in the API's shape (create)"),
      targeting_update = S.obj({}, nil, "TargetingUpdate in the API's shape (add_targeting)"),
      dry_run = tool.DRY_RUN,
      confirm = tool.CONFIRM,
    },
  })
end

return M
