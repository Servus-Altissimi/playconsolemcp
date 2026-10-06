-- the rockspec ships every module under src/playconsolemcp
describe("rockspec", function()
  it("lists every module and nothing absent", function()
    local env = {}
    local chunk = assert(loadfile("playconsolemcp-0.1.0-1.rockspec", "t", env))
    chunk()
    local listed = {}
    for name, path in pairs(env.build.modules) do listed[path] = name end
    local p = io.popen("find src/playconsolemcp -name '*.lua' | sort")
    local files = {}
    for line in p:lines() do files[#files + 1] = line end
    p:close()
    assert.is_true(#files > 0)
    for _, path in ipairs(files) do
      local name = listed[path]
      assert.truthy(name, path .. " missing from the rockspec")
      local expected = path:match("^src/(.*)/init%.lua$") or path:match("^src/(.*)%.lua$")
      assert.equal((expected:gsub("/", ".")), name)
    end
    for path in pairs(listed) do
      assert.truthy(io.open(path, "r"), path .. " listed but absent")
    end
    assert.equal(require("playconsolemcp.config").VERSION .. "-1", env.version)
  end)

  it("registers every tool module it ships", function()
    local env = {}
    assert(loadfile("playconsolemcp-0.1.0-1.rockspec", "t", env))()
    local mods = {}
    for _, m in ipairs(require("playconsolemcp").MODULES) do mods[m] = true end
    for name in pairs(env.build.modules) do
      if name:match("^playconsolemcp%.tools%.") then
        assert.truthy(mods[name], name .. " is shipped but never registered")
      end
    end
  end)
end)
