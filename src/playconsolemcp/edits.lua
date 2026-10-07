-- Play keeps store data behind edits: open one, change it, commit it. A tool
-- either works inside the caller's edit (and leaves committing to them) or
-- runs the whole open, work, commit-or-discard cycle itself.
local client = require("playconsolemcp.client")
local util = require("playconsolemcp.util")

local M = {}

function M.base(pkg, edit_id)
  return client.path("applications/%s/edits/%s", pkg, edit_id)
end

function M.open(s, pkg)
  local e = s:send{ method = "POST", path = client.path("applications/%s/edits", pkg), body = util.object() }
  if type(e) ~= "table" or type(e.id) ~= "string" then util.fail("Play API opened an edit without an id") end
  return e.id
end

function M.discard(s, pkg, id)
  return pcall(s.send, s, { method = "DELETE", path = M.base(pkg, id) })
end

function M.commit(s, pkg, id, not_for_review)
  return s:write{ method = "POST", path = M.base(pkg, id) .. ":commit",
    query = not_for_review and { changesNotSentForReview = "true" } or nil }
end

-- opts: { edit_id?, write?, not_for_review? }. fn(edit_id) does the work and
-- may return false as a second value to say it changed nothing, in which case
-- the edit is discarded rather than committed. Returns fn's result and
-- { edit_id, committed }.
function M.run(s, pkg, opts, fn)
  if opts.edit_id then
    return fn(opts.edit_id), { edit_id = opts.edit_id, committed = false }
  end
  local id = M.open(s, pkg)
  s.aliases[id] = "{edit_id}"
  local ok, res, changed = pcall(fn, id)
  if not ok then
    M.discard(s, pkg, id)
    if opts.write then util.fail(tostring(res) .. " (edit discarded, nothing committed)") end
    util.fail(tostring(res))
  end
  if not opts.write or changed == false then
    M.discard(s, pkg, id)
    return res, { committed = false }
  end
  if s.dry_run then
    M.commit(s, pkg, id, opts.not_for_review)
    M.discard(s, pkg, id)
    return res, { committed = false }
  end
  local cok, cerr = pcall(M.commit, s, pkg, id, opts.not_for_review)
  if not cok then
    M.discard(s, pkg, id)
    if tostring(cerr):match("^Play API request failed") then
      util.fail("No answer to the commit, so it may have gone through; check the live state before retrying: " .. cerr)
    end
    util.fail("Commit failed, nothing changed: " .. tostring(cerr))
  end
  return res, { edit_id = id, committed = true }
end

-- The common shape of a tool call over an edit: resolves the package, the
-- session and the edit options from args, runs fn(s, pkg, base_path), and
-- puts the edit outcome (or the dry-run plan) on a table result.
function M.call(args, env, write, fn)
  local s = env.session(write and args.dry_run == true)
  local pkg = env.package()
  local res, meta = M.run(s, pkg, {
    edit_id = util.str(args, "edit_id"),
    write = write,
    not_for_review = args.changes_not_sent_for_review == true,
  }, function(id) return fn(s, pkg, M.base(pkg, id)) end)
  if type(res) ~= "table" then return res end
  if write then
    if s.dry_run then return s:plan(res) end
    res.edit = meta
  end
  return res
end

return M
