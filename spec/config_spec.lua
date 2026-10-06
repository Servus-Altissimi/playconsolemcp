local H = require("spec.helper")
local config = require("playconsolemcp.config")

describe("config", function()
  local saved
  before_each(function() saved = { config.path, config.getenv } end)
  after_each(function()
    os.remove(config.path())
    config.path, config.getenv = table.unpack(saved)
  end)

  it("falls back to the environment with no config file", function()
    H.use_config(nil)
    H.use_env({ GOOGLE_APPLICATION_CREDENTIALS = "/k/sa.json", PLAYCONSOLE_PACKAGE = "com.a.b", HOME = "/h" })
    local p = config.resolve()
    assert.same({ name = "default", credentials = "/k/sa.json", package = "com.a.b" }, p)
  end)

  it("prefers PLAYCONSOLE_CREDENTIALS over GOOGLE_APPLICATION_CREDENTIALS", function()
    H.use_config(nil)
    H.use_env({ GOOGLE_APPLICATION_CREDENTIALS = "/g.json", PLAYCONSOLE_CREDENTIALS = "/p.json" })
    assert.equal("/p.json", config.resolve().credentials)
  end)

  it("uses the file's default profile and expands ~", function()
    H.use_config({ default_profile = "b", profiles = {
      a = { credentials = "/a.json" },
      b = { credentials = "~/b.json", package = "com.b.app", developer_id = 7 } } })
    H.use_env({ HOME = "/home/x" })
    local p = config.resolve()
    assert.same({ name = "b", credentials = "/home/x/b.json", package = "com.b.app", developer_id = "7" }, p)
  end)

  it("lets a profile's missing fields fall back to the environment", function()
    H.use_config({ profiles = { main = { credentials = "/a.json" } }, default_profile = "main" })
    H.use_env({ PLAYCONSOLE_PACKAGE = "com.env.app" })
    assert.equal("com.env.app", config.resolve().package)
  end)

  it("rejects an unknown explicit profile and a malformed name", function()
    H.use_config({ profiles = { main = {} } })
    H.use_env({})
    assert.has_error(function() config.resolve("nope") end, "Unknown profile nope; the profiles tool lists them")
    assert.has_error(function() config.resolve("../x") end, "profile must be a plain name such as main")
  end)

  it("names the file when it is not JSON", function()
    local path = H.tmpfile("{oops")
    config.path = function() return path end
    H.use_env({})
    local ok, err = pcall(config.resolve)
    assert.is_false(ok)
    assert.truthy(err:find(path, 1, true))
  end)

  it("validates package names", function()
    assert.is_true(config.valid_package("com.example.app"))
    assert.is_true(config.valid_package("a.b_c.D9"))
    for _, bad in ipairs({ "com", "com..x", "com.x.", "1com.x", "com/x.y", "com.x?y=1" }) do
      assert.is_false(config.valid_package(bad), bad)
    end
  end)
end)

describe("profiles tool", function()
  local saved, e
  before_each(function()
    saved = { config.path, config.getenv }
    H.use_env({})
    e = require("playconsolemcp").server():engine()
    H.init(e)
  end)
  after_each(function()
    os.remove(config.path())
    config.path, config.getenv = table.unpack(saved)
  end)

  it("lists profiles with paths only and flags the default", function()
    local cred = H.tmpfile("{\"private_key\":\"SECRET\"}")
    H.use_config({ default_profile = "b", profiles = {
      b = { credentials = cred, package = "com.b.app" },
      a = { credentials = "/missing.json" } } })
    local _, out = H.call(e, 2, "profiles", {})
    assert.same({ "a", "b" }, { out.profiles[1].name, out.profiles[2].name })
    assert.is_false(out.profiles[1].credentials_found)
    assert.is_true(out.profiles[2].credentials_found)
    assert.is_true(out.profiles[2].default)
    assert.equal(cred, out.profiles[2].credentials)
    local _, raw = H.call(e, 3, "profiles", {})
    assert.is_nil(require("dkjson").encode(raw):find("SECRET", 1, true))
    os.remove(cred)
  end)

  it("reports the implicit default profile when there is no file", function()
    H.use_config(nil)
    local _, out = H.call(e, 2, "profiles", {})
    assert.equal("default", out.profiles[1].name)
    assert.is_false(out.profiles[1].credentials_found)
  end)
end)
