local T = ...
local test, eq, ok, near = T.test, T.eq, T.ok, T.near
local mock = T.mock

T.suite("gateway")

local HELLO = { op = 10, d = { heartbeat_interval = 40000 } }

local function ready(seq, sid)
    return {
        op = 0, t = "READY", s = seq or 1,
        d = { session_id = sid or "SESS", resume_gateway_url = "wss://resume.discord.gg", user = { id = "100" }, guilds = {} }
    }
end

-- Start a gateway with a deterministic jitter (random = 0.5)
local function start(opts, token, ints)
    local d = T.fresh()
    d.random = function() return 0.5 end
    local gw = d.startGateway(token or "TOKEN", ints or 513, opts)
    local ws = mock.ws.last()
    return d, gw, ws
end

local function rawHeartbeats(ws)
    local out = {}
    for _, m in ipairs(ws.written) do
        if m:find('"op":1}', 1, true) or m:find('"op":1,', 1, true) then out[#out + 1] = m end
    end
    return out
end

test("startGateway opens a socket to the gateway url with a User-Agent", function()
    local d, gw, ws = start()
    ok(ws.opened)
    eq(ws.url, "wss://gateway.discord.gg/?v=10&encoding=json")
    eq(ws.headers["User-Agent"], d.userAgent)
    ok(gw:IsValid())
end)

test("HELLO triggers identify with a bare token, intents and properties", function()
    local d, gw, ws = start({}, "Bot TOKEN", 513)
    ws:_connect()
    ws:_recv(HELLO)
    local ident = ws:sentOp(2)
    eq(#ident, 1)
    eq(ident[1].d.token, "TOKEN")
    eq(ident[1].d.intents, 513)
    eq(ident[1].d.properties.browser, "DisFlip")
    eq(ident[1].d.properties.os, "linux")
end)

test("intents default to ALL", function()
    local d = T.fresh()
    d.startGateway("T")
    local ws = mock.ws.last()
    ws:_connect()
    ws:_recv(HELLO)
    eq(ws:sentOp(2)[1].d.intents, d.intents.ALL)
end)

test("first heartbeat carries d = null, later ones the sequence number", function()
    local d, gw, ws = start()
    ws:_connect()
    ws:_recv(HELLO)
    mock.advance(19.9)
    eq(#ws:sentOp(1), 0, "jittered first heartbeat has not fired yet")
    mock.advance(0.2)
    local hb = rawHeartbeats(ws)
    eq(#hb, 1)
    eq(hb[1], '{"d":null,"op":1}')
    ws:_recv({ op = 11 })
    ws:_recv({ op = 0, t = "MESSAGE_CREATE", s = 7, d = {} })
    mock.advance(40)
    hb = rawHeartbeats(ws)
    eq(#hb, 2)
    eq(hb[2], '{"d":7,"op":1}')
end)

test("a heartbeat request (op 1) is answered immediately", function()
    local d, gw, ws = start()
    ws:_connect()
    ws:_recv(HELLO)
    ws:_recv({ op = 0, t = "X", s = 3, d = {} })
    ws:_recv({ op = 1 })
    eq(rawHeartbeats(ws)[1], '{"d":3,"op":1}')
end)

test("missing heartbeat ACK drops the connection and reconnects", function()
    local d, gw, ws = start()
    ws:_connect()
    ws:_recv(HELLO)
    mock.advance(20.1)     -- first heartbeat, never acknowledged
    eq(#mock.ws.list, 1)
    mock.advance(40)       -- next tick finds no ACK
    eq(ws.closeKind, "closeNow", "socket must be closed abruptly, not with code 1000")
    eq(#mock.ws.list, 1, "reconnect waits for the backoff")
    mock.advance(1.3)
    eq(#mock.ws.list, 2)
end)

test("acknowledged heartbeats keep the connection", function()
    local d, gw, ws = start()
    ws:_connect()
    ws:_recv(HELLO)
    for _ = 1, 5 do
        mock.advance(40)
        ws:_recv({ op = 11 })
    end
    eq(#mock.ws.list, 1)
    ok(gw.latency ~= nil)
end)

test("READY stores the session, then op 7 reconnects with resume (op 6)", function()
    local d, gw, ws = start()
    ws:_connect()
    ws:_recv(HELLO)
    ws:_recv(ready(1, "SESS"))
    ws:_recv({ op = 0, t = "MESSAGE_CREATE", s = 5, d = {} })
    ws:_recv({ op = 7 })
    eq(ws.closeKind, "closeNow")
    mock.advance(1.3)
    eq(#mock.ws.list, 2)
    local ws2 = mock.ws.last()
    eq(ws2.url, "wss://resume.discord.gg/?v=10&encoding=json")
    ws2:_connect()
    ws2:_recv(HELLO)
    eq(#ws2:sentOp(2), 0, "no identify while resuming")
    local r = ws2:sentOp(6)
    eq(#r, 1)
    eq(r[1].d, { token = "TOKEN", session_id = "SESS", seq = 5 })
end)

test("seq is kept across reconnects and RESUMED resets the attempt counter", function()
    local d, gw, ws = start()
    ws:_connect(); ws:_recv(HELLO); ws:_recv(ready(1))
    ws:_drop(1006, "abnormal")
    mock.advance(1.3)
    local ws2 = mock.ws.last()
    ws2:_connect(); ws2:_recv(HELLO)
    eq(gw.attempts, 1)
    ws2:_recv({ op = 0, t = "RESUMED", s = 2, d = {} })
    eq(gw.attempts, 0)
    eq(gw.seq, 2)
end)

test("op 9 with d=false clears the session and identifies again", function()
    local d, gw, ws = start()
    ws:_connect(); ws:_recv(HELLO); ws:_recv(ready(1))
    ws:_recv({ op = 9, d = false })
    mock.advance(6)
    eq(#mock.ws.list, 2)
    local ws2 = mock.ws.last()
    eq(ws2.url, "wss://gateway.discord.gg/?v=10&encoding=json", "fresh session uses the normal url")
    ws2:_connect(); ws2:_recv(HELLO)
    eq(#ws2:sentOp(2), 1)
    eq(#ws2:sentOp(6), 0)
end)

test("op 9 with d=true keeps the session and resumes", function()
    local d, gw, ws = start()
    ws:_connect(); ws:_recv(HELLO); ws:_recv(ready(4, "KEEP"))
    ws:_recv({ op = 9, d = true })
    mock.advance(6)
    local ws2 = mock.ws.last()
    ok(ws2 ~= ws)
    ws2:_connect(); ws2:_recv(HELLO)
    eq(ws2:sentOp(6)[1].d.session_id, "KEEP")
    eq(ws2:sentOp(6)[1].d.seq, 4)
end)

test("op 9 waits one to five seconds before reconnecting", function()
    local d, gw, ws = start()
    d.random = function() return 0 end
    ws:_connect(); ws:_recv(HELLO)
    ws:_recv({ op = 9, d = false })
    mock.advance(0.9)
    eq(#mock.ws.list, 1)
    mock.advance(0.3)
    eq(#mock.ws.list, 2)
end)

test("close code 4009 / 4007 forget the session", function()
    local d, gw, ws = start()
    ws:_connect(); ws:_recv(HELLO); ws:_recv(ready(1))
    ws:_drop(4009, "timed out")
    mock.advance(1.3)
    local ws2 = mock.ws.last()
    ws2:_connect(); ws2:_recv(HELLO)
    eq(#ws2:sentOp(2), 1)
    eq(#ws2:sentOp(6), 0)
end)

test("fatal close codes stop reconnecting and fire GATEWAY_FATAL", function()
    local d, gw, ws = start()
    local fatal
    gw:AddHook("GATEWAY_FATAL", function(info) fatal = info end)
    ws:_connect(); ws:_recv(HELLO)
    ws:_drop(4004, "Authentication failed")
    mock.advance(500)
    eq(#mock.ws.list, 1)
    eq(fatal.code, 4004)
    ok(not gw:IsValid())
    ok(mock.printed[#mock.printed]:find("token", 1, true))
end)

test("4013/4014 give an actionable message", function()
    local d, gw, ws = start()
    ws:_connect()
    ws:_drop(4014, "disallowed")
    mock.advance(500)
    eq(#mock.ws.list, 1)
    ok(mock.printed[#mock.printed]:find("privileged", 1, true))
end)

test("backoff grows exponentially up to a cap", function()
    local d = T.fresh()
    d.random = function() return 0 end
    eq(d.gatewayBackoff(0), 1)
    eq(d.gatewayBackoff(1), 2)
    eq(d.gatewayBackoff(2), 4)
    eq(d.gatewayBackoff(5), 32)
    eq(d.gatewayBackoff(6), 60)
    eq(d.gatewayBackoff(20), 60)
    d.random = function() return 1 end
    near(d.gatewayBackoff(0), 1.2, 1e-9)
end)

test("repeated failures back off 1.1s, 2.2s, 4.4s (jitter 0.5 * 20%)", function()
    local d, gw, ws = start()
    ws:_connect()
    ws:_drop(1006)
    mock.advance(1.0); eq(#mock.ws.list, 1)
    mock.advance(0.2); eq(#mock.ws.list, 2)
    mock.ws.last():_drop(1006)
    mock.advance(2.1); eq(#mock.ws.list, 2)
    mock.advance(0.2); eq(#mock.ws.list, 3)
    mock.ws.last():_drop(1006)
    mock.advance(4.3); eq(#mock.ws.list, 3)
    mock.advance(0.2); eq(#mock.ws.list, 4)
end)

test("connection that never says HELLO is dropped and retried", function()
    local d, gw, ws = start()
    ws:_connect()
    mock.advance(31)
    eq(ws.closeKind, "closeNow")
    mock.advance(1.5)
    eq(#mock.ws.list, 2)
end)

test("callbacks of an old socket are ignored after a reconnect", function()
    local d, gw, ws = start()
    ws:_connect(); ws:_recv(HELLO); ws:_recv(ready(1))
    ws:_recv({ op = 7 })
    mock.advance(1.3)
    local count = 0
    gw:AddHook("MESSAGE_CREATE", function() count = count + 1 end)
    ws:_recv({ op = 0, t = "MESSAGE_CREATE", s = 9, d = {} })
    eq(count, 0)
    ws:_drop(1000)       -- late onDisconnected of the old socket must not start another reconnect
    mock.advance(5)
    eq(#mock.ws.list, 2)
end)

test("no timers are left behind after close() and reconnect cycles", function()
    local d, gw, ws = start()
    ws:_connect(); ws:_recv(HELLO); ws:_recv(ready(1))
    for _ = 1, 6 do
        local cur = mock.ws.last()
        cur:_recv({ op = 7 })
        mock.advance(1.3)
        cur = mock.ws.last()
        cur:_connect(); cur:_recv(HELLO)
        cur:_recv({ op = 0, t = "RESUMED", s = 2, d = {} })
    end
    ok(mock.timerCount() <= 4, "timers: " .. mock.timerCount())
    eq(#mock.ws.list, 7, "one socket per cycle")
    gw:close()
    eq(mock.timerCount(), 0)
    eq(mock.ws.last().closeKind, "close", "graceful close ends the session")
    mock.advance(1000)
    eq(#mock.ws.list, 7, "no reconnect after close()")
    ok(not gw:IsValid())
end)

test("only one HB timer per connection (no duplicate heartbeats)", function()
    local d, gw, ws = start()
    ws:_connect(); ws:_recv(HELLO)
    ws:_recv(HELLO) -- a second HELLO on the same socket must not stack timers
    mock.advance(20.1)
    ws:_recv({ op = 11 })
    mock.advance(40)
    ws:_recv({ op = 11 })
    -- one heartbeat per interval, plus the first one
    eq(#ws:sentOp(1), 2)
end)

----------------------------------------------------------------------
-- hooks
----------------------------------------------------------------------

test("several hooks per event run in order", function()
    local d, gw, ws = start()
    local order = {}
    gw:AddHook("MESSAGE_CREATE", function(m) order[#order + 1] = "a:" .. m.content end)
    gw:AddHook("MESSAGE_CREATE", function(m) order[#order + 1] = "b:" .. m.content end)
    ws:_connect()
    ws:_recv({ op = 0, t = "MESSAGE_CREATE", s = 1, d = { content = "x" } })
    eq(order, { "a:x", "b:x" })
end)

test("AddHook with an id replaces, RemoveHook by id or function", function()
    local d, gw, ws = start()
    local n = 0
    gw:AddHook("E", "same", function() n = n + 1 end)
    gw:AddHook("E", "same", function() n = n + 10 end)
    ws:_recv({ op = 0, t = "E", s = 1, d = {} })
    eq(n, 10)
    ok(gw:RemoveHook("E", "same"))
    ws:_recv({ op = 0, t = "E", s = 2, d = {} })
    eq(n, 10)
    local fn = function() n = n + 1 end
    gw:AddHook("E", fn)
    ok(gw:RemoveHook("E", fn))
    ok(not gw:RemoveHook("E", fn))
    ws:_recv({ op = 0, t = "E", s = 3, d = {} })
    eq(n, 10)
end)

test("AddHook(event, nil, fn) is anonymous and does not replace other hooks", function()
    local d, gw, ws = start()
    local n = 0
    gw:AddHook("E", function() n = n + 1 end)
    gw:AddHook("E", nil, function() n = n + 10 end)
    ws:_recv({ op = 0, t = "E", s = 1, d = {} })
    eq(n, 11)
end)

test("a hook may remove itself while the event is dispatched", function()
    local d, gw, ws = start()
    local n = 0
    local id
    id = gw:AddHook("E", function() n = n + 1; gw:RemoveHook("E", id) end)
    gw:AddHook("E", function() n = n + 100 end)
    ws:_recv({ op = 0, t = "E", s = 1, d = {} })
    ws:_recv({ op = 0, t = "E", s = 2, d = {} })
    eq(n, 201)
end)

test("an error in one hook does not stop the others or the gateway", function()
    local d, gw, ws = start()
    local ran
    gw:AddHook("E", function() error("boom") end)
    gw:AddHook("E", function() ran = true end)
    ws:_recv({ op = 0, t = "E", s = 1, d = {} })
    ok(ran)
    eq(#mock.errors, 1)
    mock.errors = {}
end)

test("legacy con[name] = fn and con.callback[name] still receive events", function()
    local d, gw, ws = start()
    local a, b
    gw["MESSAGE_CREATE"] = function(m) a = m.content end
    gw.callback["MESSAGE_UPDATE"] = function(m) b = m.content end
    ws:_recv({ op = 0, t = "MESSAGE_CREATE", s = 1, d = { content = "one" } })
    ws:_recv({ op = 0, t = "MESSAGE_UPDATE", s = 2, d = { content = "two" } })
    eq({ a, b }, { "one", "two" })
end)

test("the * hook receives every event with its name", function()
    local d, gw, ws = start()
    local seen = {}
    gw:AddHook("*", function(data, name) seen[#seen + 1] = name end)
    ws:_recv({ op = 0, t = "A", s = 1, d = {} })
    ws:_recv({ op = 0, t = "B", s = 2, d = {} })
    eq(seen, { "A", "B" })
end)

test("dispatch ignores garbage and unknown ops", function()
    local d, gw, ws = start()
    ws:_connect()
    ws:onMessage("not json")
    ws:onMessage("[]")
    ws:_recv({ op = 99 })
    ok(gw:IsValid())
end)

----------------------------------------------------------------------
-- WaitFor
----------------------------------------------------------------------

test("WaitFor with a function filter fires once and cleans up", function()
    local d, gw, ws = start()
    local got, n = nil, 0
    gw:WaitFor("MESSAGE_CREATE", function(m) return m.author == "bob" end, 30, function(data, err)
        got, n = data, n + 1
    end)
    ws:_recv({ op = 0, t = "MESSAGE_CREATE", s = 1, d = { author = "al", content = "no" } })
    eq(n, 0)
    ws:_recv({ op = 0, t = "MESSAGE_CREATE", s = 2, d = { author = "bob", content = "yes" } })
    ws:_recv({ op = 0, t = "MESSAGE_CREATE", s = 3, d = { author = "bob", content = "again" } })
    eq(n, 1)
    eq(got.content, "yes")
    eq(gw.hooks["MESSAGE_CREATE"], nil, "hook removed")
    eq(mock.hasTimerLike("DisFlipWait_"), false, "timeout timer removed")
end)

test("WaitFor with a table filter", function()
    local d, gw, ws = start()
    local got
    gw:WaitFor("INTERACTION_CREATE", { custom_id = "ok" }, 30, function(data) got = data end)
    ws:_recv({ op = 0, t = "INTERACTION_CREATE", s = 1, d = { custom_id = "no" } })
    eq(got, nil)
    ws:_recv({ op = 0, t = "INTERACTION_CREATE", s = 2, d = { custom_id = "ok" } })
    eq(got.custom_id, "ok")
end)

test("WaitFor times out", function()
    local d, gw, ws = start()
    local res
    gw:WaitFor("X", nil, 5, function(data, err) res = { data, err } end)
    mock.advance(4.9)
    eq(res, nil)
    mock.advance(0.2)
    eq(res, { nil, "timeout" })
    eq(gw.hooks["X"], nil)
    ws:_recv({ op = 0, t = "X", s = 1, d = {} })
    eq(res, { nil, "timeout" }, "no second call")
end)

test("WaitFor inside a coroutine yields and returns the data", function()
    local d, gw, ws = start()
    local got
    local co = coroutine.create(function()
        got = { gw:WaitFor("MESSAGE_CREATE", nil, 10) }
    end)
    coroutine.resume(co)
    eq(got, nil)
    ws:_recv({ op = 0, t = "MESSAGE_CREATE", s = 1, d = { content = "hi" } })
    eq(got[1].content, "hi")
    eq(coroutine.status(co), "dead")
end)

test("WaitFor coroutine style returns nil, 'timeout'", function()
    local d, gw, ws = start()
    local a, b = "unset", "unset"
    local co = coroutine.create(function() a, b = gw:WaitFor("X", nil, 3) end)
    coroutine.resume(co)
    mock.advance(3.1)
    eq({ a, b }, { nil, "timeout" })
end)

test("WaitFor handle:cancel() removes hook and timer", function()
    local d, gw, ws = start()
    local called
    local h = gw:WaitFor("X", nil, 10, function() called = true end)
    h.cancel()
    ws:_recv({ op = 0, t = "X", s = 1, d = {} })
    mock.advance(20)
    eq(called, nil)
    eq(mock.timerCount() <= 3, true)
end)

test("a failing WaitFor filter counts as no match", function()
    local d, gw, ws = start()
    local got
    gw:WaitFor("X", function() error("bad filter") end, 10, function(data) got = data end)
    ws:_recv({ op = 0, t = "X", s = 1, d = {} })
    eq(got, nil)
end)

----------------------------------------------------------------------
-- presence and member requests
----------------------------------------------------------------------

test("setPresence sends op 3 with null since", function()
    local d, gw, ws = start()
    ws:_connect()
    gw:setPresence("dnd", "with Lua")
    local raw = ws.written[#ws.written]
    ok(raw:find('"since":null', 1, true), raw)
    local p = ws:sentOp(3)[1].d
    eq(p.status, "dnd")
    eq(p.afk, false)
    eq(p.activities, { { name = "with Lua", type = 0 } })
end)

test("setPresence with an activity table and an empty list", function()
    local d, gw, ws = start()
    gw:setPresence("online", d.activity("a stream", "WATCHING"))
    eq(ws:sentOp(3)[1].d.activities[1].type, 3)
    gw:setPresence("idle")
    ok(ws.written[#ws.written]:find('"activities":[]', 1, true), "empty activities must be []")
    gw:setPresence("online", d.activity("hello", "CUSTOM"))
    eq(ws:sentOp(3)[3].d.activities[1].state, "hello")
end)

test("presence is re-sent when the bot has to identify again", function()
    local d, gw, ws = start({ presence = { status = "idle", activities = {}, afk = false } })
    gw:setPresence("dnd", "x")
    ws:_connect(); ws:_recv(HELLO)
    eq(ws:sentOp(2)[1].d.presence.status, "dnd")
end)

test("requestGuildMembers sends op 8 and collects chunks", function()
    local d, gw, ws = start()
    ws:_connect()
    local res
    gw:requestGuildMembers("55", { query = "bo", limit = 10 }, function(ok_, members) res = { ok_, members } end)
    local req = ws:sentOp(8)[1].d
    eq(req.guild_id, "55")
    eq(req.query, "bo")
    eq(req.limit, 10)
    ok(req.nonce)
    ws:_recv({ op = 0, t = "GUILD_MEMBERS_CHUNK", s = 1, d = { guild_id = "55", nonce = req.nonce, chunk_index = 0, chunk_count = 2, members = { { user = { id = "1" } } } } })
    eq(res, nil)
    ws:_recv({ op = 0, t = "GUILD_MEMBERS_CHUNK", s = 2, d = { guild_id = "55", nonce = req.nonce, chunk_index = 1, chunk_count = 2, members = { { user = { id = "2" } } } } })
    eq(res[1], true)
    eq(#res[2], 2)
    eq(mock.hasTimerLike("DisFlipRGM_"), false)
end)

test("requestGuildMembers with user_ids and a timeout", function()
    local d, gw, ws = start()
    local res
    gw:requestGuildMembers("55", { user_ids = { 1, "2" }, timeout = 5 }, function(ok_, m, err) res = { ok_, err } end)
    eq(ws:sentOp(8)[1].d.user_ids, { "1", "2" })
    eq(ws:sentOp(8)[1].d.query, nil)
    mock.advance(6)
    eq(res, { false, "timeout" })
end)

test("requestGuildMembers while disconnected reports an error", function()
    local d, gw, ws = start()
    ws:_drop(1006)
    local res
    gw:requestGuildMembers("55", {}, function(ok_, m, err) res = { ok_, err } end)
    eq(res, { false, "not connected" })
end)

test("formGatewayMsg always has d", function()
    local d = T.fresh()
    eq(d.formGatewayMsg(1), '{"d":null,"op":1}')
    eq(d.formGatewayMsg(1, 5), '{"d":5,"op":1}')
    eq(d.formGatewayMsg(2, { a = 1 }), '{"d":{"a":1},"op":2}')
end)

test("startGateway without gwsockets warns and returns nil", function()
    local d = T.fresh()
    GWSockets = nil
    mock.loadLib()
    d = disFlip
    eq(d.startGateway("T", 1), nil)
end)

test("REST works when gwsockets is missing", function()
    T.fresh()
    GWSockets = nil
    mock.loadLib()
    mock.autoReply(200, {})
    local ok_
    disFlip.sendMessage("T", "1", "x", nil, function(s) ok_ = s end)
    eq(ok_, true)
end)

----------------------------------------------------------------------
-- cache
----------------------------------------------------------------------

local function guildCreate()
    return {
        op = 0, t = "GUILD_CREATE", s = 2,
        d = {
            id = "G1", name = "Guild", owner_id = "9",
            channels = { { id = "C1", name = "general", type = 0 }, { id = "C2", name = "voice", type = 2 } },
            threads = { { id = "T1", name = "thread", type = 11 } },
            roles = { { id = "R1", name = "Admin" } },
            members = { { user = { id = "U1", username = "alice" }, roles = { "R1" } } }
        }
    }
end

test("cache is off unless requested", function()
    local d, gw, ws = start()
    eq(gw.cache, nil)
end)

test("cache stores guilds, channels, roles and members from GUILD_CREATE", function()
    local d, gw, ws = start({ cache = true })
    ws:_connect()
    ws:_recv(guildCreate())
    local c = gw.cache
    eq(c:getGuild("G1").name, "Guild")
    eq(c:getChannel("C1").name, "general")
    eq(c:getChannel("T1").name, "thread")
    eq(c:getRole("G1", "R1").name, "Admin")
    eq(c:getMember("G1", "U1").user.username, "alice")
    eq(c:getChannel("C1").guild_id, "G1")
    eq(c:guildCount(), 1)
end)

test("cache follows channel, role and member events", function()
    local d, gw, ws = start({ cache = true })
    ws:_recv(guildCreate())
    local c = gw.cache
    ws:_recv({ op = 0, t = "CHANNEL_CREATE", s = 3, d = { id = "C3", guild_id = "G1", name = "new" } })
    eq(c:getChannel("C3").name, "new")
    ws:_recv({ op = 0, t = "CHANNEL_UPDATE", s = 4, d = { id = "C3", guild_id = "G1", name = "renamed" } })
    eq(c:getChannel("C3").name, "renamed")
    ws:_recv({ op = 0, t = "CHANNEL_DELETE", s = 5, d = { id = "C3", guild_id = "G1" } })
    eq(c:getChannel("C3"), nil)

    ws:_recv({ op = 0, t = "GUILD_ROLE_CREATE", s = 6, d = { guild_id = "G1", role = { id = "R2", name = "Mod" } } })
    eq(c:getRole("G1", "R2").name, "Mod")
    ws:_recv({ op = 0, t = "GUILD_ROLE_UPDATE", s = 7, d = { guild_id = "G1", role = { id = "R2", name = "Mods" } } })
    eq(c:getRole("G1", "R2").name, "Mods")
    ws:_recv({ op = 0, t = "GUILD_ROLE_DELETE", s = 8, d = { guild_id = "G1", role_id = "R2" } })
    eq(c:getRole("G1", "R2"), nil)

    ws:_recv({ op = 0, t = "GUILD_MEMBER_ADD", s = 9, d = { guild_id = "G1", user = { id = "U2", username = "bob" }, roles = {} } })
    eq(c:getMember("G1", "U2").user.username, "bob")
    ws:_recv({ op = 0, t = "GUILD_MEMBER_UPDATE", s = 10, d = { guild_id = "G1", user = { id = "U2", username = "bob" }, nick = "Bobby" } })
    eq(c:getMember("G1", "U2").nick, "Bobby")
    ws:_recv({ op = 0, t = "GUILD_MEMBER_REMOVE", s = 11, d = { guild_id = "G1", user = { id = "U2" } } })
    eq(c:getMember("G1", "U2"), nil)
end)

test("removal hooks still see the cached object, then it is dropped", function()
    local d, gw, ws = start({ cache = true })
    ws:_recv(guildCreate())
    local seen
    gw:AddHook("GUILD_MEMBER_REMOVE", function(data)
        seen = gw.cache:getMember("G1", "U1")
    end)
    ws:_recv({ op = 0, t = "GUILD_MEMBER_REMOVE", s = 3, d = { guild_id = "G1", user = { id = "U1" } } })
    eq(seen.user.username, "alice")
    eq(gw.cache:getMember("G1", "U1"), nil)
end)

test("GUILD_DELETE: outage keeps the guild, leaving drops it", function()
    local d, gw, ws = start({ cache = true })
    ws:_recv(guildCreate())
    ws:_recv({ op = 0, t = "GUILD_DELETE", s = 3, d = { id = "G1", unavailable = true } })
    ok(gw.cache:getGuild("G1"))
    ok(gw.cache:getGuild("G1").unavailable)
    ws:_recv({ op = 0, t = "GUILD_DELETE", s = 4, d = { id = "G1" } })
    eq(gw.cache:getGuild("G1"), nil)
    eq(gw.cache:getChannel("C1"), nil)
end)

test("a hook sees the updated cache on create events", function()
    local d, gw, ws = start({ cache = true })
    local seen
    gw:AddHook("GUILD_CREATE", function(g) seen = gw.cache:getGuild(g.id) end)
    ws:_recv(guildCreate())
    ok(seen)
end)

test("GUILD_MEMBERS_CHUNK fills the cache", function()
    local d, gw, ws = start({ cache = true })
    ws:_recv(guildCreate())
    ws:_recv({ op = 0, t = "GUILD_MEMBERS_CHUNK", s = 3, d = { guild_id = "G1", chunk_index = 0, chunk_count = 1, members = { { user = { id = "U9", username = "zed" }, roles = {} } } } })
    eq(gw.cache:getMember("G1", "U9").user.username, "zed")
end)

test("READY stores the bot user and the application id", function()
    local d, gw, ws = start({ cache = true })
    ws:_recv({ op = 0, t = "READY", s = 1, d = { session_id = "S", resume_gateway_url = "wss://x", user = { id = "100" }, application = { id = "200" }, guilds = { { id = "G1", unavailable = true } } } })
    eq(gw.user.id, "100")
    eq(gw.applicationId, "200")
    eq(gw.cache.user.id, "100")
    ok(gw.cache.unavailable["G1"])
end)

test("an error in a coroutine after WaitFor is reported, not swallowed", function()
    local d, gw, ws = start()
    local co = coroutine.create(function()
        gw:WaitFor("MESSAGE_CREATE", nil, 10)
        error("boom")
    end)
    coroutine.resume(co)
    ws:_recv({ op = 0, t = "MESSAGE_CREATE", s = 1, d = {} })
    eq(coroutine.status(co), "dead")
    eq(#mock.errors, 1)
    ok(mock.errors[1]:find("boom", 1, true), "the error text is reported")
    mock.errors = {} -- expected, do not fail the test
end)

----------------------------------------------------------------------
-- review fixes: close codes gwsockets does not report, cache reset on READY
----------------------------------------------------------------------

test("closes right after IDENTIFY without READY stop the retry loop (no close code available)", function()
    local d, gw, ws = start()
    d.reconnectJitter = 0
    local fatal
    gw:AddHook("GATEWAY_FATAL", function(info) fatal = info end)
    local identifies = 0
    for i = 1, 20 do
        ws = mock.ws.last()
        ws:_connect(); ws:_recv(HELLO)
        identifies = identifies + #ws:sentOp(2)
        ws:_drop() -- onDisconnected() without arguments, like the real gwsockets
        mock.advance(70)
        if not gw:IsValid() then break end
    end
    eq(identifies, d.maxIdentifyFailures, "gives up after maxIdentifyFailures identifies")
    ok(fatal, "GATEWAY_FATAL fired")
    ok(fatal.reason:find("IDENTIFY", 1, true))
    ok(not gw:IsValid())
    local before = #mock.ws.list
    mock.advance(1000)
    eq(#mock.ws.list, before, "no further connection attempts")
end)

test("a successful READY resets the identify failure counter", function()
    local d, gw, ws = start()
    for i = 1, d.maxIdentifyFailures - 1 do
        ws = mock.ws.last()
        ws:_connect(); ws:_recv(HELLO)
        ws:_drop()
        mock.advance(70)
    end
    ws = mock.ws.last()
    ws:_connect(); ws:_recv(HELLO); ws:_recv(ready(1))
    ws:_drop()
    mock.advance(70)
    for i = 1, d.maxIdentifyFailures - 1 do
        ws = mock.ws.last()
        ws:_connect(); ws:_recv(HELLO)
        ws:_drop()
        mock.advance(70)
    end
    ok(gw:IsValid(), "still trying: the counter started over after READY")
end)

test("ordinary drops while connected or resuming never count as identify failures", function()
    local d, gw, ws = start()
    ws:_connect(); ws:_recv(HELLO); ws:_recv(ready(1))
    for i = 1, 10 do
        mock.ws.last():_drop()
        mock.advance(70)
        local w = mock.ws.last()
        w:_connect(); w:_recv(HELLO); w:_recv({ op = 0, t = "RESUMED", s = 2 + i, d = {} })
    end
    ok(gw:IsValid())
end)

test("op 9 (not resumable) pauses are not identify failures", function()
    local d, gw, ws = start()
    for i = 1, 10 do
        ws = mock.ws.last()
        ws:_connect(); ws:_recv(HELLO)
        ws:_recv({ op = 9, d = false })
        mock.advance(6)
    end
    ok(gw:IsValid())
end)

test("READY after a fresh session clears the cache, GUILD_CREATE refills it", function()
    local d, gw, ws = start({ cache = true })
    ws:_connect(); ws:_recv(HELLO)
    ws:_recv({ op = 0, t = "READY", s = 1, d = { session_id = "S", user = { id = "1" }, guilds = { { id = "G1" }, { id = "G2" } } } })
    ws:_recv({ op = 0, t = "GUILD_CREATE", s = 2, d = { id = "G1", channels = { { id = "C1" } }, members = { { user = { id = "U1" } } } } })
    ws:_recv({ op = 0, t = "GUILD_CREATE", s = 3, d = { id = "G2", channels = { { id = "C2" } } } })
    eq(gw.cache:guildCount(), 2)
    ws:_recv({ op = 9, d = false })
    mock.advance(6)
    ws = mock.ws.last()
    ws:_connect(); ws:_recv(HELLO)
    ws:_recv({ op = 0, t = "READY", s = 1, d = { session_id = "S2", user = { id = "1" }, guilds = { { id = "G1" } } } })
    eq(gw.cache:getGuild("G2"), nil, "left guild is gone")
    eq(gw.cache:getChannel("C2"), nil)
    eq(gw.cache:guildCount(), 0)
    ws:_recv({ op = 0, t = "GUILD_CREATE", s = 2, d = { id = "G1", channels = { { id = "C9" } } } })
    ok(gw.cache:getGuild("G1"))
    eq(gw.cache:getChannel("C1"), nil, "deleted channel is gone")
    ok(gw.cache:getChannel("C9"))
end)

test("RESUMED keeps the cache", function()
    local d, gw, ws = start({ cache = true })
    ws:_connect(); ws:_recv(HELLO); ws:_recv(ready(1))
    ws:_recv({ op = 0, t = "GUILD_CREATE", s = 2, d = { id = "G1" } })
    ws:_recv({ op = 7 })
    mock.advance(1.5)
    ws = mock.ws.last()
    ws:_connect(); ws:_recv(HELLO)
    ws:_recv({ op = 0, t = "RESUMED", s = 3, d = {} })
    ok(gw.cache:getGuild("G1"))
end)

----------------------------------------------------------------------
-- previously untested public surface (now documented in the README)
----------------------------------------------------------------------

test("startGateway honours the url and shard options and sends the shard when identifying", function()
    local d, gw, ws = start({ url = "wss://example.test/?v=10&encoding=json", shard = { 0, 2 } })
    eq(ws.url, "wss://example.test/?v=10&encoding=json")
    ws:_connect(); ws:_recv(HELLO)
    eq(ws:sentOp(2)[1].d.shard, { 0, 2 })
end)

test("disFlip.helloTimeout is the HELLO wait", function()
    local d = T.fresh()
    d.helloTimeout = 5
    local gw = d.startGateway("TOKEN", 1)
    local ws = mock.ws.last()
    ws:_connect()
    mock.advance(4)
    eq(ws.closed, false)
    mock.advance(1.5)
    eq(ws.closeKind, "closeNow")
end)

test("Gateway:ClearHooks removes the hooks of one event or all of them", function()
    local d, gw, ws = start()
    local n = 0
    gw:AddHook("A", function() n = n + 1 end)
    gw:AddHook("B", function() n = n + 10 end)
    gw:ClearHooks("A")
    ws:_recv({ op = 0, t = "A", s = 1, d = {} })
    ws:_recv({ op = 0, t = "B", s = 2, d = {} })
    eq(n, 10)
    gw:ClearHooks()
    ws:_recv({ op = 0, t = "B", s = 3, d = {} })
    eq(n, 10)
end)

test("disFlip.createCache works standalone and Cache:clear empties it", function()
    local d = T.fresh()
    local c = d.createCache()
    c:handle("GUILD_CREATE", { id = "G1", channels = { { id = "C1" } }, roles = { { id = "R1" } }, members = { { user = { id = "U1" } } } })
    ok(c:getGuild("G1")); ok(c:getChannel("C1")); ok(c:getRole("G1", "R1")); ok(c:getMember("G1", "U1"))
    eq(c:guildCount(), 1)
    c:clear()
    eq(c:guildCount(), 0)
    eq(c:getChannel("C1"), nil)
end)
