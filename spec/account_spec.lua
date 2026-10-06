local H = require("spec.helper")
local auth = require("playconsolemcp.auth")

describe("account tools", function()
  local call = H.tools(before_each, after_each)

  it("apps follows page tokens", function()
    local calls = H.fake_http({
      H.ok({ apps = { { packageName = "com.a", displayName = "A" } }, nextPageToken = "p2" }),
      H.ok({ apps = { { packageName = "com.b", displayName = "B" } } }),
    })
    local _, out = call("apps", {})
    assert.equal(2, out.count)
    assert.same({ package = "com.b", display_name = "B" }, out.apps[2])
    assert.equal("p2", H.shape(calls[2]).query.pageToken)
  end)

  it("status reports each check and skips nothing it can run", function()
    local real_identity = auth.identity
    auth.identity = function() return { client_email = "bot@x.iam.gserviceaccount.com", project_id = "x" } end
    H.fake_http({
      H.ok({ apps = { { packageName = "com.example.app" } } }),
      H.ok({ id = "E" }), H.ok({ defaultLanguage = "en-US" }), H.ok(),
    })
    local _, out = call("status", {})
    auth.identity = real_identity
    assert.is_true(out.ok)
    assert.equal(5, out.passed)
    assert.equal("Publisher API", out.checks[5].check)
    assert.truthy(out.checks[5].message:find("default language en-US", 1, true))
  end)

  it("status reports a failure instead of raising", function()
    local _, out = call("status", {})
    assert.is_false(out.ok)
    assert.equal("fail", out.checks[2].status)
    assert.truthy(out.checks[2].message:find("/nonexistent/sa.json", 1, true))
    assert.equal(2, #out.checks)
  end)

  it("status skips the Publisher check for a malformed package", function()
    local real_identity = auth.identity
    auth.identity = function() return { client_email = "bot@x.iam.gserviceaccount.com" } end
    H.fake_http({ H.ok({}) })
    local _, out = call("status", { package = "nope" })
    auth.identity = real_identity
    local last = out.checks[#out.checks]
    assert.equal("skip", last.status)
    assert.equal("package is not a valid application id: nope", last.message)
    assert.is_true(out.ok)
  end)
end)
