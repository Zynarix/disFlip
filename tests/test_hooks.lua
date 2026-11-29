local T = ...
local test, eq, ok = T.test, T.eq, T.ok
local mock = T.mock

T.suite("hooks")

local HELLO = { op = 10, d = { heartbeat_interval = 40000 } }

local function start(opts)
    local d = T.fresh()
    d.random = function() return 0.5 end
    local gw = d.startGateway("TOKEN", 513, opts)
    local ws = mock.ws.last()
    ws:_connect()
    ws:_recv(HELLO)
    return d, gw, ws
end

local function fire(ws, name, data, seq)
    ws:_recv({ op = 0, t = name, s = seq or 1, d = data or {} })
end

test("one handler for several events", function()
    local d, gw, ws = start()
    local seen = {}
    local id = gw:AddHook({ "GUILD_MEMBER_ADD", "GUILD_MEMBER_REMOVE" }, function(_, name) seen[#seen + 1] = name end)
    fire(ws, "GUILD_MEMBER_ADD")
    fire(ws, "GUILD_MEMBER_REMOVE", {}, 2)
    eq(seen, { "GUILD_MEMBER_ADD", "GUILD_MEMBER_REMOVE" })
    ok(gw:RemoveHook({ "GUILD_MEMBER_ADD", "GUILD_MEMBER_REMOVE" }, id))
    fire(ws, "GUILD_MEMBER_ADD", {}, 3)
    eq(#seen, 2)
end)

test("a list of handlers per event runs in order and is removed as a group", function()
    local d, gw, ws = start()
    local order = {}
    local id = gw:AddHook("MESSAGE_CREATE", { function() order[#order + 1] = 1 end, function() order[#order + 1] = 2 end, function() order[#order + 1] = 3 end })
    fire(ws, "MESSAGE_CREATE")
    eq(order, { 1, 2, 3 })
    ok(gw:RemoveHook("MESSAGE_CREATE", id))
    fire(ws, "MESSAGE_CREATE", {}, 2)
    eq(#order, 3)
    eq(gw:RemoveHook("MESSAGE_CREATE", id), false)
end)

test("a list with an explicit id replaces the same group", function()
    local d, gw, ws = start()
    local n = 0
    gw:AddHook("MESSAGE_CREATE", "grp", { function() n = n + 1 end, function() n = n + 1 end })
    gw:AddHook("MESSAGE_CREATE", "grp", { function() n = n + 10 end, function() n = n + 10 end })
    fire(ws, "MESSAGE_CREATE")
    eq(n, 20)
end)

test("an error in one handler of a list does not stop the others and names the hook", function()
    local d, gw, ws = start()
    local ran = false
    gw:AddHook("MESSAGE_CREATE", { function() error("bad handler") end, function() ran = true end })
    fire(ws, "MESSAGE_CREATE")
    ok(ran)
    eq(#mock.errors, 1)
    T.contains(mock.errors[1], "hook MESSAGE_CREATE")
    T.contains(mock.errors[1], "bad handler")
    mock.errors = {}
end)

test("AddHook validates its arguments", function()
    local d, gw = start()
    T.throws(function() gw:AddHook(nil, function() end) end, "event name")
    T.throws(function() gw:AddHook("", function() end) end, "event name")
    T.throws(function() gw:AddHook("X", 5) end, "needs a function")
    T.throws(function() gw:AddHook("X", {}) end, "empty list")
    T.throws(function() gw:AddHook("X", { function() end, 5 }) end, "not a function")
end)

test("event names are case insensitive and typos are warned about once", function()
    local d, gw, ws = start()
    local n = 0
    gw:AddHook("message_create", function() n = n + 1 end)
    fire(ws, "MESSAGE_CREATE")
    eq(n, 1)
    ok(gw:RemoveHook("Message_Create", gw:AddHook("message_create", function() end)))
    gw:AddHook("MESAGE_CREATE", function() end)
    gw:AddHook("MESAGE_CREATE", function() end)
    local warnings = 0
    for _, line in ipairs(mock.printed) do if line:find("unknown gateway event", 1, true) then warnings = warnings + 1 end end
    eq(warnings, 1)
end)

test("AddHooks registers a table of hooks", function()
    local d, gw, ws = start()
    local got = {}
    local ids = gw:AddHooks({
        MESSAGE_CREATE = function() got[#got + 1] = "m" end,
        READY = { function() got[#got + 1] = "r1" end, function() got[#got + 1] = "r2" end },
    })
    ok(ids.MESSAGE_CREATE and ids.READY)
    fire(ws, "MESSAGE_CREATE")
    fire(ws, "READY", { session_id = "S", user = { id = "1" }, guilds = {} }, 2)
    eq(got, { "m", "r1", "r2" })
    T.throws(function() gw:AddHooks("x") end, "needs a table")
end)

test("disFlip.onError receives errors thrown by hooks", function()
    local d, gw, ws = start()
    local label
    d.onError = function(err, l) label = l end
    gw:AddHook("MESSAGE_CREATE", "named", function() error("x") end)
    fire(ws, "MESSAGE_CREATE")
    T.contains(label, "hook MESSAGE_CREATE (named)")
    mock.errors = {}
end)

----------------------------------------------------------------------
-- Closing and timers
----------------------------------------------------------------------

test("close cancels pending WaitFor and requestGuildMembers and leaves no timers", function()
    local d, gw, ws = start()
    ws:_recv({ op = 0, t = "READY", s = 1, d = { session_id = "S", resume_gateway_url = "wss://r", user = { id = "1" }, guilds = {} } })
    local waitRes, memberRes = {}, {}
    gw:WaitFor("MESSAGE_CREATE", nil, 60, function(data, err) waitRes = { data, err } end)
    gw:requestGuildMembers("1", {}, function(success, members, err) memberRes = { success, err } end)
    ok(mock.hasTimerLike("DisFlipWait_"))
    ok(mock.hasTimerLike("DisFlipRGM_"))
    gw:close()
    eq(waitRes, { nil, "closed" })
    eq(memberRes, { false, "closed" })
    eq(mock.timerCount(), 0)
    gw:close() -- twice is fine
    eq(mock.timerCount(), 0)
    mock.advance(1000)
    eq(#mock.ws.list, 1, "no reconnect after close")
end)

test("WaitFor on a closed gateway answers at once and creates no timer", function()
    local d, gw, ws = start()
    gw:close()
    local res
    gw:WaitFor("MESSAGE_CREATE", nil, 60, function(data, err) res = err end)
    eq(res, "closed")
    eq(mock.timerCount(), 0)
end)

test("a cancelled WaitFor is not called again by close", function()
    local d, gw, ws = start()
    local calls = 0
    local h = gw:WaitFor("MESSAGE_CREATE", nil, 60, function() calls = calls + 1 end)
    h.cancel()
    gw:close()
    eq(calls, 0)
end)

test("Shutdown is an alias of close", function()
    local d, gw, ws = start()
    gw:Shutdown()
    eq(gw:IsValid(), false)
    eq(mock.timerCount(), 0)
end)

test("awaitMsg warns once that it is deprecated and gives up after awaitMaxPolls", function()
    local d = T.fresh()
    mock.http.handler = function(req)
        if req.url:find("after=", 1, true) then return { code = 200, body = {} } end
        return { code = 200, body = { { id = "10" } } }
    end
    d.awaitMaxPolls = 3
    local name = d.awaitMsg("T", "42", function() end)
    d.awaitMsg("T", "43", function() end)
    local notes = 0
    for _, line in ipairs(mock.printed) do if line:find("awaitMsg is deprecated", 1, true) then notes = notes + 1 end end
    eq(notes, 1)
    T.contains(mock.printed[1], "WaitFor")
    mock.advance(10)
    ok(not mock.timers[name], "poll timer removed")
    eq(mock.timerCount(), 0)
    T.throws(function() d.awaitMsg("T", "42") end, "callback")
end)

test("awaitMsg warning can be switched off", function()
    local d = T.fresh()
    mock.autoReply(200, {})
    d.deprecationWarnings = false
    d.awaitMsg("T", "42", function() end)
    for _, line in ipairs(mock.printed) do eq(line:find("deprecated", 1, true), nil) end
end)

----------------------------------------------------------------------
-- Cache limits
----------------------------------------------------------------------

local function guild(id, members, channels)
    local g = { id = id, name = "g", members = {}, channels = {}, roles = {} }
    for i = 1, members or 0 do g.members[i] = { user = { id = "u" .. i } } end
    for i = 1, channels or 0 do g.channels[i] = { id = id .. "c" .. i } end
    return g
end

local function countKeys(t) local n = 0 for _ in pairs(t) do n = n + 1 end return n end

test("cache keeps at most limits.members members per guild", function()
    local d, gw, ws = start({ cache = { limits = { members = 10 } } })
    fire(ws, "GUILD_CREATE", guild("G", 25, 0))
    local entry = gw.cache:getGuild("G")
    eq(countKeys(entry.members), 10)
    fire(ws, "GUILD_MEMBER_ADD", { guild_id = "G", user = { id = "new" } }, 2)
    eq(countKeys(entry.members), 10)
    ok(gw.cache:getMember("G", "new"), "the newest member is kept")
    fire(ws, "GUILD_MEMBER_REMOVE", { guild_id = "G", user = { id = "new" } }, 3)
    eq(countKeys(entry.members), 9)
    fire(ws, "GUILD_MEMBER_ADD", { guild_id = "G", user = { id = "x1" } }, 4)
    fire(ws, "GUILD_MEMBER_ADD", { guild_id = "G", user = { id = "x2" } }, 5)
    eq(countKeys(entry.members), 10, "count tracks removals")
end)

test("cache keeps at most limits.channels channels and their index", function()
    local d, gw, ws = start({ cache = { limits = { channels = 5 } } })
    fire(ws, "GUILD_CREATE", guild("G", 0, 12))
    eq(countKeys(gw.cache:getGuild("G").channels), 5)
    eq(countKeys(gw.cache.channelGuild), 5, "evicted channels leave the index too")
end)

test("cache keeps at most limits.guilds guilds", function()
    local d, gw, ws = start({ cache = { limits = { guilds = 3 } } })
    for i = 1, 6 do fire(ws, "GUILD_CREATE", guild("G" .. i, 1, 1), i) end
    eq(gw.cache:guildCount(), 3)
    eq(countKeys(gw.cache.channelGuild), 3)
end)

test("members = false stores no members", function()
    local d, gw, ws = start({ cache = { members = false } })
    fire(ws, "GUILD_CREATE", guild("G", 5, 2))
    fire(ws, "GUILD_MEMBER_ADD", { guild_id = "G", user = { id = "n" } }, 2)
    fire(ws, "GUILD_MEMBER_UPDATE", { guild_id = "G", user = { id = "m" }, nick = "z" }, 3)
    fire(ws, "GUILD_MEMBERS_CHUNK", { guild_id = "G", members = { { user = { id = "k" } } } }, 4)
    eq(countKeys(gw.cache:getGuild("G").members), 0)
    eq(countKeys(gw.cache:getGuild("G").channels), 2)
end)

test("cache = true keeps the default limits and replacing keeps the counts right", function()
    local d, gw, ws = start({ cache = true })
    fire(ws, "GUILD_CREATE", guild("G", 3, 0))
    fire(ws, "GUILD_CREATE", guild("G", 3, 0), 2) -- the same guild again (resume / reload)
    fire(ws, "GUILD_MEMBER_REMOVE", { guild_id = "G", user = { id = "u1" } }, 3)
    eq(gw.cache.counts.G.members, 2)
    eq(gw.cache.limits.members, d.cacheLimits.members)
end)
