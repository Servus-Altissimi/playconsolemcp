local H = require("spec.helper")

local EDIT = H.ok({ id = "E" })
local GONE = H.ok()
local COMMIT = H.ok({ id = "E" })

local function trail(calls)
  local out = {}
  for i, c in ipairs(calls) do
    local sh = H.shape(c)
    out[i] = sh.method .. " " .. sh.path:gsub("^androidpublisher/v3/applications/com%.example%.app/", "")
      :gsub("^upload/androidpublisher/v3/applications/com%.example%.app/", "upload:")
      :gsub("^upload/androidpublisher/v3/", "upload:")
  end
  return out
end

local LIVE = { track = "production", releases = {
  { name = "1.0", status = "completed", versionCodes = { "10" },
    releaseNotes = { { language = "en-US", text = "First" } } } } }

describe("tracks", function()
  local call = H.tools(before_each, after_each)

  it("lists tracks with compact releases", function()
    H.fake_http({ EDIT, H.ok({ tracks = { LIVE, { track = "beta" } } }), GONE })
    local _, out = call("tracks", { action = "list" })
    assert.equal(2, out.count)
    assert.same({ name = "1.0", status = "completed", version_codes = { "10" }, release_notes_languages = { "en-US" } },
      out.tracks[1].releases[1])
    assert.same({}, out.tracks[2].releases)
  end)

  it("gets one track with full notes, and an unknown one as empty", function()
    H.fake_http({ EDIT, H.ok(LIVE), GONE })
    local _, out = call("tracks", { action = "get", track = "production" })
    assert.same({ ["en-US"] = "First" }, out.releases[1].release_notes)
    H.fake_http({ EDIT, H.google_error(404, "Track not found", "NOT_FOUND"), GONE })
    local _, none = call("tracks", { action = "get", track = "qa" })
    assert.same({}, none.releases)
  end)

  it("puts a staged release beside the live one", function()
    local calls = H.fake_http({ EDIT, H.ok(LIVE), H.ok({}), COMMIT })
    local _, out = call("tracks", { action = "update", track = "production", confirm = true, release = {
      version_codes = { 11 }, status = "inProgress", user_fraction = 0.1, release_notes = { ["en-US"] = "Fixes" } } })
    local body = H.shape(calls[3]).body
    assert.equal("PUT edits/E/tracks/production", trail(calls)[3])
    assert.equal(2, #body.releases)
    assert.equal("completed", body.releases[1].status)
    assert.same({ status = "inProgress", versionCodes = { "11" }, userFraction = 0.1,
      releaseNotes = { { language = "en-US", text = "Fixes" } } }, body.releases[2])
    assert.equal(2, #out.after)
    assert.is_true(out.edit.committed)
  end)

  it("lets a completed release replace the live one", function()
    local calls = H.fake_http({ EDIT, H.ok(LIVE), H.ok({}), COMMIT })
    call("tracks", { action = "update", track = "beta", release = { version_codes = { 12 } } })
    local body = H.shape(calls[3]).body
    assert.same({ { status = "completed", versionCodes = { "12" } } }, body.releases)
  end)

  it("guards production and validates the release before any call", function()
    local calls = H.fake_http({})
    local _, err = call("tracks", { action = "update", track = "production", release = { version_codes = { 11 } } })
    assert.equal("Changing a release on production (it reaches real users) needs confirm=true; it cannot be undone", err)
    local _, e2 = call("tracks", { action = "update", track = "beta", release = { version_codes = { 11 }, status = "inProgress" } })
    assert.truthy(e2:find("user_fraction is required for a staged rollout", 1, true))
    local _, e3 = call("tracks", { action = "update", track = "beta", release = { version_codes = { 11 },
      release_notes = { ["en-US"] = string.rep("x", 501) } } })
    assert.equal("release.release_notes[en-US] is 501 characters; Play allows 500", e3)
    local _, e4 = call("tracks", { action = "update", track = "beta", release = { version_codes = { 0 } } })
    assert.equal("release.version_codes[1] must be a positive version code", e4)
    assert.equal(0, #calls)
  end)

  it("guards the production track of every form factor", function()
    local calls = H.fake_http({})
    for _, track in ipairs({ "wear:production", "tv:production", "automotive:production" }) do
      local _, err = call("tracks", { action = "update", track = track, release = { version_codes = { 11 } } })
      assert.truthy(err:find("needs confirm=true", 1, true), track)
    end
    assert.equal(0, #calls)
  end)

  it("keeps a running rollout when a draft is added", function()
    local releases = { LIVE.releases[1], { status = "inProgress", versionCodes = { "11" }, userFraction = 0.1 },
      { status = "draft", versionCodes = { "12" } } }
    local calls = H.fake_http({ EDIT, H.ok({ track = "beta", releases = releases }), H.ok({}), COMMIT })
    call("tracks", { action = "update", track = "beta", release = { version_codes = { 13 }, status = "draft" } })
    local after = H.shape(calls[3]).body.releases
    assert.same({ "completed", "inProgress", "draft" }, { after[1].status, after[2].status, after[3].status })
    assert.same({ "13" }, after[3].versionCodes)
  end)

  it("promotes the live release, overriding status and fraction", function()
    local calls = H.fake_http({ EDIT, H.ok({ track = "internal", releases = { { name = "1.1", status = "completed",
      versionCodes = { "11" }, releaseNotes = { { language = "en-US", text = "New" } } } } }), H.ok(LIVE), H.ok({}), COMMIT })
    local _, out = call("tracks", { action = "promote", from_track = "internal", track = "production", confirm = true,
      release = { status = "inProgress", user_fraction = 0.2 } })
    local body = H.shape(calls[4]).body
    assert.same({ name = "1.1", status = "inProgress", versionCodes = { "11" }, userFraction = 0.2,
      releaseNotes = { { language = "en-US", text = "New" } } }, body.releases[2])
    assert.equal("internal", out.from_track)
  end)

  it("halts, resumes, completes and sets the rollout", function()
    local staged = { track = "production", releases = { LIVE.releases[1],
      { name = "1.1", status = "inProgress", versionCodes = { "11" }, userFraction = 0.1 } } }
    local calls = H.fake_http({ EDIT, H.ok(staged), H.ok({}), COMMIT })
    call("tracks", { action = "halt", track = "production", confirm = true })
    local b = H.shape(calls[3]).body
    assert.equal("completed", b.releases[1].status)
    assert.equal("halted", b.releases[2].status)

    local halted = { track = "beta", releases = { { status = "halted", versionCodes = { "11" }, userFraction = 0.1 } } }
    calls = H.fake_http({ EDIT, H.ok(halted), H.ok({}), COMMIT })
    call("tracks", { action = "resume", track = "beta" })
    assert.equal("inProgress", H.shape(calls[3]).body.releases[1].status)

    calls = H.fake_http({ EDIT, H.ok(staged), H.ok({}), COMMIT })
    call("tracks", { action = "complete", track = "production", confirm = true })
    assert.same({ { name = "1.1", status = "completed", versionCodes = { "11" } } }, H.shape(calls[3]).body.releases)

    calls = H.fake_http({ EDIT, H.ok(staged), H.ok({}), COMMIT })
    call("tracks", { action = "set_rollout", track = "production", user_fraction = 0.5, confirm = true })
    assert.equal(0.5, H.shape(calls[3]).body.releases[2].userFraction)
    assert.equal(0.1, staged.releases[2].userFraction)
  end)

  it("says so when there is no rollout to change", function()
    H.fake_http({ EDIT, H.ok(LIVE), GONE })
    local _, err = call("tracks", { action = "halt", track = "beta" })
    assert.equal("track beta has no inProgress release (edit discarded, nothing committed)", err)
    H.fake_http({ EDIT, H.ok({ releases = { { status = "inProgress", versionCodes = { "1" }, userFraction = 0.5 } } }), GONE })
    local _, out = call("tracks", { action = "set_rollout", track = "beta", user_fraction = 0.5 })
    assert.is_false(out.changed)
  end)

  it("lists country availability", function()
    H.fake_http({ EDIT, H.ok({ restOfWorld = true, countries = { { countryCode = "NL" }, { countryCode = "BE" } } }), GONE })
    local _, out = call("tracks", { action = "countries", track = "production" })
    assert.same({ "NL", "BE" }, out.countries)
    assert.is_true(out.rest_of_world)
  end)
end)

describe("bundles and apks", function()
  local call = H.tools(before_each, after_each)

  it("lists newest first, clamped, and finds one", function()
    H.fake_http({ EDIT, H.ok({ bundles = { { versionCode = 1, sha256 = "a" }, { versionCode = 9, sha256 = "b" } } }), GONE })
    local _, out = call("bundles", { action = "list", limit = 1000 })
    assert.equal(9, out.bundles[1].version_code)
    assert.equal(2, out.shown)
    H.fake_http({ EDIT, H.ok({ bundles = { { versionCode = 9, sha256 = "b" } } }), GONE })
    local _, f = call("bundles", { action = "find", version_code = 9 })
    assert.is_true(f.found)
    H.fake_http({ EDIT, H.ok({ apks = { { versionCode = 3, binary = { sha256 = "c" } } } }), GONE })
    local _, a = call("apks", { action = "list" })
    assert.same({ { version_code = 3, sha256 = "c" } }, a.apks)
  end)

  it("uploads a bundle and releases it on a track in one edit", function()
    local aab = H.tmpfile("AAB", ".aab")
    local calls = H.fake_http({ EDIT, H.ok({ versionCode = 11, sha256 = "s" }), H.ok({ track = "internal" }), H.ok({}), COMMIT })
    local _, out = call("bundles", { action = "upload", path = aab, track = "internal",
      release = { release_notes = { ["en-US"] = "Hi" } } })
    assert.equal(11, out.version_code)
    assert.same({ "POST edits", "POST upload:edits/E/bundles", "GET edits/E/tracks/internal",
      "PUT edits/E/tracks/internal", "POST edits/E:commit" }, trail(calls))
    assert.equal(aab, calls[2].file)
    assert.same({ "11" }, H.shape(calls[4]).body.releases[1].versionCodes)
    os.remove(aab)
  end)

  it("plans an upload on a dry run without sending the file", function()
    local aab = H.tmpfile("AAB", ".aab")
    local calls = H.fake_http({ EDIT, H.ok({ track = "internal" }), GONE })
    local _, out = call("bundles", { action = "upload", path = aab, track = "internal", dry_run = true })
    assert.same({ "POST edits", "GET edits/E/tracks/internal", "DELETE edits/E" }, trail(calls))
    assert.equal(aab, out.requests[1].file)
    assert.same({ "{version_code}" }, out.requests[2].body.releases[1].versionCodes)
    os.remove(aab)
  end)

  it("rejects a wrong file, and production without confirm, before uploading", function()
    local calls = H.fake_http({})
    local _, e1 = call("bundles", { action = "upload", path = "/tmp/x.apk" })
    assert.equal("path must be a .aab file", e1)
    local aab = H.tmpfile("AAB", ".aab")
    local _, e2 = call("bundles", { action = "upload", path = aab, track = "production" })
    assert.truthy(e2:find("needs confirm=true", 1, true))
    local _, e3 = call("apks", { action = "upload", path = H.tmpfile("A", ".apk"), track = "beta",
      release = { status = "inProgress" } })
    assert.truthy(e3:find("user_fraction is required", 1, true))
    assert.equal(0, #calls)
    os.remove(aab)
  end)
end)

describe("artifact uploads", function()
  local call = H.tools(before_each, after_each)

  it("uploads a mapping file for a version code", function()
    local map = H.tmpfile("a -> b", ".txt")
    local calls = H.fake_http({ EDIT, H.ok({}), COMMIT })
    local _, out = call("deobfuscation_upload", { version_code = 11, path = map, type = "proguard" })
    assert.equal("POST upload:edits/E/apks/11/deobfuscationFiles/proguard", trail(calls)[2])
    assert.is_true(out.edit.committed)
    local _, err = call("deobfuscation_upload", { version_code = 11, path = map, type = "nativeCode" })
    assert.equal("path must be a .zip file", err)
    os.remove(map)
  end)

  it("uploads to internal sharing without an edit", function()
    local aab = H.tmpfile("AAB", ".aab")
    local calls = H.fake_http({ H.ok({ downloadUrl = "https://play.google.com/apps/test/x", sha256 = "s" }) })
    local _, out = call("internal_sharing_upload", { path = aab })
    assert.equal("https://play.google.com/apps/test/x", out.download_url)
    assert.same({ "POST upload:applications/internalappsharing/com.example.app/artifacts/bundle" }, trail(calls))
    os.remove(aab)
  end)
end)
