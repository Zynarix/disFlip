local T = ...
local test, eq, ok = T.test, T.eq, T.ok
local mock = T.mock

T.suite("hardening")

local BASE = "https://discord.com/api/v10"

test("request validates its arguments with clear errors", function()
    local d = T.fresh()
    mock.autoReply(200, {})
    T.throws(function() d.request("T", nil) end, "opts must be a table")
    T.throws(function() d.request("T", { path = "channels/1" }) end, "starting with '/'")
    T.throws(function() d.request("T", {}) end, "opts.path")
    T.throws(function() d.request(nil, { path = "/x" }) end, "token")
    T.throws(function() d.request("  ", { path = "/x" }) end, "token")
    T.throws(function() d.request("T", { path = "/x" }, "nope") end, "callback must be a function")
    -- webhooks and interactions need no token
    d.request(nil, { path = "/webhooks/1/abc", noAuth = true })
    eq(mock.http.count(), 1)
end)

test("audit log reason is cut to 512 characters and url-encoded", function()
    local d = T.fresh()
    mock.autoReply(204)
    d.kickMember("T", "1", "2", string.rep("a", 600))
    eq(#mock.http.last().h["x-audit-log-reason"], 512)
    d.kickMember("T", "1", "2", "ü rule")
    eq(mock.http.last().h["x-audit-log-reason"], d.urlEncode("ü rule"))
end)

test("a full queue fails new requests instead of growing", function()
    local d = T.fresh()
    d.maxQueueSize = 2
    mock.http.handler = function() return nil end -- never answers: the first request stays in flight
    local results = {}
    for i = 1, 5 do
        d.request("T", { path = "/channels/1/messages", method = "POST", body = {} }, function(success, data, status)
            results[i] = { success, data.error, status }
        end)
    end
    eq(d.queueSize(), 2)
    eq(results[4], { false, "queue_full", 0 })
    eq(results[5], { false, "queue_full", 0 })
    eq(results[3], nil, "requests that fit are still waiting")
end)

test("a dropped request without callback is reported", function()
    local d = T.fresh()
    d.maxQueueSize = 0
    d.request("T", { path = "/channels/1/messages" })
    ok(mock.printed[#mock.printed]:find("queue is full", 1, true))
end)

test("cancelQueued fails the waiting requests of one token only", function()
    local d = T.fresh()
    mock.http.handler = function() return nil end
    local a, b = {}, {}
    for i = 1, 3 do d.request("TOKEN_A", { path = "/channels/1/messages" }, function(s, data) a[#a + 1] = data.error end) end
    for i = 1, 3 do d.request("TOKEN_B", { path = "/channels/1/messages" }, function(s, data) b[#b + 1] = data.error end) end
    eq(d.queueSize(), 4) -- one in flight per token
    eq(d.cancelQueued("TOKEN_A"), 2)
    eq(a, { "cancelled", "cancelled" })
    eq(#b, 0)
    eq(d.queueSize(), 2)
end)

test("errors in callbacks carry a traceback and reach disFlip.onError", function()
    local d = T.fresh()
    mock.autoReply(200, {})
    local seenErr, seenLabel
    d.onError = function(err, label) seenErr, seenLabel = err, label end
    d.request("T", { path = "/x" }, function() error("kaboom") end)
    eq(#mock.errors, 1)
    T.contains(mock.errors[1], "kaboom")
    T.contains(mock.errors[1], "stack traceback")
    T.contains(seenErr, "kaboom")
    eq(seenLabel, "callback")
    mock.errors = {}
end)

test("an error inside disFlip.onError is ignored", function()
    local d = T.fresh()
    mock.autoReply(200, {})
    d.onError = function() error("handler broke") end
    d.request("T", { path = "/x" }, function() error("first") end)
    eq(#mock.errors, 1)
    mock.errors = {}
end)
