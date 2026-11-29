local T = ...
local test, eq, ok = T.test, T.eq, T.ok
local mock = T.mock

T.suite("json")

test("empty table encodes as [] unless marked as object", function()
    local d = T.fresh()
    eq(d.json.encode({}), "[]")
    eq(d.json.encode(d.json.object({})), "{}")
    eq(d.json.encode({ allowed_mentions = d.json.object({}) }), '{"allowed_mentions":{}}')
end)

test("null marker survives, nil fields are dropped", function()
    local d = T.fresh()
    eq(d.json.encode({ a = d.null, b = nil, c = 1 }), '{"a":null,"c":1}')
end)

test("strings are escaped", function()
    local d = T.fresh()
    eq(d.json.encode({ s = 'a"b\\c\n\t' }), '{"s":"a\\"b\\\\c\\n\\t"}')
    eq(d.json.encode("\1"), '"\\u0001"')
end)

test("snowflake strings stay strings, integers have no exponent", function()
    local d = T.fresh()
    eq(d.json.encode({ id = "175928847299117063" }), '{"id":"175928847299117063"}')
    eq(d.json.encode(56052435), "56052435")
    eq(d.json.encode(2 ^ 40), "1099511627776")
    eq(d.json.encode(0.5), "0.5")
end)

test("arrays, nested objects, keys are sorted deterministically", function()
    local d = T.fresh()
    eq(d.json.encode({ b = { 1, 2, 3 }, a = { x = true } }), '{"a":{"x":true},"b":[1,2,3]}')
end)

test("decode keeps string keys and does not turn ids into numbers", function()
    local d = T.fresh()
    local t = d.json.decode('{"123":{"name":"x"}}')
    ok(t["123"], "key must stay a string")
    eq(t[123], nil)
end)

test("urlEncode and buildQuery", function()
    local d = T.fresh()
    eq(d.urlEncode("a b/\195\188"), "a%20b%2F%C3%BC")
    eq(d.buildQuery({ limit = 50, after = "123" }), "?after=123&limit=50")
    eq(d.buildQuery({}), "")
    eq(d.buildQuery({ wait = true }), "?wait=true")
end)

test("valid UTF-8 (2, 3 and 4 byte characters) passes through untouched", function()
    local d = T.fresh()
    local s = "h\xC3\xA9llo \xE2\x82\xAC \xF0\x9F\x98\x80 \xD0\x9F\xD1\x80"
    eq(d.json.encode({ s = s }), '{"s":"' .. s .. '"}')
    eq(d.sanitizeUtf8(s), s)
end)

test("invalid UTF-8 is replaced by U+FFFD, so the body is always valid", function()
    local d = T.fresh()
    local R = "\xEF\xBF\xBD"
    eq(d.sanitizeUtf8("ab\xC3"), "ab" .. R, "half cut 2 byte character at the end")
    eq(d.sanitizeUtf8("\xE2\x82"), R .. R, "half cut 3 byte character")
    eq(d.sanitizeUtf8("a\xFFb"), "a" .. R .. "b", "never valid byte")
    eq(d.sanitizeUtf8("a\x80b"), "a" .. R .. "b", "stray continuation byte")
    eq(d.sanitizeUtf8("\xC0\x80"), R .. R, "overlong encoding")
    eq(d.sanitizeUtf8("\xED\xA0\x80"), R .. R .. R, "UTF-16 surrogate")
    eq(d.sanitizeUtf8("\xF4\x90\x80\x80"), R .. R .. R .. R, "above U+10FFFF")
    eq(d.sanitizeUtf8("\xC3x"), R .. "x", "a good byte after a bad lead survives")
    eq(d.json.encode({ s = "n\xC3" }), '{"s":"n' .. R .. '"}')
end)

test("a body with an invalid string is sent as valid UTF-8", function()
    local d = T.fresh()
    mock.autoReply(200, {})
    d.sendMessage("T", "1", "player \xE2\x82")
    local body = mock.http.last().body
    ok(not body:find("\xE2\x82\"", 1, true), "no cut sequence left in the body")
    ok(body:find("\xEF\xBF\xBD", 1, true))
end)
