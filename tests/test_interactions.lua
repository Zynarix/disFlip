local T = ...
local test, eq, ok = T.test, T.eq, T.ok
local mock = T.mock

T.suite("interactions")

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
-- command definitions
----------------------------------------------------------------------

test("slashCommand builds a definition, required options first", function()
    local d = setup()
    local cmd = d.slashCommand("say", "Repeat text", {
        d.option("integer", "times", "How often", { min_value = 1, max_value = 5 }),
        d.option("string", "text", "What to say", { required = true }),
    }, { default_member_permissions = d.permissions.MANAGE_MESSAGES })
    eq(cmd.type, 1)
    eq(cmd.name, "say")
    eq(cmd.options[1].name, "text")
    eq(cmd.options[1].required, true)
    eq(cmd.options[2].name, "times")
    eq(cmd.options[2].type, 4)
    eq(cmd.options[2].min_value, 1)
    eq(cmd.default_member_permissions, "8192")
end)

test("command and option names are validated", function()
    local d = setup()
    d.throws = nil
    T.throws(function() d.slashCommand("Bad Name", "x") end, "lowercase")
    T.throws(function() d.slashCommand("ok", "") end, "description")
    T.throws(function() d.option("string", "UPPER", "x") end, "lowercase")
    T.throws(function() d.option("bogus", "x", "x") end, "unknown option type")
end)

test("option choices accept plain values", function()
    local d = setup()
    local o = d.option("string", "color", "pick", { choices = { "red", { name = "Blue", value = "b" } } })
    eq(o.choices, { { name = "red", value = "red" }, { name = "Blue", value = "b" } })
end)

test("subcommands keep their options nested", function()
    local d = setup()
    local cmd = d.slashCommand("admin", "Admin tools", {
        d.option("subcommand", "ban", "Ban someone", { options = { d.option("user", "target", "Who", { required = true }) } })
    })
    eq(cmd.options[1].type, 1)
    eq(cmd.options[1].options[1].type, 6)
end)

test("context menu command definitions", function()
    local d = setup()
    eq(d.userCommand("Get info"), { type = 2, name = "Get info" })
    eq(d.messageCommand("Report"), { type = 3, name = "Report" })
end)

test("registerCommands: bulk overwrite global, application id is looked up once", function()
    local d = T.fresh()
    mock.http.handler = function(req)
        if req.url:find("/applications/@me", 1, true) then return { code = 200, body = { id = "APP9" } } end
        return { code = 200, body = {} }
    end
    local res
    d.registerCommands("T", nil, { d.slashCommand("ping", "Pong") }, function(s, data, st) res = { s, st } end)
    eq(mock.http.log[1].url, BASE .. "/applications/@me")
    eq(mock.http.log[2].method, "PUT")
    eq(mock.http.log[2].url, BASE .. "/applications/APP9/commands")
    eq(mock.http.log[2].json[1].name, "ping")
    eq(res, { true, 200 })
    d.registerCommands("T", nil, {}, "G1")
    eq(mock.http.count(), 3, "application id is cached")
    eq(last().url, BASE .. "/applications/APP9/guilds/G1/commands")
    eq(last().body, "[]", "no commands = empty array")
end)

test("registerCommands with a known application id", function()
    local d = setup()
    d.registerCommands("T", "APP", { d.slashCommand("a", "b") }, "G1")
    eq(mock.http.count(), 1)
    eq(last().url, BASE .. "/applications/APP/guilds/G1/commands")
end)

test("registerCommand, getCommands, deleteCommand", function()
    local d = setup()
    d.registerCommand("T", "APP", d.slashCommand("a", "b"))
    eq(last().method, "POST")
    eq(last().url, BASE .. "/applications/APP/commands")
    d.getCommands("T", "APP", "G1")
    eq(last().url, BASE .. "/applications/APP/guilds/G1/commands")
    d.deleteCommand("T", "APP", "77")
    eq(last().method, "DELETE")
    eq(last().url, BASE .. "/applications/APP/commands/77")
end)

test("registerCommands passes a failed application lookup to the callback", function()
    local d = T.fresh()
    mock.autoReply(401, { message = "401: Unauthorized" })
    local res
    d.registerCommands("T", nil, {}, function(s, data, st) res = { s, st } end)
    eq(res, { false, 401 })
end)

----------------------------------------------------------------------
-- components
----------------------------------------------------------------------

test("buttons: styles, links, emoji, validation", function()
    local d = setup()
    eq(d.button("Go", "PRIMARY", "go"), { type = 2, style = 1, label = "Go", custom_id = "go" })
    eq(d.button("Del", "DANGER", "del", { disabled = true }).disabled, true)
    eq(d.button("Docs", "LINK", "https://x.y"), { type = 2, style = 5, label = "Docs", url = "https://x.y" })
    eq(d.button("Hi", 3, "id", { emoji = "party:123" }).emoji, { name = "party", id = "123" })
    eq(d.button("Hi", 3, "id", { emoji = "\240\159\145\141" }).emoji, { name = "\240\159\145\141" })
    T.throws(function() d.button("x", "PRIMARY") end, "custom_id")
    T.throws(function() d.button("x", "NOPE", "id") end, "unknown button style")
    T.throws(function() d.button("x", "PRIMARY", string.rep("a", 101)) end, "100")
end)

test("string select", function()
    local d = setup()
    local s = d.stringSelect("pick", { d.selectOption("One", "1", "first"), "two" }, { placeholder = "Choose", max_values = 2 })
    eq(s.type, 3)
    eq(s.custom_id, "pick")
    eq(s.placeholder, "Choose")
    eq(s.max_values, 2)
    eq(s.options, { { label = "One", value = "1", description = "first" }, { label = "two", value = "two" } })
    T.throws(function() d.stringSelect("x", {}) end, "1 to 25")
end)

test("user/role/mentionable/channel selects", function()
    local d = setup()
    eq(d.userSelect("u").type, 5)
    eq(d.roleSelect("r").type, 6)
    eq(d.mentionableSelect("m").type, 7)
    local c = d.channelSelect("c", { channel_types = { 0, 2 } })
    eq(c.type, 8)
    eq(c.channel_types, { 0, 2 })
end)

test("actionRow rules: 5 buttons or one select", function()
    local d = setup()
    local b = function(i) return d.button("b" .. i, "PRIMARY", "b" .. i) end
    local row = d.actionRow(b(1), b(2))
    eq(row.type, 1)
    eq(#row.components, 2)
    eq(#d.actionRow({ b(1), b(2), b(3) }).components, 3)
    T.throws(function() d.actionRow(b(1), b(2), b(3), b(4), b(5), b(6)) end, "5 buttons")
    T.throws(function() d.actionRow(b(1), d.userSelect("u")) end, "single select")
    T.throws(function() d.actionRow(d.userSelect("u"), d.roleSelect("r")) end, "single select")
    T.throws(function() d.actionRow() end, "empty")
end)

test("components survive JSON encoding in a message payload", function()
    local d = setup()
    d.sendMessageEx("T", "5", {
        content = "pick",
        components = {
            d.actionRow(d.button("A", "PRIMARY", "a"), d.button("B", "LINK", "https://b.c")),
            d.actionRow(d.stringSelect("s", { "x", "y" })),
        }
    })
    local b = T.lastBody()
    eq(b.components[1].components[2].url, "https://b.c")
    eq(b.components[2].components[1].options[2].value, "y")
end)

test("modal wraps inputs in labels", function()
    local d = setup()
    local m = d.modal("report", "Bug report", {
        d.textInput("what", "What happened?", "paragraph", { max_length = 500, required = true, placeholder = "..." }),
        d.textInput("where", "Where?"),
        d.stringSelect("sev", { "low", "high" }, { label = "Severity" }),
    })
    eq(m.custom_id, "report")
    eq(m.title, "Bug report")
    eq(m.components[1].type, 18)
    eq(m.components[1].label, "What happened?")
    eq(m.components[1].component.type, 4)
    eq(m.components[1].component.style, 2)
    eq(m.components[1].component.max_length, 500)
    eq(m.components[1].component.label, nil, "label text lives in the Label wrapper")
    eq(m.components[2].component.style, 1)
    eq(m.components[3].label, "Severity")
    T.throws(function() d.modal("x", "t", {}) end, "1 to 5")
end)

test("modalValues reads labels, rows and selects", function()
    local d = setup()
    local vals = d.modalValues({
        components = {
            { type = 18, component = { type = 4, custom_id = "what", value = "it broke" } },
            { type = 1, components = { { type = 4, custom_id = "where", value = "here" } } },
            { type = 18, component = { type = 3, custom_id = "sev", values = { "high" } } },
        }
    })
    eq(vals, { what = "it broke", where = "here", sev = { "high" } })
end)

----------------------------------------------------------------------
-- responses
----------------------------------------------------------------------

test("reply / defer / update / modal / autocomplete callbacks use the right type", function()
    local d = setup()
    local i = slash("x")
    d.interactionReply(i, "hello")
    eq(last().url, BASE .. "/interactions/I1/ITOKEN/callback")
    eq(last().h["authorization"], nil, "interaction callbacks need no bot token")
    eq(T.lastBody(), { type = 4, data = { content = "hello" } })

    d.interactionReply(i, { content = "secret" }, true)
    eq(T.lastBody().data.flags, 64)

    d.interactionDefer(i)
    eq(T.lastBody(), { type = 5 })
    d.interactionDefer(i, true)
    eq(T.lastBody(), { type = 5, data = { flags = 64 } })

    d.interactionDeferUpdate(i)
    eq(T.lastBody(), { type = 6 })

    d.interactionUpdate(i, { content = "changed", components = {} })
    eq(T.lastBody().type, 7)
    eq(T.lastBody().data.content, "changed")

    d.interactionModal(i, d.modal("m", "T", { d.textInput("a", "A") }))
    eq(T.lastBody().type, 9)
    eq(T.lastBody().data.custom_id, "m")

    d.interactionAutocomplete(i, { "one", { name = "Two", value = 2 } })
    eq(T.lastBody(), { type = 8, data = { choices = { { name = "one", value = "one" }, { name = "Two", value = 2 } } } })
    d.interactionAutocomplete(i, {})
    ok(last().body:find('"choices":[]', 1, true), "empty choices must stay an array")
end)

test("ephemeral does not double the flag", function()
    local d = setup()
    d.interactionReply(slash("x"), { content = "a", flags = 64 }, true)
    eq(T.lastBody().data.flags, 64)
end)

test("original response and followups use the webhook endpoints", function()
    local d = setup()
    local i = slash("x")
    d.interactionEditOriginal(i, "edited")
    eq(last().method, "PATCH")
    eq(last().url, BASE .. "/webhooks/APP/ITOKEN/messages/@original")
    eq(T.lastBody(), { content = "edited" })
    eq(last().h["authorization"], nil)
    d.interactionDeleteOriginal(i)
    eq(last().method, "DELETE")
    eq(last().url, BASE .. "/webhooks/APP/ITOKEN/messages/@original")
    d.interactionFollowup(i, "more", true)
    eq(last().method, "POST")
    eq(last().url, BASE .. "/webhooks/APP/ITOKEN")
    eq(T.lastBody(), { content = "more", flags = 64 })
    d.interactionEditFollowup(i, "55", "edit")
    eq(last().url, BASE .. "/webhooks/APP/ITOKEN/messages/55")
    d.interactionDeleteFollowup(i, "55")
    eq(last().method, "DELETE")
end)

test("responses need an interaction payload", function()
    local d = setup()
    T.throws(function() d.interactionReply({}, "x") end, "INTERACTION_CREATE")
end)

test("interaction responses report to the callback", function()
    local d = setup()
    local res
    d.interactionReply(slash("x"), "hi", function(s, data, st) res = { s, st } end)
    eq(res, { true, 200 })
    mock.autoReply(404, { message = "Unknown interaction", code = 10062 })
    d.interactionReply(slash("x"), "hi", function(s, data, st) res = { s, st, data.code } end)
    eq(res, { false, 404, 10062 })
end)

----------------------------------------------------------------------
-- context
----------------------------------------------------------------------

test("context exposes user, options, subcommand path", function()
    local d = setup()
    local i = slash("admin", { { type = 2, name = "users", options = { { type = 1, name = "ban", options = {
        { type = 6, name = "target", value = "U9" },
        { type = 3, name = "why", value = "spam" },
        { type = 4, name = "days", value = 3 },
    } } } } }, { data = nil })
    i.data = { id = "CMD", name = "admin", type = 1, resolved = { users = { U9 = { id = "U9", username = "bob" } } }, options = { { type = 2, name = "users", options = { { type = 1, name = "ban", options = {
        { type = 6, name = "target", value = "U9" },
        { type = 3, name = "why", value = "spam" },
        { type = 4, name = "days", value = 3 },
    } } } } } }
    local ctx = d.newContext("T", i)
    eq(ctx:CommandPath(), "admin users ban")
    eq(ctx.user.username, "alice")
    eq(ctx.guild_id, "G1")
    eq(ctx.channel_id, "C1")
    eq(ctx:GetOption("why"), "spam")
    eq(ctx:GetOption("days"), 3)
    eq(ctx:GetOption("missing", "dflt"), "dflt")
    eq(ctx:GetResolved("target").username, "bob")
    ok(ctx:HasPermission("SEND_MESSAGES"))
    ok(not ctx:HasPermission("BAN_MEMBERS"))
end)

test("context of a DM interaction uses interaction.user", function()
    local d = setup()
    local ctx = d.newContext("T", { id = "I", token = "T", type = 2, user = { id = "U2", username = "dm" }, data = { name = "ping" } })
    eq(ctx.user.id, "U2")
    eq(ctx.guild_id, nil)
end)

test("Reply, then Reply again becomes a followup", function()
    local d = setup()
    local ctx = d.newContext("T", slash("ping"))
    ctx:Reply("pong")
    eq(last().url, BASE .. "/interactions/I1/ITOKEN/callback")
    ctx:Reply("again")
    eq(last().url, BASE .. "/webhooks/APP/ITOKEN")
    ctx:Followup("third", true)
    eq(T.lastBody().flags, 64)
end)

test("Defer, then Reply edits the original, then further Replies are followups", function()
    local d = setup()
    local ctx = d.newContext("T", slash("slow"))
    ctx:Defer()
    eq(T.lastBody().type, 5)
    ctx:Reply("done")
    eq(last().method, "PATCH")
    eq(last().url, BASE .. "/webhooks/APP/ITOKEN/messages/@original")
    ctx:Reply("extra")
    eq(last().method, "POST")
    eq(last().url, BASE .. "/webhooks/APP/ITOKEN")
end)

test("Defer twice reports an error instead of sending twice", function()
    local d = setup()
    local ctx = d.newContext("T", slash("slow"))
    ctx:Defer()
    local n = mock.http.count()
    local res
    ctx:Defer(function(s) res = s end)
    eq(res, false)
    eq(mock.http.count(), n)
end)

test("Followup before any response is the response", function()
    local d = setup()
    local ctx = d.newContext("T", slash("x"))
    ctx:Followup("hi")
    eq(last().url, BASE .. "/interactions/I1/ITOKEN/callback")
end)

test("Edit and Delete work on the original response", function()
    local d = setup()
    local ctx = d.newContext("T", slash("x"))
    ctx:Reply("one")
    ctx:Edit("two")
    eq(last().method, "PATCH")
    ctx:Delete()
    eq(last().method, "DELETE")
end)

test("component context: Update edits the message, DeferUpdate acknowledges", function()
    local d = setup()
    local i = { id = "I2", token = "TK", application_id = "APP", type = 3, channel_id = "C1", member = { user = { id = "U1" } },
        message = { id = "M1" }, data = { custom_id = "btn:5", component_type = 2 } }
    local ctx = d.newContext("T", i)
    eq(ctx.customId, "btn:5")
    ctx:Update({ content = "clicked", components = {} })
    eq(T.lastBody().type, 7)
    local ctx2 = d.newContext("T", i)
    ctx2:DeferUpdate()
    eq(T.lastBody(), { type = 6 })
    ctx2:Edit("later")
    eq(last().url, BASE .. "/webhooks/APP/TK/messages/@original")
end)

test("select menu values reach the context", function()
    local d = setup()
    local ctx = d.newContext("T", { id = "I", token = "T", type = 3, data = { custom_id = "sel", component_type = 3, values = { "a", "b" } } })
    eq(ctx.values, { "a", "b" })
end)

test("modal submit exposes fields", function()
    local d = setup()
    local ctx = d.newContext("T", { id = "I", token = "T", type = 5, data = { custom_id = "report", components = {
        { type = 18, component = { type = 4, custom_id = "what", value = "bug" } } } } })
    eq(ctx.customId, "report")
    eq(ctx.fields, { what = "bug" })
end)

test("Modal as first response only", function()
    local d = setup()
    local ctx = d.newContext("T", slash("x"))
    ctx:Modal(d.modal("m", "T", { d.textInput("a", "A") }))
    eq(T.lastBody().type, 9)
    local n = mock.http.count()
    local res
    ctx:Modal(d.modal("m", "T", { d.textInput("a", "A") }), function(s) res = s end)
    eq(res, false)
    eq(mock.http.count(), n)
end)

test("context menu target", function()
    local d = setup()
    local ctx = d.newContext("T", { id = "I", token = "T", type = 2, data = { name = "Report", type = 3, target_id = "M7",
        resolved = { messages = { M7 = { id = "M7", content = "bad" } } } } })
    eq(ctx:GetTarget().content, "bad")
end)

test("autocomplete focused option", function()
    local d = setup()
    local ctx = d.newContext("T", { id = "I", token = "T", type = 4, data = { name = "tag", options = {
        { type = 3, name = "name", value = "ru", focused = true } } } })
    eq(ctx.focused, { name = "name", value = "ru", type = 3 })
    ctx:Autocomplete({ "rust", "ruby" })
    eq(T.lastBody().type, 8)
end)

----------------------------------------------------------------------
-- router
----------------------------------------------------------------------

test("router dispatches commands, components, modals, autocomplete", function()
    local d = setup()
    local r = d.createRouter("T", { autoDefer = false })
    local seen = {}
    r:command("ping", function(ctx) seen[#seen + 1] = "cmd:" .. ctx.name end)
    r:command("admin ban", function(ctx) seen[#seen + 1] = "sub:" .. ctx:CommandPath() end)
    r:component("btn:*", function(ctx) seen[#seen + 1] = "btn:" .. ctx.customId end)
    r:component("exact", function(ctx) seen[#seen + 1] = "exact" end)
    r:modal("report", function(ctx) seen[#seen + 1] = "modal:" .. ctx.fields.what end)
    r:autocomplete("tag", function(ctx) seen[#seen + 1] = "ac:" .. ctx.focused.value end)

    r:handle(slash("ping"))
    r:handle(slash("admin", { { type = 1, name = "ban", options = {} } }))
    r:handle({ id = "I", token = "T", type = 3, data = { custom_id = "btn:42", component_type = 2 } })
    r:handle({ id = "I", token = "T", type = 3, data = { custom_id = "exact", component_type = 2 } })
    r:handle({ id = "I", token = "T", type = 5, data = { custom_id = "report", components = { { type = 18, component = { type = 4, custom_id = "what", value = "bug" } } } } })
    r:handle({ id = "I", token = "T", type = 4, data = { name = "tag", options = { { type = 3, name = "n", value = "ru", focused = true } } } })
    eq(seen, { "cmd:ping", "sub:admin ban", "btn:btn:42", "exact", "modal:bug", "ac:ru" })
end)

test("a command with a subcommand falls back to the plain command handler", function()
    local d = setup()
    local r = d.createRouter("T", { autoDefer = false })
    local hit
    r:command("tools", function(ctx) hit = ctx.subcommand end)
    r:handle(slash("tools", { { type = 1, name = "list", options = {} } }))
    eq(hit, "list")
end)

test("router ignores PING and unknown interactions", function()
    local d = setup()
    local r = d.createRouter("T", { autoDefer = false })
    eq(r:handle({ id = "I", token = "T", type = 1 }), false)
    eq(r:handle(slash("nothing")), false)
    eq(r:handle("garbage"), false)
end)

test("router: a failing handler gets an ephemeral error reply", function()
    local d = setup()
    local r = d.createRouter("T", { autoDefer = false })
    r:command("boom", function() error("bug") end)
    r:handle(slash("boom"))
    eq(#mock.errors, 1)
    mock.errors = {}
    eq(T.lastBody().type, 4)
    eq(T.lastBody().data.flags, 64)
end)

test("router: no error reply if the handler already answered", function()
    local d = setup()
    local r = d.createRouter("T", { autoDefer = false })
    r:command("boom", function(ctx) ctx:Reply("fine"); error("late bug") end)
    r:handle(slash("boom"))
    mock.errors = {}
    eq(mock.http.count(), 1)
end)

test("router auto-defers if the handler is slow, cancels the timer if it answers", function()
    local d = setup()
    local r = d.createRouter("T")
    local held
    r:command("slow", function(ctx) held = ctx end)
    r:command("fast", function(ctx) ctx:Reply("quick") end)
    r:handle(slash("slow"))
    eq(mock.http.count(), 0)
    mock.advance(2.4)
    eq(mock.http.count(), 0)
    mock.advance(0.2)
    eq(mock.http.count(), 1)
    eq(T.lastBody().type, 5)
    held:Reply("finally")
    eq(last().method, "PATCH", "late reply edits the deferred message")

    mock.http.clear()
    r:handle(slash("fast", nil, { id = "I2" }))
    eq(mock.http.count(), 1)
    mock.advance(10)
    eq(mock.http.count(), 1, "no deferral after the handler answered")
    eq(mock.hasTimerLike("DisFlipAD_"), false)
end)

test("router auto-defer of a component interaction does not show a loading state", function()
    local d = setup()
    local r = d.createRouter("T")
    r:component("slowbtn", function() end)
    r:handle({ id = "I9", token = "T", application_id = "APP", type = 3, data = { custom_id = "slowbtn", component_type = 2 } })
    mock.advance(3)
    eq(T.lastBody(), { type = 6 })
end)

test("router attach listens to INTERACTION_CREATE on the gateway", function()
    local d = T.fresh()
    mock.autoReply(200, {})
    local gw = d.startGateway("T", 1)
    local ws = mock.ws.last()
    local r = d.createRouter("T", { autoDefer = false })
    local hit
    r:command("ping", function(ctx) hit = ctx.user.username end)
    r:attach(gw)
    ws:_recv({ op = 0, t = "INTERACTION_CREATE", s = 1, d = slash("ping") })
    eq(hit, "alice")
    r:detach()
    hit = nil
    ws:_recv({ op = 0, t = "INTERACTION_CREATE", s = 2, d = slash("ping") })
    eq(hit, nil)
end)

test("clear removes all handlers", function()
    local d = setup()
    local r = d.createRouter("T", { autoDefer = false })
    r:command("a", function() end)
    r:clear()
    eq(r:handle(slash("a")), false)
end)

----------------------------------------------------------------------
-- review fixes: ephemeral after defer, ack ordering, nested option order
----------------------------------------------------------------------

test("Reply(x, true) after a public Defer deletes the thinking message and answers ephemerally", function()
    local d = setup()
    local ctx = d.newContext("T", slash("slow"))
    ctx:Defer()                      -- public, like the auto-defer
    mock.http.clear()
    ctx:Reply("secret", true)
    eq(mock.http.log[1].method, "DELETE")
    eq(mock.http.log[1].url, BASE .. "/webhooks/APP/ITOKEN/messages/@original")
    eq(mock.http.log[2].method, "POST")
    eq(mock.http.log[2].url, BASE .. "/webhooks/APP/ITOKEN")
    eq(mock.http.log[2].json.content, "secret")
    eq(mock.http.log[2].json.flags, 64)
end)

test("Reply(x, true) after an ephemeral Defer just edits the original", function()
    local d = setup()
    local ctx = d.newContext("T", slash("slow"))
    ctx:Defer(true)
    eq(T.lastBody().data.flags, 64)
    mock.http.clear()
    ctx:Reply("secret", true)
    eq(mock.http.count(), 1)
    eq(last().method, "PATCH")
end)

test("a public Reply after a public Defer is a plain edit", function()
    local d = setup()
    local ctx = d.newContext("T", slash("slow"))
    ctx:Defer()
    mock.http.clear()
    ctx:Reply("hello")
    eq(mock.http.count(), 1)
    eq(last().method, "PATCH")
end)

test("the auto-defer is public, a late ephemeral Reply still ends up private", function()
    local d = setup()
    local r = d.createRouter("T")
    local held
    r:command("slow", function(ctx) held = ctx end)
    r:handle(slash("slow"))
    mock.advance(3)
    eq(T.lastBody().type, 5)
    mock.http.clear()
    held:Reply("private", true)
    eq(mock.http.log[#mock.http.log].json.flags, 64)
    eq(mock.http.log[#mock.http.log].method, "POST")
end)

test("Reply after Defer waits until the defer request has finished", function()
    local d = T.fresh()
    local pending = {}
    mock.http.handler = function(req) pending[#pending + 1] = req end
    local ctx = d.newContext("T", slash("slow"))
    ctx:Defer()
    ctx:Reply("done")
    eq(mock.http.count(), 1, "only the defer was sent")
    mock.http.complete(pending[1], 204, "")
    eq(mock.http.count(), 2, "the edit follows once the defer was answered")
    eq(mock.http.log[2].method, "PATCH")
end)

test("Followup after a failed defer is still sent (not stuck)", function()
    local d = T.fresh()
    local pending = {}
    mock.http.handler = function(req) pending[#pending + 1] = req end
    local ctx = d.newContext("T", slash("slow"))
    ctx:Defer()
    ctx:Followup("later")
    mock.http.fail(pending[1], "x", "boom")
    eq(mock.http.count(), 2)
end)

test("nested options of subcommands and groups are sorted, required first", function()
    local d = setup()
    local cmd = d.slashCommand("admin", "Admin tools", {
        d.option("subcommand", "ban", "Ban", { options = {
            d.option("string", "reason", "Why"),
            d.option("user", "target", "Who", { required = true }),
        } }),
        d.option("group", "tools", "Tools", { options = {
            d.option("subcommand", "kick", "Kick", { options = {
                d.option("string", "note", "Note"),
                d.option("user", "who", "Who", { required = true }),
            } }),
        } }),
    })
    eq(cmd.options[1].options[1].name, "target")
    eq(cmd.options[1].options[2].name, "reason")
    eq(cmd.options[2].options[1].options[1].name, "who")
    eq(cmd.options[2].options[1].options[2].name, "note")
    eq(cmd.options[1].name, "ban", "subcommands keep their order")
end)

test("registerCommands sorts nested options of hand written command tables", function()
    local d = setup()
    mock.http.handler = function() return { code = 200, body = {} } end
    d.registerCommands("T", "APP", { { type = 1, name = "x", description = "x", options = {
        { type = 1, name = "sub", description = "s", options = {
            { type = 3, name = "a", description = "a" },
            { type = 3, name = "b", description = "b", required = true },
        } }
    } } })
    eq(mock.http.last().json[1].options[1].options[1].name, "b")
end)

test("router.onUnhandled is called for an interaction nobody handles", function()
    local d = setup()
    local r = d.createRouter("T", { autoDefer = false })
    local seen
    r.onUnhandled = function(ctx) seen = ctx.name end
    eq(r:handle(slash("nobody")), false)
    eq(seen, "nobody")
end)
