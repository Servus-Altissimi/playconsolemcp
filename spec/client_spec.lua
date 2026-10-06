local H = require("spec.helper")
local auth = require("playconsolemcp.auth")
local client = require("playconsolemcp.client")
local edits = require("playconsolemcp.edits")
local http = require("playconsolemcp.http")

describe("client", function()
  local saved
  before_each(function()
    saved = { auth.token, http.request }
    auth.token = function() return "tok" end
  end)
  after_each(function() auth.token, http.request = table.unpack(saved) end)

  it("escapes every path argument as one segment", function()
    assert.equal("applications/com.a/edits/x%2F..%2Fy%3Fz", client.path("applications/%s/edits/%s", "com.a", "x/../y?z"))
  end)

  it("sends the bearer, JSON body and query, and decodes the reply", function()
    local calls = H.fake_http({ H.ok({ id = "e1" }) })
    local out = client.send({}, { method = "POST", path = "applications/com.a/edits", body = { a = 1 },
      query = { ids = { "x", "y" } } })
    assert.same({ id = "e1" }, out)
    assert.equal("Bearer tok", calls[1].headers.authorization)
    assert.equal("application/json", calls[1].headers["content-type"])
    assert.equal("https://androidpublisher.googleapis.com/androidpublisher/v3/applications/com.a/edits?ids=x&ids=y",
      calls[1].url)
    assert.same({ a = 1 }, H.shape(calls[1]).body)
  end)

  it("routes reporting and upload calls to their roots", function()
    local calls = H.fake_http({ H.ok({}), H.ok({}) })
    client.send({}, { api = "reporting", path = "apps:search" })
    client.send({}, { api = "upload", method = "POST", path = "p", file = "/tmp/x.aab" })
    assert.equal("https://playdeveloperreporting.googleapis.com/v1beta1/apps:search", calls[1].url)
    assert.equal("https://androidpublisher.googleapis.com/upload/androidpublisher/v3/p", calls[2].url)
    assert.equal("/tmp/x.aab", calls[2].file)
    assert.equal("application/octet-stream", calls[2].headers["content-type"])
  end)

  it("returns nil for an empty body", function()
    H.fake_http({ { status = 204, body = "" } })
    assert.is_nil(client.send({}, { method = "DELETE", path = "x" }))
  end)

  it("maps Google errors to one line with status, reason and call", function()
    H.fake_http({ H.google_error(403, "The caller does not have permission", "PERMISSION_DENIED") })
    assert.has_error(function() client.send({}, { path = "applications/com.a/reviews" }) end,
      "Play API 403 PERMISSION_DENIED (GET applications/com.a/reviews): The caller does not have permission")
  end)

  it("maps a non-JSON error body and a connection failure", function()
    H.fake_http({ { status = 502, body = "<html>Bad   Gateway</html>" }, { err = "closed" } })
    assert.has_error(function() client.send({}, { path = "x" }) end, "Play API 502 (GET x): <html>Bad Gateway</html>")
    assert.has_error(function() client.send({}, { path = "x" }) end, "Play API request failed (GET x): closed")
  end)

  it("records writes on a dry run and still sends reads", function()
    local calls = H.fake_http({ H.ok({ ok = 1 }) })
    local s = client.session({}, true)
    s:send{ path = "r" }
    assert.is_nil(s:write{ method = "PATCH", path = "w/1", body = { t = "x" } })
    assert.equal(1, #calls)
    assert.same({ { method = "PATCH", url = client.url("publisher", "w/1"), body = { t = "x" } } }, s.planned)
  end)
end)

describe("edits.run", function()
  local saved
  before_each(function()
    saved = { auth.token, http.request }
    auth.token = function() return "tok" end
  end)
  after_each(function() auth.token, http.request = table.unpack(saved) end)

  local function methods(calls)
    local out = {}
    for i, c in ipairs(calls) do
      local sh = H.shape(c)
      out[i] = sh.method .. " " .. sh.path:gsub("^androidpublisher/v3/", "")
    end
    return out
  end

  it("opens and discards an edit around a read", function()
    local calls = H.fake_http({ H.ok({ id = "E" }), H.ok({ v = 1 }), H.ok() })
    local s = client.session({})
    local res, meta = edits.run(s, "com.a", {}, function(id) return s:send{ path = edits.base("com.a", id) .. "/details" } end)
    assert.same({ v = 1 }, res)
    assert.is_false(meta.committed)
    assert.same({ "POST applications/com.a/edits", "GET applications/com.a/edits/E/details",
      "DELETE applications/com.a/edits/E" }, methods(calls))
  end)

  it("commits a write, passing changesNotSentForReview", function()
    local calls = H.fake_http({ H.ok({ id = "E" }), H.ok({}), H.ok({ id = "E" }) })
    local s = client.session({})
    local _, meta = edits.run(s, "com.a", { write = true, not_for_review = true }, function(id)
      return s:write{ method = "PATCH", path = edits.base("com.a", id) .. "/details", body = {} }
    end)
    assert.same({ edit_id = "E", committed = true }, meta)
    assert.equal("POST applications/com.a/edits/E:commit", methods(calls)[3])
    assert.same({ changesNotSentForReview = "true" }, H.shape(calls[3]).query)
  end)

  it("discards the edit when the work fails and says nothing was committed", function()
    local calls = H.fake_http({ H.ok({ id = "E" }), H.google_error(400, "bad title", "INVALID_ARGUMENT"), H.ok() })
    local s = client.session({})
    local ok, err = pcall(edits.run, s, "com.a", { write = true }, function(id)
      return s:write{ method = "PATCH", path = edits.base("com.a", id) .. "/listings/en-US", body = {} }
    end)
    assert.is_false(ok)
    assert.truthy(err:find("bad title", 1, true))
    assert.truthy(err:find("(edit discarded, nothing committed)", 1, true))
    assert.equal("DELETE applications/com.a/edits/E", methods(calls)[3])
  end)

  it("discards and reports a failed commit", function()
    local calls = H.fake_http({ H.ok({ id = "E" }), H.ok({}),
      H.google_error(400, "Changes cannot be sent for review automatically", "FAILED_PRECONDITION"), H.ok() })
    local s = client.session({})
    local ok, err = pcall(edits.run, s, "com.a", { write = true }, function(id)
      return s:write{ method = "PATCH", path = edits.base("com.a", id) .. "/details", body = {} }
    end)
    assert.is_false(ok)
    assert.truthy(err:find("^Commit failed, nothing changed: Play API 400"))
    assert.equal("DELETE applications/com.a/edits/E", methods(calls)[4])
  end)

  it("works inside a caller's edit without opening or committing", function()
    local calls = H.fake_http({ H.ok({}) })
    local s = client.session({})
    local _, meta = edits.run(s, "com.a", { write = true, edit_id = "MINE" }, function(id)
      return s:write{ method = "PATCH", path = edits.base("com.a", id) .. "/details", body = {} }
    end)
    assert.same({ edit_id = "MINE", committed = false }, meta)
    assert.same({ "PATCH applications/com.a/edits/MINE/details" }, methods(calls))
  end)

  it("plans the write and the commit on a dry run with the edit id aliased", function()
    local calls = H.fake_http({ H.ok({ id = "E123" }), H.ok() })
    local s = client.session({}, true)
    edits.run(s, "com.a", { write = true }, function(id)
      return s:write{ method = "PATCH", path = edits.base("com.a", id) .. "/details", body = {} }
    end)
    assert.same({ "POST applications/com.a/edits", "DELETE applications/com.a/edits/E123" }, methods(calls))
    assert.equal(2, #s.planned)
    assert.truthy(s.planned[1].url:find("/edits/{edit_id}/details", 1, true))
    assert.truthy(s.planned[2].url:find("/edits/{edit_id}:commit", 1, true))
  end)
end)
