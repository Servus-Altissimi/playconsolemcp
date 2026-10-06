-- Argument checks and result shaping shared by every tool module.
local json = require("dkjson")

local M = {}

function M.fail(msg) error(msg, 0) end

function M.present(v)
  return v ~= nil and v ~= json.null
end

function M.str(args, key, required)
  local v = args[key]
  if not M.present(v) then
    if required then M.fail(key .. " is required") end
    return nil
  end
  if type(v) ~= "string" or v == "" then M.fail(key .. " must be a non-empty string") end
  return v
end

function M.bool(args, key)
  local v = args[key]
  if not M.present(v) then return nil end
  if type(v) ~= "boolean" then M.fail(key .. " must be true or false") end
  return v
end

function M.int(args, key, required)
  local v = args[key]
  if not M.present(v) then
    if required then M.fail(key .. " is required") end
    return nil
  end
  if math.type(v) ~= "integer" then
    if type(v) == "number" and v == math.floor(v) then return math.tointeger(v) end
    M.fail(key .. " must be an integer")
  end
  return v
end

-- non-empty array of non-empty strings, duplicates dropped, order kept
function M.strings(args, key, required)
  local v = args[key]
  if not M.present(v) then
    if required then M.fail(key .. " is required (a non-empty array)") end
    return nil
  end
  if type(v) ~= "table" or #v == 0 then M.fail(key .. " must be a non-empty array") end
  local out, seen = {}, {}
  for i, s in ipairs(v) do
    if type(s) ~= "string" or s == "" then M.fail(("%s[%d] must be a non-empty string"):format(key, i)) end
    if not seen[s] then
      seen[s] = true
      out[#out + 1] = s
    end
  end
  return out
end

-- non-empty array of objects
function M.objects(args, key)
  local v = args[key]
  if type(v) ~= "table" or #v == 0 then M.fail(key .. " is required (a non-empty array of objects)") end
  for i, o in ipairs(v) do
    if type(o) ~= "table" then M.fail(("%s[%d] must be an object"):format(key, i)) end
  end
  return v
end

function M.object(args, key, required)
  local v = args[key]
  if not M.present(v) then
    if required then M.fail(key .. " is required (an object)") end
    return nil
  end
  if type(v) ~= "table" or (#v > 0) then M.fail(key .. " must be an object") end
  return v
end

function M.enum(args, key, values, required)
  local v = M.str(args, key, required)
  if v == nil then return nil end
  for _, ok in ipairs(values) do
    if v == ok then return v end
  end
  M.fail(("%s must be one of: %s"):format(key, table.concat(values, ", ")))
end

function M.clamp(v, lo, hi, default)
  if v == nil then return default end
  if v < lo then return lo end
  if v > hi then return hi end
  return v
end

-- deep copy, so nothing a handler builds aliases the caller's arguments
function M.copy(v)
  if type(v) ~= "table" then return v end
  local out = {}
  for k, x in pairs(v) do out[k] = M.copy(x) end
  return setmetatable(out, getmetatable(v))
end

-- cut to at most n bytes without splitting a UTF-8 sequence
function M.truncate(s, n)
  if type(s) ~= "string" or #s <= n then return s, false end
  local cut = n
  while cut > 0 do
    local b = s:byte(cut + 1)
    if not b or b < 0x80 or b >= 0xC0 then break end
    cut = cut - 1
  end
  return s:sub(1, cut) .. "...", true
end

-- An irreversible action without confirm=true fails here; a dry run never does.
function M.need_confirm(args, what)
  if args.dry_run == true then return end
  if args.confirm ~= true then
    M.fail(what .. " needs confirm=true; it cannot be undone")
  end
end

-- tag a table so an empty one still encodes as [] or {}
function M.array(t) return setmetatable(t or {}, { __jsontype = "array" }) end
function M.object(t) return setmetatable(t or {}, { __jsontype = "object" }) end

return M
