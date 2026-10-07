local H = require("spec.helper")

local function where(rec)
  local sh = H.shape(rec)
  return sh.method .. " " .. sh.path:gsub("^androidpublisher/v3/", "")
end

describe("users", function()
  local call = H.tools(before_each, after_each)

  it("lists users with grants across pages", function()
    local calls = H.fake_http({
      H.ok({ users = { { email = "a@x.com", accessState = "ACCESS_GRANTED", developerAccountPermissions = { "CAN_SEE_ALL_APPS" },
        grants = { { packageName = "com.example.app", appLevelPermissions = { "CAN_REPLY_TO_REVIEWS" } } } } }, nextPageToken = "n" }),
      H.ok({ users = { { email = "b@x.com" } } }),
    })
    local _, out = call("users", { action = "list" })
    assert.equal(2, out.count)
    assert.same({ { package = "com.example.app", permissions = { "CAN_REPLY_TO_REVIEWS" } } }, out.users[1].grants)
    assert.equal("GET developers/42/users", where(calls[1]))
    assert.truthy(calls[1].url:find("pageSize=-1", 1, true))
  end)

  it("needs a developer id", function()
    local saved = require("playconsolemcp.config").resolve
    require("playconsolemcp.config").resolve = function() return { name = "main", package = "com.example.app" } end
    local _, err = call("users", { action = "list" })
    require("playconsolemcp.config").resolve = saved
    assert.truthy(err:find("has no developer_id", 1, true))
  end)

  it("guards every write and sends what it was given", function()
    local _, err = call("users", { action = "create", email = "new@x.com" })
    assert.equal("Inviting new@x.com to the developer account needs confirm=true; it cannot be undone", err)
    local calls = H.fake_http({ H.ok({ email = "new@x.com" }), H.ok({}), H.ok(), H.ok({}), H.ok({}), H.ok() })
    call("users", { action = "create", email = "new@x.com", permissions = { "CAN_VIEW_FINANCIAL_DATA_GLOBAL" }, confirm = true })
    assert.same({ email = "new@x.com", developerAccountPermissions = { "CAN_VIEW_FINANCIAL_DATA_GLOBAL" } }, H.shape(calls[1]).body)
    call("users", { action = "update", email = "new@x.com", expiration_time = "2027-01-01T00:00:00Z", confirm = true })
    assert.same({ updateMask = "expirationTime" }, H.shape(calls[2]).query)
    call("users", { action = "delete", email = "new@x.com", confirm = true })
    assert.equal("DELETE developers/42/users/new%40x.com", where(calls[3]))
    call("users", { action = "grant", email = "new@x.com", permissions = { "CAN_REPLY_TO_REVIEWS" }, confirm = true })
    assert.same({ packageName = "com.example.app", appLevelPermissions = { "CAN_REPLY_TO_REVIEWS" } }, H.shape(calls[4]).body)
    call("users", { action = "update_grant", email = "new@x.com", permissions = { "CAN_MANAGE_TRACK_APKS" }, confirm = true })
    assert.equal("PATCH developers/42/users/new%40x.com/grants/com.example.app", where(calls[5]))
    call("users", { action = "revoke", email = "new@x.com", confirm = true })
    assert.equal("DELETE developers/42/users/new%40x.com/grants/com.example.app", where(calls[6]))
  end)

  it("validates the email and that update changes something", function()
    local _, e1 = call("users", { action = "delete", email = "nope", confirm = true })
    assert.equal("email must be an email address", e1)
    local _, e2 = call("users", { action = "update", email = "a@x.com", confirm = true })
    assert.equal("give permissions or expiration_time", e2)
  end)
end)

describe("device tiers and recovery", function()
  local call = H.tools(before_each, after_each)

  it("lists, gets and creates device tier configs", function()
    local calls = H.fake_http({
      H.ok({ deviceTierConfigs = { { deviceTierConfigId = "7", deviceGroups = { { name = "high" } },
        deviceTierSet = { deviceTiers = { {}, {} } } } } }),
      H.ok({ deviceTierConfigId = "7" }), H.ok({ deviceTierConfigId = "8" }),
    })
    local _, l = call("device_tiers", { action = "list" })
    assert.same({ id = "7", groups = { "high" }, tiers = 2 }, l.configs[1])
    call("device_tiers", { action = "get", config_id = "7" })
    assert.equal("GET applications/com.example.app/deviceTierConfigs/7", where(calls[2]))
    local _, c = call("device_tiers", { action = "create", config = { deviceGroups = {} }, allow_unknown_devices = true })
    assert.equal("8", c.created)
    assert.same({ allowUnknownDevices = "true" }, H.shape(calls[3]).query)
  end)

  it("drafts, targets, deploys and cancels recovery actions", function()
    local calls = H.fake_http({
      H.ok({ recoveryActions = { { appRecoveryId = "5", status = "RECOVERY_STATUS_DRAFT" } } }),
      H.ok({ appRecoveryId = "6", status = "RECOVERY_STATUS_DRAFT" }), H.ok({}), H.ok({}), H.ok({}),
    })
    local _, l = call("recovery", { action = "list", version_code = 10 })
    assert.equal("5", l.actions[1].id)
    assert.same({ versionCode = "10" }, H.shape(calls[1]).query)
    call("recovery", { action = "create", targeting = { versionList = { versionCodes = { "10" } } } })
    assert.is_true(H.shape(calls[2]).body.remoteInAppUpdate.isRemoteInAppUpdateRequested)
    local update = { allUsers = { isAllUsersRequested = true } }
    local _, unsure = call("recovery", { action = "add_targeting", recovery_id = "6", targeting_update = update })
    assert.truthy(unsure:find("needs confirm=true", 1, true))
    call("recovery", { action = "add_targeting", recovery_id = "6", targeting_update = update, confirm = true })
    assert.equal("POST applications/com.example.app/appRecoveries/6:addTargeting", where(calls[3]))
    local _, err = call("recovery", { action = "deploy", recovery_id = "6" })
    assert.truthy(err:find("needs confirm=true", 1, true))
    call("recovery", { action = "deploy", recovery_id = "6", confirm = true })
    call("recovery", { action = "cancel", recovery_id = "6", confirm = true })
    assert.equal("POST applications/com.example.app/appRecoveries/6:cancel", where(calls[5]))
    local _, bad = call("recovery", { action = "cancel", recovery_id = "6/../x", confirm = true })
    assert.equal("recovery_id must be the numeric id from recovery list", bad)
  end)
end)
