local T = ...
local test, eq, ok = T.test, T.eq, T.ok
local mock = T.mock

T.suite("compat")

-- These tests replay the usage documented in the original README, unchanged.

local HELLO = { op = 10, d = { heartbeat_interval = 40000 } }

test("README example bot still works", function()
    local d = T.fresh()
    mock.http.handler = function(req)
        if req.url:find("/users/@me", 1, true) then return { code = 200, body = { id = "1", username = "bot" } } end
        return { code = 200, body = {} }
    end

    local myBot = dsBot("TOKEN_HERE", "GUILD_ID")
    myBot:initWss(disFlip.intents.GUILD_MESSAGES + disFlip.intents.GUILD_MEMBERS)

    local text
    myBot:AddHook("MESSAGE_CREATE", function(data)
        text = "New message: " .. data.content
    end)
    myBot:SendMsg("CHANNEL_ID", "Hello world!")

    local ws = mock.ws.last()
    ws:_connect()
    ws:_recv(HELLO)
    ws:_recv({ op = 0, t = "MESSAGE_CREATE", s = 1, d = { content = "hey" } })
    eq(text, "New message: hey")
    eq(ws:sentOp(2)[1].d.intents, 512 + 2)
    eq(mock.http.last().url, "https://discord.com/api/v10/channels/CHANNEL_ID/messages")
    eq(mock.http.last().json.content, "Hello world!")
end)

test("README: con[event] = function style on startGateway", function()
    local d = T.fresh()
    local con = disFlip.startGateway("T", disFlip.intents.GUILD_MESSAGES)
    local got
    con["MESSAGE_CREATE"] = function(data) got = data.content end
    local ws = mock.ws.last()
    ws:_connect()
    ws:_recv({ op = 0, t = "MESSAGE_CREATE", s = 1, d = { content = "legacy" } })
    eq(got, "legacy")
end)

test("README: disFlip.auth(token, function(success, data) end)", function()
    local d = T.fresh()
    mock.autoReply(200, { id = "1" })
    local s, data
    disFlip.auth("T", function(success, res) s, data = success, res end)
    eq(s, true)
    eq(data.id, "1")
end)

test("README: msgRead returns the list and calls back with it", function()
    local d = T.fresh()
    mock.autoReply(200, { { id = "1" } })
    local seen
    local list = disFlip.msgRead("T", "5", function(msgs) seen = msgs end)
    eq(#list, 1)
    eq(#seen, 1)
end)

test("README: startGateway returns the connection object, op/intents tables are intact", function()
    local d = T.fresh()
    local con = disFlip.startGateway("T", disFlip.intents.ALL)
    ok(con)
    eq(disFlip.intents.ALL, 56052435)
    eq(disFlip.op.hello, 10)
    eq(disFlip.op.disallowedIntents, 4014)
    eq(type(disFlip.formGatewayMsg), "function")
end)

test("README: dsBot methods exist with their documented names", function()
    local d = T.fresh()
    for _, name in ipairs({ "Auth", "SendMsg", "FormatEmbed", "createChannel", "deleteChannel", "ReadMessages",
        "AwaitMessage", "GetGuildMembers", "initWss", "AddHook" }) do
        eq(type(dsBot[name]), "function", name)
    end
end)

test("README: disFlip functions exist with their documented names", function()
    local d = T.fresh()
    for _, name in ipairs({ "auth", "sendMessage", "formatEmbed", "createChannel", "deleteChannel", "msgRead",
        "awaitMsg", "getGuildMembers", "startGateway" }) do
        eq(type(disFlip[name]), "function", name)
    end
end)

test("old call styles without a callback do not error", function()
    local d = T.fresh()
    mock.autoReply(200, {})
    disFlip.sendMessage("T", "1", "x")
    disFlip.sendMessage("T", "1", "x", disFlip.formatEmbed("a", "b", 1, "c"))
    disFlip.createChannel("T", "1", "n")
    disFlip.createChannel("T", "1", "n", "2", {})
    disFlip.deleteChannel("T", "1")
    eq(mock.http.count(), 5)
end)
