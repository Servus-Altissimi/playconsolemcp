package = "playconsolemcp"
version = "0.1.0-1"
source = { url = "git+https://github.com/Servus-Altissimi/playconsolemcp.git" }
description = {
  summary = "Google Play Console as an MCP server, in Lua",
  detailed = "MCP server (RocksMCP) for the Google Play Developer and Reporting APIs: store listings, images, " ..
    "tracks, bundle uploads, reviews, vitals, products, subscriptions, purchases, orders and users. Talks to " ..
    "the APIs directly with a service account.",
  homepage = "https://github.com/Servus-Altissimi/playconsolemcp",
  license = "MIT",
}
dependencies = {
  "lua >= 5.4",
  "dkjson >= 2.5",
  "luasocket >= 3.0",
  "luasec >= 1.0",
  "luaossl >= 20200709",
  "rocksmcp >= 0.1.1",
}
build = {
  type = "builtin",
  modules = {
    ["playconsolemcp"] = "src/playconsolemcp/init.lua",
    ["playconsolemcp.auth"] = "src/playconsolemcp/auth.lua",
    ["playconsolemcp.client"] = "src/playconsolemcp/client.lua",
    ["playconsolemcp.config"] = "src/playconsolemcp/config.lua",
    ["playconsolemcp.edits"] = "src/playconsolemcp/edits.lua",
    ["playconsolemcp.http"] = "src/playconsolemcp/http.lua",
    ["playconsolemcp.tool"] = "src/playconsolemcp/tool.lua",
    ["playconsolemcp.util"] = "src/playconsolemcp/util.lua",
    ["playconsolemcp.tools.account"] = "src/playconsolemcp/tools/account.lua",
    ["playconsolemcp.tools.admin"] = "src/playconsolemcp/tools/admin.lua",
    ["playconsolemcp.tools.feedback"] = "src/playconsolemcp/tools/feedback.lua",
    ["playconsolemcp.tools.money"] = "src/playconsolemcp/tools/money.lua",
    ["playconsolemcp.tools.releases"] = "src/playconsolemcp/tools/releases.lua",
    ["playconsolemcp.tools.store"] = "src/playconsolemcp/tools/store.lua",
  },
  install = { bin = { playconsolemcp = "bin/playconsolemcp" } },
}
