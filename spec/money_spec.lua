local H = require("spec.helper")

local A = "androidpublisher/v3/applications/com.example.app/"

local function where(rec)
  local sh = H.shape(rec)
  return sh.method .. " " .. sh.path:gsub("^" .. A:gsub("%p", "%%%0"), "")
end

local LIFETIME = { productId = "premium.lifetime", listings = { { languageCode = "en-GB", title = "Lifetime" } },
  purchaseOptions = { { purchaseOptionId = "buy", state = "ACTIVE", regionalPricingAndAvailabilityConfigs = {
    { regionCode = "US", price = { currencyCode = "USD", units = "23", nanos = 110000000 } },
    { regionCode = "NL", price = { currencyCode = "EUR", units = "23", nanos = 990000000 } } } } } }

local MONTHLY = { productId = "premium.monthly", listings = { { languageCode = "en-GB", title = "Premium" } },
  basePlans = { { basePlanId = "monthly", state = "ACTIVE", autoRenewingBasePlanType = { billingPeriodDuration = "P1M" },
    regionalConfigs = { { regionCode = "US", price = { currencyCode = "USD", units = "5", nanos = 490000000 } },
      { regionCode = "NL", price = { currencyCode = "EUR", units = "5", nanos = 990000000 } } } } } }

describe("products", function()
  local call = H.tools(before_each, after_each)

  it("lists with prices for the asked regions, following pages", function()
    local calls = H.fake_http({ H.ok({ oneTimeProducts = { LIFETIME }, nextPageToken = "p2" }), H.ok({}) })
    local _, out = call("products", { action = "list", regions = { "NL" } })
    assert.same({ product_id = "premium.lifetime", titles = { ["en-GB"] = "Lifetime" }, purchase_options = { {
      id = "buy", state = "ACTIVE", regions = 2, prices = { NL = "23.99 EUR" } } } }, out.products[1])
    assert.equal("p2", H.shape(calls[2]).query.pageToken)
  end)

  it("gets in bulk and cuts regional lists", function()
    local calls = H.fake_http({ H.ok({ oneTimeProducts = { LIFETIME } }) })
    local _, out = call("products", { action = "get", product_ids = { "premium.lifetime", "x" }, regions = { "US" } })
    assert.same({ "premium.lifetime", "x" }, H.shape(calls[1]).query.productIds)
    local configs = out.products[1].purchaseOptions[1].regionalPricingAndAvailabilityConfigs
    assert.equal(1, #configs)
    assert.equal("US", configs[1].regionCode)
    assert.equal(2, #LIFETIME.purchaseOptions[1].regionalPricingAndAvailabilityConfigs)
  end)

  it("updates with a mask of only the supplied fields", function()
    local calls = H.fake_http({ H.ok({ oneTimeProducts = { { productId = "premium.lifetime" } } }) })
    local _, out = call("products", { action = "update", products = {
      { productId = "premium.lifetime", listings = { { languageCode = "en-GB", title = "Forever" } } } } })
    local req = H.shape(calls[1]).body.requests[1]
    assert.equal("POST oneTimeProducts:batchUpdate", where(calls[1]))
    assert.equal("listings", req.updateMask)
    assert.equal("2022/02", req.regionsVersion.version)
    assert.equal("com.example.app", req.oneTimeProduct.packageName)
    assert.is_false(req.allowMissing)
    assert.is_true(out.ok)
  end)

  it("refuses an update that names no field", function()
    local _, err = call("products", { action = "update", products = { { productId = "p" } } })
    assert.equal("nothing to update: give at least one field besides the ids", err)
  end)

  it("deletes behind confirm and echoes the titles", function()
    local _, err = call("products", { action = "delete", product_ids = { "premium.lifetime" } })
    assert.truthy(err:find("needs confirm=true", 1, true))
    local calls = H.fake_http({ H.ok({ oneTimeProducts = { LIFETIME } }), H.ok() })
    local _, out = call("products", { action = "delete", product_ids = { "premium.lifetime" }, confirm = true })
    assert.same({ { product_id = "premium.lifetime", titles = { ["en-GB"] = "Lifetime" } } }, out.deleted)
    assert.same({ requests = { { packageName = "com.example.app", productId = "premium.lifetime" } } },
      H.shape(calls[2]).body)
  end)
end)

describe("subscriptions, base plans and offers", function()
  local call = H.tools(before_each, after_each)

  it("lists subscriptions with plan types and prices", function()
    H.fake_http({ H.ok({ subscriptions = { MONTHLY } }) })
    local _, out = call("subscriptions", { action = "list" })
    assert.same({ id = "monthly", state = "ACTIVE", type = "auto-renewing P1M", regions = 2,
      prices = { US = "5.49 USD" } }, out.subscriptions[1].base_plans[1])
  end)

  it("creates, updates, archives and deletes subscriptions", function()
    local calls = H.fake_http({ H.ok(MONTHLY), H.ok({}), H.ok({}), H.ok(MONTHLY), H.ok() })
    call("subscriptions", { action = "create", subscription = { productId = "premium.monthly", listings = {} } })
    local q = H.shape(calls[1]).query
    assert.same({ productId = "premium.monthly", ["regionsVersion.version"] = "2022/02" }, q)
    call("subscriptions", { action = "update", subscriptions = { { productId = "premium.monthly", listings = {}, basePlans = {} } } })
    assert.equal("basePlans,listings", H.shape(calls[2]).body.requests[1].updateMask)
    call("subscriptions", { action = "archive", product_id = "premium.monthly", confirm = true })
    assert.equal("POST subscriptions/premium.monthly:archive", where(calls[3]))
    local _, d = call("subscriptions", { action = "delete", product_id = "premium.monthly", confirm = true })
    assert.equal("premium.monthly", d.deleted.product_id)
    assert.equal("DELETE subscriptions/premium.monthly", where(calls[5]))
  end)

  it("changes base plan states and guards the destructive ones", function()
    local calls = H.fake_http({ H.ok(MONTHLY), H.ok({}) })
    local _, a = call("base_plans", { action = "activate", product_id = "premium.monthly", base_plan_id = "monthly" })
    assert.equal("ACTIVE", a.state)
    assert.equal("POST subscriptions/premium.monthly/basePlans/monthly:activate", where(calls[1]))
    local _, err = call("base_plans", { action = "deactivate", product_id = "premium.monthly", base_plan_id = "monthly" })
    assert.truthy(err:find("needs confirm=true", 1, true))
    local _, m = call("base_plans", { action = "migrate_prices", product_id = "premium.monthly", base_plan_id = "monthly",
      confirm = true, regional_price_migrations = { { regionCode = "US", priceIncreaseType = "PRICE_INCREASE_TYPE_OPT_IN" } } })
    assert.equal(1, m.migrated_regions)
    assert.equal("2022/02", H.shape(calls[2]).body.regionsVersion.version)
  end)

  it("lists, creates, updates and deletes offers", function()
    local calls = H.fake_http({
      H.ok({ subscriptionOffers = { { offerId = "trial", basePlanId = "monthly", state = "ACTIVE",
        phases = { { recurrenceCount = 1, duration = "P1W", otherRegionsConfig = { free = {} } } } } } }),
      H.ok({ offerId = "promo" }), H.ok({}), H.ok(),
    })
    local _, l = call("offers", { action = "list", product_id = "premium.monthly", base_plan_id = "-" })
    assert.same({ { recurrences = 1, duration = "P1W", free = true } }, l.offers[1].phases)
    assert.equal("GET subscriptions/premium.monthly/basePlans/-/offers", where(calls[1]))
    call("offers", { action = "create", product_id = "premium.monthly", base_plan_id = "monthly", offer = { offerId = "promo", phases = {} } })
    assert.equal("promo", H.shape(calls[2]).query.offerId)
    assert.equal("monthly", H.shape(calls[2]).body.basePlanId)
    call("offers", { action = "update", product_id = "premium.monthly", base_plan_id = "monthly",
      offers = { { offerId = "promo", offerTags = {} } } })
    assert.equal("offerTags", H.shape(calls[3]).body.requests[1].updateMask)
    call("offers", { action = "delete", product_id = "premium.monthly", base_plan_id = "monthly", offer_id = "promo", confirm = true })
    assert.equal("DELETE subscriptions/premium.monthly/basePlans/monthly/offers/promo", where(calls[4]))
  end)

  it("activates and deactivates offers", function()
    local calls = H.fake_http({ H.ok({ state = "ACTIVE" }), H.ok({ state = "INACTIVE" }) })
    local _, a = call("offers", { action = "activate", product_id = "p", base_plan_id = "b", offer_id = "o" })
    assert.equal("ACTIVE", a.state)
    local _, d = call("offers", { action = "deactivate", product_id = "p", base_plan_id = "b", offer_id = "o", confirm = true })
    assert.equal("INACTIVE", d.state)
    assert.equal("POST subscriptions/p/basePlans/b/offers/o:deactivate", where(calls[2]))
  end)
end)

describe("purchases, orders, external transactions", function()
  local call = H.tools(before_each, after_each)

  it("reads purchase tokens", function()
    H.fake_http({
      H.ok({ orderId = "GPA.1", purchaseStateContext = { purchaseState = "PURCHASED" },
        acknowledgementState = "ACKNOWLEDGEMENT_STATE_PENDING", productLineItem = { { productId = "p", productOfferDetails = { quantity = 1 } } } }),
      H.ok({ subscriptionState = "SUBSCRIPTION_STATE_ACTIVE", lineItems = { { productId = "s", expiryTime = "2026-11-01T00:00:00Z",
        offerDetails = { basePlanId = "monthly" }, autoRenewingPlan = { autoRenewEnabled = true } } } }),
    })
    local _, p = call("purchases", { action = "product_get", token = "tok/en" })
    assert.equal("PURCHASED", p.state)
    assert.same({ { product_id = "p", quantity = 1 } }, p.line_items)
    local _, s = call("purchases", { action = "subscription_get", token = "t" })
    assert.equal("monthly", s.line_items[1].base_plan_id)
    assert.is_true(s.line_items[1].auto_renewing)
  end)

  it("acknowledges, and consumes or revokes only with confirm", function()
    local calls = H.fake_http({ H.ok(), H.ok(), H.ok() })
    call("purchases", { action = "product_acknowledge", product_id = "p", token = "t" })
    assert.equal("POST purchases/products/p/tokens/t:acknowledge", where(calls[1]))
    local _, e1 = call("purchases", { action = "product_consume", product_id = "p", token = "t" })
    assert.truthy(e1:find("needs confirm=true", 1, true))
    local _, e2 = call("purchases", { action = "subscription_revoke", token = "t" })
    assert.truthy(e2:find("full refund", 1, true))
    call("purchases", { action = "subscription_revoke", token = "t", refund = "prorated", confirm = true })
    assert.same({ revocationContext = { proratedRefund = {} } }, H.shape(calls[2]).body)
    call("purchases", { action = "subscription_acknowledge", product_id = "s", token = "t" })
    assert.equal("POST purchases/subscriptions/s/tokens/t:acknowledge", where(calls[3]))
  end)

  it("lists voided purchases", function()
    local calls = H.fake_http({ H.ok({ voidedPurchases = { { orderId = "GPA.2", voidedTimeMillis = "1791001480000",
      voidedSource = 1, voidedReason = 7, kind = "androidpublisher#voidedPurchase" } } }) })
    local _, out = call("purchases", { action = "voided", limit = 5000, include_subscriptions = true })
    assert.same({ order_id = "GPA.2", voided = "2026-10-03T04:24:40Z", source = 1, reason = 7, kind = "voidedPurchase" }, out.voided[1])
    assert.same({ maxResults = "1000", type = "1" }, H.shape(calls[1]).query)
  end)

  it("gets orders in bulk without the buyer address and reports missing ids", function()
    H.fake_http({ H.ok({ orders = { { orderId = "GPA.1", state = "PROCESSED", buyerAddress = { buyerState = "NH" },
      total = { currencyCode = "EUR", units = "5", nanos = 990000000 },
      lineItems = { { productId = "s", productTitle = "Premium" } } } } }) })
    local _, out = call("orders", { action = "get", order_ids = { "GPA.1", "GPA.9" } })
    assert.equal("5.99 EUR", out.orders[1].total)
    assert.is_nil(out.orders[1].buyerAddress)
    assert.same({ "GPA.9" }, out.missing)
  end)

  it("refunds an order only with confirm, revoke passed through", function()
    local _, err = call("orders", { action = "refund", order_id = "GPA.1", revoke = true })
    assert.equal("Refunding an order and revoking the purchase needs confirm=true; it cannot be undone", err)
    local calls = H.fake_http({ H.ok() })
    call("orders", { action = "refund", order_id = "GPA.1", revoke = true, confirm = true })
    assert.equal("POST orders/GPA.1:refund", where(calls[1]))
    assert.same({ revoke = "true" }, H.shape(calls[1]).query)
  end)

  it("handles external transactions", function()
    local calls = H.fake_http({ H.ok({ externalTransactionId = "x1" }), H.ok({ transactionState = "TRANSACTION_REPORTED" }), H.ok({}) })
    call("external_transactions", { action = "create", transaction_id = "x1", transaction = { oneTimeTransaction = {} } })
    assert.same({ externalTransactionId = "x1" }, H.shape(calls[1]).query)
    call("external_transactions", { action = "get", transaction_id = "x1" })
    local _, err = call("external_transactions", { action = "refund", transaction_id = "x1", refund_time = "2026-10-06T10:00:00Z" })
    assert.truthy(err:find("needs confirm=true", 1, true))
    call("external_transactions", { action = "refund", transaction_id = "x1", refund_time = "2026-10-06T10:00:00Z", confirm = true })
    assert.same({ refundTime = "2026-10-06T10:00:00Z", fullRefund = {} }, H.shape(calls[3]).body)
  end)

  it("plans a refund on a dry run", function()
    local calls = H.fake_http({})
    local _, out = call("orders", { action = "refund", order_id = "GPA.1", dry_run = true })
    assert.is_true(out.dry_run)
    assert.equal(0, #calls)
  end)
end)

describe("orders batch fallback", function()
  local call = H.tools(before_each, after_each)

  it("looks ids up one by one when Play rejects the batch for an unknown id", function()
    H.fake_http({
      H.google_error(404, "The following order(s) were not found: GPA.9.", "NOT_FOUND"),
      H.ok({ orderId = "GPA.1", state = "PROCESSED" }),
      H.google_error(404, "Order not found", "NOT_FOUND"),
    })
    local _, out = call("orders", { action = "get", order_ids = { "GPA.1", "GPA.9" } })
    assert.equal("GPA.1", out.orders[1].order_id)
    assert.same({ "GPA.9" }, out.missing)
  end)

  it("still fails on a non-404 error", function()
    H.fake_http({ H.google_error(403, "denied", "PERMISSION_DENIED") })
    local _, err = call("orders", { action = "get", order_ids = { "GPA.1" } })
    assert.truthy(err:find("^Play API 403"))
  end)
end)
