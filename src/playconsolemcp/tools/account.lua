-- Profiles, status, apps, users and grants.
local config = require("playconsolemcp.config")
local tool = require("playconsolemcp.tool")

local M = {}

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
end

return M
