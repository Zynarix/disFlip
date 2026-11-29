-- disFlip: Discord REST + Gateway library for Garry's Mod (reqwest + gwsockets)
-- https://github.com/Zynarix/disFlip

pcall(require, "reqwest")
pcall(require, "gwsockets")

local userAgent = "DisFlip (https://github.com/Zynarix/disFlip/, 1.0)"
local api = "https://discord.com/api/v10"
local wss = "wss://gateway.discord.gg/?v=10&encoding=json"

if not reqwest then
    return print("reqwest.dll not found")
end

-- The REST half of the library works without gwsockets, only the Gateway needs it.
local hasGateway = GWSockets ~= nil
if not hasGateway then
    print("gwsockets.dll not found, Discord Gateway features are disabled")
end

local disFlip = {}

disFlip.apiBase = api
disFlip.userAgent = userAgent

-- Set to true to print every request/response and gateway event.
-- Failures that have no callback to report to are always printed.
disFlip.debug = false

-- How many times a request is retried after HTTP 429 before the 429 is reported.
disFlip.maxRetries = 5

----------------------------------------------------------------------
-- Small helpers
----------------------------------------------------------------------

local function now()
    return (SysTime and SysTime()) or CurTime()
end

local function dlog(...)
    if not disFlip.debug then return end
    local parts = {}
    for i = 1, select("#", ...) do parts[i] = tostring((select(i, ...))) end
    print("[DisFlip] " .. table.concat(parts, " "))
end

-- Always printed, used when something fails and nobody can be told through a callback.
local function warn(...)
    local parts = {}
    for i = 1, select("#", ...) do parts[i] = tostring((select(i, ...))) end
    print("[DisFlip] " .. table.concat(parts, " "))
end

-- Run user code without letting its errors break the library.
local function safeCall(fn, ...)
    local args, n = { ... }, select("#", ...)
    local ok, err = pcall(function() return fn(unpack(args, 1, n)) end)
    if not ok then
        local msg = "[DisFlip] error in callback: " .. tostring(err) .. "\n"
        if ErrorNoHalt then ErrorNoHalt(msg) else print(msg) end
    end
    return ok
end

disFlip._safeCall = safeCall
disFlip._now = now

local function copy(t)
    local out = {}
    for k, v in pairs(t or {}) do out[k] = v end
    return out
end

----------------------------------------------------------------------
-- JSON
--
-- util.TableToJSON has three nasty properties: nil/null fields vanish,
-- an empty table is always "[]" and big numbers are doubles. The library
-- therefore encodes request bodies itself. Use disFlip.null for JSON null,
-- disFlip.json.object({}) for "{}". Snowflake IDs must always be strings.
----------------------------------------------------------------------

local json = {}
disFlip.json = json

local NULL = setmetatable({}, { __tostring = function() return "disFlip.null" end })
disFlip.null = NULL

local OBJ_MT = { __jsontype = "object" }
local ARR_MT = { __jsontype = "array" }

-- Mark a table as a JSON object (so an empty table encodes as {}).
function json.object(t) return setmetatable(t or {}, OBJ_MT) end
-- Mark a table as a JSON array.
function json.array(t) return setmetatable(t or {}, ARR_MT) end

local escapes = { ['"'] = '\\"', ["\\"] = "\\\\", ["\n"] = "\\n", ["\r"] = "\\r", ["\t"] = "\\t", ["\b"] = "\\b", ["\f"] = "\\f" }

local function encodeString(s)
    return '"' .. s:gsub('[%c"\\]', function(c)
        return escapes[c] or string.format("\\u%04x", c:byte())
    end) .. '"'
end

local function encodeNumber(n)
    if n ~= n or n == math.huge or n == -math.huge then return "null" end
    if n == 0 then return "0" end
    if n == math.floor(n) and math.abs(n) < 1e15 then return string.format("%.0f", n) end
    local s = string.format("%.14g", n)
    if tonumber(s) ~= n then s = string.format("%.17g", n) end
    return s
end

local function isSequence(t)
    local n = 0
    for k in pairs(t) do
        if type(k) ~= "number" or k < 1 or k ~= math.floor(k) then return false end
        n = n + 1
    end
    for i = 1, n do
        if t[i] == nil then return false end
    end
    return true
end

local function encode(v, depth)
    depth = depth or 0
    if depth > 64 then error("disFlip.json.encode: structure too deep (cyclic?)", 0) end
    local tv = type(v)
    if v == nil or v == NULL then return "null" end
    if tv == "string" then return encodeString(v) end
    if tv == "number" then return encodeNumber(v) end
    if tv == "boolean" then return v and "true" or "false" end
    if tv ~= "table" then return "null" end

    local mt = getmetatable(v)
    local kind = mt and mt.__jsontype
    local out = {}
    if kind == "array" or (kind ~= "object" and isSequence(v)) then
        for i = 1, #v do out[i] = encode(v[i], depth + 1) end
        return "[" .. table.concat(out, ",") .. "]"
    end

    local keys = {}
    for k in pairs(v) do keys[#keys + 1] = k end
    table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
    for _, k in ipairs(keys) do
        if v[k] ~= nil then
            out[#out + 1] = encodeString(tostring(k)) .. ":" .. encode(v[k], depth + 1)
        end
    end
    return "{" .. table.concat(out, ",") .. "}"
end

function json.encode(v) return encode(v, 0) end

-- Decode without GMod's key conversion (snowflake keys must stay strings)
-- and without the 15000 key limit (member lists are big).
function json.decode(s)
    if type(s) ~= "string" or s == "" then return nil end
    return util.JSONToTable(s, true, true)
end

----------------------------------------------------------------------
-- Misc string helpers
----------------------------------------------------------------------

function disFlip.urlEncode(s)
    return (tostring(s):gsub("[^%w%-_%.~]", function(c) return string.format("%%%02X", c:byte()) end))
end

local function queryValue(v)
    if type(v) == "boolean" then return v and "true" or "false" end
    if type(v) == "number" and v == math.floor(v) then return string.format("%.0f", v) end
    return tostring(v)
end

function disFlip.buildQuery(q)
    if not q then return "" end
    local keys = {}
    for k, v in pairs(q) do
        if v ~= nil then keys[#keys + 1] = k end
    end
    if #keys == 0 then return "" end
    table.sort(keys)
    local parts = {}
    for _, k in ipairs(keys) do
        parts[#parts + 1] = disFlip.urlEncode(k) .. "=" .. disFlip.urlEncode(queryValue(q[k]))
    end
    return "?" .. table.concat(parts, "&")
end

-- The REST API wants "Bot <token>", the Gateway wants the bare token. Both
-- "TOKEN" and "Bot TOKEN" are accepted everywhere in the library.
local function authHeader(token)
    token = tostring(token)
    if token:find("^Bot ") or token:find("^Bearer ") then return token end
    return "Bot " .. token
end

local function bareToken(token)
    return (tostring(token):gsub("^Bot ", ""))
end

disFlip._bareToken = bareToken

----------------------------------------------------------------------
-- Request layer: unified callbacks, 429 handling, per-bucket queue
----------------------------------------------------------------------

local routeBuckets = {}    -- routeKey -> bucket
local sharedBuckets = {}   -- "<discord bucket hash>:<major id>" -> bucket
local bucketSeq = 0
local globalState = { blockedUntil = 0, windowStart = 0, count = 0 }
local GLOBAL_PER_SECOND = 45 -- Discord allows 50, stay below it
local pump

-- Turn a path into a rate limit route key + major parameter.
-- /channels/123/messages/456 -> "GET /channels/123/messages/:id", major "channels/123"
local function routeOf(method, path)
    local segs, out, major = {}, {}, nil
    for seg in path:gsub("%?.*$", ""):gmatch("[^/]+") do segs[#segs + 1] = seg end
    local prev
    for i, seg in ipairs(segs) do
        local rep = seg
        if seg:match("^%d+$") then
            if prev == "channels" or prev == "guilds" or prev == "webhooks" then
                major = major or (prev .. "/" .. seg)
            else
                rep = ":id"
            end
        elseif prev == "reactions" then
            rep = ":emoji"
        elseif segs[i - 2] == "webhooks" or segs[i - 2] == "interactions" then
            rep = ":token" -- /webhooks/<id>/<token>, /interactions/<id>/<token>
        end
        out[#out + 1] = rep
        prev = seg
    end
    if segs[1] == "interactions" then major = "interaction" end
    return method .. " /" .. table.concat(out, "/"), major or "global"
end

local function getBucket(routeKey)
    local b = routeBuckets[routeKey]
    if not b then
        bucketSeq = bucketSeq + 1
        b = { id = bucketSeq, key = routeKey, queue = {}, inflight = 0, remaining = nil, limit = nil, resetAt = 0 }
        routeBuckets[routeKey] = b
    end
    return b
end

local function pruneBuckets()
    local n = 0
    for _ in pairs(routeBuckets) do n = n + 1 end
    if n < 500 then return end
    local t = now()
    for key, b in pairs(routeBuckets) do
        if #b.queue == 0 and b.inflight == 0 and t > b.resetAt then
            routeBuckets[key] = nil
        end
    end
    for key, b in pairs(sharedBuckets) do
        if routeBuckets[b.key] ~= b then sharedBuckets[key] = nil end
    end
end

-- Case-insensitive header lookup
local function headerMap(headers)
    local out = {}
    for k, v in pairs(headers or {}) do out[tostring(k):lower()] = v end
    return out
end

local function schedule(bucket, wait)
    local at = now() + wait
    if bucket.timerAt and bucket.timerAt <= at + 0.001 and timer.Exists("DisFlipRL_" .. bucket.id) then return end
    bucket.timerAt = at
    timer.Create("DisFlipRL_" .. bucket.id, wait + 0.02, 1, function()
        bucket.timerAt = nil
        pump(bucket)
    end)
end

-- How long a job from this bucket has to wait before it may be sent.
local function waitTime(bucket, job)
    local t = now()
    local wait = 0

    if not job.noGlobal then
        if globalState.blockedUntil > t then
            wait = math.max(wait, globalState.blockedUntil - t)
        end
        if t - globalState.windowStart >= 1 then
            globalState.windowStart, globalState.count = t, 0
        end
        if globalState.count >= GLOBAL_PER_SECOND then
            wait = math.max(wait, globalState.windowStart + 1 - t)
        end
    end

    if bucket.remaining ~= nil and bucket.remaining <= 0 then
        if t < bucket.resetAt then
            wait = math.max(wait, bucket.resetAt - t)
        else
            bucket.remaining = bucket.limit -- window passed, nil if unknown
        end
    end
    return wait
end

local function finishJob(job, ok, data, status, headers)
    if job.callback then
        safeCall(job.callback, ok, data, status, headers)
    end
end

local function learnBucket(bucket, job, h)
    local hash = h["x-ratelimit-bucket"]
    if hash then
        local shareKey = hash .. ":" .. job.major
        local shared = sharedBuckets[shareKey]
        if shared and shared ~= bucket then
            -- Another route already uses this Discord bucket: merge into it.
            routeBuckets[bucket.key] = shared
            for _, queued in ipairs(bucket.queue) do shared.queue[#shared.queue + 1] = queued end
            bucket.queue = {}
            bucket.merged = shared
            bucket = shared
        else
            sharedBuckets[shareKey] = bucket
        end
    end
    local limit, remaining, after = tonumber(h["x-ratelimit-limit"]), tonumber(h["x-ratelimit-remaining"]), tonumber(h["x-ratelimit-reset-after"])
    if limit then bucket.limit = limit end
    if remaining and after then
        bucket.remaining = remaining
        bucket.resetAt = now() + after
    end
    return bucket
end

local function onResponse(bucket, job, code, body, headers)
    bucket.inflight = math.max(0, bucket.inflight - 1)
    bucket.learned = true
    local h = headerMap(headers)
    local live = learnBucket(bucket, job, h)
    live.learned = true

    if code == 429 then
        local data = json.decode(body) or {}
        local retry = tonumber(h["retry-after"]) or tonumber(data.retry_after) or 1
        local isGlobal = h["x-ratelimit-global"] ~= nil or data.global == true
        job.retries = (job.retries or 0) + 1
        dlog("429 on", job.method, job.path, "retry after", retry, isGlobal and "(global)" or "")
        if job.retries <= (job.maxRetries or disFlip.maxRetries) then
            if isGlobal then
                globalState.blockedUntil = math.max(globalState.blockedUntil, now() + retry)
            else
                live.remaining = 0
                live.resetAt = math.max(live.resetAt, now() + retry)
            end
            table.insert(live.queue, 1, job)
            pump(live)
            return
        end
        finishJob(job, false, data, code, headers)
        pump(live)
        return
    end

    local ok = code >= 200 and code < 300
    local data
    if body == nil or body == "" then
        data = {}
    else
        data = json.decode(body)
        if data == nil then data = { raw = body } end
    end
    dlog(job.method, job.path, "->", code)
    finishJob(job, ok, data, code, headers)
    pump(live)
end

local function onTransportError(bucket, job, err, errExt)
    bucket.inflight = math.max(0, bucket.inflight - 1)
    bucket.learned = true
    local msg = tostring(errExt or err)
    dlog(job.method, job.path, "failed:", msg)
    if not job.callback then
        warn(job.method .. " " .. job.path .. " failed: " .. tostring(err) .. " (" .. tostring(errExt) .. ")")
    end
    finishJob(job, false, { error = errExt, message = err }, 0, {})
    pump(bucket)
end

local function send(bucket, job)
    local headers = copy(job.headers)
    if not job.noAuth then headers["Authorization"] = authHeader(job.token) end
    headers["User-Agent"] = userAgent
    if job.reason then headers["X-Audit-Log-Reason"] = disFlip.urlEncode(job.reason) end

    local body, ctype
    if type(job.body) == "table" then
        body, ctype = json.encode(job.body), "application/json"
    elseif job.body ~= nil then
        body, ctype = tostring(job.body), job.contentType or "application/json"
    end
    local req = {
        method = job.method,
        url = job.url,
        headers = headers,
        body = body,
        type = ctype,
        timeout = job.timeout or 30,
        success = function(code, resBody, resHeaders)
            onResponse(bucket, job, code, resBody, resHeaders)
        end,
        failed = function(err, errExt)
            onTransportError(bucket, job, err, errExt)
        end
    }
    if job.blocking and job.syncPump then req.blocking = true end

    if not job.noGlobal then globalState.count = globalState.count + 1 end
    dlog(job.method, job.url)
    reqwest(req)
end

function pump(bucket)
    -- a bucket merged into a shared one forwards its queue
    if bucket.merged then return pump(bucket.merged) end
    while #bucket.queue > 0 do
        local job = bucket.queue[1]
        -- until the first response tells us the limits only one request may fly
        if not bucket.learned and bucket.inflight > 0 then return end
        local wait = waitTime(bucket, job)
        if wait > 0 then
            schedule(bucket, wait)
            return
        end
        table.remove(bucket.queue, 1)
        bucket.inflight = bucket.inflight + 1
        if bucket.remaining ~= nil then bucket.remaining = bucket.remaining - 1 end
        send(bucket, job)
    end
end

-- The one function every REST helper goes through.
--   opts.method   HTTP method (default GET)
--   opts.path     path below /api/v10, may contain a query string
--   opts.query    table turned into ?a=b&c=d
--   opts.body     table (encoded as JSON) or string
--   opts.reason   X-Audit-Log-Reason
--   opts.noAuth   do not send the Authorization header (webhooks, interactions)
--   opts.blocking ask reqwest to block until the answer (only used if the
--                 request does not have to wait in the queue)
--   callback(success: boolean, data: table, status: number, headers: table)
function disFlip.request(token, opts, callback)
    local method = (opts.method or "GET"):upper()
    local path = opts.path or ""
    if opts.query then path = path .. disFlip.buildQuery(opts.query) end
    local routeKey, major = routeOf(method, path)

    local job = {
        token = token,
        method = method,
        path = path,
        url = api .. path,
        body = opts.body,
        contentType = opts.contentType,
        headers = opts.headers,
        reason = opts.reason,
        noAuth = opts.noAuth,
        noGlobal = opts.noGlobal,
        blocking = opts.blocking,
        timeout = opts.timeout,
        maxRetries = opts.maxRetries,
        major = major,
        callback = callback,
    }

    pruneBuckets()
    local bucket = getBucket(routeKey .. "@" .. major)
    if bucket.merged then bucket = bucket.merged end
    bucket.queue[#bucket.queue + 1] = job
    job.syncPump = true
    pump(bucket)
    job.syncPump = nil
end

-- number of requests waiting in the queue (for diagnostics and tests)
function disFlip.queueSize()
    local n, seen = 0, {}
    for _, b in pairs(routeBuckets) do
        if not seen[b] then
            seen[b] = true
            n = n + #b.queue
        end
    end
    return n
end

-- Convenience: GET/POST/... helper with a REST path.
local function call(token, method, path, body, callback, extra)
    local opts = extra or {}
    opts.method = method
    opts.path = path
    opts.body = body
    disFlip.request(token, opts, callback)
end

disFlip._call = call

-- Builds a request callback for the legacy functions: failures are printed
-- (as before) unless a callback is there to take them.
local function legacyLog(label, hasCallback)
    return function(ok, data, status)
        if ok then
            dlog(label .. " OK, HTTP " .. tostring(status))
        elseif not hasCallback then
            warn(label .. " error: HTTP " .. tostring(status) .. " " .. json.encode(data))
        end
    end
end

local function chain(label, callback)
    local log = legacyLog(label, callback ~= nil)
    return function(ok, data, status, headers)
        log(ok, data, status)
        if callback then callback(ok, data, status, headers) end
    end
end

disFlip._chain = chain

----------------------------------------------------------------------
-- Legacy API (signatures kept; an optional trailing callback was added)
----------------------------------------------------------------------

-- @ param callback function(success: bool, data: table, status: number)
function disFlip.auth(token, callback)
    disFlip.request(token, { blocking = true, path = "/users/@me" }, function(ok, data, status)
        if not ok then
            dlog("Auth error: HTTP " .. tostring(status))
            -- data.error is the legacy error field, keep it filled
            if data and data.error == nil then data.error = data.message or tostring(status) end
        end
        if callback then callback(ok, data, status) end
    end)
end

-- @ param channel id MUST be a STRING
-- @ param msg string
-- @ param embed table (one embed, or an array of embeds)
-- @ param callback optional function(success, data, status)
function disFlip.sendMessage(token, channel, msg, embed, callback)
    local payload = {}
    if msg ~= nil then payload.content = tostring(msg) end
    if embed then
        if embed[1] ~= nil then payload.embeds = embed else payload.embeds = { embed } end
    end
    call(token, "POST", "/channels/" .. tostring(channel) .. "/messages", payload, chain("Send message", callback))
end

-- @ param title string
-- @ param desc string
-- @ param color int
-- @ param footer string
function disFlip.formatEmbed(title, desc, color, footer)
    local embed = {}
    if title then embed.title = tostring(title) end
    if desc then embed.description = tostring(desc) end
    if color then embed.color = tonumber(color) end
    if footer then embed.footer = { text = tostring(footer) } end
    embed.timestamp = os.date("!%Y-%m-%dT%H:%M:%SZ")
    return embed
end

-- Create channel (text channel; see disFlip.createChannelEx for other types)
function disFlip.createChannel(token, guild, name, category, access, callback)
    local body = {
        name = tostring(name),
        type = 0,
        permission_overwrites = access or {}
    }
    if category ~= nil then body.parent_id = tostring(category) end
    call(token, "POST", "/guilds/" .. tostring(guild) .. "/channels", body, chain("Create channel", callback))
end

-- Delete channel
function disFlip.deleteChannel(token, channel, callback)
    call(token, "DELETE", "/channels/" .. tostring(channel), nil, chain("Delete channel", callback))
end

-- Read messages. The legacy callback gets the plain message list; use
-- disFlip.getMessages for the (success, data, status) style.
function disFlip.msgRead(token, channel, callback)
    local ret = {}
    disFlip.request(token, {
        blocking = true,
        path = "/channels/" .. tostring(channel) .. "/messages",
        query = { limit = 50 }
    }, function(ok, data, status)
        if ok then
            ret = data
            if callback then callback(data) end
        else
            warn("Read messages error: HTTP " .. tostring(status))
        end
    end)
    return ret or {}
end

----------------------------------------------------------------------
-- Snowflakes (needed by awaitMsg already)
----------------------------------------------------------------------

local DISCORD_EPOCH = 1420070400000

-- Unix timestamp in seconds (float, millisecond precision) of a snowflake.
function disFlip.snowflakeToTimestamp(id)
    local n = tonumber(id)
    if not n then return nil end
    return (math.floor(n / 4194304) + DISCORD_EPOCH) / 1000
end

-- Smallest snowflake (string) for a Unix timestamp in seconds.
function disFlip.timestampToSnowflake(ts)
    local ms = math.floor(ts * 1000) - DISCORD_EPOCH
    if ms < 0 then ms = 0 end
    return string.format("%.0f", ms * 4194304)
end

-- Compare two snowflake strings numerically without losing precision.
-- Returns -1, 0 or 1.
function disFlip.compareSnowflakes(a, b)
    a, b = tostring(a), tostring(b)
    if #a ~= #b then return #a < #b and -1 or 1 end
    if a == b then return 0 end
    return a < b and -1 or 1
end

-- Await new message (legacy: polling. Prefer bot:WaitFor with the Gateway.)
-- Calls callback(newMessages) once and stops. Returns the timer name, pass it
-- to timer.Remove to cancel.
function disFlip.awaitMsg(token, chan, callback)
    local newest
    local busy = false
    local name = "disFlipMsgAwait" .. tostring(chan) .. tostring(math.Round(CurTime(), 0)) .. "_" .. tostring(math.random(1, 1e9))

    local function poll()
        if busy then return end
        busy = true
        local query = { limit = 50 }
        if newest then query.after = newest end
        disFlip.request(token, { path = "/channels/" .. tostring(chan) .. "/messages", query = query }, function(ok, data)
            busy = false
            if not ok then return end
            if not newest then
                -- first poll only remembers the newest message already there
                newest = "0"
                for _, m in ipairs(data) do
                    if disFlip.compareSnowflakes(m.id, newest) > 0 then newest = m.id end
                end
                return
            end
            if #data > 0 then
                timer.Remove(name)
                callback(data)
            end
        end)
    end

    poll()
    timer.Create(name, 1, 0, poll)
    return name
end

----------------------------------------------------------------------
-- Guild members (legacy shape) with ?after= pagination
----------------------------------------------------------------------

-- Fetch every member of a guild (1000 per page, ?after=<last id>).
--   opts.limit   page size, 1..1000 (default 1000)
--   opts.after   start after this user id
--   opts.single  fetch one page only
--   opts.maxPages safety limit (default 1000)
--   callback(success, members: array, status)
-- Requires the GUILD_MEMBERS privileged intent to be enabled for the bot.
function disFlip.listGuildMembers(token, guild, opts, callback)
    if type(opts) == "function" then callback, opts = opts, nil end
    opts = opts or {}
    local limit = math.max(1, math.min(1000, opts.limit or 1000))
    local all, pages = {}, 0
    local maxPages = opts.maxPages or 1000

    local function page(after)
        pages = pages + 1
        disFlip.request(token, {
            blocking = opts.blocking,
            path = "/guilds/" .. tostring(guild) .. "/members",
            query = { limit = limit, after = after }
        }, function(ok, data, status, headers)
            if not ok then
                if callback then callback(false, data, status, headers) end
                return
            end
            for _, m in ipairs(data) do all[#all + 1] = m end
            local last = data[#data]
            if opts.single or #data < limit or pages >= maxPages or not (last and last.user) then
                if callback then callback(true, all, status, headers) end
                return
            end
            page(last.user.id)
        end)
    end

    page(opts.after)
end

-- Legacy: callback(result) with result[userId] = { username, roles = {names} }
function disFlip.getGuildMembers(token, guild, callback)
    disFlip.listGuildMembers(token, guild, { blocking = true }, function(ok, members, status)
        if not ok then
            warn("Members error: HTTP " .. tostring(status))
            return
        end
        disFlip.request(token, { blocking = true, path = "/guilds/" .. tostring(guild) .. "/roles" }, function(ok2, roles, status2)
            if not ok2 then
                warn("Roles error: HTTP " .. tostring(status2))
                return
            end
            local roleMap = {}
            for _, role in ipairs(roles) do roleMap[role.id] = role.name end

            local result = {}
            for _, member in ipairs(members) do
                local user = member.user
                if user then
                    local userRoles = {}
                    for _, rid in ipairs(member.roles or {}) do
                        table.insert(userRoles, roleMap[rid] or rid)
                    end
                    local name = user.username
                    -- accounts migrated to the new username system have discriminator "0"
                    if user.discriminator and user.discriminator ~= "0" and user.discriminator ~= "0000" then
                        name = name .. "#" .. user.discriminator
                    end
                    result[user.id] = { username = name, roles = userRoles }
                end
            end
            if callback then callback(result) end
        end)
    end)
end

-- Gateways and etc.

disFlip.op = {
    dispatch = 0,
    heartbeat = 1,
    identify = 2,
    presenceUpdate = 3,
    voiceUpdate = 4,
    resume = 6,
    reconnect = 7,
    requestGuildMembers = 8,
    invalidSession = 9,
    hello = 10,
    heartbeatAck = 11,
    unkerr = 4000,
    unknownOp = 4001,
    decodeErr = 4002,
    notAuthenticated = 4003,
    authFailed = 4004,
    alreadyAuthenticated = 4005,
    invalidSeq = 4007,
    rateLimited = 4008,
    sessionTimedOut = 4009,
    invalidShard = 4010,
    shardingRequired = 4011,
    invalidAPIVersion = 4012,
    invalidIntents = 4013,
    disallowedIntents = 4014
}

disFlip.intents = {
    GUILDS = 2^0,
    GUILD_MEMBERS = 2^1,
    GUILD_MODERATION = 2^2,
    GUILD_EXPRESSIONS = 2^3,
    GUILD_INTEGRATIONS = 2^4,
    GUILD_WEBHOOKS = 2^5,
    GUILD_INVITES = 2^6,
    GUILD_VOICE_STATES = 2^7,
    GUILD_PRESENCES = 2^8,
    GUILD_MESSAGES = 2^9,
    GUILD_MESSAGE_REACTIONS = 2^10,
    GUILD_MESSAGE_TYPING = 2^11,
    DIRECT_MESSAGES = 2^12,
    DIRECT_MESSAGE_REACTIONS = 2^13,
    DIRECT_MESSAGE_TYPING = 2^14,
    MESSAGE_CONTENT = 2^15,
    GUILD_SCHEDULED_EVENTS = 2^16,
    AUTO_MODERATION_CONFIGURATION = 2^20,
    AUTO_MODERATION_EXECUTION = 2^21,
    GUILD_MESSAGE_POLLS = 2^24,
    DIRECT_MESSAGE_POLLS = 2^25,
    ALL = 56052435
}

function disFlip.formGatewayMsg(op, data)
    if not data then
        return util.TableToJSON({ op = op })
    end
    return util.TableToJSON({ op = op, d = data })
end

function disFlip.startGateway(token, ints)
    local con = GWSockets.createWebSocket(wss)
    con.hbint = 0
    con.sid = nil
    con.resu = ""
    con.seq = 0
    con.callback = {}

    con:setHeader("User-Agent", userAgent)

    function con:onConnected()
        print("[DisFlip] Connected to Discord Gateway")
    end

    function con:onDisconnected(errCode, errStr)
        print("[DisFlip] Disconnected: " .. tostring(errCode) .. " (" .. tostring(errStr) .. ")")
        timer.Remove("DisFlipHB_" .. (self.sid or "nil"))
    end

    function con:onMessage(msg)
        local op, intents = disFlip.op, disFlip.intents
        local data = util.JSONToTable(msg)
        if not data or not data.op then return end

        local opc = tonumber(data.op)
        local t = data.d

        if opc == op.hello then
            if not t or not t.heartbeat_interval then return end
            self.hbint = t.heartbeat_interval / 1000

            timer.Simple(self.hbint * math.Rand(0.1, 0.8), function()
                if not self:IsValid() then return end

                self:write(disFlip.formGatewayMsg(op.heartbeat, nil))
                timer.Simple(0.05, function()
                    if not self:IsValid() then return end

                    self:write(disFlip.formGatewayMsg(op.identify, {
                        token = token,
                        properties = {
                            os = system.IsWindows() and "windows" or "linux",
                            browser = "DisFlip",
                            device = "DisFlip",
                        },
                        large_threshold = 250,
                        intents = ints or intents.ALL
                    }))
                end)

                local tid = "DisFlipHB_" .. string.sub(token, 1, 8)
                timer.Create(tid, self.hbint, 0, function()
                    if not self:IsValid() then timer.Remove(tid) return end
                    self:write(disFlip.formGatewayMsg(op.heartbeat, self.seq))
                end)
            end)

        elseif opc == op.heartbeat then
            self:write(disFlip.formGatewayMsg(op.heartbeat, self.seq))

        elseif opc == op.dispatch then
            self.seq = data.s
            self.sid = (t and t.session_id) or self.sid
            self.resu = (t and t.resume_gateway_url) or self.resu

            if data.t and self.callback[data.t] then
                self.callback[data.t](t)
            end

        elseif opc == op.invalidSession then
            self:close()
            error("[DisFlip] Invalid session")

        elseif opc == op.invalidIntents then
            self:close()
            error("[DisFlip] Invalid intents. Check https://discord.com/developers/docs/topics/gateway#gateway-intents")

        elseif opc == op.sessionTimedOut then
            print("[DisFlip] Session timed out. Reconnecting...")
            self:close()
            disFlip.startGateway(token, ints)
        end
    end

    con:connect()
    return con
end



_G.disFlip = disFlip
