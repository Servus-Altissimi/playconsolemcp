-- Registers one tool with the arguments every tool shares (profile, package)
-- and, for an action-enum tool, dispatches on `action`. Handlers get
-- (args, env): env.profile is the resolved profile, env.package() the app
-- package (argument, else the profile's default) and fails when there is none.
local mcp = require("rocksmcp")
local json = require("dkjson")
local config = require("playconsolemcp.config")
local client = require("playconsolemcp.client")
local util = require("playconsolemcp.util")

local S = mcp.schema
local M = {}

-- largest result text handed to the client; above it the call fails and says how to narrow it
M.MAX_RESULT = 256 * 1024

M.PROFILE = S.str("Profile from the playconsolemcp config (profiles lists them); default $PLAYCONSOLE_PROFILE, " ..
  "else the config's default_profile")
M.PACKAGE = S.str("App package name, e.g. com.example.app; default: the profile's package")
M.DRY_RUN = S.bool("Return the exact requests that would be sent and send no change")
M.CONFIRM = S.bool("Required true for irreversible actions")
M.EDIT_ID = S.str("Work inside this open edit and do not commit it (see edits). Omit to open, apply and " ..
  "commit (writes) or open and discard (reads) an edit within this one call")
M.NOT_FOR_REVIEW = S.bool("On commit, pass changesNotSentForReview=true (needed when Play rejects a commit " ..
  "with 'changes cannot be sent for review automatically')")

function M.env(args)
  local name = args.profile
  if not util.present(name) then
    name = nil
  elseif not config.valid_profile(name) then
    util.fail("profile must be a plain name such as main")
  end
  local profile = config.resolve(name)
  local env = { profile = profile }
  function env.session(dry_run) return client.session(profile, dry_run == true) end
  function env.package()
    local p = args.package
    if not util.present(p) then p = profile.package end
    if p == nil then
      util.fail(("package is required (profile %s has no default package)"):format(profile.name))
    end
    if not config.valid_package(p) then util.fail("package is not a valid application id: " .. tostring(p)) end
    return p
  end
  function env.developer()
    local d = profile.developer_id
    if not d then
      util.fail(("profile %s has no developer_id (the number in the Play Console URL " ..
        "play.google.com/console/developers/<id>); add it to the config or set PLAYCONSOLE_DEVELOPER_ID"):format(profile.name))
    end
    if not tostring(d):match("^%d+$") then util.fail("developer_id must be digits") end
    return tostring(d)
  end
  return env
end

local function keys(t)
  local out = {}
  for k in pairs(t) do out[#out + 1] = k end
  table.sort(out)
  return out
end

-- def: { name, description, props, required?, handler(args, env) | actions = {name = fn},
--        read_only?, destructive?, idempotent?, no_package? }
function M.define(srv, def)
  local props = {}
  for k, v in pairs(def.props or {}) do props[k] = v end
  props.profile = M.PROFILE
  if not def.no_package then props.package = M.PACKAGE end
  local required = def.required or {}
  local run = def.handler
  if def.actions then
    local names = def.action_order or keys(def.actions)
    props.action = S.enum(names, "What to do")
    required = { "action", table.unpack(required) }
    run = function(args, env)
      local action = util.enum(args, "action", names, true)
      return def.actions[action](args, env)
    end
  end
  srv:tool{
    name = def.name,
    description = def.description,
    input = S.obj(props, required),
    annotations = {
      title = def.title,
      readOnlyHint = def.read_only == true,
      destructiveHint = def.destructive == true,
      idempotentHint = def.idempotent == true,
      openWorldHint = def.open_world ~= false,
    },
    handler = function(args)
      if type(args) ~= "table" then util.fail("arguments must be an object") end
      -- a dry_run of "true" must never pass for a real run
      for name, schema in pairs(props) do
        if schema.type == "boolean" then util.bool(args, name) end
      end
      local res = run(args, M.env(args))
      if res == nil then res = util.object({ ok = true }) end
      local text = json.encode(res)
      if #text > M.MAX_RESULT then
        util.fail(("Result is %d bytes, over the %d byte cap; narrow it (limit, regions, locales, ids)")
          :format(#text, M.MAX_RESULT))
      end
      -- always our own content block, so a result field named `content` is data
      return { content = util.array({ { type = "text", text = text } }) }
    end,
  }
end

return M
