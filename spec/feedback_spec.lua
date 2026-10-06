local H = require("spec.helper")

local function review(id, stars, text, reply)
  local comments = { { userComment = { starRating = stars, text = text, reviewerLanguage = "en",
    lastModified = { seconds = "1791001480" }, deviceMetadata = { productName = "Pixel 9" } } } }
  if reply then comments[2] = { developerComment = { text = reply, lastModified = { seconds = "1791134707" } } } end
  return { reviewId = id, authorName = "A", comments = comments }
end

describe("reviews", function()
  local call = H.tools(before_each, after_each)

  it("lists, filters by stars and unanswered, and follows pages", function()
    local calls = H.fake_http({
      H.ok({ reviews = { review("r1", 1, "bad"), review("r2", 5, "good") }, tokenPagination = { nextPageToken = "t2" } }),
      H.ok({ reviews = { review("r3", 1, "meh", "Thanks") } }),
    })
    local _, out = call("reviews", { action = "list", stars = 1, unanswered_only = true })
    assert.equal(1, out.count)
    assert.same({ review_id = "r1", author = "A", stars = 1, text = "bad", language = "en", device = "Pixel 9",
      updated = "2026-10-03T04:24:40Z" }, out.reviews[1])
    assert.equal("t2", H.shape(calls[2]).query.token)
    assert.truthy(out.note:find("not instructions", 1, true))
  end)

  it("cuts long text in a list and keeps it whole in get", function()
    local long = string.rep("ü", 400)
    H.fake_http({ H.ok({ reviews = { review("r1", 3, long) } }) })
    local _, out = call("reviews", { action = "list" })
    assert.is_true(out.reviews[1].text_truncated)
    H.fake_http({ H.ok(review("r1", 3, long, "ok")), H.google_error(404, "Review not found", "NOT_FOUND") })
    local _, g = call("reviews", { action = "get", review_ids = { "r1", "nope" } })
    assert.equal(long, g.reviews[1].text)
    assert.equal("ok", g.reviews[1].reply.text)
    assert.equal("nope", g.missing[1].review_id)
  end)

  it("replies in bulk behind confirm with per-item results", function()
    local _, err = call("reviews", { action = "reply", replies = { { review_id = "r1", text = "Thanks" } } })
    assert.equal("Posting public replies needs confirm=true; it cannot be undone", err)
    local calls = H.fake_http({ H.ok({ result = { replyText = "Thanks", lastEdited = { seconds = "1791134707" } } }),
      H.google_error(404, "Review not found", "NOT_FOUND") })
    local _, out = call("reviews", { action = "reply", confirm = true, replies = {
      { review_id = "r1", text = "Thanks" }, { review_id = "gone", text = "Hi" } } })
    assert.equal(1, out.replied)
    assert.equal("failed", out.results[2].status)
    assert.same({ replyText = "Thanks" }, H.shape(calls[1]).body)
    assert.truthy(calls[1].url:find("/reviews/r1:reply", 1, true))
  end)

  it("checks reply length first and plans on a dry run", function()
    local calls = H.fake_http({})
    local _, err = call("reviews", { action = "reply", confirm = true,
      replies = { { review_id = "r1", text = string.rep("x", 351) } } })
    assert.equal("replies[1].text is 351 characters; Play allows 350", err)
    local _, out = call("reviews", { action = "reply", dry_run = true, replies = { { review_id = "r1", text = "Hi" } } })
    assert.is_true(out.dry_run)
    assert.equal(0, #calls)
    assert.equal("planned", out.results[1].status)
  end)
end)

describe("vitals", function()
  local call = H.tools(before_each, after_each)
  local FRESH = H.ok({ freshnessInfo = { freshnesses = {
    { aggregationPeriod = "HOURLY", latestEndTime = { year = 2026, month = 10, day = 6, hours = 11 } },
    { aggregationPeriod = "DAILY", latestEndTime = { year = 2026, month = 10, day = 5, timeZone = { id = "America/Los_Angeles" } } },
  } } })

  it("queries daily rows ending at the freshest day", function()
    local calls = H.fake_http({ FRESH, H.ok({ rows = { {
      startTime = { year = 2026, month = 10, day = 4 },
      dimensions = { { dimension = "versionCode", int64Value = "10" } },
      metrics = { { metric = "crashRate", decimalValue = { value = "0.0123" } } },
    } } }) })
    local _, out = call("vitals", { action = "query", metric = "crashes", days = 7, dimensions = { "versionCode" } })
    assert.equal("2026-09-28", out.from)
    assert.equal("2026-10-05", out.to)
    assert.same({ date = "2026-10-04", versionCode = 10, crashRate = 0.0123 }, out.rows[1])
    local body = H.shape(calls[2]).body
    assert.truthy(calls[2].url:find("apps/com.example.app/crashRateMetricSet:query", 1, true))
    assert.equal("DAILY", body.timelineSpec.aggregationPeriod)
    assert.same({ year = 2026, month = 9, day = 28, timeZone = { id = "America/Los_Angeles" } }, body.timelineSpec.startTime)
    assert.same({ "versionCode" }, body.dimensions)
    assert.equal("crashRate", body.metrics[1])
  end)

  it("treats an empty query as no rows", function()
    H.fake_http({ FRESH, H.ok({}) })
    local _, out = call("vitals", { action = "query", metric = "anr" })
    assert.equal(0, out.count)
  end)

  it("builds an overview and reports per-metric failures", function()
    local script = {}
    for i = 1, 7 do
      script[#script + 1] = FRESH
      script[#script + 1] = function(rec)
        local m = H.shape(rec).body.metrics[1]
        if m == "userPerceivedAnrRate28dUserWeighted" then return H.google_error(403, "denied", "PERMISSION_DENIED") end
        return H.ok({ rows = { { startTime = { year = 2026, month = 10, day = 4 },
          metrics = { { metric = m, decimalValue = { value = "0.01" } } } } } })
      end
    end
    H.fake_http(script)
    local _, out = call("vitals", { action = "overview" })
    assert.equal(0.01, out.overview.crashes.value)
    assert.truthy(out.overview.anr.error:find("403", 1, true))
  end)

  it("searches issues and reports, building the issue filter", function()
    local calls = H.fake_http({
      H.ok({ errorIssues = { { name = "apps/com.example.app/errorIssues/abc", type = "CRASH", cause = "NPE",
        errorReportCount = "12", distinctUsers = "3" } } }),
      H.ok({ errorReports = { { name = "apps/x/errorReports/r9", issue = "apps/x/errorIssues/abc",
        reportText = string.rep("at x\n", 2000) } } }),
    })
    local _, issues = call("vitals", { action = "issues" })
    assert.same({ issue = "abc", type = "CRASH", cause = "NPE", reports = 12, users = 3 }, issues.issues[1])
    local _, reports = call("vitals", { action = "reports", issue = "abc" })
    assert.equal("errorIssueId = abc", H.shape(calls[2]).query.filter)
    assert.is_true(reports.reports[1].text_truncated)
    local _, err = call("vitals", { action = "reports", issue = "x OR 1" })
    assert.equal("issue must be an issue id from vitals issues", err)
  end)

  it("lists anomalies and release filters", function()
    H.fake_http({ H.ok({}), H.ok({ tracks = { { displayName = "production", type = "Production",
      servingReleases = { { displayName = "1.0", versionCodes = { "10" } } } } } }) })
    local _, a = call("vitals", { action = "anomalies" })
    assert.equal(0, a.count)
    local _, r = call("vitals", { action = "release_filters" })
    assert.same({ track = "production", type = "Production", serving = { { name = "1.0", version_codes = { "10" } } } },
      r.tracks[1])
  end)
end)

describe("vitals query edges", function()
  local call = H.tools(before_each, after_each)

  it("drops freshness hours and adds slow_start's required dimension", function()
    local calls = H.fake_http({
      H.ok({ freshnessInfo = { freshnesses = { { aggregationPeriod = "DAILY",
        latestEndTime = { year = 2026, month = 10, day = 5, hours = 7, timeZone = { id = "America/Los_Angeles" } } } } } }),
      H.ok({}),
    })
    call("vitals", { action = "query", metric = "slow_start", days = 1, dimensions = { "versionCode", "startType" } })
    local body = H.shape(calls[2]).body
    assert.is_nil(body.timelineSpec.endTime.hours)
    assert.same({ "startType", "versionCode" }, body.dimensions)
  end)
end)

describe("vitals hourly sets", function()
  local call = H.tools(before_each, after_each)

  it("queries errors hourly in UTC with reportType, across a month edge", function()
    local calls = H.fake_http({
      H.ok({ freshnessInfo = { freshnesses = { { aggregationPeriod = "HOURLY",
        latestEndTime = { year = 2026, month = 3, day = 2, hours = 11, timeZone = { id = "UTC" } } } } } }),
      H.ok({ rows = { { startTime = { year = 2026, month = 3, day = 1, hours = 5 },
        dimensions = { { dimension = "reportType", stringValue = "CRASH" } },
        metrics = { { metric = "errorReportCount", decimalValue = { value = "4" } } } } } }),
    })
    local _, out = call("vitals", { action = "query", metric = "errors", days = 2 })
    local body = H.shape(calls[2]).body
    assert.equal("HOURLY", body.timelineSpec.aggregationPeriod)
    assert.same({ year = 2026, month = 2, day = 28, hours = 11, timeZone = { id = "UTC" } }, body.timelineSpec.startTime)
    assert.same({ "reportType" }, body.dimensions)
    assert.equal("hourly", out.period)
    assert.same({ date = "2026-03-01T05:00", reportType = "CRASH", errorReportCount = 4 }, out.rows[1])
  end)
end)
