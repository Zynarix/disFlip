-- disFlip test runner.  Usage (from the repository root):  luajit tests/run.lua
-- Exits with code 0 only if every check passed.

local dir = (arg and arg[0] or "tests/run.lua"):match("^(.*)[/\\]run%.lua$") or "."
package.path = dir .. "/?.lua;" .. package.path

local mock = dofile(dir .. "/mock.lua")
mock.root = dir .. "/.."

local T = {}
T.mock = mock

local function fmt(v, depth)
    depth = depth or 0
    if type(v) == "table" then
        if depth > 3 then return "{...}" end
        local keys = {}
        for k in pairs(v) do keys[#keys + 1] = k end
        table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
        local parts = {}
        for _, k in ipairs(keys) do parts[#parts + 1] = tostring(k) .. "=" .. fmt(v[k], depth + 1) end
        return "{" .. table.concat(parts, ", ") .. "}"
    end
    if type(v) == "string" then return string.format("%q", v) end
    return tostring(v)
end
T.fmt = fmt

local function deepEq(a, b)
    if type(a) ~= type(b) then return false end
    if type(a) ~= "table" then return a == b end
    for k, v in pairs(a) do if not deepEq(v, b[k]) then return false end end
    for k in pairs(b) do if a[k] == nil then return false end end
    return true
end

function T.eq(actual, expected, msg)
    if not deepEq(actual, expected) then
        error((msg and (msg .. ": ") or "") .. "expected " .. fmt(expected) .. ", got " .. fmt(actual), 2)
    end
end

function T.ok(v, msg)
    if not v then error(msg or "expected truthy value, got " .. tostring(v), 2) end
end

function T.notOk(v, msg)
    if v then error(msg or "expected falsy value, got " .. fmt(v), 2) end
end

function T.contains(haystack, needle, msg)
    if type(haystack) ~= "string" or not haystack:find(needle, 1, true) then
        error((msg and (msg .. ": ") or "") .. "expected " .. fmt(haystack) .. " to contain " .. fmt(needle), 2)
    end
end

function T.near(a, b, eps, msg)
    if math.abs(a - b) > (eps or 1e-9) then
        error((msg and (msg .. ": ") or "") .. "expected ~" .. tostring(b) .. ", got " .. tostring(a), 2)
    end
end

function T.throws(fn, pattern, msg)
    local ok, err = pcall(fn)
    if ok then error((msg or "expected an error") .. " but none was raised", 2) end
    if pattern and not tostring(err):find(pattern, 1, true) then
        error("expected error containing " .. fmt(pattern) .. ", got " .. fmt(tostring(err)), 2)
    end
end

-- fresh environment with the library loaded
function T.fresh()
    mock.reset()
    return mock.loadLib()
end

-- Helper: parse the last request body
function T.lastBody()
    local r = mock.http.last()
    return r and r.json
end

local tests = {}
local currentSuite = ""
function T.suite(name) currentSuite = name end
function T.test(name, fn) tests[#tests + 1] = { name = currentSuite .. " :: " .. name, fn = fn } end

-- Every file listed here must exist: a missing or misnamed suite is a failure,
-- it is never skipped silently. (Cache tests live in test_gateway, utility tests
-- in test_json / test_rest.)
local suites = {
    "test_smoke",
    "test_json",
    "test_request",
    "test_rest",
    "test_gateway",
    "test_interactions",
    "test_bot",
    "test_compat",
    "test_hardening",
    "test_format",
    "test_hooks",
    "test_objects",
    "test_commands",
    "test_bot2",
    "test_readme",
}

local missing = {}
for _, name in ipairs(suites) do
    local path = dir .. "/" .. name .. ".lua"
    local f = io.open(path, "r")
    if f then
        f:close()
        local chunk = assert(loadfile(path))
        chunk(T)
    else
        missing[#missing + 1] = path
    end
end

local passed, failed = 0, 0
local realPrint = mock.realPrint or print

for _, path in ipairs(missing) do
    failed = failed + 1
    realPrint("FAIL  missing test suite file: " .. path)
end

for _, t in ipairs(tests) do
    mock.reset()
    local ok, err = xpcall(t.fn, function(e) return tostring(e) .. "\n" .. debug.traceback("", 2) end)
    if ok and #mock.errors > 0 then
        ok = false
        err = "unexpected errors reported through ErrorNoHalt: " .. table.concat(mock.errors, " | ")
    end
    if ok then
        passed = passed + 1
    else
        failed = failed + 1
        realPrint("FAIL  " .. t.name)
        realPrint("      " .. tostring(err):gsub("\n", "\n      "))
    end
end

realPrint(string.format("\n%d passed, %d failed, %d total", passed, failed, passed + failed))
os.exit(failed == 0 and 0 or 1)
