-- Mock of the parts of the Garry's Mod environment that disFlip uses.
-- Lets the library load and be exercised under plain LuaJIT, outside the game.
--
-- Usage (see tests/run.lua):
--   local mock = dofile("tests/mock.lua")
--   mock.reset()            -- fresh globals, virtual clock at 1000s
--   mock.loadLib()          -- (re)load lib.lua and bot.lua
--   mock.advance(5)         -- run timers for 5 virtual seconds

local mock = {}

mock.root = "."

----------------------------------------------------------------------
-- Minimal JSON codec emulating util.TableToJSON / util.JSONToTable
-- (including their quirks: [] for empty tables, null is dropped,
--  string keys are converted to numbers unless ignoreConversions)
----------------------------------------------------------------------

local function escapeStr(s)
    return '"' .. s:gsub('[%c"\\]', function(c)
        if c == '"' then return '\\"' end
        if c == "\\" then return "\\\\" end
        if c == "\n" then return "\\n" end
        if c == "\r" then return "\\r" end
        if c == "\t" then return "\\t" end
        return string.format("\\u%04x", c:byte())
    end) .. '"'
end

local function isArray(t)
    local n = 0
    for _ in pairs(t) do n = n + 1 end
    if n == 0 then return true end
    for i = 1, n do
        if t[i] == nil then return false end
    end
    return true
end

local function encode(v)
    local tv = type(v)
    if tv == "string" then return escapeStr(v) end
    if tv == "number" then
        if v ~= v or v == math.huge or v == -math.huge then return "null" end
        if v == math.floor(v) and math.abs(v) < 1e15 then return string.format("%d", v) end
        return string.format("%.14g", v)
    end
    if tv == "boolean" then return tostring(v) end
    if tv == "table" then
        local out = {}
        if isArray(v) then
            for i = 1, #v do out[#out + 1] = encode(v[i]) end
            return "[" .. table.concat(out, ",") .. "]"
        end
        local keys = {}
        for k in pairs(v) do keys[#keys + 1] = k end
        table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
        for _, k in ipairs(keys) do
            out[#out + 1] = escapeStr(tostring(k)) .. ":" .. encode(v[k])
        end
        return "{" .. table.concat(out, ",") .. "}"
    end
    return "null"
end

local function utf8char(cp)
    if cp < 0x80 then return string.char(cp) end
    if cp < 0x800 then return string.char(0xC0 + math.floor(cp / 64), 0x80 + cp % 64) end
    if cp < 0x10000 then
        return string.char(0xE0 + math.floor(cp / 4096), 0x80 + math.floor(cp / 64) % 64, 0x80 + cp % 64)
    end
    return string.char(0xF0 + math.floor(cp / 262144), 0x80 + math.floor(cp / 4096) % 64,
        0x80 + math.floor(cp / 64) % 64, 0x80 + cp % 64)
end

local function decode(s, convertKeys)
    local pos = 1
    local function ws() pos = s:find("[^ \t\r\n]", pos) or #s + 1 end
    local value

    local function str()
        pos = pos + 1
        local buf = {}
        while true do
            local c = s:sub(pos, pos)
            if c == "" then error("unterminated string") end
            if c == '"' then pos = pos + 1; break end
            if c == "\\" then
                local n = s:sub(pos + 1, pos + 1)
                local map = { n = "\n", r = "\r", t = "\t", b = "\b", f = "\f", ["/"] = "/", ["\\"] = "\\", ['"'] = '"' }
                if n == "u" then
                    local cp = tonumber(s:sub(pos + 2, pos + 5), 16)
                    pos = pos + 6
                    if cp >= 0xD800 and cp < 0xDC00 and s:sub(pos, pos + 1) == "\\u" then
                        local lo = tonumber(s:sub(pos + 2, pos + 5), 16)
                        cp = 0x10000 + (cp - 0xD800) * 1024 + (lo - 0xDC00)
                        pos = pos + 6
                    end
                    buf[#buf + 1] = utf8char(cp)
                else
                    buf[#buf + 1] = map[n]
                    pos = pos + 2
                end
            else
                buf[#buf + 1] = c
                pos = pos + 1
            end
        end
        return table.concat(buf)
    end

    function value()
        ws()
        local c = s:sub(pos, pos)
        if c == "{" then
            pos = pos + 1
            local t = {}
            ws()
            if s:sub(pos, pos) == "}" then pos = pos + 1; return t end
            while true do
                ws()
                local k = str()
                ws()
                if s:sub(pos, pos) ~= ":" then error("expected : at " .. pos) end
                pos = pos + 1
                local v = value()
                if convertKeys and tonumber(k) then k = tonumber(k) end
                t[k] = v -- nil (null) simply drops the key
                ws()
                local d = s:sub(pos, pos)
                pos = pos + 1
                if d == "}" then break end
                if d ~= "," then error("expected , or } at " .. pos) end
            end
            return t
        elseif c == "[" then
            pos = pos + 1
            local t, n = {}, 0
            ws()
            if s:sub(pos, pos) == "]" then pos = pos + 1; return t end
            while true do
                local v = value()
                n = n + 1
                t[n] = v
                ws()
                local d = s:sub(pos, pos)
                pos = pos + 1
                if d == "]" then break end
                if d ~= "," then error("expected , or ] at " .. pos) end
            end
            return t
        elseif c == '"' then
            return str()
        elseif s:sub(pos, pos + 3) == "true" then pos = pos + 4; return true
        elseif s:sub(pos, pos + 4) == "false" then pos = pos + 5; return false
        elseif s:sub(pos, pos + 3) == "null" then pos = pos + 4; return nil
        else
            local num = s:match("^-?%d+%.?%d*[eE]?[+-]?%d*", pos)
            if not num or num == "" then error("bad json at " .. pos) end
            pos = pos + #num
            return tonumber(num)
        end
    end

    local v = value()
    ws()
    if pos <= #s then error("trailing garbage at " .. pos) end
    return v
end

-- Strict decode for tests (no key conversion, null is dropped)
mock.encode = encode
function mock.decode(s) return decode(s, false) end

----------------------------------------------------------------------
-- Virtual clock + timers
----------------------------------------------------------------------

mock.clock = 1000
mock.timers = {}
local timerSeq = 0

local function installTimer()
    timer = {}
    function timer.Create(name, delay, reps, fn)
        timerSeq = timerSeq + 1
        mock.timers[name] = { name = name, due = mock.clock + delay, delay = delay, reps = reps, fn = fn, seq = timerSeq }
    end
    function timer.Simple(delay, fn)
        timerSeq = timerSeq + 1
        local name = "__simple" .. timerSeq
        mock.timers[name] = { name = name, due = mock.clock + delay, delay = delay, reps = 1, fn = fn, seq = timerSeq }
    end
    function timer.Remove(name) mock.timers[name] = nil end
    function timer.Exists(name) return mock.timers[name] ~= nil end
    function timer.Adjust(name, delay, reps, fn)
        local t = mock.timers[name]
        if not t then return false end
        t.delay = delay
        if reps then t.reps = reps end
        if fn then t.fn = fn end
        return true
    end
    function timer.Stop(name) return timer.Remove(name) end
end

function mock.timerCount()
    local n = 0
    for _ in pairs(mock.timers) do n = n + 1 end
    return n
end

function mock.hasTimerLike(prefix)
    for name in pairs(mock.timers) do
        if name:sub(1, #prefix) == prefix then return true end
    end
    return false
end

-- Advance the virtual clock, firing due timers in order.
function mock.advance(dt)
    local target = mock.clock + dt
    local guard = 0
    while true do
        local best
        for _, t in pairs(mock.timers) do
            if t.due <= target and (not best or t.due < best.due or (t.due == best.due and t.seq < best.seq)) then
                best = t
            end
        end
        if not best then break end
        guard = guard + 1
        if guard > 100000 then error("timer storm in mock.advance") end
        if best.due > mock.clock then mock.clock = best.due end
        if best.reps == 1 then
            mock.timers[best.name] = nil
        else
            if best.reps > 1 then best.reps = best.reps - 1 end
            best.due = best.due + best.delay
            timerSeq = timerSeq + 1
            best.seq = timerSeq
        end
        best.fn()
    end
    mock.clock = target
end

----------------------------------------------------------------------
-- reqwest mock
----------------------------------------------------------------------

local function lowerHeaders(h)
    local out = {}
    for k, v in pairs(h or {}) do out[tostring(k):lower()] = v end
    return out
end

local function installReqwest()
    mock.http = { log = {}, handler = nil }
    local http = mock.http

    function http.complete(req, code, body, headers)
        if req.done then error("request already completed") end
        req.done = true
        if type(body) == "table" then body = encode(body) end
        body = body or ""
        if req.opts.success then req.opts.success(code, body, headers or {}) end
        return true, code, body, headers
    end

    function http.fail(req, err, ext)
        if req.done then error("request already completed") end
        req.done = true
        if req.opts.failed then req.opts.failed(err or "unsuccessful", ext or "mock failure") end
        return false, err or "unsuccessful", ext or "mock failure"
    end

    function http.last() return http.log[#http.log] end
    function http.count() return #http.log end
    function http.clear() http.log = {} end

    reqwest = function(opts)
        local req = { opts = opts, method = opts.method or "GET", url = opts.url, headers = opts.headers or {},
            body = opts.body, type = opts.type, done = false, blocking = opts.blocking, at = mock.clock }
        req.h = lowerHeaders(opts.headers)
        if type(opts.body) == "string" and (opts.type == "application/json") then
            local ok, v = pcall(decode, opts.body, false)
            if ok then req.json = v end
        end
        http.log[#http.log + 1] = req
        if http.handler then
            local r = http.handler(req)
            if r then
                if r.fail then return http.fail(req, r.fail, r.ext) end
                return http.complete(req, r.code or 200, r.body, r.headers)
            end
        end
        if opts.blocking and not req.done then
            error("mock: blocking request had no immediate response: " .. tostring(opts.url))
        end
    end
end

----------------------------------------------------------------------
-- GWSockets mock
----------------------------------------------------------------------

local function installGWSockets()
    mock.ws = { list = {} }
    GWSockets = {}
    function GWSockets.createWebSocket(url, verify)
        local ws = { url = url, written = {}, headers = {}, opened = false, closed = false, connected = false }
        mock.ws.list[#mock.ws.list + 1] = ws
        function ws:open() self.opened = true end
        function ws:write(msg) self.written[#self.written + 1] = msg end
        function ws:close() self.closed = true; self.closeKind = "close" end
        function ws:closeNow() self.closed = true; self.closeKind = "closeNow" end
        function ws:clearQueue() end
        function ws:isConnected() return self.connected end
        function ws:setHeader(k, v) self.headers[k] = v end
        -- test helpers
        function ws:_connect()
            self.connected = true
            if self.onConnected then self:onConnected() end
        end
        function ws:_recv(tbl)
            local s = type(tbl) == "string" and tbl or encode(tbl)
            self:onMessage(s)
        end
        function ws:_drop(...)
            self.connected = false
            if self.onDisconnected then self:onDisconnected(...) end
        end
        function ws:sent()
            local out = {}
            for i, m in ipairs(self.written) do out[i] = decode(m, false) end
            return out
        end
        function ws:sentOp(op)
            local out = {}
            for _, m in ipairs(self:sent()) do if m.op == op then out[#out + 1] = m end end
            return out
        end
        return ws
    end
    function mock.ws.last() return mock.ws.list[#mock.ws.list] end
end

----------------------------------------------------------------------
-- Globals
----------------------------------------------------------------------

mock.errors = {}
mock.printed = {}

function mock.reset()
    mock.clock = 1000
    mock.timers = {}
    mock.errors = {}
    mock.printed = {}

    disFlip = nil
    dsBot = nil

    util = {}
    function util.TableToJSON(t) return encode(t) end
    function util.JSONToTable(s, ignoreLimits, ignoreConversions)
        if type(s) ~= "string" then return nil end
        local ok, v = pcall(decode, s, not ignoreConversions)
        if not ok then return nil end
        return v
    end

    installTimer()
    installReqwest()
    installGWSockets()

    function CurTime() return mock.clock end
    function SysTime() return mock.clock end
    function ErrorNoHalt(...)
        local parts = {}
        for i = 1, select("#", ...) do parts[i] = tostring((select(i, ...))) end
        mock.errors[#mock.errors + 1] = table.concat(parts)
    end
    system = { IsWindows = function() return false end }
    math.Round = function(n, d) d = d or 0; local m = 10 ^ d; return math.floor(n * m + 0.5) / m end
    math.Rand = function(a, b) return (a + b) / 2 end

    -- capture print output instead of spamming the test log
    mock.realPrint = mock.realPrint or print
    print = function(...)
        local parts = {}
        for i = 1, select("#", ...) do parts[i] = tostring((select(i, ...))) end
        mock.printed[#mock.printed + 1] = table.concat(parts, "\t")
    end

    -- "require" for the binary modules is a no-op: globals are already provided
    package.preload["reqwest"] = function() return true end
    package.preload["gwsockets"] = function() return true end
end

-- GMod runs autorun files alphabetically: bot.lua is loaded BEFORE lib.lua, so
-- bot.lua must not touch disFlip while loading.
function mock.loadLib()
    dofile(mock.root .. "/lua/autorun/server/bot.lua")
    dofile(mock.root .. "/lua/autorun/server/lib.lua")
    return disFlip
end

-- Make every request succeed with the given reply by default
function mock.autoReply(code, body, headers)
    mock.http.handler = function() return { code = code or 200, body = body or {}, headers = headers } end
end

return mock
