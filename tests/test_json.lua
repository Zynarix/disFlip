local T = ...
local test, eq, ok = T.test, T.eq, T.ok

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
