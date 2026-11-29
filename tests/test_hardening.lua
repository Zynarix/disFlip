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

----------------------------------------------------------------------
-- Discord limits, path validation, splitMessage
----------------------------------------------------------------------

test("validatePayload reports every broken limit", function()
    local d = T.fresh()
    eq(d.validatePayload("short"), {})
    eq(d.validatePayload({ content = string.rep("a", 2000) }), {})
    eq(#d.validatePayload({ content = string.rep("a", 2001) }), 1)
    local many = {}
    for i = 1, 11 do many[i] = { title = "t" } end
    T.contains(d.validatePayload({ embeds = many })[1], "at most 10 embeds")
    T.contains(d.validatePayload({ embeds = { { title = string.rep("x", 257) } } })[1], "title")
    T.contains(d.validatePayload({ embeds = { { description = string.rep("x", 4097) } } })[1], "description")
    local fields = {}
    for i = 1, 26 do fields[i] = { name = "n", value = "v" } end
    T.contains(d.validatePayload({ embeds = { { fields = fields } } })[1], "26 fields")
    T.contains(d.validatePayload({ embeds = { { fields = { { name = "n", value = string.rep("v", 1025) } } } } })[1], "too long")
    -- 4 x 2000 characters over several embeds exceed 6000 in total
    local big = {}
    for i = 1, 4 do big[i] = { description = string.rep("é", 2000) } end
    T.contains(d.validatePayload({ embeds = big })[1], "6000")
    local rows = {}
    for i = 1, 6 do rows[i] = { type = 1, components = {} } end
    T.contains(d.validatePayload({ components = rows })[1], "at most 5 top level")
    eq(#d.validatePayload({ components = rows, flags = 32768 }), 0, "components v2 allow 40")
    T.contains(d.validatePayload({ components = { { type = 1, components = { 1, 2, 3, 4, 5, 6 } } } })[1], "limit is 5")
    T.contains(d.validatePayload({ sticker_ids = { 1, 2, 3, 4 } })[1], "stickers")
    T.contains(d.validatePayload({ username = string.rep("u", 81) })[1], "username")
    eq(d.validatePayload(nil), {})
end)

test("limit characters are counted as characters, not bytes", function()
    local d = T.fresh()
    eq(d.validatePayload({ content = string.rep("é", 2000) }), {}) -- 4000 bytes
    eq(#d.validatePayload({ content = string.rep("é", 2001) }), 1)
end)

test("limitMode warn prints once and still sends", function()
    local d = T.fresh()
    mock.autoReply(200, {})
    local long = string.rep("a", 2500)
    d.sendMessage("T", "1", long)
    d.sendMessage("T", "1", long)
    eq(#T.lastBody().content, 2500)
    local n = 0
    for _, line in ipairs(mock.printed) do if line:find("breaks a Discord limit", 1, true) then n = n + 1 end end
    eq(n, 1, "the same problem is reported once")
end)

test("limitMode truncate cuts content and embed texts", function()
    local d = T.fresh()
    mock.autoReply(200, {})
    d.limitMode = "truncate"
    d.sendMessageEx("T", "1", { content = string.rep("é", 2100), embeds = { { title = string.rep("t", 300) } } })
    eq(#T.lastBody().content, 4000) -- 2000 characters, 2 bytes each
    eq(#T.lastBody().embeds[1].title, 256)
end)

test("limitMode error raises, off skips the check", function()
    local d = T.fresh()
    mock.autoReply(200, {})
    d.limitMode = "error"
    T.throws(function() d.sendMessageEx("T", "1", string.rep("a", 2001)) end, "Discord limit")
    eq(mock.http.count(), 0)
    d.limitMode = "off"
    d.sendMessageEx("T", "1", string.rep("a", 2001))
    eq(mock.http.count(), 1)
end)

test("REST paths reject missing and malformed ids", function()
    local d = T.fresh()
    mock.autoReply(200, {})
    T.throws(function() d.getMessage("T", nil, "1") end, "missing id")
    T.throws(function() d.getMessage("T", "1", "") end, "missing id")
    T.throws(function() d.getChannel("T", "1/../2") end, "invalid id")
    T.throws(function() d.getChannel("T", "1?x=2") end, "invalid id")
    T.throws(function() d.sendMessage("T", nil, "hi") end, "missing id")
    T.throws(function() d.deleteChannel("T", nil) end, "missing id")
    eq(mock.http.count(), 0)
    d.getChannel("T", 123) -- a number is still accepted
    eq(mock.http.last().url, "https://discord.com/api/v10/channels/123")
    d.addRole("T", "1", "2", "3")
    d.getMember("T", "1", "@me")
    ok(mock.http.last().url:find("/members/@me", 1, true))
end)

test("splitMessage splits at line breaks, spaces and never inside a character", function()
    local d = T.fresh()
    eq(d.splitMessage("short"), { "short" })
    eq(d.splitMessage(""), { "" })
    eq(d.splitMessage("aaaa\nbbbb\ncccc", 9), { "aaaa\nbbbb", "cccc" })
    eq(d.splitMessage("one two three four", 9), { "one two", "three", "four" })
    eq(d.splitMessage("abcdefghij", 4), { "abcd", "efgh", "ij" })
    local parts = d.splitMessage(string.rep("é", 25), 10)
    eq(#parts, 3)
    for _, p in ipairs(parts) do ok(#p % 2 == 0, "no half characters") end
    for _, p in ipairs(d.splitMessage(string.rep("word ", 1000))) do ok(#p <= 2000) end
    T.throws(function() d.splitMessage("x", 0) end, "limit must be")
end)
