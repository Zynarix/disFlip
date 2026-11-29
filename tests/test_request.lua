local T = ...
local test, eq, ok, near = T.test, T.eq, T.ok, T.near
local mock = T.mock

T.suite("request")

local function limitHeaders(bucket, limit, remaining, after)
    return {
        ["X-RateLimit-Bucket"] = bucket,
        ["X-RateLimit-Limit"] = tostring(limit),
        ["X-RateLimit-Remaining"] = tostring(remaining),
        ["X-RateLimit-Reset-After"] = tostring(after),
    }
end

test("adds Bot auth header, user agent and json body", function()
    local d = T.fresh()
    mock.autoReply(200, { id = "1" })
    local got
    d.request("TOKEN", { method = "POST", path = "/channels/5/messages", body = { content = "hi" } }, function(s, data, status)
        got = { s, data, status }
    end)
    local r = mock.http.last()
    eq(r.h["authorization"], "Bot TOKEN")
    eq(r.h["user-agent"], d.userAgent)
    eq(r.type, "application/json")
    eq(r.url, "https://discord.com/api/v10/channels/5/messages")
    eq(r.json, { content = "hi" })
    eq(got, { true, { id = "1" }, 200 })
end)

test("a token that already has the Bot prefix is not doubled", function()
    local d = T.fresh()
    mock.autoReply(200, {})
    d.request("Bot ABC", { path = "/users/@me" })
    eq(mock.http.last().h["authorization"], "Bot ABC")
end)

test("noAuth skips the Authorization header", function()
    local d = T.fresh()
    mock.autoReply(200, {})
    d.request(nil, { path = "/webhooks/1/tok", noAuth = true })
    eq(mock.http.last().h["authorization"], nil)
end)

test("audit log reason is url-encoded into a header", function()
    local d = T.fresh()
    mock.autoReply(204, nil)
    d.request("T", { method = "DELETE", path = "/channels/1", reason = "spam bot" })
    eq(mock.http.last().h["x-audit-log-reason"], "spam%20bot")
end)

test("204 with empty body gives success and an empty table", function()
    local d = T.fresh()
    mock.http.handler = function() return { code = 204, body = "" } end
    local got
    d.request("T", { method = "DELETE", path = "/channels/1" }, function(s, data, status) got = { s, data, status } end)
    eq(got, { true, {}, 204 })
end)

test("4xx gives success=false with the parsed error body", function()
    local d = T.fresh()
    mock.autoReply(403, { code = 50013, message = "Missing Permissions" })
    local got
    d.request("T", { path = "/guilds/1" }, function(s, data, status) got = { s, data, status } end)
    eq(got[1], false)
    eq(got[2].code, 50013)
    eq(got[3], 403)
end)

test("transport failure is reported with status 0", function()
    local d = T.fresh()
    mock.http.handler = function() return { fail = "unsuccessful", ext = "dns error" } end
    local got
    d.request("T", { path = "/users/@me" }, function(s, data, status) got = { s, data, status } end)
    eq(got[1], false)
    eq(got[2].error, "dns error")
    eq(got[3], 0)
end)

test("transport failure without callback is printed, not thrown", function()
    local d = T.fresh()
    mock.http.handler = function() return { fail = "unsuccessful", ext = "boom" } end
    d.request("T", { path = "/users/@me" })
    ok(mock.printed[#mock.printed]:find("boom", 1, true))
end)

test("an error inside a user callback does not break the library", function()
    local d = T.fresh()
    mock.autoReply(200, {})
    d.request("T", { path = "/channels/1" }, function() error("user bug") end)
    -- ErrorNoHalt is mocked and records it
    eq(#mock.errors, 1)
    mock.errors = {}
    local called
    d.request("T", { path = "/channels/1" }, function() called = true end)
    ok(called)
end)

test("429 waits Retry-After and then retries", function()
    local d = T.fresh()
    local n = 0
    mock.http.handler = function()
        n = n + 1
        if n == 1 then
            return { code = 429, body = { message = "slow", retry_after = 2.5, global = false }, headers = { ["Retry-After"] = "3" } }
        end
        return { code = 200, body = { ok = true } }
    end
    local got
    d.request("T", { path = "/channels/9/messages", method = "POST", body = { content = "x" } }, function(s, data, st) got = { s, data, st } end)
    eq(n, 1)
    eq(got, nil, "callback must wait for the retry")
    mock.advance(2.9)
    eq(n, 1, "must not retry before Retry-After")
    mock.advance(0.5)
    eq(n, 2)
    eq(got, { true, { ok = true }, 200 })
    eq(mock.http.log[1].json, mock.http.log[2].json)
end)

test("429 gives up after maxRetries and reports the 429", function()
    local d = T.fresh()
    d.maxRetries = 2
    mock.http.handler = function() return { code = 429, body = { retry_after = 0.1 }, headers = { ["retry-after"] = "0.1" } } end
    local got
    d.request("T", { path = "/channels/9" }, function(s, data, st) got = { s, st } end)
    mock.advance(5)
    eq(mock.http.count(), 3)
    eq(got, { false, 429 })
end)

test("global 429 blocks requests to other routes too", function()
    local d = T.fresh()
    local first = true
    mock.http.handler = function()
        if first then
            first = false
            return { code = 429, body = { retry_after = 4, global = true }, headers = { ["Retry-After"] = "4", ["X-RateLimit-Global"] = "true" } }
        end
        return { code = 200, body = {} }
    end
    d.request("T", { path = "/channels/1/messages" })
    local other
    d.request("T", { path = "/guilds/2/roles" }, function() other = mock.clock end)
    eq(other, nil)
    mock.advance(3)
    eq(other, nil, "other route still blocked by global limit")
    mock.advance(1.5)
    ok(other, "other route sent after global limit expired")
end)

test("remaining=0 holds the next requests in the queue until reset, in order", function()
    local d = T.fresh()
    mock.http.handler = function()
        return { code = 200, body = {}, headers = limitHeaders("abc", 1, 0, 2) }
    end
    local sent = {}
    for i = 1, 3 do
        d.request("T", { method = "POST", path = "/channels/7/messages", body = { content = tostring(i) } }, function() sent[#sent + 1] = i end)
    end
    eq(#sent, 1)
    eq(d.queueSize(), 2)
    mock.advance(1)
    eq(#sent, 1)
    mock.advance(1.2)
    eq(#sent, 2)
    mock.advance(2.1)
    eq(#sent, 3)
    eq(d.queueSize(), 0)
    eq(mock.http.log[1].json.content, "1")
    eq(mock.http.log[2].json.content, "2")
    eq(mock.http.log[3].json.content, "3")
end)

test("different channels have independent buckets", function()
    local d = T.fresh()
    mock.http.handler = function()
        return { code = 200, body = {}, headers = limitHeaders("abc", 1, 0, 5) }
    end
    local a, b
    d.request("T", { method = "POST", path = "/channels/1/messages", body = { content = "a" } }, function() a = true end)
    d.request("T", { method = "POST", path = "/channels/2/messages", body = { content = "b" } }, function() b = true end)
    ok(a and b, "channel 2 must not wait for channel 1")
    d.request("T", { method = "POST", path = "/channels/1/messages", body = { content = "c" } })
    eq(d.queueSize(), 1)
end)

test("an unknown bucket sends one request, the rest wait for its headers", function()
    local d = T.fresh()
    local pending = {}
    mock.http.handler = function(req) pending[#pending + 1] = req end
    for i = 1, 3 do d.request("T", { method = "POST", path = "/channels/3/messages", body = { content = tostring(i) } }) end
    eq(mock.http.count(), 1)
    mock.http.complete(pending[1], 200, {}, limitHeaders("b", 5, 4, 5))
    mock.advance(0.05)
    eq(mock.http.count(), 3, "after the limits are known the rest is sent")
end)

test("global limiter spreads a burst over seconds", function()
    local d = T.fresh()
    mock.autoReply(200, {})
    -- distinct major ids => distinct buckets, so only the global limiter slows them
    for i = 1, 100 do
        d.request("T", { path = "/channels/" .. i })
    end
    ok(mock.http.count() <= 50, "at most 50 requests in the first second, got " .. mock.http.count())
    mock.advance(1.5)
    ok(mock.http.count() > 50)
    mock.advance(5)
    eq(mock.http.count(), 100)
end)

test("query table is appended to the url", function()
    local d = T.fresh()
    mock.autoReply(200, {})
    d.request("T", { path = "/guilds/1/members", query = { limit = 1000, after = "5" } })
    eq(mock.http.last().url, "https://discord.com/api/v10/guilds/1/members?after=5&limit=1000")
end)

test("blocking is passed to reqwest only for requests sent immediately", function()
    local d = T.fresh()
    mock.autoReply(200, {})
    d.request("T", { path = "/users/@me", blocking = true })
    eq(mock.http.last().blocking, true)
    d.request("T", { path = "/users/@me" })
    ok(not mock.http.last().blocking)
end)

----------------------------------------------------------------------
-- legacy functions on top of the request layer
----------------------------------------------------------------------

test("legacy auth keeps (success, data) and gains status", function()
    local d = T.fresh()
    mock.autoReply(200, { id = "1", username = "bot" })
    local res
    d.auth("T", function(s, data, st) res = { s, data.username, st } end)
    eq(res, { true, "bot", 200 })
    eq(mock.http.last().url, "https://discord.com/api/v10/users/@me")
end)

test("legacy auth failure fills data.error", function()
    local d = T.fresh()
    mock.autoReply(401, { message = "401: Unauthorized", code = 0 })
    local res
    d.auth("T", function(s, data) res = { s, data.error } end)
    eq(res[1], false)
    ok(res[2])
end)

test("legacy sendMessage with and without callback", function()
    local d = T.fresh()
    mock.autoReply(200, { id = "9" })
    d.sendMessage("T", "123", "hello", d.formatEmbed("t", "d", 1, "f"))
    local r = mock.http.last()
    eq(r.method, "POST")
    eq(r.url, "https://discord.com/api/v10/channels/123/messages")
    eq(r.json.content, "hello")
    eq(#r.json.embeds, 1)
    eq(r.json.embeds[1].title, "t")
    local res
    d.sendMessage("T", "123", "x", nil, function(s, data, st) res = { s, data.id, st } end)
    eq(res, { true, "9", 200 })
end)

test("sendMessage is quiet on success and loud only if nobody can be told", function()
    local d = T.fresh()
    mock.autoReply(200, {})
    d.sendMessage("T", "1", "x")
    eq(#mock.printed, 0, "silent by default")
    mock.autoReply(403, { message = "Missing Access" })
    d.sendMessage("T", "1", "x")
    ok(#mock.printed >= 1, "failure with no callback is printed")
    mock.printed = {}
    d.sendMessage("T", "1", "x", nil, function() end)
    eq(#mock.printed, 0, "failure with a callback is left to the callback")
end)

test("debug=true logs requests", function()
    local d = T.fresh()
    mock.autoReply(200, {})
    d.debug = true
    d.sendMessage("T", "1", "x")
    ok(#mock.printed >= 1)
end)

test("createChannel without category sends no parent_id (no 'nil' string)", function()
    local d = T.fresh()
    mock.autoReply(200, {})
    d.createChannel("T", "55", "general", nil, nil)
    local b = T.lastBody()
    eq(b.name, "general")
    eq(b.type, 0)
    eq(b.parent_id, nil)
    eq(mock.http.last().url, "https://discord.com/api/v10/guilds/55/channels")
    d.createChannel("T", "55", "general", "777", { { id = "1", type = 0, allow = "1024" } })
    eq(T.lastBody().parent_id, "777")
    eq(T.lastBody().permission_overwrites[1].id, "1")
end)

test("deleteChannel", function()
    local d = T.fresh()
    mock.autoReply(200, {})
    local res
    d.deleteChannel("T", "9", function(s) res = s end)
    eq(mock.http.last().method, "DELETE")
    eq(mock.http.last().url, "https://discord.com/api/v10/channels/9")
    eq(res, true)
end)

test("msgRead returns messages and calls the legacy callback with the list", function()
    local d = T.fresh()
    mock.autoReply(200, { { id = "1", content = "a" }, { id = "2", content = "b" } })
    local cb
    local ret = d.msgRead("T", "42", function(msgs) cb = msgs end)
    eq(#ret, 2)
    eq(#cb, 2)
    eq(mock.http.last().url, "https://discord.com/api/v10/channels/42/messages?limit=50")
end)

test("getGuildMembers: pagination with ?after= and 1000 per page", function()
    local d = T.fresh()
    local function page(from, to)
        local out = {}
        for i = from, to do
            out[#out + 1] = { user = { id = tostring(i), username = "u" .. i, discriminator = "0" }, roles = { "r1" } }
        end
        return out
    end
    mock.http.handler = function(req)
        if req.url:find("/roles", 1, true) then return { code = 200, body = { { id = "r1", name = "Admin" } } } end
        if req.url:find("after=1000", 1, true) then return { code = 200, body = page(1001, 1500) } end
        return { code = 200, body = page(1, 1000) }
    end
    local res
    d.getGuildMembers("T", "G", function(m) res = m end)
    ok(res, "callback called")
    local count = 0
    for _ in pairs(res) do count = count + 1 end
    eq(count, 1500)
    eq(mock.http.log[1].url, "https://discord.com/api/v10/guilds/G/members?limit=1000")
    eq(mock.http.log[2].url, "https://discord.com/api/v10/guilds/G/members?after=1000&limit=1000")
    eq(res["1"].roles, { "Admin" })
end)

test("getGuildMembers: discriminator 0 is not rendered as #0", function()
    local d = T.fresh()
    mock.http.handler = function(req)
        if req.url:find("/roles", 1, true) then return { code = 200, body = {} } end
        return { code = 200, body = {
            { user = { id = "1", username = "new", discriminator = "0" }, roles = {} },
            { user = { id = "2", username = "old", discriminator = "1234" }, roles = { "zz" } },
        } }
    end
    local res
    d.getGuildMembers("T", "G", function(m) res = m end)
    eq(res["1"].username, "new")
    eq(res["2"].username, "old#1234")
    eq(res["2"].roles, { "zz" }, "unknown role falls back to the id")
end)

test("listGuildMembers reports failure through the callback", function()
    local d = T.fresh()
    mock.autoReply(403, { message = "Missing Access" })
    local res
    d.listGuildMembers("T", "G", function(s, data, st) res = { s, st } end)
    eq(res, { false, 403 })
end)

test("awaitMsg polls with ?after= and fires once", function()
    local d = T.fresh()
    local calls = 0
    mock.http.handler = function(req)
        calls = calls + 1
        if req.url:find("after=", 1, true) then
            if calls >= 3 then return { code = 200, body = { { id = "11", content = "new" } } } end
            return { code = 200, body = {} }
        end
        return { code = 200, body = { { id = "10" } } }
    end
    local got, n = nil, 0
    local name = d.awaitMsg("T", "42", function(msgs) got = msgs; n = n + 1 end)
    ok(mock.timers[name], "poll timer exists")
    mock.advance(5)
    eq(n, 1)
    eq(got[1].content, "new")
    ok(not mock.timers[name], "timer removed after firing")
end)

test("snowflake helpers", function()
    local d = T.fresh()
    -- 175928847299117063 is the example id from the Discord docs: 2016-04-30 11:18:25.796 UTC
    near(d.snowflakeToTimestamp("175928847299117063"), 1462015105.796, 0.002)
    eq(d.compareSnowflakes("99", "100"), -1)
    eq(d.compareSnowflakes("100", "100"), 0)
    local sf = d.timestampToSnowflake(1462015105.796)
    near(d.snowflakeToTimestamp(sf), 1462015105.796, 0.002)
end)

----------------------------------------------------------------------
-- review fixes: user agent, apiBase, webhook buckets, per-token limits, blocking
----------------------------------------------------------------------

test("User-Agent follows Discord's DiscordBot ($url, $version) format", function()
    local d = T.fresh()
    mock.autoReply(200, {})
    d.request("T", { path = "/users/@me" })
    local ua = mock.http.last().h["user-agent"]
    ok(ua:match("^DiscordBot %(https?://[^,%s]+, [%d%.]+%)$"), "bad User-Agent: " .. ua)
end)

test("assigning disFlip.apiBase and disFlip.userAgent changes the requests", function()
    local d = T.fresh()
    mock.autoReply(200, {})
    d.apiBase = "http://localhost:1/api"
    d.userAgent = "DiscordBot (http://example.test, 9)"
    d.request("T", { path = "/x" })
    eq(mock.http.last().url, "http://localhost:1/api/x")
    eq(mock.http.last().h["user-agent"], "DiscordBot (http://example.test, 9)")
end)

test("webhook routes are bucketed per webhook id and token", function()
    local d = T.fresh()
    -- a 429 on the followups of interaction A must not hold back interaction B
    mock.http.handler = function(req)
        if req.url:find("/webhooks/APP/TOKA", 1, true) then
            return { code = 429, body = { retry_after = 5 }, headers = { ["Retry-After"] = "5" } }
        end
        return { code = 200, body = {} }
    end
    d.request(nil, { method = "POST", path = "/webhooks/APP/TOKA", noAuth = true, noGlobal = true, body = { content = "a" } })
    local b
    d.request(nil, { method = "POST", path = "/webhooks/APP/TOKB", noAuth = true, noGlobal = true, body = { content = "b" } }, function() b = true end)
    ok(b, "followup of another interaction is not delayed")
    -- same webhook + token still shares one bucket
    d.request(nil, { method = "POST", path = "/webhooks/APP/TOKA", noAuth = true, noGlobal = true, body = { content = "a2" } })
    eq(d.queueSize(), 2, "both TOKA requests wait for the 429")
end)

test("a global 429 of one token does not block another token", function()
    local d = T.fresh()
    mock.http.handler = function(req)
        if req.h["authorization"] == "Bot A" and not req.retried then
            req.retried = true
            return { code = 429, body = { retry_after = 4, global = true }, headers = { ["Retry-After"] = "4", ["X-RateLimit-Global"] = "true" } }
        end
        return { code = 200, body = {} }
    end
    d.request("A", { path = "/channels/1/messages" })
    local got
    d.request("B", { path = "/channels/1/messages" }, function() got = true end)
    ok(got, "bot B is not held back by bot A's global limit")
    local gotA
    d.request("A", { path = "/channels/2/messages" }, function() gotA = true end)
    eq(gotA, nil, "bot A still waits")
end)

test("the 45 requests per second limit is per token", function()
    local d = T.fresh()
    mock.autoReply(200, {})
    for i = 1, 45 do d.request("A", { path = "/channels/" .. i }) end
    local got
    d.request("B", { path = "/channels/1000" }, function() got = true end)
    ok(got, "bot B has its own budget")
    d.request("A", { path = "/channels/2000" })
    eq(d.queueSize(), 1, "bot A is over its budget")
end)

test("blocking requests are not queued behind our own limits", function()
    local d = T.fresh()
    mock.autoReply(200, { id = "BOT", username = "bot" })
    for i = 1, 45 do d.request("T", { path = "/channels/" .. i }) end
    local res
    d.auth("T", function(s, data) res = { s, data.id } end)
    eq(res, { true, "BOT" }, "auth answered synchronously")
    eq(mock.http.last().blocking, true)
end)

test("dsBot(token) works right after a burst of requests", function()
    local d = T.fresh()
    mock.autoReply(200, { id = "BOT", username = "bot" })
    for i = 1, 45 do d.request("T", { path = "/channels/" .. i }) end
    local bot = dsBot("T", "G")
    eq(bot.id, "BOT")
end)

test("dsBot(token) does not raise while the auth answer is merely delayed", function()
    local d = T.fresh()
    local n = 0
    mock.http.handler = function()
        n = n + 1
        if n == 1 then
            return { code = 429, body = { retry_after = 2, global = true }, headers = { ["Retry-After"] = "2", ["X-RateLimit-Global"] = "true" } }
        end
        return { code = 200, body = { id = "BOT", username = "bot" } }
    end
    local bot = dsBot("T", "G")
    eq(bot.id, nil)
    mock.advance(3)
    eq(bot.id, "BOT", "identity arrives after the retry")
end)

test("dsBot still raises when Discord rejects the token (also after a delay)", function()
    local d = T.fresh()
    mock.autoReply(401, { message = "401: Unauthorized" })
    T.throws(function() dsBot("BAD", "G") end, "can't auth")
end)

test("msgRead after a 429 fills the returned list when the answer arrives", function()
    local d = T.fresh()
    local n = 0
    mock.http.handler = function()
        n = n + 1
        if n == 1 then
            return { code = 429, body = { retry_after = 1 }, headers = { ["Retry-After"] = "1", ["X-RateLimit-Global"] = "true" } }
        end
        return { code = 200, body = { { id = "1" }, { id = "2" } } }
    end
    local cb
    local ret = d.msgRead("T", "42", function(m) cb = m end)
    eq(#ret, 0)
    mock.advance(2)
    eq(#ret, 2, "the very table that was returned is filled in")
    eq(cb, ret)
end)

test("awaitMsg reports a failing poll and stops on hopeless errors", function()
    local d = T.fresh()
    mock.autoReply(403, { message = "Missing Access", code = 50001 })
    local name = d.awaitMsg("T", "42", function() end)
    mock.advance(1.1)
    local found = false
    for _, line in ipairs(mock.printed) do if line:find("Await messages error: HTTP 403", 1, true) then found = true end end
    ok(found, "the error is printed")
    ok(not mock.timers[name], "polling stops on 403")
    local before = mock.http.count()
    mock.advance(10)
    eq(mock.http.count(), before, "no more requests")
end)

test("awaitMsg keeps polling after a transient failure", function()
    local d = T.fresh()
    mock.autoReply(500, {})
    local name = d.awaitMsg("T", "42", function() end)
    mock.advance(3)
    ok(mock.timers[name], "still polling on 500")
end)

test("listGuildMembers only blocks the first page", function()
    local d = T.fresh()
    local function page(from, to)
        local out = {}
        for i = from, to do out[#out + 1] = { user = { id = tostring(i), username = "u" }, roles = {} } end
        return out
    end
    mock.http.handler = function(req)
        if req.url:find("after=1000", 1, true) then return { code = 200, body = page(1001, 1005) } end
        return { code = 200, body = page(1, 1000) }
    end
    local res
    d.listGuildMembers("T", "G", { blocking = true }, function(s, all) res = all end)
    eq(#res, 1005)
    eq(mock.http.log[1].blocking, true)
    ok(not mock.http.log[2].blocking, "second page is not blocking")
end)

test("routes that share an X-RateLimit-Bucket hash share one queue", function()
    local d = T.fresh()
    -- two different routes, same Discord bucket (limit 1 per 3 s)
    mock.http.handler = function() return { code = 200, body = {}, headers = limitHeaders("shared", 1, 0, 3) } end
    d.request("T", { method = "PUT", path = "/channels/9/pins/1" })
    d.request("T", { method = "DELETE", path = "/channels/9/pins/2" })
    eq(mock.http.count(), 2, "the second route has its own bucket until its first answer names the hash")
    d.request("T", { method = "PUT", path = "/channels/9/pins/3" })
    d.request("T", { method = "DELETE", path = "/channels/9/pins/4" })
    eq(mock.http.count(), 2, "now both routes wait on the one exhausted bucket")
    eq(d.queueSize(), 2)
    mock.advance(3.1)
    eq(mock.http.count(), 3, "one request per window, whichever route it came from")
    eq(d.queueSize(), 1)
    mock.advance(3.1)
    eq(mock.http.count(), 4)
    eq(d.queueSize(), 0)
end)

test("the same hash in different channels does not share a bucket", function()
    local d = T.fresh()
    mock.http.handler = function() return { code = 200, body = {}, headers = limitHeaders("shared", 1, 0, 3) } end
    d.request("T", { method = "PUT", path = "/channels/1/pins/1" })
    d.request("T", { method = "PUT", path = "/channels/2/pins/1" })
    eq(mock.http.count(), 2, "channel 2 is not held back by channel 1")
    d.request("T", { method = "PUT", path = "/channels/2/pins/2" })
    eq(d.queueSize(), 1, "only a second request in channel 2 waits")
end)

-- find a local of the library through the upvalues of a function (tests only)
local function upvalue(fn, name)
    local i = 1
    while true do
        local n, v = debug.getupvalue(fn, i)
        if not n then return nil end
        if n == name then return v end
        i = i + 1
    end
end

test("idle buckets are pruned once there are 500 of them, busy ones are kept", function()
    local d = T.fresh()
    mock.autoReply(200, {})
    local buckets = upvalue(upvalue(d.request, "pruneBuckets"), "routeBuckets")
    ok(buckets, "found the bucket table")
    local function count() local n = 0 for _ in pairs(buckets) do n = n + 1 end return n end
    -- a bucket that still has a request waiting must survive pruning
    mock.http.handler = function() return { code = 200, body = {}, headers = limitHeaders("busy", 1, 0, 1000) } end
    d.request("T", { method = "POST", path = "/channels/999999/messages", body = { content = "1" } })
    d.request("T", { method = "POST", path = "/channels/999999/messages", body = { content = "2" } })
    eq(d.queueSize(), 1)
    mock.autoReply(200, {})
    for i = 1, 1200 do d.request("T", { path = "/channels/" .. i, noGlobal = true }) end
    ok(count() < 1200, "the table did not grow without bound: " .. count())
    eq(d.queueSize(), 1, "the waiting request was not lost")
    mock.advance(1001)
    eq(d.queueSize(), 0)
end)
