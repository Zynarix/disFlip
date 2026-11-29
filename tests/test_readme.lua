local T = ...
local test, eq, ok = T.test, T.eq, T.ok
local mock = T.mock

T.suite("readme")

-- README.md is checked like code, so an example cannot rot:
--   1. every ```lua block is compiled and then RUN against the mock environment
--      (a typo, a wrong function name or a call that raises fails the test);
--   2. every `disFlip.x`, `bot:X`, `gw:X`, `ctx:X` ... named anywhere in the text must exist.
-- Code inside handlers is only executed by the scenario tests at the end of this file.

local function readFile(path)
    local f = assert(io.open(path, "rb"))
    local s = f:read("*a")
    f:close()
    return (s:gsub("\r\n", "\n"))
end

local readme = readFile(mock.root .. "/README.md")

-- list of { line = n, code = "..." }
local function luaBlocks()
    local blocks = {}
    local line = 1
    local pos = 1
    while true do
        local s, e, body = readme:find("```lua\n(.-)\n```", pos)
        if not s then break end
        local _, before = readme:sub(1, s):gsub("\n", "\n")
        blocks[#blocks + 1] = { line = before + 1, code = body }
        pos = e + 1
    end
    return blocks
end

-- The values the examples take for granted ("your token", "some channel id" ...)
local PRELUDE = {
    token = "TOKEN", channelId = "111111111111111111", guildId = "222222222222222222",
    messageId = "333333333333333333", userId = "444444444444444444", roleId = "555555555555555555",
    threadId = "666666666666666666", webhookId = "777777777777777777", webhookToken = "WEBHOOK_TOKEN",
}

-- Variables the README says its examples start from (see "Conventions used in examples").
local function newEnv()
    local env = {}
    for k, v in pairs(PRELUDE) do env[k] = v end
    env.interaction = { id = "800", token = "ITOKEN", application_id = "901", type = 2, data = { name = "x" } }
    local lazy = {
        bot = function() return dsBot("TOKEN", PRELUDE.guildId) end,
        gw = function() return disFlip.startGateway("TOKEN", disFlip.intents.GUILDS) end,
    }
    return setmetatable(env, { __index = function(t, k)
        if lazy[k] then
            local v = lazy[k]()
            rawset(t, k, v)
            return v
        end
        local v = _G[k]
        if v == nil then error("README example uses an undefined variable: " .. tostring(k), 2) end
        return v
    end })
end

local function installHttp()
    mock.http.handler = function(req)
        if req.url:find("/users/@me", 1, true) and req.method == "GET" and not req.url:find("guilds", 1, true) then
            return { code = 200, body = { id = "900", username = "bot" } }
        end
        if req.url:find("/applications/@me", 1, true) then return { code = 200, body = { id = "901" } } end
        return { code = 200, body = { id = "1", token = "tok", name = "x" } }
    end
end

test("the README has lua examples and a table of contents", function()
    ok(#luaBlocks() >= 25, "expected many examples, found " .. #luaBlocks())
    ok(readme:find("## Table of contents", 1, true), "no table of contents")
end)

test("every lua example compiles", function()
    for _, b in ipairs(luaBlocks()) do
        local fn, err = loadstring(b.code, "README:" .. b.line)
        if not fn then error("README line " .. b.line .. ": " .. tostring(err), 0) end
    end
end)

test("every lua example runs against the mock", function()
    for _, b in ipairs(luaBlocks()) do
        T.fresh()
        installHttp()
        local fn = assert(loadstring(b.code, "README:" .. b.line))
        setfenv(fn, newEnv())
        local good, err = pcall(fn)
        if not good then error("README line " .. b.line .. " failed: " .. tostring(err) .. "\n" .. b.code, 0) end
        -- nothing may be reported as an error in user code either
        if #mock.errors > 0 then error("README line " .. b.line .. " reported: " .. table.concat(mock.errors, " | "), 0) end
        for _, w in ipairs(mock.printed) do
            if w:find("is deprecated", 1, true) then error("README line " .. b.line .. " uses a deprecated function without saying so", 0) end
        end
    end
end)

test("every function named in the README exists", function()
    local d = T.fresh()
    -- { text before the name, table that has to contain it }
    local spaces = {
        { "disFlip%.", d },
        { "bot:", dsBot },
        { "gw:", d.Gateway }, { "gateway:", d.Gateway },
        { "ctx:", d.Context }, { "r:", d.Router },
        { "msg:", d.Message }, { "member:", d.Member }, { "reaction:", d.Reaction },
        { "e:", getmetatable(d.embed()).__index },
        { "cache:", getmetatable(d.createCache()).__index },
    }
    -- settings that are nil until the user sets them
    local optionalSettings = { ["disFlip.defaultAllowedMentions"] = true, ["disFlip.onError"] = true }
    local missing = {}
    for _, sp in ipairs(spaces) do
        for name in readme:gmatch("%f[%w_]" .. sp[1] .. "([%a_][%w_]*)") do
            local full = sp[1]:gsub("%%", "") .. name
            if sp[2][name] == nil and not optionalSettings[full] then missing[full] = true end
        end
    end
    local list = {}
    for k in pairs(missing) do list[#list + 1] = k end
    table.sort(list)
    eq(list, {}, "names in the README that the library does not have")
end)

test("README links to sections that exist", function()
    local anchors = {}
    for h in readme:gmatch("\n#+ ([^\n]+)") do
        local a = h:lower():gsub("[^%w%s%-]", ""):gsub("%s", "-")
        anchors[a] = true
    end
    local bad = {}
    for link in readme:gmatch("%]%(#([^%)]+)%)") do
        if not anchors[link] then bad[#bad + 1] = link end
    end
    eq(bad, {}, "links without a matching heading")
end)

----------------------------------------------------------------------
-- Scenarios: the handlers of the examples, run for real
----------------------------------------------------------------------

local function boot(bot)
    local con = bot.con
    local ws = mock.ws.last()
    ws:_connect()
    ws:_recv({ op = 10, d = { heartbeat_interval = 40000 } })
    ws:_recv({ op = 0, t = "READY", s = 1, d = { session_id = "S", resume_gateway_url = "wss://r",
        user = { id = "900" }, application = { id = "901" }, guilds = {} } })
    return con, ws
end

test("quick start: a slash command and a message hook answer", function()
    T.fresh()
    installHttp()
    local bot = dsBot("TOKEN")
    bot:initWss(disFlip.intents.GUILDS + disFlip.intents.GUILD_MESSAGES + disFlip.intents.MESSAGE_CONTENT, { syncCommands = true })
    bot:SlashCommand("echo", "Repeat a text", {
        disFlip.option("string", "text", "What to say", { required = true })
    }, function(ctx) ctx:Reply(ctx:GetOption("text")) end)
    bot:OnMessage(function(msg) if msg.content == "!ping" then msg:Reply("pong") end end)

    local _, ws = boot(bot)
    -- READY synced the commands
    local put
    for _, r in ipairs(mock.http.log) do if r.method == "PUT" then put = r end end
    ok(put and put.url:find("/applications/901/commands", 1, true), "commands were not registered")
    eq(put.json[1].name, "echo")

    ws:_recv({ op = 0, t = "MESSAGE_CREATE", s = 2, d = { id = "9", channel_id = "C", content = "!ping", author = { id = "U" } } })
    eq(mock.http.last().json.content, "pong")
    eq(mock.http.last().json.message_reference.message_id, "9")

    ws:_recv({ op = 0, t = "INTERACTION_CREATE", s = 3, d = { id = "I", token = "IT", application_id = "901", type = 2,
        data = { name = "echo", type = 1, options = { { type = 3, name = "text", value = "hi" } } } } })
    eq(mock.http.last().url, "https://discord.com/api/v10/interactions/I/IT/callback")
    eq(mock.http.last().json.data.content, "hi")
    bot:Shutdown()
end)

test("README: the old example keeps working unchanged", function()
    T.fresh()
    installHttp()
    local myBot = dsBot("TOKEN_HERE", "GUILD_ID")
    myBot:initWss(disFlip.intents.GUILD_MESSAGES + disFlip.intents.GUILD_MEMBERS)
    local text
    myBot:AddHook("MESSAGE_CREATE", function(data) text = "New message: " .. data.content end)
    myBot:SendMsg("CHANNEL_ID", "Hello world!")
    local ws = mock.ws.last()
    ws:_connect()
    ws:_recv({ op = 10, d = { heartbeat_interval = 40000 } })
    ws:_recv({ op = 0, t = "MESSAGE_CREATE", s = 1, d = { content = "hey" } })
    eq(text, "New message: hey")
end)

test("README: commands with prefix, member join and reactions", function()
    T.fresh()
    installHttp()
    local bot = dsBot("TOKEN", "GUILD")
    bot:OnMessage(function(msg, cmd, args, argString)
        if cmd == "kick" and args[1] then bot:Kick(args[1], table.concat(args, " ", 2)) end
    end, { prefix = "!" })
    bot:OnMemberJoin(function(member) member:SendDM("Welcome!"); member:AddRole("123", "autorole") end)
    local seen
    bot:OnReaction(function(reaction, removed) seen = reaction:EmojiString() end, { removals = true })
    bot:initWss(disFlip.intents.GUILD_MESSAGES)
    local _, ws = boot(bot)
    ws:_recv({ op = 0, t = "MESSAGE_CREATE", s = 2, d = { id = "9", channel_id = "C", content = "!kick 77 spam", author = { id = "U" } } })
    eq(mock.http.last().method, "DELETE")
    eq(mock.http.last().url, "https://discord.com/api/v10/guilds/GUILD/members/77")
    eq(mock.http.last().h["x-audit-log-reason"], "spam")
    ws:_recv({ op = 0, t = "MESSAGE_REACTION_ADD", s = 3, d = { user_id = "U", channel_id = "C", message_id = "9", emoji = { name = "party", id = "5" } } })
    eq(seen, "party:5")
    ws:_recv({ op = 0, t = "GUILD_MEMBER_ADD", s = 4, d = { guild_id = "GUILD", user = { id = "55" } } })
    eq(mock.http.last().url, "https://discord.com/api/v10/guilds/GUILD/members/55/roles/123")
end)

test("README: autocomplete, button and modal handlers", function()
    T.fresh()
    installHttp()
    local bot = dsBot("TOKEN")
    local tags = { rules = "be nice" }
    bot:SlashCommand("tag", "Show a tag", { disFlip.option("string", "name", "Tag name", { autocomplete = true }) }, function(ctx)
        ctx:Reply(tags[ctx:GetOption("name")] or "unknown tag")
    end)
    bot:OnAutocomplete("tag", function(ctx) ctx:AutocompleteFrom({ "rules", "faq", "ranks", "donate" }) end)
    bot:OnComponent("wave:*", function(ctx)
        ctx:Update({ content = "waved back by " .. ctx.user.username, components = {} })
    end)
    bot:OnModal("bugform", function(ctx)
        ctx:Defer(true)
        ctx:Reply("Thanks, got: " .. ctx.fields.what)
    end)
    bot:initWss(disFlip.intents.GUILDS)
    local _, ws = boot(bot)

    ws:_recv({ op = 0, t = "INTERACTION_CREATE", s = 2, d = { id = "A", token = "AT", application_id = "901", type = 4,
        data = { name = "tag", options = { { type = 3, name = "name", value = "r", focused = true } } } } })
    local names = {}
    for _, c in ipairs(mock.http.last().json.data.choices) do names[#names + 1] = c.name end
    eq(names, { "rules", "ranks" })

    ws:_recv({ op = 0, t = "INTERACTION_CREATE", s = 3, d = { id = "B", token = "BT", application_id = "901", type = 3,
        member = { user = { id = "U", username = "alice" } }, data = { custom_id = "wave:1", component_type = 2 } } })
    eq(mock.http.last().json.type, 7)
    eq(mock.http.last().json.data.content, "waved back by alice")

    ws:_recv({ op = 0, t = "INTERACTION_CREATE", s = 4, d = { id = "C", token = "CT", application_id = "901", type = 5,
        data = { custom_id = "bugform", components = { { type = 18, component = { type = 4, custom_id = "what", value = "crash" } } } } } })
    mock.advance(0.1)
    local last = mock.http.last()
    eq(last.method, "PATCH")
    eq(last.json.content, "Thanks, got: crash")
    bot:Shutdown()
end)
