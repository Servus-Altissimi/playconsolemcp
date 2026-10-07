local H = require("spec.helper")

local EDIT = H.ok({ id = "E", expiryTimeSeconds = "1791308698" })
local GONE = H.ok()

-- "METHOD path" of each recorded call, with the API prefix dropped
local function trail(calls)
  local out = {}
  for i, c in ipairs(calls) do
    local sh = H.shape(c)
    out[i] = sh.method .. " " .. sh.path:gsub("^androidpublisher/v3/applications/com%.example%.app/", "")
      :gsub("^upload/androidpublisher/v3/applications/com%.example%.app/", "upload:")
  end
  return out
end

describe("app_details", function()
  local call = H.tools(before_each, after_each)

  it("gets details inside a throwaway edit", function()
    local calls = H.fake_http({ EDIT, H.ok({ defaultLanguage = "en-GB", contactEmail = "a@b.c" }), GONE })
    local _, out = call("app_details", { action = "get" })
    assert.equal("en-GB", out.default_language)
    assert.same({ "POST edits", "GET edits/E/details", "DELETE edits/E" }, trail(calls))
  end)

  it("patches only the fields that differ and commits", function()
    local calls = H.fake_http({ EDIT, H.ok({ defaultLanguage = "en-GB", contactEmail = "a@b.c" }), H.ok({}), H.ok({}) })
    local _, out = call("app_details", { action = "update", contact_email = "a@b.c", contact_website = "https://x.y" })
    assert.same({ contactWebsite = { to = "https://x.y" } }, out.changes)
    assert.same({ contactWebsite = "https://x.y" }, H.shape(calls[3]).body)
    assert.same({ "POST edits", "GET edits/E/details", "PATCH edits/E/details", "POST edits/E:commit" }, trail(calls))
    assert.is_true(out.edit.committed)
  end)

  it("sends nothing when every value already matches", function()
    local calls = H.fake_http({ EDIT, H.ok({ contactEmail = "a@b.c" }), GONE })
    local _, out = call("app_details", { action = "update", contact_email = "a@b.c" })
    assert.is_false(out.changed)
    assert.same({ "POST edits", "GET edits/E/details", "DELETE edits/E" }, trail(calls))
  end)

  it("needs a field and refuses to empty the email", function()
    local _, err = call("app_details", { action = "update" })
    assert.truthy(err:find("give at least one of", 1, true))
    local _, err2 = call("app_details", { action = "update", contact_email = "" })
    assert.equal("contact_email cannot be empty", err2)
  end)
end)

describe("edits tool", function()
  local call = H.tools(before_each, after_each)

  it("creates, gets, validates, commits and deletes", function()
    local calls = H.fake_http({ EDIT, EDIT, EDIT, H.ok({ id = "E" }), GONE })
    local _, c = call("edits", { action = "create" })
    assert.equal("E", c.edit_id)
    assert.equal(1791308698, c.expires_at)
    call("edits", { action = "get", edit_id = "E" })
    local _, v = call("edits", { action = "validate", edit_id = "E" })
    assert.is_true(v.valid)
    local _, cm = call("edits", { action = "commit", edit_id = "E", changes_not_sent_for_review = true })
    assert.is_true(cm.committed)
    call("edits", { action = "delete", edit_id = "E" })
    assert.same({ "POST edits", "GET edits/E", "POST edits/E:validate", "POST edits/E:commit", "DELETE edits/E" },
      trail(calls))
    assert.same({ changesNotSentForReview = "true" }, H.shape(calls[4]).query)
  end)

  it("does not call a commit failed when Play never answered", function()
    H.fake_http({ EDIT, H.ok({ defaultLanguage = "en-US" }), H.ok({}), { err = "timeout" }, GONE })
    local _, err = call("app_details", { action = "update", default_language = "nl-NL" })
    assert.truthy(err:find("may have gone through", 1, true), err)
    assert.is_nil(err:find("nothing changed", 1, true))
  end)

  it("plans a commit on a dry run", function()
    local calls = H.fake_http({})
    local _, out = call("edits", { action = "commit", edit_id = "E", dry_run = true })
    assert.is_true(out.dry_run)
    assert.equal(0, #calls)
    assert.truthy(out.requests[1].url:find("/edits/E:commit", 1, true))
  end)

  it("needs edit_id", function()
    local _, err = call("edits", { action = "commit" })
    assert.equal("edit_id is required", err)
  end)

  it("diffs an edit against the live app", function()
    local function snap(title, rel)
      return {
        H.ok({ defaultLanguage = "en-GB" }),
        H.ok({ listings = { { language = "en-GB", title = title }, rel and { language = "es-ES", title = "x" } or nil } }),
        H.ok({ tracks = { { track = "internal", releases = { { versionCodes = { rel or "10" } } } } } }),
      }
    end
    local script = {}
    for _, r in ipairs(snap("New", "11")) do script[#script + 1] = r end
    script[#script + 1] = EDIT
    for _, r in ipairs(snap("Old")) do script[#script + 1] = r end
    script[#script + 1] = GONE
    H.fake_http(script)
    local _, out = call("edits", { action = "diff", edit_id = "MINE" })
    assert.is_true(out.changed)
    assert.is_nil(out.details)
    assert.same({ title = { live = "Old", edit = "New" } }, out.listings["en-GB"])
    assert.equal("added", out.listings["es-ES"])
    assert.same({ "11" }, out.tracks.internal.edit[1].versionCodes)
  end)
end)

describe("listings", function()
  local call = H.tools(before_each, after_each)

  it("lists compactly with the full description cut", function()
    local long = string.rep("é", 150)
    H.fake_http({ EDIT, H.ok({ listings = { { language = "en-US", title = "T", fullDescription = long } } }), GONE })
    local _, out = call("listings", { action = "list" })
    local l = out.listings[1]
    assert.is_true(l.full_description_truncated)
    assert.equal(150, l.full_description_chars)
    assert.truthy(#l.full_description <= 203)
    assert.truthy(utf8.len(l.full_description))
  end)

  it("gets full text per locale and reports missing ones", function()
    local calls = H.fake_http({ EDIT, H.ok({ language = "en-US", fullDescription = "all of it" }),
      H.google_error(404, "Not found", "NOT_FOUND"), GONE })
    local _, out = call("listings", { action = "get", locales = { "en-US", "fr-FR" } })
    assert.equal("all of it", out.listings[1].full_description)
    assert.same({ "fr-FR" }, out.missing)
    assert.equal("GET edits/E/listings/en-US", trail(calls)[2])
  end)

  it("updates in bulk: patch, create, unchanged, one commit", function()
    local calls = H.fake_http({
      EDIT,
      H.ok({ language = "en-US", title = "Old", shortDescription = "same" }), H.ok({}),
      H.google_error(404, "Not found", "NOT_FOUND"), H.ok({}),
      H.ok({ language = "es-ES", title = "Igual" }),
      H.ok({}),
    })
    local _, out = call("listings", { action = "update", listings = {
      { locale = "en-US", title = "New", short_description = "same" },
      { locale = "de-DE", title = "Neu" },
      { locale = "es-ES", title = "Igual" },
    } })
    assert.equal(2, out.applied)
    assert.same({ "updated", "created", "unchanged" }, { out.results[1].status, out.results[2].status, out.results[3].status })
    assert.same({ title = "New" }, H.shape(calls[3]).body)
    assert.same({ title = "Neu", language = "de-DE" }, H.shape(calls[5]).body)
    assert.equal("PUT edits/E/listings/de-DE", trail(calls)[5])
    assert.equal("POST edits/E:commit", trail(calls)[7])
  end)

  it("keeps going after one item fails and commits the rest", function()
    local calls = H.fake_http({
      EDIT,
      H.ok({ language = "en-US", title = "Old" }), H.google_error(400, "Title has a banned word", "INVALID_ARGUMENT"),
      H.ok({ language = "es-ES", title = "Viejo" }), H.ok({}),
      H.ok({}),
    })
    local _, out = call("listings", { action = "update", listings = {
      { locale = "en-US", title = "Bad" }, { locale = "es-ES", title = "Nuevo" } } })
    assert.equal(1, out.applied)
    assert.equal("failed", out.results[1].status)
    assert.truthy(out.results[1].error:find("banned word", 1, true))
    assert.equal("POST edits/E:commit", trail(calls)[6])
  end)

  it("rejects over-long text before sending anything", function()
    local calls = H.fake_http({})
    local _, err = call("listings", { action = "update", listings = { { locale = "en-US", title = string.rep("a", 31) } } })
    assert.equal("title is 31 characters; Play allows 30", err)
    assert.equal(0, #calls)
  end)

  it("dry run plans the patch and commit and changes nothing", function()
    local calls = H.fake_http({ EDIT, H.ok({ language = "en-US", title = "Old" }), GONE })
    local _, out = call("listings", { action = "update", dry_run = true,
      listings = { { locale = "en-US", title = "New" } } })
    assert.is_true(out.dry_run)
    assert.same({ "POST edits", "GET edits/E/listings/en-US", "DELETE edits/E" }, trail(calls))
    assert.equal("PATCH", out.requests[1].method)
    assert.truthy(out.requests[1].url:find("{edit_id}/listings/en-US", 1, true))
    assert.truthy(out.requests[2].url:find("{edit_id}:commit", 1, true))
  end)

  it("delete needs confirm and echoes what it removed", function()
    local _, err = call("listings", { action = "delete", locales = { "de-DE" } })
    assert.equal("Deleting store listings needs confirm=true; it cannot be undone", err)
    local calls = H.fake_http({ EDIT, H.ok({ language = "de-DE", title = "Neu" }), GONE,
      H.google_error(404, "nf", "NOT_FOUND"), H.ok({}) })
    local _, out = call("listings", { action = "delete", locales = { "de-DE", "fr-FR" }, confirm = true })
    assert.equal(1, out.deleted)
    assert.same({ locale = "de-DE", status = "deleted", title = "Neu" }, out.results[1])
    assert.equal("absent", out.results[2].status)
    assert.equal("DELETE edits/E/listings/de-DE", trail(calls)[3])
  end)
end)

describe("images", function()
  local call = H.tools(before_each, after_each)

  it("lists the requested types", function()
    local calls = H.fake_http({ EDIT, H.ok({ images = { { id = "i1", url = "u", sha1 = "s", sha256 = "t" } } }), H.ok({}), GONE })
    local _, out = call("images", { action = "list", locale = "en-US", types = { "icon", "phoneScreenshots" } })
    assert.same({ { id = "i1", url = "u", sha256 = "t" } }, out.images.icon)
    assert.same({}, out.images.phoneScreenshots)
    assert.equal("GET edits/E/listings/en-US/icon", trail(calls)[2])
  end)

  it("uploads each file with per-file results", function()
    local png = H.tmpfile("PNGDATA", ".png")
    local calls = H.fake_http({ EDIT, H.ok({ image = { id = "n1", url = "u1" } }), H.ok({}) })
    local _, out = call("images", { action = "upload", locale = "en-US", type = "phoneScreenshots",
      files = { png, "/nope/x.gif" } })
    assert.equal(1, out.uploaded)
    assert.equal("n1", out.results[1].id)
    assert.equal("not a .png or .jpg file", out.results[2].error)
    local sh = H.shape(calls[2])
    assert.equal("POST upload:edits/E/listings/en-US/phoneScreenshots", trail(calls)[2])
    assert.equal("media", sh.query.uploadType)
    assert.equal(png, calls[2].file)
    assert.equal("image/png", calls[2].headers["content-type"])
    os.remove(png)
  end)

  it("deletes known ids and reports unknown ones", function()
    H.fake_http({ EDIT, H.ok({ images = { { id = "a", url = "ua" } } }), H.ok(), H.ok({}) })
    local _, out = call("images", { action = "delete", locale = "en-US", type = "icon", ids = { "a", "zz" }, confirm = true })
    assert.equal(1, out.deleted)
    assert.same({ id = "a", status = "deleted", url = "ua" }, out.results[1])
    assert.equal("absent", out.results[2].status)
  end)

  it("delete_all echoes the removed images and skips an empty type", function()
    H.fake_http({ EDIT, H.ok({ images = { { id = "a", url = "ua" } } }), H.ok({ deleted = {} }), H.ok({}) })
    local _, out = call("images", { action = "delete_all", locale = "en-US", type = "tvBanner", confirm = true })
    assert.equal("a", out.deleted[1].id)
    local calls = H.fake_http({ EDIT, H.ok({}), GONE })
    local _, out2 = call("images", { action = "delete_all", locale = "en-US", type = "tvBanner", confirm = true })
    assert.same({}, out2.deleted)
    assert.equal("DELETE edits/E", trail(calls)[3])
  end)

  it("rejects an unknown type", function()
    local _, err = call("images", { action = "delete_all", locale = "en-US", type = "banner", confirm = true })
    assert.truthy(err:find("^type must be one of"))
  end)
end)

describe("testers", function()
  local call = H.tools(before_each, after_each)

  it("gets and replaces the group list", function()
    H.fake_http({ EDIT, H.ok({}), GONE })
    local _, g = call("testers", { action = "get", track = "internal" })
    assert.same({}, g.google_groups)
    local calls = H.fake_http({ EDIT, H.ok({ googleGroups = { "old@googlegroups.com" } }), H.ok({}), H.ok({}) })
    local _, out = call("testers", { action = "update", track = "internal", google_groups = { "qa@googlegroups.com" } })
    assert.is_true(out.changed)
    assert.same({ "old@googlegroups.com" }, out.before)
    assert.same({ googleGroups = { "qa@googlegroups.com" } }, H.shape(calls[3]).body)
    assert.equal("PUT edits/E/testers/internal", trail(calls)[3])
  end)

  it("validates group emails", function()
    local _, err = call("testers", { action = "update", track = "internal", google_groups = { "nope" } })
    assert.equal("google_groups[1] must be a group email address", err)
  end)
end)
