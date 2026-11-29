local T = ...
local test, eq, ok = T.test, T.eq, T.ok
local mock = T.mock

T.suite("commands")

local BASE = "https://discord.com/api/v10"

local function last() return mock.http.last() end

local function setup()
    local d = T.fresh()
    mock.autoReply(200, { id = "1" })
    return d
end

local function slash(name, options, extra)
    local i = {
        id = "I1", token = "ITOKEN", application_id = "APP", type = 2, guild_id = "G1", channel_id = "C1",
        member = { user = { id = "U1", username = "alice" }, permissions = "2048" },
        data = { id = "CMD", name = name, type = 1, options = options }
    }
    for k, v in pairs(extra or {}) do i[k] = v end
    return i
end

----------------------------------------------------------------------
-- option / command validation
----------------------------------------------------------------------

test("option: choices are validated per type", function()
    local d = setup()
    T.throws(function() d.option("boolean", "flag", "x", { choices = { "a" } }) end, "only string, integer and number")
    T.throws(function() d.option("string", "c", "x", { choices = { { name = "n", value = 5 } } }) end, "needs a string value")
    T.throws(function() d.option("integer", "c", "x", { choices = { { name = "n", value = "5" } } }) end, "needs a number value")
    T.throws(function() d.option("string", "c", "x", { choices = { { name = "n", value = string.rep("v", 101) } } }) end, "longer than 100")
    local many = {}
    for i = 1, 26 do many[i] = "c" .. i end
    T.throws(function() d.option("string", "c", "x", { choices = many }) end, "at most 25 choices")
    T.throws(function() d.option("string", "c", "x", { choices = { "a" }, autocomplete = true }) end, "cannot be combined")
    T.throws(function() d.option("user", "u", "x", { autocomplete = true }) end, "only string, integer and number")
    local o = d.option("integer", "n", "x", { choices = { { name = "one", value = 1 }, { name = "two", value = 2 } } })
    eq(o.choices[2], { name = "two", value = 2 })
    eq(d.option("string", "s", "x", { autocomplete = true }).autocomplete, true)
end)

test("option and command: empty names and too many options are refused", function()
    local d = setup()
    T.throws(function() d.option("string", "", "x") end, "needs a name")
    T.throws(function() d.slashCommand("", "x") end, "needs a name")
    local opts = {}
    for i = 1, 26 do opts[i] = d.option("string", "o" .. i, "x") end
    T.throws(function() d.slashCommand("big", "x", opts) end, "at most 25 options")
    T.throws(function() d.option("subcommand", "sub", "x", { options = opts }) end, "at most 25 sub options")
end)

test("context menu commands: names may have capitals and spaces, up to 32 characters", function()
    local d = setup()
    eq(d.userCommand("Show Profile").name, "Show Profile")
    eq(d.userCommand("Show Profile").type, 2)
    eq(d.messageCommand("Report message", { default_member_permissions = d.permissions.MANAGE_MESSAGES }).default_member_permissions, "8192")
    eq(d.messageCommand("Report message").type, 3)
    T.throws(function() d.userCommand("") end, "1 to 32")
    T.throws(function() d.messageCommand(string.rep("x", 33)) end, "1 to 32")
    eq(d.userCommand(string.rep("é", 32)).name, string.rep("é", 32), "characters, not bytes")
end)

test("validateCommands finds duplicates and count limits", function()
    local d = setup()
    eq(d.validateCommands({ d.slashCommand("a", "x"), d.userCommand("a"), d.messageCommand("a") }), {})
    T.contains(d.validateCommands({ d.slashCommand("a", "x"), d.slashCommand("a", "y") })[1], "defined twice")
    local many = {}
    for i = 1, 101 do many[i] = d.slashCommand("c" .. i, "x") end
    T.contains(d.validateCommands(many)[1], "at most 100 slash")
    local menus = {}
    for i = 1, 16 do menus[i] = d.userCommand("u" .. i) end
    T.contains(d.validateCommands(menus)[1], "15 user")
    eq(d.validateCommands(nil), {})
end)

test("registerCommands warns about invalid command lists but still sends", function()
    local d = setup()
    d.registerCommands("T", "APP", { d.slashCommand("a", "x"), d.slashCommand("a", "y") })
    eq(last().method, "PUT")
    local found = false
    for _, line in ipairs(mock.printed) do if line:find("defined twice", 1, true) then found = true end end
    ok(found)
end)

test("textInput and select validation", function()
    local d = setup()
    T.throws(function() d.textInput("id", "L", "huge") end, "short")
    T.throws(function() d.textInput(string.rep("x", 101), "L") end, "100 characters")
    T.throws(function() d.textInput("id", "L", "short", { max_length = 5000 }) end, "max_length")
    T.throws(function() d.textInput("id", "L", "short", { max_length = 0 }) end, "max_length")
    T.throws(function() d.textInput("id", "L", "short", { min_length = 10, max_length = 5 }) end, "min_length")
    eq(#d.textInput("id", "L", "short", { placeholder = string.rep("p", 200) }).placeholder, 100)
    eq(#d.textInput("id", "L", "short", { value = string.rep("v", 50), max_length = 10 }).value, 10)
    T.throws(function() d.userSelect("id", { min_values = 3, max_values = 2 }) end, "larger than")
    T.throws(function() d.userSelect("id", { max_values = 26 }) end, "max_values")
    T.throws(function() d.userSelect("id", { min_values = -1 }) end, "min_values")
    eq(#d.roleSelect("id", { placeholder = string.rep("p", 200) }).placeholder, 150)
end)

----------------------------------------------------------------------
-- autocomplete
----------------------------------------------------------------------

test("filterChoices: prefix matches first, then contains, case-insensitive, capped", function()
    local d = setup()
    eq(d.filterChoices({ "banana", "Apple", "pineapple", "apricot" }, "ap"), { "Apple", "apricot", "pineapple" })
    eq(d.filterChoices({ "a", "b", "c" }, ""), { "a", "b", "c" })
    eq(d.filterChoices({ "a", "b", "c" }, nil, 2), { "a", "b" })
    eq(d.filterChoices({ { name = "Red", value = 1 }, { name = "Blue", value = 2 } }, "BL"), { { name = "Blue", value = 2 } })
    eq(d.filterChoices({ "x" }, "zzz"), {})
    eq(d.filterChoices(nil, "a"), {})
    local many = {}
    for i = 1, 40 do many[i] = "item" .. i end
    eq(#d.filterChoices(many, "item"), 25)
    eq(#d.filterChoices(many, "item", 100), 25)
    eq(d.filterChoices({ 10, 20, 15 }, "1"), { 10, 15 })
end)

test("autocomplete answers: numbers stay numbers, texts are cut, over 25 warns once", function()
    local d = setup()
    local i = { id = "I", token = "T", type = 4 }
    d.interactionAutocomplete(i, { 5, "text", { name = string.rep("n", 120), value = string.rep("v", 120) } })
    local c = T.lastBody().data.choices
    eq(c[1], { name = "5", value = 5 })
    eq(c[2], { name = "text", value = "text" })
    eq(#c[3].name, 100)
    eq(#c[3].value, 100)
    local many = {}
    for n = 1, 30 do many[n] = "c" .. n end
    d.interactionAutocomplete(i, many)
    d.interactionAutocomplete(i, many)
    eq(#T.lastBody().data.choices, 25)
    local notes = 0
    for _, line in ipairs(mock.printed) do if line:find("at most 25 choices", 1, true) then notes = notes + 1 end end
    eq(notes, 1)
end)

test("ctx:AutocompleteFrom filters by the focused value", function()
    local d = setup()
    local ctx = d.newContext("T", { id = "I", token = "T", type = 4, data = { name = "tag", options = {
        { type = 3, name = "name", value = "ru", focused = true } } } })
    ctx:AutocompleteFrom({ "rust", "ruby", "lua", "peru" })
    eq(T.lastBody().data.choices, { { name = "rust", value = "rust" }, { name = "ruby", value = "ruby" }, { name = "peru", value = "peru" } })
end)

test("autocomplete handler through dsBot-style router answers without acking twice", function()
    local d = setup()
    local r = d.createRouter("T", { autoDefer = false })
    r:autocomplete("tag", function(ctx) ctx:AutocompleteFrom({ "a1", "b2" }) end)
    r:handle({ id = "I", token = "IT", type = 4, application_id = "APP", data = { name = "tag", options = {
        { type = 3, name = "name", value = "a", focused = true } } } })
    eq(mock.http.count(), 1)
    eq(T.lastBody().data.choices, { { name = "a1", value = "a1" } })
end)

----------------------------------------------------------------------
-- context menu commands end to end
----------------------------------------------------------------------

test("user and message context commands reach their own handlers", function()
    local d = setup()
    local r = d.createRouter("T", { autoDefer = false })
    local seen = {}
    r:userCommand("Show Profile", function(ctx)
        local user, member = ctx:GetTarget()
        seen[#seen + 1] = "user:" .. user.username
        ctx:Reply("profile of " .. user.username, true)
    end)
    r:messageCommand("Report", function(ctx)
        seen[#seen + 1] = "message:" .. ctx:GetTarget().content
        ctx:Reply("reported", true)
    end)
    r:handle({ id = "I1", token = "T1", application_id = "APP", type = 2, data = { name = "Show Profile", type = 2, target_id = "U9",
        resolved = { users = { U9 = { id = "U9", username = "bob" } } } } })
    r:handle({ id = "I2", token = "T2", application_id = "APP", type = 2, data = { name = "Report", type = 3, target_id = "M7",
        resolved = { messages = { M7 = { id = "M7", content = "bad" } } } } })
    eq(seen, { "user:bob", "message:bad" })
    eq(mock.http.log[1].json.data.flags, 64)
    eq(mock.http.log[2].json.data.content, "reported")
end)

----------------------------------------------------------------------
-- ctx helpers
----------------------------------------------------------------------

test("ctx:RequireGuild and RequirePermission answer ephemeral and return false", function()
    local d = setup()
    local dm = d.newContext("T", { id = "I", token = "IT", application_id = "APP", type = 2, user = { id = "U" }, data = { name = "x", type = 1 } })
    eq(dm:IsGuild(), false)
    eq(dm:RequireGuild(), false)
    eq(T.lastBody().data.content, "This only works in a server.")
    eq(T.lastBody().data.flags, 64)

    mock.http.clear()
    local ctx = d.newContext("T", slash("x"))
    eq(ctx:IsGuild(), true)
    eq(ctx:RequireGuild(), true)
    eq(mock.http.count(), 0)
    eq(ctx:RequirePermission("SEND_MESSAGES"), true)
    eq(ctx:RequirePermission("BAN_MEMBERS", "no way"), false)
    eq(T.lastBody().data.content, "no way")
end)

test("ctx resolved shortcuts", function()
    local d = setup()
    local ctx = d.newContext("T", slash("x", {
        { type = 6, name = "who", value = "U2" },
        { type = 7, name = "where", value = "C2" },
        { type = 8, name = "rank", value = "R2" },
        { type = 11, name = "file", value = "A1" },
    }, { data = { name = "x", type = 1, options = {
        { type = 6, name = "who", value = "U2" }, { type = 7, name = "where", value = "C2" },
        { type = 8, name = "rank", value = "R2" }, { type = 11, name = "file", value = "A1" } },
        resolved = { users = { U2 = { id = "U2" } }, members = { U2 = { nick = "n" } }, channels = { C2 = { id = "C2" } },
            roles = { R2 = { id = "R2" } }, attachments = { A1 = { id = "A1" } } } } }))
    local u, m = ctx:GetUser("who")
    eq(u.id, "U2")
    eq(m.nick, "n")
    eq(ctx:GetChannel("where").id, "C2")
    eq(ctx:GetRole("rank").id, "R2")
    eq(ctx:GetAttachment("file").id, "A1")
end)

test("a failing interaction handler is reported with its name and answered", function()
    local d = setup()
    local r = d.createRouter("T", { autoDefer = false })
    r:command("boom", function() error("handler exploded") end)
    r:handle(slash("boom"))
    eq(#mock.errors, 1)
    T.contains(mock.errors[1], "handler of interaction boom")
    T.contains(mock.errors[1], "handler exploded")
    mock.errors = {}
    eq(mock.http.count(), 1, "the user got the error reply")
end)
