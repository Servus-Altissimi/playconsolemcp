local H = require("spec.helper")
local tool = require("playconsolemcp.tool")

describe("tool wrapper", function()
  local call = H.tools(before_each, after_each)

  it("refuses an oversized result and says how to narrow it", function()
    local saved = tool.MAX_RESULT
    tool.MAX_RESULT = 50
    H.fake_http({ H.ok({ apps = { { packageName = "com.a.b", displayName = string.rep("x", 100) } } }) })
    local _, err = call("apps", {})
    tool.MAX_RESULT = saved
    assert.truthy(err:find("over the 50 byte cap; narrow it", 1, true))
  end)

  it("rejects an unknown action and a bad profile name", function()
    local _, e1 = call("tracks", { action = "explode" })
    assert.truthy(e1:find("^action must be one of: list, get"))
    local _, e2 = call("tracks", { action = "list", profile = "../../etc" })
    assert.equal("profile must be a plain name such as main", e2)
  end)

  it("refuses a flag that is not a boolean instead of ignoring it", function()
    local calls = H.fake_http({})
    local _, e1 = call("listings", { action = "update", listings = { { locale = "en-US", title = "x" } }, dry_run = "true" })
    assert.equal("dry_run must be true or false", e1)
    local _, e2 = call("orders", { action = "refund", order_id = "GPA.1", confirm = true, revoke = "true" })
    assert.equal("revoke must be true or false", e2)
    assert.equal(0, #calls)
  end)

  it("marks reads read-only and anything that can publish or delete destructive", function()
    local srv = require("playconsolemcp").server()
    local reads = { profiles = true, status = true, apps = true, vitals = true }
    local destructive = { edits = true, listings = true, images = true, tracks = true, bundles = true, apks = true,
      reviews = true, products = true, subscriptions = true, base_plans = true, offers = true, purchases = true,
      orders = true, external_transactions = true, users = true, recovery = true }
    for _, name in ipairs(srv.registry.tool_order) do
      local a = srv.registry.tools[name].annotations
      assert.equal(reads[name] == true, a.readOnlyHint, name .. " readOnlyHint")
      assert.equal(destructive[name] == true, a.destructiveHint, name .. " destructiveHint")
    end
  end)
end)
