-- Releases: tracks, bundle and APK uploads, deobfuscation files, internal sharing.
local mcp = require("rocksmcp")
local json = require("dkjson")
local client = require("playconsolemcp.client")
local edits = require("playconsolemcp.edits")
local tool = require("playconsolemcp.tool")
local util = require("playconsolemcp.util")

local S = mcp.schema
local M = {}

M.STATUSES = { "draft", "inProgress", "halted", "completed" }
M.NOTES_LIMIT = 500
M.LIST_LIMIT = 100

local function edit_props(props, write)
  props.edit_id = tool.EDIT_ID
  if write then
    props.dry_run = tool.DRY_RUN
    props.changes_not_sent_for_review = tool.NOT_FOR_REVIEW
  end
  return props
end

local function track_path(base, track) return base .. client.path("/tracks/%s", track) end

local function get_track(s, base, track)
  local ok, t = pcall(s.send, s, { path = track_path(base, track) })
  if ok then return t or { track = track } end
  if tostring(t):match("^Play API 404") then return { track = track } end
  error(t, 0)
end

local function compact_release(r)
  local langs = util.array()
  for _, n in ipairs(r.releaseNotes or {}) do langs[#langs + 1] = n.language end
  return { name = r.name, status = r.status, version_codes = r.versionCodes or util.array(),
    user_fraction = r.userFraction, release_notes_languages = langs }
end

local function full_release(r)
  local notes = {}
  for _, n in ipairs(r.releaseNotes or {}) do notes[n.language] = n.text end
  return { name = r.name, status = r.status, version_codes = r.versionCodes or util.array(),
    user_fraction = r.userFraction, release_notes = util.object(notes),
    country_targeting = r.countryTargeting, in_app_update_priority = r.inAppUpdatePriority }
end

local function codes(list, key)
  local out = util.array()
  for i, v in ipairs(list) do
    local n = math.tointeger(tonumber(v))
    if not n or n < 1 then util.fail(("%s[%d] must be a positive version code"):format(key, i)) end
    out[i] = tostring(n)
  end
  return out
end

-- a Play release body from the tool's release object
function M.release(spec, key)
  key = key or "release"
  if type(spec) ~= "table" then util.fail(key .. " is required (an object)") end
  local status = util.enum(spec, "status", M.STATUSES) or "completed"
  local vc = spec.version_codes
  if type(vc) ~= "table" or #vc == 0 then util.fail(key .. ".version_codes is required (a non-empty array)") end
  local r = { status = status, versionCodes = codes(vc, key .. ".version_codes") }
  if util.present(spec.name) then r.name = util.str(spec, "name") end
  local f = spec.user_fraction
  if status == "inProgress" or status == "halted" then
    if type(f) ~= "number" or f <= 0 or f >= 1 then
      util.fail(key .. ".user_fraction is required for a staged rollout: a number above 0 and below 1")
    end
    r.userFraction = f
  elseif util.present(f) then
    util.fail(key .. ".user_fraction only applies to inProgress or halted releases")
  end
  if util.present(spec.release_notes) then
    local notes = util.array()
    if type(spec.release_notes) ~= "table" then util.fail(key .. ".release_notes must be an object of locale: text") end
    local langs = {}
    for lang in pairs(spec.release_notes) do langs[#langs + 1] = lang end
    table.sort(langs)
    for _, lang in ipairs(langs) do
      local text = spec.release_notes[lang]
      if type(lang) ~= "string" or type(text) ~= "string" then
        util.fail(key .. ".release_notes must map locale to text")
      end
      local n = utf8.len(text)
      if not n or n > M.NOTES_LIMIT then
        util.fail(("%s.release_notes[%s] is %s characters; Play allows %d"):format(key, lang, tostring(n), M.NOTES_LIMIT))
      end
      notes[#notes + 1] = { language = lang, text = text }
    end
    r.releaseNotes = notes
  end
  if util.present(spec.in_app_update_priority) then
    local p = util.int(spec, "in_app_update_priority")
    if p < 0 or p > 5 then util.fail(key .. ".in_app_update_priority must be 0 to 5") end
    r.inAppUpdatePriority = p
  end
  if util.present(spec.countries) or util.present(spec.include_rest_of_world) then
    local countries = util.strings(spec, "countries") or {}
    local ct = { countries = util.array(util.copy(countries)) }
    if util.present(spec.include_rest_of_world) then ct.includeRestOfWorld = util.bool(spec, "include_rest_of_world") end
    r.countryTargeting = ct
  end
  return r
end

-- The releases a track keeps when `new` goes on it: a completed release
-- replaces them all, a staged one the last rollout, a draft only other drafts.
function M.merge(current, new)
  local out = util.array()
  if new.status ~= "completed" then
    for _, r in ipairs(current.releases or {}) do
      if r.status == "completed" or (new.status == "draft" and r.status ~= "draft") then out[#out + 1] = r end
    end
  end
  out[#out + 1] = new
  return out
end

local function guard_production(args, track, what)
  -- other form factors have their own, such as wear:production
  if track == "production" or track:match(":production$") then util.need_confirm(args, what .. " on production (it reaches real users)") end
end

local function put_track(s, base, track, releases)
  s:write{ method = "PUT", path = track_path(base, track), body = { track = track, releases = releases } }
end

local function summary(track, before, after)
  local b, a = util.array(), util.array()
  for _, r in ipairs(before or {}) do b[#b + 1] = compact_release(r) end
  for _, r in ipairs(after or {}) do a[#a + 1] = compact_release(r) end
  return { track = track, before = b, after = a }
end

-- the one release on a track with the given status(es)
local function find_release(t, statuses, track)
  local want = {}
  for _, st in ipairs(statuses) do want[st] = true end
  for _, r in ipairs(t.releases or {}) do
    if want[r.status] then return r end
  end
  util.fail(("track %s has no %s release"):format(track, table.concat(statuses, " or ")))
end

local function set_status(args, env, from, to, what)
  local track = util.str(args, "track", true)
  guard_production(args, track, what)
  return edits.call(args, env, true, function(s, _, base)
    local t = get_track(s, base, track)
    local r = util.copy(find_release(t, from, track))
    r.status = to
    if to == "completed" then r.userFraction = nil end
    local releases
    if to == "completed" then
      releases = util.array({ r })
    else
      releases = util.array()
      for _, x in ipairs(t.releases or {}) do
        releases[#releases + 1] = (x.status == from[1] or x.status == from[2]) and r or x
      end
    end
    put_track(s, base, track, releases)
    return summary(track, t.releases, releases)
  end)
end

local TRACK_ACTIONS = {
  list = function(args, env)
    return edits.call(args, env, false, function(s, _, base)
      local out = util.array()
      for _, t in ipairs((s:send{ path = base .. "/tracks" } or {}).tracks or {}) do
        local rs = util.array()
        for _, r in ipairs(t.releases or {}) do rs[#rs + 1] = compact_release(r) end
        out[#out + 1] = { track = t.track, releases = rs }
      end
      return { count = #out, tracks = out }
    end)
  end,
  get = function(args, env)
    local track = util.str(args, "track", true)
    return edits.call(args, env, false, function(s, _, base)
      local rs = util.array()
      for _, r in ipairs(get_track(s, base, track).releases or {}) do rs[#rs + 1] = full_release(r) end
      return { track = track, releases = rs }
    end)
  end,
  update = function(args, env)
    local track = util.str(args, "track", true)
    local new = M.release(args.release)
    guard_production(args, track, "Changing a release")
    return edits.call(args, env, true, function(s, _, base)
      local t = get_track(s, base, track)
      local releases = M.merge(t, new)
      put_track(s, base, track, releases)
      return summary(track, t.releases, releases)
    end)
  end,
  promote = function(args, env)
    local from = util.str(args, "from_track", true)
    local to = util.str(args, "track", true)
    if from == to then util.fail("from_track and track are the same") end
    guard_production(args, to, "Promoting a release")
    local over = util.record(args, "release") or {}
    return edits.call(args, env, true, function(s, _, base)
      local src = get_track(s, base, from)
      local pick
      for _, r in ipairs(src.releases or {}) do
        if r.status == "completed" or r.status == "inProgress" then pick = r break end
      end
      if not pick then util.fail(("track %s has no completed or in-progress release to promote"):format(from)) end
      local spec = full_release(pick)
      spec.status, spec.user_fraction = over.status or "completed", over.user_fraction
      for _, k in ipairs({ "name", "release_notes", "in_app_update_priority" }) do
        if util.present(over[k]) then spec[k] = over[k] end
      end
      if not util.present(over.release_notes) and next(spec.release_notes) == nil then spec.release_notes = nil end
      spec.country_targeting = nil
      local new = M.release(spec)
      local t = get_track(s, base, to)
      local releases = M.merge(t, new)
      put_track(s, base, to, releases)
      local out = summary(to, t.releases, releases)
      out.from_track = from
      return out
    end)
  end,
  halt = function(args, env) return set_status(args, env, { "inProgress" }, "halted", "Halting a rollout") end,
  resume = function(args, env) return set_status(args, env, { "halted" }, "inProgress", "Resuming a rollout") end,
  complete = function(args, env)
    return set_status(args, env, { "inProgress", "halted" }, "completed", "Completing a rollout to 100%")
  end,
  set_rollout = function(args, env)
    local track = util.str(args, "track", true)
    local f = args.user_fraction
    if type(f) ~= "number" or f <= 0 or f >= 1 then
      util.fail("user_fraction is required: a number above 0 and below 1 (complete rolls out to everyone)")
    end
    guard_production(args, track, "Changing the rollout")
    return edits.call(args, env, true, function(s, _, base)
      local t = get_track(s, base, track)
      local r = find_release(t, { "inProgress", "halted" }, track)
      if r.userFraction == f then return { track = track, changed = false, user_fraction = f }, false end
      local releases = util.array()
      for _, x in ipairs(t.releases) do
        if x == r then
          x = util.copy(x)
          x.userFraction = f
        end
        releases[#releases + 1] = x
      end
      put_track(s, base, track, releases)
      return summary(track, t.releases, releases)
    end)
  end,
  countries = function(args, env)
    local track = util.str(args, "track", true)
    return edits.call(args, env, false, function(s, _, base)
      local c = s:send{ path = base .. client.path("/countryAvailability/%s", track) } or {}
      local list = util.array()
      for _, x in ipairs(c.countries or {}) do list[#list + 1] = x.countryCode end
      return { track = track, rest_of_world = c.restOfWorld == true, count = #list, countries = list }
    end)
  end,
}

-- uploads ---------------------------------------------------------------------

local function need_file(args, key, exts)
  local path = util.str(args, key, true)
  local ext = (path:match("%.(%w+)$") or ""):lower()
  local ok = false
  for _, e in ipairs(exts) do if e == ext then ok = true end end
  if not ok then util.fail(("%s must be a .%s file"):format(key, table.concat(exts, " or ."))) end
  local f, err = io.open(path, "rb")
  if not f then util.fail(("cannot open %s: %s"):format(path, tostring(err))) end
  local size = f:seek("end")
  f:close()
  return path, size
end

-- upload an artifact and, given a track, release it there in the same edit
local function upload_artifact(args, env, kind, exts)
  local file, size = need_file(args, "path", exts)
  local new_release
  local track = util.str(args, "track")
  if track then
    new_release = util.record(args, "release") or {}
    guard_production(args, track, "Releasing an upload")
    -- validate the release before spending an upload on it
    local probe = util.copy(new_release)
    probe.version_codes = { 1 }
    M.release(probe)
  end
  return edits.call(args, env, true, function(s, _, base)
    local query = { uploadType = "media" }
    if kind == "bundles" and args.ack_bundle_installation_warning == true then
      query.ackBundleInstallationWarning = "true"
    end
    local r = s:write{ api = "upload", method = "POST", path = base .. "/" .. kind, query = query, file = file }
    local out = { file = file, bytes = size }
    if s.dry_run then
      out.version_code = "{version_code}"
    else
      if type(r) ~= "table" or r.versionCode == nil then util.fail("Play accepted the upload but returned no version code") end
      out.version_code, out.sha256 = r.versionCode, r.sha256
    end
    if new_release then
      local spec = util.copy(new_release)
      spec.version_codes = { s.dry_run and 1 or out.version_code }
      local rel = M.release(spec)
      if s.dry_run then rel.versionCodes = util.array({ "{version_code}" }) end
      local t = get_track(s, base, track)
      local releases = M.merge(t, rel)
      put_track(s, base, track, releases)
      out.release = summary(track, t.releases, releases)
    end
    return out
  end)
end

local function list_artifacts(args, env, kind)
  local limit = util.clamp(util.int(args, "limit"), 1, M.LIST_LIMIT, 20)
  return edits.call(args, env, false, function(s, _, base)
    local all = (s:send{ path = base .. "/" .. kind } or {})[kind] or {}
    table.sort(all, function(a, b) return (a.versionCode or 0) > (b.versionCode or 0) end)
    local out = util.array()
    for i = 1, math.min(limit, #all) do
      out[i] = { version_code = all[i].versionCode, sha256 = all[i].binary and all[i].binary.sha256 or all[i].sha256 }
    end
    return { count = #all, shown = #out, [kind] = out }
  end)
end

local RELEASE_PROPS = S.obj({
  name = S.str("Release name (default: Play's, from the version name)"),
  status = S.enum(M.STATUSES, "Release status (default completed)"),
  version_codes = S.arr(S.int(), "Version codes in the release"),
  user_fraction = S.num("Staged rollout fraction, above 0 and below 1 (inProgress/halted only)"),
  release_notes = S.obj({}, nil, "What's new, locale to text (<= 500 characters each), e.g. {\"en-US\": \"Fixes\"}"),
  in_app_update_priority = S.int("0 to 5"),
  countries = S.arr(S.str(), "Country targeting: ISO 3166 codes"),
  include_rest_of_world = S.bool("Country targeting: also target countries added later"),
}, nil, "The release")

function M.register(srv)
  tool.define(srv, {
    name = "tracks",
    title = "Release tracks",
    description = "Release tracks (production, beta, alpha, internal, custom). list/get show releases. " ..
      "update puts release{version_codes, status, user_fraction, release_notes, ...} on a track: a completed " ..
      "release replaces everything there, a staged (inProgress) one sits beside the live release and replaces " ..
      "the last rollout, a draft only replaces another draft. " ..
      "promote copies from_track's live release to track. halt / resume / complete / set_rollout manage a " ..
      "staged rollout. countries lists a track's country availability. Any write to production needs " ..
      "confirm=true.",
    action_order = { "list", "get", "update", "promote", "halt", "resume", "complete", "set_rollout", "countries" },
    actions = TRACK_ACTIONS,
    destructive = true,
    props = edit_props({
      track = S.str("Track name"),
      from_track = S.str("Source track (promote)"),
      release = RELEASE_PROPS,
      user_fraction = S.num("New rollout fraction (set_rollout)"),
      confirm = tool.CONFIRM,
    }, true),
  })

  tool.define(srv, {
    name = "bundles",
    title = "App bundles",
    destructive = true,
    description = "Android App Bundles. list: newest first (limit default 20, max 100). find: one version " ..
      "code. upload: path to an .aab; with track (and optional release{status, user_fraction, " ..
      "release_notes, name}) it also puts the new version code on that track, all in one edit and one " ..
      "commit. Production needs confirm=true. Upload can take minutes for a large bundle.",
    action_order = { "list", "find", "upload" },
    actions = {
      list = function(args, env) return list_artifacts(args, env, "bundles") end,
      find = function(args, env)
        local vc = util.int(args, "version_code", true)
        return edits.call(args, env, false, function(s, _, base)
          for _, b in ipairs((s:send{ path = base .. "/bundles" } or {}).bundles or {}) do
            if b.versionCode == vc then return { found = true, version_code = vc, sha256 = b.sha256, sha1 = b.sha1 } end
          end
          return { found = false, version_code = vc }
        end)
      end,
      upload = function(args, env) return upload_artifact(args, env, "bundles", { "aab" }) end,
    },
    props = edit_props({
      path = S.str("Absolute path of the .aab (upload)"),
      version_code = S.int("Version code (find)"),
      limit = S.int("List size (default 20, max 100)"),
      track = S.str("Also release the upload on this track (upload)"),
      release = RELEASE_PROPS,
      ack_bundle_installation_warning = S.bool("Accept Play's warning for bundles over the size threshold"),
      confirm = tool.CONFIRM,
    }, true),
  })

  tool.define(srv, {
    name = "apks",
    title = "APKs",
    destructive = true,
    description = "Legacy APK uploads. list: newest first (limit default 20, max 100). upload: path to an " ..
      ".apk, optionally released on track like bundles upload. Production needs confirm=true.",
    action_order = { "list", "upload" },
    actions = {
      list = function(args, env) return list_artifacts(args, env, "apks") end,
      upload = function(args, env) return upload_artifact(args, env, "apks", { "apk" }) end,
    },
    props = edit_props({
      path = S.str("Absolute path of the .apk (upload)"),
      limit = S.int("List size (default 20, max 100)"),
      track = S.str("Also release the upload on this track (upload)"),
      release = RELEASE_PROPS,
      confirm = tool.CONFIRM,
    }, true),
  })

  tool.define(srv, {
    name = "deobfuscation_upload",
    title = "Upload deobfuscation file",
    description = "Upload a ProGuard/R8 mapping (type proguard, mapping.txt) or native debug symbols " ..
      "(type nativeCode, .zip) for a version code, so crash stacks in vitals are readable.",
    props = edit_props({
      version_code = S.int("Version code the file belongs to"),
      path = S.str("Absolute path of mapping.txt or the symbols .zip"),
      type = S.enum({ "proguard", "nativeCode" }, "File type"),
    }, true),
    required = { "version_code", "path", "type" },
    handler = function(args, env)
      local vc = util.int(args, "version_code", true)
      local kind = util.enum(args, "type", { "proguard", "nativeCode" }, true)
      local file, size = need_file(args, "path", kind == "proguard" and { "txt" } or { "zip" })
      return edits.call(args, env, true, function(s, _, base)
        s:write{ api = "upload", method = "POST", query = { uploadType = "media" }, file = file,
          path = base .. client.path("/apks/%s/deobfuscationFiles/%s", vc, kind) }
        return { version_code = vc, type = kind, file = file, bytes = size }
      end)
    end,
  })

  tool.define(srv, {
    name = "internal_sharing_upload",
    title = "Internal app sharing",
    description = "Upload an .aab or .apk to internal app sharing and get a download link for testers. " ..
      "No edit, no review, no track; the link is usable by anyone you send it to who is allowed in the " ..
      "console's internal sharing settings.",
    props = { path = S.str("Absolute path of the .aab or .apk"), dry_run = tool.DRY_RUN },
    required = { "path" },
    handler = function(args, env)
      local file, size = need_file(args, "path", { "aab", "apk" })
      local kind = file:lower():match("%.aab$") and "bundle" or "apk"
      local s = env.session(args.dry_run == true)
      local r = s:write{ api = "upload", method = "POST", query = { uploadType = "media" }, file = file,
        path = client.path("applications/internalappsharing/%s/artifacts/" .. kind, env.package()) }
      if s.dry_run then return s:plan({ file = file, bytes = size }) end
      r = r or {}
      return { file = file, bytes = size, download_url = r.downloadUrl, sha256 = r.sha256,
        certificate_fingerprint = r.certificateFingerprint }
    end,
  })
end

return M
