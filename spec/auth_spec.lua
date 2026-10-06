local H = require("spec.helper")
local json = require("dkjson")
local auth = require("playconsolemcp.auth")
local http = require("playconsolemcp.http")

-- a throwaway key generated per run; no key material lives in the repo
local function keyfile(over)
  local pkey = require("openssl.pkey")
  local key = pkey.new{ type = "RSA", bits = 2048 }
  local sa = { type = "service_account", client_email = "bot@proj.iam.gserviceaccount.com",
    private_key = key:toPEM("private"), token_uri = "https://oauth2.googleapis.com/token", project_id = "proj" }
  for k, v in pairs(over or {}) do sa[k] = v end
  return H.tmpfile(json.encode(sa)), key
end

local function b64decode(s)
  local B = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_"
  local bits = {}
  for c in s:gmatch(".") do
    local v = B:find(c, 1, true) - 1
    for i = 5, 0, -1 do bits[#bits + 1] = (v >> i) & 1 end
  end
  local out = {}
  for i = 1, #bits - 7, 8 do
    local n = 0
    for j = 0, 7 do n = n * 2 + bits[i + j] end
    out[#out + 1] = string.char(n)
  end
  return table.concat(out)
end

describe("auth", function()
  local real_request, real_now
  before_each(function()
    real_request, real_now = http.request, auth.NOW
    auth.NOW = function() return 1000 end
    auth.forget()
  end)
  after_each(function()
    http.request, auth.NOW = real_request, real_now
  end)

  it("encodes base64url without padding", function()
    assert.equal("", auth.base64url(""))
    assert.equal("Zg", auth.base64url("f"))
    assert.equal("Zm8", auth.base64url("fo"))
    assert.equal("Zm9v", auth.base64url("foo"))
    assert.equal("-_8", auth.base64url("\251\255"))
  end)

  it("mints a JWT the key verifies and trades it for a token", function()
    local path, key = keyfile()
    local calls = H.fake_http({ H.ok({ access_token = "ya29.x", expires_in = 3599 }) })
    assert.equal("ya29.x", auth.token({ credentials = path }))
    assert.equal("https://oauth2.googleapis.com/token", calls[1].url)
    local form = http.decode_query(calls[1].body)
    assert.equal("urn:ietf:params:oauth:grant-type:jwt-bearer", form.grant_type)
    local h, c, sig = form.assertion:match("^([^.]+)%.([^.]+)%.([^.]+)$")
    assert.same({ alg = "RS256", typ = "JWT" }, json.decode(b64decode(h)))
    local claims = json.decode(b64decode(c))
    assert.equal("bot@proj.iam.gserviceaccount.com", claims.iss)
    assert.equal("https://oauth2.googleapis.com/token", claims.aud)
    assert.equal(1000, claims.iat)
    assert.equal(4600, claims.exp)
    assert.truthy(claims.scope:find("androidpublisher", 1, true))
    assert.truthy(claims.scope:find("playdeveloperreporting", 1, true))
    local d = require("openssl.digest").new("sha256")
    d:update(h .. "." .. c)
    assert.is_true(key:verify(b64decode(sig), d))
    os.remove(path)
  end)

  it("reuses a cached token until 60s before expiry", function()
    local path = keyfile()
    H.fake_http({ H.ok({ access_token = "a", expires_in = 100 }), H.ok({ access_token = "b", expires_in = 100 }) })
    assert.equal("a", auth.token({ credentials = path }))
    auth.NOW = function() return 1039 end
    assert.equal("a", auth.token({ credentials = path }))
    auth.NOW = function() return 1041 end
    assert.equal("b", auth.token({ credentials = path }))
    os.remove(path)
  end)

  it("surfaces a rejected exchange with Google's reason", function()
    local path = keyfile()
    H.fake_http({ { status = 400, body = json.encode({ error = "invalid_grant", error_description = "Invalid JWT Signature." }) } })
    assert.has_error(function() auth.token({ credentials = path }) end,
      "Token request rejected (HTTP 400): Invalid JWT Signature.")
    os.remove(path)
  end)

  it("names the file and the problem, never the contents", function()
    assert.has_error(function() auth.token({}) end,
      "No service-account credentials: set credentials in the profile, or PLAYCONSOLE_CREDENTIALS")
    local user = H.tmpfile(json.encode({ type = "authorized_user", private_key = "SECRET" }))
    local ok, err = pcall(auth.load, user)
    assert.is_false(ok)
    assert.truthy(err:find("not a service-account key", 1, true))
    assert.is_nil(err:find("SECRET", 1, true))
    os.remove(user)
    local bad = keyfile({ token_uri = "https://evil.example/token" })
    assert.has_error(function() auth.load(bad) end, ("Credentials %s name an unexpected token_uri"):format(bad))
    os.remove(bad)
  end)

  it("reports a key that does not load without echoing it", function()
    local path = keyfile({ private_key = "-----BEGIN PRIVATE KEY-----\nnope\n-----END PRIVATE KEY-----\n" })
    H.fake_http({})
    assert.has_error(function() auth.token({ credentials = path }) end,
      "The service-account private_key could not be loaded")
    os.remove(path)
  end)
end)
