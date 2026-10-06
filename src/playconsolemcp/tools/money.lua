-- Monetization: one-time products, subscriptions, base plans, offers,
-- purchases, orders and external transactions. Product and subscription
-- bodies are passed in the API's own shape (camelCase), as get returns them.
local mcp = require("rocksmcp")
local client = require("playconsolemcp.client")
local tool = require("playconsolemcp.tool")
local util = require("playconsolemcp.util")

local S = mcp.schema
local M = {}

-- the first published regions version; Play accepts older versions on purpose
M.REGIONS_VERSION = "2022/02"
M.MAX_ITEMS = 500
M.KEYS = { productId = true, packageName = true, basePlanId = true, offerId = true }

local function app(env, fmt, ...)
  return client.path("applications/%s" .. (fmt or ""), env.package(), ...)
end

local function regions_version(args)
  local v = util.str(args, "regions_version") or M.REGIONS_VERSION
  if not v:match("^%d%d%d%d/%d%d$") then util.fail("regions_version looks like 2022/02") end
  return v
end

function M.price(p)
  if type(p) ~= "table" then return nil end
  local units = tonumber(p.units) or 0
  local cents = math.floor((tonumber(p.nanos) or 0) / 1e7 + 0.5)
  return ("%d.%02d %s"):format(units, cents, tostring(p.currencyCode))
end

-- {count, prices = {REGION = "9.99 EUR"}} for the regions asked for
local function price_summary(configs, regions)
  local want = {}
  for _, r in ipairs(regions) do want[r] = true end
  local prices = {}
  for _, c in ipairs(configs or {}) do
    if want[c.regionCode] then prices[c.regionCode] = M.price(c.price) end
  end
  return { regions = #(configs or {}), prices = util.object(prices) }
end

-- a copy with every regional list cut to the asked regions
local function only_regions(obj, regions)
  if not regions then return obj end
  local want = {}
  for _, r in ipairs(regions) do want[r] = true end
  local function walk(v, key)
    if type(v) ~= "table" then return v end
    if key == "regionalConfigs" or key == "regionalPricingAndAvailabilityConfigs" then
      local out = util.array()
      for _, c in ipairs(v) do
        if want[c.regionCode] then out[#out + 1] = c end
      end
      return out
    end
    local out = setmetatable({}, getmetatable(v))
    for k, x in pairs(v) do out[k] = walk(x, k) end
    return out
  end
  return walk(obj)
end

local function titles(listings)
  local out = {}
  for _, l in ipairs(listings or {}) do out[l.languageCode] = l.title end
  return util.object(out)
end

-- every page of a list call, capped
local function all_pages(s, path, key, query)
  local out, token = {}, nil
  repeat
    local q = util.copy(query or {})
    q.pageToken = token
    local page = s:send{ path = path, query = q } or {}
    for _, x in ipairs(page[key] or {}) do
      if #out < M.MAX_ITEMS then out[#out + 1] = x end
    end
    token = page.nextPageToken
  until not token or token == "" or #out >= M.MAX_ITEMS
  return out
end

-- "listings,purchaseOptions" from the fields a caller supplied
local function mask(obj)
  local keys = {}
  for k in pairs(obj) do
    if not M.KEYS[k] then keys[#keys + 1] = k end
  end
  table.sort(keys)
  if #keys == 0 then util.fail("nothing to update: give at least one field besides the ids") end
  return table.concat(keys, ",")
end

local function need_obj(args, key)
  local v = util.record(args, key, true)
  return util.copy(v)
end

local function regions_arg(args) return util.strings(args, "regions") end

-- a batch write whose dry run shows the request and whose real run reports per-item results
local function batch(args, env, path, body, results_key)
  local s = env.session(args.dry_run == true)
  local r = s:write{ method = "POST", path = path, body = body }
  if s.dry_run then return s:plan() end
  return { ok = true, [results_key] = r and r[results_key] or util.array() }
end

-- products ------------------------------------------------------------------

local function product_summary(p, regions)
  local opts = util.array()
  for _, o in ipairs(p.purchaseOptions or {}) do
    local sum = price_summary(o.regionalPricingAndAvailabilityConfigs, regions)
    opts[#opts + 1] = { id = o.purchaseOptionId, state = o.state, regions = sum.regions, prices = sum.prices }
  end
  return { product_id = p.productId, titles = titles(p.listings), purchase_options = opts }
end

local PRODUCT_ACTIONS = {
  list = function(args, env)
    local regions = regions_arg(args) or { "US" }
    local all = all_pages(env.session(), app(env, "/oneTimeProducts"), "oneTimeProducts", { pageSize = 100 })
    local out = util.array()
    for i, p in ipairs(all) do out[i] = product_summary(p, regions) end
    return { count = #out, products = out }
  end,
  get = function(args, env)
    local ids = util.strings(args, "product_ids", true)
    local r = env.session():send{ path = app(env, "/oneTimeProducts:batchGet"), query = { productIds = ids } } or {}
    return { products = only_regions(r.oneTimeProducts or util.array(), regions_arg(args)) }
  end,
  update = function(args, env)
    local items = util.objects(args, "products")
    local rv = regions_version(args)
    local reqs = util.array()
    for i, p in ipairs(items) do
      if not util.str(p, "productId") then util.fail(("products[%d].productId is required"):format(i)) end
      local body = util.copy(p)
      body.packageName = env.package()
      reqs[i] = { oneTimeProduct = body, updateMask = mask(p), regionsVersion = { version = rv },
        allowMissing = args.allow_missing == true }
    end
    return batch(args, env, app(env, "/oneTimeProducts:batchUpdate"), { requests = reqs }, "oneTimeProducts")
  end,
  delete = function(args, env)
    local ids = util.strings(args, "product_ids", true)
    util.need_confirm(args, "Deleting one-time products")
    local s = env.session(args.dry_run == true)
    local found = (s:send{ path = app(env, "/oneTimeProducts:batchGet"), query = { productIds = ids } } or {}).oneTimeProducts or {}
    local reqs = util.array()
    for i, id in ipairs(ids) do reqs[i] = { packageName = env.package(), productId = id } end
    s:write{ method = "POST", path = app(env, "/oneTimeProducts:batchDelete"), body = { requests = reqs } }
    local gone = util.array()
    for _, p in ipairs(found) do gone[#gone + 1] = { product_id = p.productId, titles = titles(p.listings) } end
    if s.dry_run then return s:plan({ would_delete = gone }) end
    return { deleted = gone }
  end,
}

-- subscriptions -------------------------------------------------------------

local function plan_type(b)
  if b.autoRenewingBasePlanType then return "auto-renewing " .. tostring(b.autoRenewingBasePlanType.billingPeriodDuration) end
  if b.prepaidBasePlanType then return "prepaid " .. tostring(b.prepaidBasePlanType.billingPeriodDuration) end
  if b.installmentsBasePlanType then return "installments" end
  return nil
end

local function sub_summary(sub, regions)
  local plans = util.array()
  for _, b in ipairs(sub.basePlans or {}) do
    local sum = price_summary(b.regionalConfigs, regions)
    plans[#plans + 1] = { id = b.basePlanId, state = b.state, type = plan_type(b), regions = sum.regions, prices = sum.prices }
  end
  return { product_id = sub.productId, titles = titles(sub.listings), archived = sub.archived or nil, base_plans = plans }
end

local SUB_ACTIONS = {
  list = function(args, env)
    local regions = regions_arg(args) or { "US" }
    local all = all_pages(env.session(), app(env, "/subscriptions"), "subscriptions", {
      pageSize = 100, showArchived = args.show_archived == true and "true" or nil })
    local out = util.array()
    for i, x in ipairs(all) do out[i] = sub_summary(x, regions) end
    return { count = #out, subscriptions = out }
  end,
  get = function(args, env)
    local ids = util.strings(args, "product_ids", true)
    local r = env.session():send{ path = app(env, "/subscriptions:batchGet"), query = { productIds = ids } } or {}
    return { subscriptions = only_regions(r.subscriptions or util.array(), regions_arg(args)) }
  end,
  create = function(args, env)
    local sub = need_obj(args, "subscription")
    local id = util.str(sub, "productId")
    if not id then util.fail("subscription.productId is required") end
    sub.packageName = env.package()
    local s = env.session(args.dry_run == true)
    local r = s:write{ method = "POST", path = app(env, "/subscriptions"), body = sub,
      query = { productId = id, ["regionsVersion.version"] = regions_version(args) } }
    if s.dry_run then return s:plan() end
    return { created = sub_summary(r or sub, { "US" }) }
  end,
  update = function(args, env)
    local items = util.objects(args, "subscriptions")
    local rv = regions_version(args)
    local reqs = util.array()
    for i, x in ipairs(items) do
      if not util.str(x, "productId") then util.fail(("subscriptions[%d].productId is required"):format(i)) end
      local body = util.copy(x)
      body.packageName = env.package()
      reqs[i] = { subscription = body, updateMask = mask(x), regionsVersion = { version = rv },
        allowMissing = args.allow_missing == true }
    end
    return batch(args, env, app(env, "/subscriptions:batchUpdate"), { requests = reqs }, "subscriptions")
  end,
  archive = function(args, env)
    local id = util.str(args, "product_id", true)
    util.need_confirm(args, "Archiving a subscription")
    local s = env.session(args.dry_run == true)
    s:write{ method = "POST", path = app(env, "/subscriptions/%s:archive", id), body = util.object() }
    if s.dry_run then return s:plan() end
    return { product_id = id, archived = true }
  end,
  delete = function(args, env)
    local id = util.str(args, "product_id", true)
    util.need_confirm(args, "Deleting a subscription")
    local s = env.session(args.dry_run == true)
    local cur = s:send{ path = app(env, "/subscriptions/%s", id) } or {}
    s:write{ method = "DELETE", path = app(env, "/subscriptions/%s", id) }
    if s.dry_run then return s:plan({ would_delete = sub_summary(cur, {}) }) end
    return { deleted = sub_summary(cur, {}) }
  end,
}

-- base plans ----------------------------------------------------------------

local function plan_path(env, args, suffix)
  local pid = util.str(args, "product_id", true)
  local bid = util.str(args, "base_plan_id", true)
  return app(env, "/subscriptions/%s/basePlans/%s" .. suffix, pid, bid), pid, bid
end

local function plan_state(verb, guard)
  return function(args, env)
    local path, pid, bid = plan_path(env, args, ":" .. verb)
    if guard then util.need_confirm(args, guard) end
    local s = env.session(args.dry_run == true)
    local r = s:write{ method = "POST", path = path, body = { packageName = env.package(), productId = pid, basePlanId = bid } }
    if s.dry_run then return s:plan() end
    local state
    for _, b in ipairs((r or {}).basePlans or {}) do
      if b.basePlanId == bid then state = b.state end
    end
    return { product_id = pid, base_plan_id = bid, state = state }
  end
end

local PLAN_ACTIONS = {
  activate = plan_state("activate"),
  deactivate = plan_state("deactivate", "Deactivating a base plan (no new subscribers)"),
  delete = function(args, env)
    local path, pid, bid = plan_path(env, args, "")
    util.need_confirm(args, "Deleting a base plan")
    local s = env.session(args.dry_run == true)
    s:write{ method = "DELETE", path = path }
    if s.dry_run then return s:plan() end
    return { product_id = pid, base_plan_id = bid, deleted = true }
  end,
  migrate_prices = function(args, env)
    local path, pid, bid = plan_path(env, args, ":migratePrices")
    local migrations = util.objects(args, "regional_price_migrations")
    util.need_confirm(args, "Moving existing subscribers to new prices")
    local s = env.session(args.dry_run == true)
    s:write{ method = "POST", path = path, body = { packageName = env.package(), productId = pid, basePlanId = bid,
      regionalPriceMigrations = util.array(util.copy(migrations)), regionsVersion = { version = regions_version(args) } } }
    if s.dry_run then return s:plan() end
    return { product_id = pid, base_plan_id = bid, migrated_regions = #migrations }
  end,
}

-- offers --------------------------------------------------------------------

local function offers_base(env, args)
  local pid = util.str(args, "product_id", true)
  local bid = util.str(args, "base_plan_id", true)
  return app(env, "/subscriptions/%s/basePlans/%s/offers", pid, bid), pid, bid
end

local function offer_summary(o, regions)
  local sum = price_summary(o.regionalConfigs, regions)
  local phases = util.array()
  for _, p in ipairs(o.phases or {}) do
    phases[#phases + 1] = { recurrences = p.recurrenceCount, duration = p.duration,
      free = p.otherRegionsConfig and p.otherRegionsConfig.free ~= nil or nil }
  end
  return { offer_id = o.offerId, base_plan_id = o.basePlanId, state = o.state, tags = o.offerTags,
    phases = phases, regions = sum.regions }
end

local function offer_state(verb, guard)
  return function(args, env)
    local base, pid, bid = offers_base(env, args)
    local oid = util.str(args, "offer_id", true)
    if guard then util.need_confirm(args, guard) end
    local s = env.session(args.dry_run == true)
    local r = s:write{ method = "POST", path = base .. client.path("/%s:" .. verb, oid),
      body = { packageName = env.package(), productId = pid, basePlanId = bid, offerId = oid } }
    if s.dry_run then return s:plan() end
    return { offer_id = oid, state = r and r.state }
  end
end

local OFFER_ACTIONS = {
  list = function(args, env)
    local base = offers_base(env, args)
    local all = all_pages(env.session(), base, "subscriptionOffers", { pageSize = 100 })
    local out = util.array()
    for i, o in ipairs(all) do out[i] = offer_summary(o, {}) end
    return { count = #out, offers = out }
  end,
  get = function(args, env)
    local base = offers_base(env, args)
    local oid = util.str(args, "offer_id", true)
    return { offer = only_regions(env.session():send{ path = base .. client.path("/%s", oid) }, regions_arg(args)) }
  end,
  create = function(args, env)
    local base, pid, bid = offers_base(env, args)
    local offer = need_obj(args, "offer")
    local oid = util.str(offer, "offerId")
    if not oid then util.fail("offer.offerId is required") end
    offer.packageName, offer.productId, offer.basePlanId = env.package(), pid, bid
    local s = env.session(args.dry_run == true)
    local r = s:write{ method = "POST", path = base, body = offer,
      query = { offerId = oid, ["regionsVersion.version"] = regions_version(args) } }
    if s.dry_run then return s:plan() end
    return { created = offer_summary(r or offer, {}) }
  end,
  update = function(args, env)
    local base, pid, bid = offers_base(env, args)
    local items = util.objects(args, "offers")
    local rv = regions_version(args)
    local reqs = util.array()
    for i, o in ipairs(items) do
      if not util.str(o, "offerId") then util.fail(("offers[%d].offerId is required"):format(i)) end
      local body = util.copy(o)
      body.packageName, body.productId, body.basePlanId = env.package(), pid, bid
      reqs[i] = { subscriptionOffer = body, updateMask = mask(o), regionsVersion = { version = rv },
        allowMissing = args.allow_missing == true }
    end
    return batch(args, env, base .. ":batchUpdate", { requests = reqs }, "subscriptionOffers")
  end,
  activate = offer_state("activate"),
  deactivate = offer_state("deactivate", "Deactivating an offer"),
  delete = function(args, env)
    local base = offers_base(env, args)
    local oid = util.str(args, "offer_id", true)
    util.need_confirm(args, "Deleting an offer")
    local s = env.session(args.dry_run == true)
    s:write{ method = "DELETE", path = base .. client.path("/%s", oid) }
    if s.dry_run then return s:plan() end
    return { offer_id = oid, deleted = true }
  end,
}

-- purchases -----------------------------------------------------------------

local function token(args) return util.str(args, "token", true) end

local function product_purchase(r)
  r = r or {}
  local items = util.array()
  for _, li in ipairs(r.productLineItem or {}) do
    items[#items + 1] = { product_id = li.productId, quantity = li.productOfferDetails and li.productOfferDetails.quantity }
  end
  return { order_id = r.orderId, state = r.purchaseStateContext and r.purchaseStateContext.purchaseState,
    acknowledged = r.acknowledgementState, region = r.regionCode, test = r.testPurchaseContext ~= nil or nil,
    purchased = r.purchaseCompletionTime, line_items = items }
end

local function subscription_purchase(r)
  r = r or {}
  local items = util.array()
  for _, li in ipairs(r.lineItems or {}) do
    items[#items + 1] = { product_id = li.productId, expires = li.expiryTime,
      base_plan_id = li.offerDetails and li.offerDetails.basePlanId, offer_id = li.offerDetails and li.offerDetails.offerId,
      auto_renewing = li.autoRenewingPlan and li.autoRenewingPlan.autoRenewEnabled, latest_order_id = li.latestSuccessfulOrderId }
  end
  return { state = r.subscriptionState, acknowledged = r.acknowledgementState, started = r.startTime,
    region = r.regionCode, test = r.testPurchase ~= nil or nil, linked_token = r.linkedPurchaseToken,
    canceled = r.canceledStateContext, line_items = items }
end

local function post(args, env, path, body, guard, done)
  if guard then util.need_confirm(args, guard) end
  local s = env.session(args.dry_run == true)
  s:write{ method = "POST", path = path, body = body or util.object() }
  if s.dry_run then return s:plan() end
  return done
end

local PURCHASE_ACTIONS = {
  product_get = function(args, env)
    return product_purchase(env.session():send{ path = app(env, "/purchases/productsv2/tokens/%s", token(args)) })
  end,
  product_acknowledge = function(args, env)
    local pid, t = util.str(args, "product_id", true), token(args)
    return post(args, env, app(env, "/purchases/products/%s/tokens/%s:acknowledge", pid, t),
      { developerPayload = util.str(args, "developer_payload") }, nil, { acknowledged = true, product_id = pid })
  end,
  product_consume = function(args, env)
    local pid, t = util.str(args, "product_id", true), token(args)
    return post(args, env, app(env, "/purchases/products/%s/tokens/%s:consume", pid, t), nil,
      "Consuming a purchase (the user can buy it again; it no longer counts as owned)", { consumed = true, product_id = pid })
  end,
  subscription_get = function(args, env)
    return subscription_purchase(env.session():send{ path = app(env, "/purchases/subscriptionsv2/tokens/%s", token(args)) })
  end,
  subscription_acknowledge = function(args, env)
    local sid, t = util.str(args, "product_id", true), token(args)
    return post(args, env, app(env, "/purchases/subscriptions/%s/tokens/%s:acknowledge", sid, t),
      { developerPayload = util.str(args, "developer_payload") }, nil, { acknowledged = true, product_id = sid })
  end,
  subscription_revoke = function(args, env)
    local t = token(args)
    local kind = util.enum(args, "refund", { "full", "prorated" }) or "full"
    local ctx = kind == "full" and { fullRefund = util.object() } or { proratedRefund = util.object() }
    return post(args, env, app(env, "/purchases/subscriptionsv2/tokens/%s:revoke", t),
      { revocationContext = ctx },
      "Revoking a subscription (access ends now, with a " .. kind .. " refund)",
      { revoked = true, refund = kind })
  end,
  voided = function(args, env)
    local limit = util.clamp(util.int(args, "limit"), 1, 1000, 100)
    local r = env.session():send{ path = app(env, "/purchases/voidedpurchases"), query = {
      maxResults = limit, startTime = util.str(args, "start_time"), endTime = util.str(args, "end_time"),
      type = args.include_subscriptions == true and 1 or nil, token = util.str(args, "page_token") } } or {}
    local out = util.array()
    for _, v in ipairs(r.voidedPurchases or {}) do
      out[#out + 1] = { order_id = v.orderId, voided = v.voidedTimeMillis and os.date("!%Y-%m-%dT%H:%M:%SZ",
        math.floor(tonumber(v.voidedTimeMillis) / 1000)), source = v.voidedSource, reason = v.voidedReason,
        kind = v.kind and v.kind:match("[^#]+$") }
    end
    return { count = #out, voided = out, next_page_token = r.tokenPagination and r.tokenPagination.nextPageToken }
  end,
}

-- orders --------------------------------------------------------------------

-- buyer address left out: the agent does not need customers' addresses
local function order_shape(o)
  local items = util.array()
  for _, li in ipairs(o.lineItems or {}) do
    items[#items + 1] = { product_id = li.productId, title = li.productTitle,
      total = li.total and M.price({ units = li.total.units, nanos = li.total.nanos, currencyCode = li.total.currencyCode }) }
  end
  return { order_id = o.orderId, state = o.state, created = o.createTime, last_event = o.lastEventTime,
    total = o.total and M.price({ units = o.total.units, nanos = o.total.nanos, currencyCode = o.total.currencyCode }),
    tax = o.tax and M.price({ units = o.tax.units, nanos = o.tax.nanos, currencyCode = o.tax.currencyCode }),
    channel = o.salesChannel, line_items = items }
end

local ORDER_ACTIONS = {
  get = function(args, env)
    local ids = util.strings(args, "order_ids", true)
    if #ids > 1000 then util.fail("order_ids takes at most 1000 ids") end
    local s = env.session()
    local ok, r = pcall(s.send, s, { path = app(env, "/orders:batchGet"), query = { orderIds = ids } })
    if not ok then
      -- Play fails the whole batch when one id is unknown; look the ids up one by one instead
      if not tostring(r):match("^Play API 404") then error(r, 0) end
      r = { orders = {} }
      for _, id in ipairs(ids) do
        local found, o = pcall(s.send, s, { path = app(env, "/orders/%s", id) })
        if found and o then table.insert(r.orders, o)
        elseif not tostring(o):match("^Play API 404") then error(o, 0) end
      end
    end
    r = r or {}
    local out, seen = util.array(), {}
    for _, o in ipairs(r.orders or {}) do
      out[#out + 1] = order_shape(o)
      seen[o.orderId] = true
    end
    local missing = util.array()
    for _, id in ipairs(ids) do if not seen[id] then missing[#missing + 1] = id end end
    return { orders = out, missing = missing }
  end,
  refund = function(args, env)
    local id = util.str(args, "order_id", true)
    local revoke = args.revoke == true
    util.need_confirm(args, "Refunding an order" .. (revoke and " and revoking the purchase" or ""))
    local s = env.session(args.dry_run == true)
    s:write{ method = "POST", path = app(env, "/orders/%s:refund", id), query = { revoke = revoke and "true" or nil } }
    if s.dry_run then return s:plan() end
    return { order_id = id, refunded = true, revoked = revoke }
  end,
}

-- external transactions -----------------------------------------------------

local EXTERNAL_ACTIONS = {
  get = function(args, env)
    local id = util.str(args, "transaction_id", true)
    return { transaction = env.session():send{ path = app(env, "/externalTransactions/%s", id) } }
  end,
  create = function(args, env)
    local id = util.str(args, "transaction_id", true)
    local tx = need_obj(args, "transaction")
    local s = env.session(args.dry_run == true)
    local r = s:write{ method = "POST", path = app(env, "/externalTransactions"), body = tx,
      query = { externalTransactionId = id } }
    if s.dry_run then return s:plan() end
    return { transaction = r }
  end,
  refund = function(args, env)
    local id = util.str(args, "transaction_id", true)
    local body = { refundTime = util.str(args, "refund_time", true) }
    local partial = util.record(args, "partial_refund")
    if partial then body.partialRefund = util.copy(partial) else body.fullRefund = util.object() end
    util.need_confirm(args, "Reporting an external transaction refund")
    local s = env.session(args.dry_run == true)
    local r = s:write{ method = "POST", path = app(env, "/externalTransactions/%s:refund", id), body = body }
    if s.dry_run then return s:plan() end
    return { transaction = r }
  end,
}

local COMMON = {
  regions = S.arr(S.str(), "Region codes to show prices for (default [\"US\"] in lists; get returns all unless given)"),
  regions_version = S.str("Regions version for prices, default 2022/02"),
  dry_run = tool.DRY_RUN,
  confirm = tool.CONFIRM,
}

local function props(extra)
  local out = {}
  for k, v in pairs(COMMON) do out[k] = v end
  for k, v in pairs(extra) do out[k] = v end
  return out
end

function M.register(srv)
  tool.define(srv, {
    name = "products",
    title = "One-time products",
    description = "One-time in-app products (monetization API). list: ids, titles and purchase options with " ..
      "prices for regions[] (default US). get: full objects for product_ids[] (regional lists cut to " ..
      "regions[] when given). update: bulk, products[] in the API's shape (productId plus only the top-level " ..
      "fields to replace, e.g. listings or purchaseOptions; each listed field is replaced whole); " ..
      "allow_missing creates. delete: product_ids[], confirm=true, echoes what it removed.",
    action_order = { "list", "get", "update", "delete" },
    actions = PRODUCT_ACTIONS,
    destructive = true,
    props = props({
      product_ids = S.arr(S.str(), "Product ids (get, delete)"),
      products = S.arr(S.obj({ productId = S.str("Product id") }, { "productId" }), "Products to write (update)"),
      allow_missing = S.bool("Create products that do not exist (update)"),
    }),
  })

  tool.define(srv, {
    name = "subscriptions",
    title = "Subscriptions",
    description = "Subscription products. list: ids, titles, base plans with prices for regions[] (default " ..
      "US). get: full objects for product_ids[]. create: subscription{productId, listings, basePlans, ...} " ..
      "in the API's shape. update: bulk, subscriptions[] with productId plus the top-level fields to replace. " ..
      "archive / delete: product_id, confirm=true.",
    action_order = { "list", "get", "create", "update", "archive", "delete" },
    actions = SUB_ACTIONS,
    destructive = true,
    props = props({
      product_id = S.str("Subscription product id (archive, delete)"),
      product_ids = S.arr(S.str(), "Subscription product ids (get)"),
      subscription = S.obj({}, nil, "Subscription in the API's shape (create)"),
      subscriptions = S.arr(S.obj({ productId = S.str("Product id") }, { "productId" }), "Subscriptions to write (update)"),
      allow_missing = S.bool("Create subscriptions that do not exist (update)"),
      show_archived = S.bool("Include archived subscriptions (list)"),
    }),
  })

  tool.define(srv, {
    name = "base_plans",
    title = "Base plans",
    description = "A subscription's base plans: activate, deactivate (confirm=true; stops new " ..
      "subscribers), delete (confirm=true; only a never-activated plan), migrate_prices " ..
      "(regional_price_migrations[] of {regionCode, oldestAllowedPriceToMaintain, priceIncreaseType}, " ..
      "confirm=true; moves existing subscribers to the current price). Create and edit base plans with " ..
      "subscriptions update.",
    action_order = { "activate", "deactivate", "delete", "migrate_prices" },
    actions = PLAN_ACTIONS,
    destructive = true,
    props = props({
      product_id = S.str("Subscription product id"),
      base_plan_id = S.str("Base plan id"),
      regional_price_migrations = S.arr(S.obj({ regionCode = S.str("Region") }, { "regionCode" }),
        "Per-region migrations (migrate_prices)"),
    }),
    required = { "product_id", "base_plan_id" },
  })

  tool.define(srv, {
    name = "offers",
    title = "Subscription offers",
    description = "Offers on a base plan (base_plan_id \"-\" lists every plan's offers). list, get, create " ..
      "(offer{offerId, phases, regionalConfigs, targeting, ...} in the API's shape), update (bulk offers[] " ..
      "with offerId plus the fields to replace), activate, deactivate (confirm=true), delete (confirm=true).",
    action_order = { "list", "get", "create", "update", "activate", "deactivate", "delete" },
    actions = OFFER_ACTIONS,
    destructive = true,
    props = props({
      product_id = S.str("Subscription product id"),
      base_plan_id = S.str("Base plan id"),
      offer_id = S.str("Offer id (get, activate, deactivate, delete)"),
      offer = S.obj({}, nil, "Offer in the API's shape (create)"),
      offers = S.arr(S.obj({ offerId = S.str("Offer id") }, { "offerId" }), "Offers to write (update)"),
      allow_missing = S.bool("Create offers that do not exist (update)"),
    }),
    required = { "product_id", "base_plan_id" },
  })

  tool.define(srv, {
    name = "purchases",
    title = "Purchases",
    description = "Verify and manage purchases by purchase token. product_get / subscription_get: state of a " ..
      "token. product_acknowledge / subscription_acknowledge: acknowledge within 3 days or Play refunds it " ..
      "(product_id needed). product_consume: confirm=true. subscription_revoke: ends access now, refund " ..
      "full (default) or prorated, confirm=true. voided: refunded, charged-back and revoked purchases " ..
      "(start_time/end_time in milliseconds since epoch, limit default 100).",
    action_order = { "product_get", "product_acknowledge", "product_consume", "subscription_get",
      "subscription_acknowledge", "subscription_revoke", "voided" },
    actions = PURCHASE_ACTIONS,
    destructive = true,
    props = {
      token = S.str("Purchase token"),
      product_id = S.str("Product or subscription id (acknowledge, consume)"),
      developer_payload = S.str("Payload to attach on acknowledge"),
      refund = S.enum({ "full", "prorated" }, "Refund with subscription_revoke (default full)"),
      start_time = S.str("voided: start, milliseconds since epoch"),
      end_time = S.str("voided: end, milliseconds since epoch"),
      include_subscriptions = S.bool("voided: include subscription purchases"),
      limit = S.int("voided: max results (default 100, max 1000)"),
      page_token = S.str("voided: continue from next_page_token"),
      dry_run = tool.DRY_RUN,
      confirm = tool.CONFIRM,
    },
  })

  tool.define(srv, {
    name = "orders",
    title = "Orders",
    description = "Orders by id (GPA.xxxx). get: bulk, order_ids[] up to 1000 in one call; state, totals, " ..
      "line items, never the buyer's address. refund: one order, optional revoke (also removes the " ..
      "entitlement), confirm=true.",
    action_order = { "get", "refund" },
    actions = ORDER_ACTIONS,
    destructive = true,
    props = {
      order_ids = S.arr(S.str(), "Order ids (get)"),
      order_id = S.str("Order id (refund)"),
      revoke = S.bool("Also revoke the purchase (refund)"),
      dry_run = tool.DRY_RUN,
      confirm = tool.CONFIRM,
    },
  })

  tool.define(srv, {
    name = "external_transactions",
    title = "External transactions",
    description = "Report transactions made through an alternative billing system (external offers / " ..
      "user choice billing programs only). get, create (transaction in the API's shape), refund (full, or " ..
      "partial_refund{refundPreTaxAmount, refundId}; refund_time RFC 3339; confirm=true).",
    action_order = { "get", "create", "refund" },
    actions = EXTERNAL_ACTIONS,
    destructive = true,
    props = {
      transaction_id = S.str("External transaction id"),
      transaction = S.obj({}, nil, "Transaction in the API's shape (create)"),
      refund_time = S.str("When the refund happened, RFC 3339 (refund)"),
      partial_refund = S.obj({}, nil, "Partial refund in the API's shape; omit for a full refund"),
      dry_run = tool.DRY_RUN,
      confirm = tool.CONFIRM,
    },
    required = { "transaction_id" },
  })
end

return M
