local T = ...
local test, eq, ok = T.test, T.eq, T.ok

T.suite("smoke")

test("library loads outside the game", function()
    local d = T.fresh()
    ok(d, "disFlip global")
    ok(dsBot, "dsBot global")
    eq(type(d.sendMessage), "function")
    eq(type(d.formatEmbed), "function")
end)

test("legacy formatEmbed shape is preserved", function()
    local d = T.fresh()
    local e = d.formatEmbed("T", "D", 255, "F")
    eq(e.title, "T")
    eq(e.description, "D")
    eq(e.color, 255)
    eq(e.footer, { text = "F" })
    ok(e.timestamp:match("^%d%d%d%d%-%d%d%-%d%dT%d%d:%d%d:%d%dZ$"), "timestamp format")
end)

test("intents and opcodes are exposed", function()
    local d = T.fresh()
    eq(d.intents.GUILDS, 1)
    eq(d.intents.GUILD_MESSAGES, 512)
    eq(d.intents.MESSAGE_CONTENT, 32768)
    eq(d.op.heartbeat, 1)
    eq(d.op.resume, 6)
end)
