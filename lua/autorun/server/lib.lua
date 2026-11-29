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

----------------------------------------------------------------------
-- Constants and small utilities
----------------------------------------------------------------------

disFlip.channelTypes = {
    GUILD_TEXT = 0,
    DM = 1,
    GUILD_VOICE = 2,
    GROUP_DM = 3,
    GUILD_CATEGORY = 4,
    GUILD_ANNOUNCEMENT = 5,
    ANNOUNCEMENT_THREAD = 10,
    PUBLIC_THREAD = 11,
    PRIVATE_THREAD = 12,
    GUILD_STAGE_VOICE = 13,
    GUILD_DIRECTORY = 14,
    GUILD_FORUM = 15,
    GUILD_MEDIA = 16
}

-- Permission bits. They stay below 2^53, so they are exact as Lua doubles.
-- The REST API wants them as decimal strings: use disFlip.permissionString().
disFlip.permissions = {
    CREATE_INSTANT_INVITE = 2 ^ 0,
    KICK_MEMBERS = 2 ^ 1,
    BAN_MEMBERS = 2 ^ 2,
    ADMINISTRATOR = 2 ^ 3,
    MANAGE_CHANNELS = 2 ^ 4,
    MANAGE_GUILD = 2 ^ 5,
    ADD_REACTIONS = 2 ^ 6,
    VIEW_AUDIT_LOG = 2 ^ 7,
    PRIORITY_SPEAKER = 2 ^ 8,
    STREAM = 2 ^ 9,
    VIEW_CHANNEL = 2 ^ 10,
    SEND_MESSAGES = 2 ^ 11,
    SEND_TTS_MESSAGES = 2 ^ 12,
    MANAGE_MESSAGES = 2 ^ 13,
    EMBED_LINKS = 2 ^ 14,
    ATTACH_FILES = 2 ^ 15,
    READ_MESSAGE_HISTORY = 2 ^ 16,
    MENTION_EVERYONE = 2 ^ 17,
    USE_EXTERNAL_EMOJIS = 2 ^ 18,
    VIEW_GUILD_INSIGHTS = 2 ^ 19,
    CONNECT = 2 ^ 20,
    SPEAK = 2 ^ 21,
    MUTE_MEMBERS = 2 ^ 22,
    DEAFEN_MEMBERS = 2 ^ 23,
    MOVE_MEMBERS = 2 ^ 24,
    USE_VAD = 2 ^ 25,
    CHANGE_NICKNAME = 2 ^ 26,
    MANAGE_NICKNAMES = 2 ^ 27,
    MANAGE_ROLES = 2 ^ 28,
    MANAGE_WEBHOOKS = 2 ^ 29,
    MANAGE_GUILD_EXPRESSIONS = 2 ^ 30,
    USE_APPLICATION_COMMANDS = 2 ^ 31,
    REQUEST_TO_SPEAK = 2 ^ 32,
    MANAGE_EVENTS = 2 ^ 33,
    MANAGE_THREADS = 2 ^ 34,
    CREATE_PUBLIC_THREADS = 2 ^ 35,
    CREATE_PRIVATE_THREADS = 2 ^ 36,
    USE_EXTERNAL_STICKERS = 2 ^ 37,
    SEND_MESSAGES_IN_THREADS = 2 ^ 38,
    USE_EMBEDDED_ACTIVITIES = 2 ^ 39,
    MODERATE_MEMBERS = 2 ^ 40,
    VIEW_CREATOR_MONETIZATION_ANALYTICS = 2 ^ 41,
    USE_SOUNDBOARD = 2 ^ 42,
    CREATE_GUILD_EXPRESSIONS = 2 ^ 43,
    CREATE_EVENTS = 2 ^ 44,
    USE_EXTERNAL_SOUNDS = 2 ^ 45,
    SEND_VOICE_MESSAGES = 2 ^ 46,
    SET_VOICE_CHANNEL_STATUS = 2 ^ 48,
    SEND_POLLS = 2 ^ 49,
    USE_EXTERNAL_APPS = 2 ^ 50,
    PIN_MESSAGES = 2 ^ 51,
    BYPASS_SLOWMODE = 2 ^ 52
}

-- Add permission flags (numbers or names) into a decimal string for the API.
--   disFlip.permissionString("SEND_MESSAGES", disFlip.permissions.VIEW_CHANNEL)
-- Duplicate flags are counted once (plain "+" would double them).
function disFlip.permissionString(...)
    local seen, total = {}, 0
    for i = 1, select("#", ...) do
        local p = select(i, ...)
        if type(p) == "string" and disFlip.permissions[p] then p = disFlip.permissions[p] end
        p = tonumber(p)
        if p and not seen[p] then
            seen[p] = true
            total = total + p
        end
    end
    return string.format("%.0f", total)
end

-- Does the permission value (number or decimal string) contain the flag?
-- ADMINISTRATOR counts as every permission.
function disFlip.hasPermission(perms, flag)
    perms = tonumber(perms) or 0
    if type(flag) == "string" then flag = disFlip.permissions[flag] end
    if not flag then return false end
    local admin = disFlip.permissions.ADMINISTRATOR
    if math.floor(perms / admin) % 2 == 1 then return true end
    return math.floor(perms / flag) % 2 == 1
end

-- Permission overwrite entry for createChannel / editChannel.
--   kind: "role" or "member" (also accepts 0 / 1)
--   allow, deny: number, name, or table of numbers/names
function disFlip.permissionOverwrite(id, kind, allow, deny)
    local function pack(v)
        if v == nil then return "0" end
        if type(v) == "table" then return disFlip.permissionString(unpack(v)) end
        return disFlip.permissionString(v)
    end
    local t = kind
    if kind == "role" then t = 0 elseif kind == "member" or kind == "user" then t = 1 end
    return { id = tostring(id), type = t, allow = pack(allow), deny = pack(deny) }
end

function disFlip.mentionUser(id) return "<@" .. tostring(id) .. ">" end
function disFlip.mentionRole(id) return "<@&" .. tostring(id) .. ">" end
function disFlip.mentionChannel(id) return "<#" .. tostring(id) .. ">" end

-- Discord timestamp markdown. style: t T d D f F R (default f)
function disFlip.timestampTag(ts, style)
    return "<t:" .. string.format("%.0f", ts) .. ":" .. (style or "f") .. ">"
end

-- Custom emoji markdown for message content: <:name:id> (or <a:name:id>)
function disFlip.emojiTag(name, id, animated)
    return "<" .. (animated and "a" or "") .. ":" .. name .. ":" .. tostring(id) .. ">"
end

local function isoTime(ts)
    return os.date("!%Y-%m-%dT%H:%M:%SZ", ts)
end

disFlip.isoTime = isoTime

-- Colour as a number: disFlip.color(255, 0, 0), disFlip.color("#ff0000"), disFlip.color(0xff0000)
function disFlip.color(r, g, b)
    if g == nil then
        if type(r) == "string" then
            local hex = r:gsub("^#", ""):gsub("^0[xX]", "")
            return tonumber(hex, 16) or 0
        end
        return tonumber(r) or 0
    end
    return math.floor(r) * 65536 + math.floor(g) * 256 + math.floor(b)
end

----------------------------------------------------------------------
-- Embed builder
--   local e = disFlip.embed():setTitle("Hi"):addField("a", "b", true)
-- The builder is the embed table itself, it can be passed anywhere an embed
-- is accepted (sendMessage, payload.embeds = { e1, e2 }). formatEmbed stays.
----------------------------------------------------------------------

local EMBED_LIMITS = { title = 256, description = 4096, footer = 2048, author = 256, fieldName = 256, fieldValue = 1024, fields = 25, total = 6000 }
disFlip.embedLimits = EMBED_LIMITS

local function clip(s, max)
    s = tostring(s)
    -- count characters, not bytes: never cut a UTF-8 sequence in half
    local len = #s
    local chars, i = 0, 1
    while i <= len do
        chars = chars + 1
        if chars > max then
            return s:sub(1, i - 1)
        end
        local b = s:byte(i)
        i = i + (b >= 240 and 4 or b >= 224 and 3 or b >= 192 and 2 or 1)
    end
    return s
end

local EmbedMT = {}
EmbedMT.__index = EmbedMT
EmbedMT.__jsontype = "object"

function EmbedMT:setTitle(t) self.title = clip(t, EMBED_LIMITS.title); return self end
function EmbedMT:setDescription(t) self.description = clip(t, EMBED_LIMITS.description); return self end
function EmbedMT:setUrl(u) self.url = tostring(u); return self end
function EmbedMT:setColor(c, g, b) self.color = disFlip.color(c, g, b); return self end
-- ts: unix time in seconds, default now
function EmbedMT:setTimestamp(ts) self.timestamp = isoTime(ts or os.time()); return self end
function EmbedMT:setFooter(text, iconUrl)
    self.footer = { text = clip(text, EMBED_LIMITS.footer), icon_url = iconUrl }
    return self
end
function EmbedMT:setAuthor(name, url, iconUrl)
    self.author = { name = clip(name, EMBED_LIMITS.author), url = url, icon_url = iconUrl }
    return self
end
function EmbedMT:setThumbnail(url) self.thumbnail = { url = tostring(url) }; return self end
function EmbedMT:setImage(url) self.image = { url = tostring(url) }; return self end
function EmbedMT:addField(name, value, inline)
    self.fields = self.fields or {}
    if #self.fields >= EMBED_LIMITS.fields then
        error("an embed can have at most " .. EMBED_LIMITS.fields .. " fields", 2)
    end
    self.fields[#self.fields + 1] = {
        name = clip(name, EMBED_LIMITS.fieldName),
        value = clip(value, EMBED_LIMITS.fieldValue),
        inline = inline and true or false
    }
    return self
end

-- Number of characters Discord counts against the 6000 limit
function EmbedMT:length()
    local n = 0
    local function add(s) if s then n = n + #clip(s, 1e9):gsub("[\128-\191]", "") end end
    add(self.title); add(self.description)
    if self.footer then add(self.footer.text) end
    if self.author then add(self.author.name) end
    for _, f in ipairs(self.fields or {}) do add(f.name); add(f.value) end
    return n
end

-- Plain table copy (no methods), e.g. for util.TableToJSON
function EmbedMT:build()
    local out = {}
    for k, v in pairs(self) do out[k] = v end
    return out
end

function disFlip.embed(base)
    local e = setmetatable({}, EmbedMT)
    if base then for k, v in pairs(base) do e[k] = v end end
    return e
end

----------------------------------------------------------------------
-- Message payloads
----------------------------------------------------------------------

-- Allowed mentions applied to every message that has none of its own.
-- Example: disFlip.defaultAllowedMentions = disFlip.allowedMentions({ parse = {} })
disFlip.defaultAllowedMentions = nil

-- allowed_mentions object: { parse = {"users","roles","everyone"}, users = {ids}, roles = {ids}, replied_user = bool }
function disFlip.allowedMentions(t)
    t = t or {}
    local out = {}
    out.parse = json.array(t.parse or {})
    if t.users then out.users = json.array(t.users) end
    if t.roles then out.roles = json.array(t.roles) end
    if t.replied_user ~= nil then out.replied_user = t.replied_user end
    return out
end

-- No mention in the message pings anybody.
disFlip.noMentions = disFlip.allowedMentions({})

-- Accepts a string or a payload table: { content, embeds | embed, components,
-- allowed_mentions, message_reference, tts, flags, sticker_ids, ... }
local function toPayload(p)
    if p == nil then p = {} end
    if type(p) == "string" or type(p) == "number" then p = { content = tostring(p) } end
    local out = copy(p)
    if out.embed ~= nil then
        out.embeds = out.embeds or { out.embed }
        out.embed = nil
    end
    if out.allowed_mentions == nil and disFlip.defaultAllowedMentions then
        out.allowed_mentions = disFlip.defaultAllowedMentions
    end
    return out
end

disFlip._toPayload = toPayload

-- Optional-argument helper: (reason?, callback?)
local function reasonCb(a, b)
    if type(a) == "function" then return nil, a end
    return a, b
end

local function id(x) return tostring(x) end

local function path(...)
    local parts = {}
    for i = 1, select("#", ...) do parts[i] = tostring((select(i, ...))) end
    return "/" .. table.concat(parts, "/")
end

local function simple(label, token, method, p, body, callback, extra)
    call(token, method, p, body, chain(label, callback), extra)
end

----------------------------------------------------------------------
-- Messages
----------------------------------------------------------------------

-- Full payload version of sendMessage. payload: string or table (see toPayload).
function disFlip.sendMessageEx(token, channel, payload, callback)
    simple("Send message", token, "POST", path("channels", channel, "messages"), toPayload(payload), callback)
end

-- Reply to a message (message_reference). Set payload.mention_author = false to
-- stop the reply from pinging the author. The reply is sent even if the
-- original message was deleted meanwhile.
function disFlip.replyMessage(token, channel, message, payload, callback)
    local p = toPayload(payload)
    p.message_reference = { message_id = id(message), channel_id = id(channel), fail_if_not_exists = false }
    if p.mention_author == false and p.allowed_mentions == nil then
        p.allowed_mentions = disFlip.allowedMentions({ parse = { "users", "roles", "everyone" }, replied_user = false })
    end
    p.mention_author = nil
    simple("Reply", token, "POST", path("channels", channel, "messages"), p, callback)
end

function disFlip.getMessage(token, channel, message, callback)
    simple("Get message", token, "GET", path("channels", channel, "messages", message), nil, callback)
end

-- opts: { limit = 1..100, before = id, after = id, around = id } (or just a limit number)
function disFlip.getMessages(token, channel, opts, callback)
    if type(opts) == "function" then callback, opts = opts, nil end
    if type(opts) == "number" then opts = { limit = opts } end
    opts = opts or {}
    local q = { limit = opts.limit or 50, before = opts.before, after = opts.after, around = opts.around }
    simple("Get messages", token, "GET", path("channels", channel, "messages"), nil, callback, { query = q })
end

-- payload: string or table. Only the fields that are present are changed.
-- Pass flags = 4 to suppress embeds, components = {} to remove components.
function disFlip.editMessage(token, channel, message, payload, callback)
    local p = toPayload(payload)
    simple("Edit message", token, "PATCH", path("channels", channel, "messages", message), p, callback)
end

function disFlip.deleteMessage(token, channel, message, reason, callback)
    reason, callback = reasonCb(reason, callback)
    simple("Delete message", token, "DELETE", path("channels", channel, "messages", message), nil, callback, { reason = reason })
end

-- Delete many messages. Ids are de-duplicated, messages older than two weeks
-- (which the API refuses) are skipped, and more than 100 ids are split into
-- several requests. callback(success, { deleted = n, skipped = { ids } }, status)
function disFlip.bulkDelete(token, channel, ids, reason, callback)
    reason, callback = reasonCb(reason, callback)
    local seen, list, skipped = {}, {}, {}
    local limit = os.time() - 14 * 86400 + 60
    for _, mid in ipairs(ids or {}) do
        mid = tostring(mid)
        if not seen[mid] then
            seen[mid] = true
            local ts = disFlip.snowflakeToTimestamp(mid)
            if ts and ts < limit then skipped[#skipped + 1] = mid else list[#list + 1] = mid end
        end
    end

    local result = { deleted = 0, skipped = skipped }
    local function finish(ok, status, data)
        if callback then
            if not ok then data = data or {}; data.deleted = result.deleted; data.skipped = skipped; callback(false, data, status)
            else callback(true, result, status) end
        end
    end

    if #list == 0 then return finish(true, 204) end
    if #list == 1 then
        return disFlip.deleteMessage(token, channel, list[1], reason, function(ok, data, status)
            if ok then result.deleted = 1 end
            finish(ok, status, data)
        end)
    end

    local i = 1
    local function nextBatch()
        local batch = {}
        for j = i, math.min(i + 99, #list) do batch[#batch + 1] = list[j] end
        i = i + #batch
        if #batch == 1 then
            -- a lonely last id: bulk-delete needs at least two
            disFlip.deleteMessage(token, channel, batch[1], reason, function(ok, data, status)
                if ok then result.deleted = result.deleted + 1 end
                finish(ok, status, data)
            end)
            return
        end
        call(token, "POST", path("channels", channel, "messages", "bulk-delete"), { messages = batch }, function(ok, data, status)
            if not ok then return finish(false, status, data) end
            result.deleted = result.deleted + #batch
            if i > #list then finish(true, status) else nextBatch() end
        end, { reason = reason })
    end
    nextBatch()
end

function disFlip.crosspostMessage(token, channel, message, callback)
    simple("Crosspost", token, "POST", path("channels", channel, "messages", message, "crosspost"), nil, callback)
end

----------------------------------------------------------------------
-- Reactions, pins, typing
----------------------------------------------------------------------

-- emoji: a unicode emoji ("👍") or "name:id" for custom emoji
function disFlip.addReaction(token, channel, message, emoji, callback)
    simple("Add reaction", token, "PUT",
        path("channels", channel, "messages", message, "reactions", disFlip.urlEncode(emoji), "@me"), nil, callback)
end

-- Remove the bot's own reaction
function disFlip.removeReaction(token, channel, message, emoji, callback)
    simple("Remove reaction", token, "DELETE",
        path("channels", channel, "messages", message, "reactions", disFlip.urlEncode(emoji), "@me"), nil, callback)
end

function disFlip.removeUserReaction(token, channel, message, emoji, user, callback)
    simple("Remove user reaction", token, "DELETE",
        path("channels", channel, "messages", message, "reactions", disFlip.urlEncode(emoji), user), nil, callback)
end

function disFlip.removeAllReactions(token, channel, message, emoji, callback)
    if type(emoji) == "function" then callback, emoji = emoji, nil end
    local p = path("channels", channel, "messages", message, "reactions")
    if emoji then p = p .. "/" .. disFlip.urlEncode(emoji) end
    simple("Remove reactions", token, "DELETE", p, nil, callback)
end

-- Users that reacted: opts { limit, after }
function disFlip.getReactions(token, channel, message, emoji, opts, callback)
    if type(opts) == "function" then callback, opts = opts, nil end
    opts = opts or {}
    simple("Get reactions", token, "GET",
        path("channels", channel, "messages", message, "reactions", disFlip.urlEncode(emoji)), nil, callback,
        { query = { limit = opts.limit, after = opts.after } })
end

function disFlip.pinMessage(token, channel, message, reason, callback)
    reason, callback = reasonCb(reason, callback)
    simple("Pin message", token, "PUT", path("channels", channel, "messages", "pins", message), nil, callback, { reason = reason })
end

function disFlip.unpinMessage(token, channel, message, reason, callback)
    reason, callback = reasonCb(reason, callback)
    simple("Unpin message", token, "DELETE", path("channels", channel, "messages", "pins", message), nil, callback, { reason = reason })
end

-- opts { limit = 1..50, before = ISO8601 timestamp }
function disFlip.getPins(token, channel, opts, callback)
    if type(opts) == "function" then callback, opts = opts, nil end
    opts = opts or {}
    simple("Get pins", token, "GET", path("channels", channel, "messages", "pins"), nil, callback,
        { query = { limit = opts.limit, before = opts.before } })
end

-- Shows "<bot> is typing..." for about 10 seconds
function disFlip.triggerTyping(token, channel, callback)
    simple("Typing", token, "POST", path("channels", channel, "typing"), nil, callback)
end

----------------------------------------------------------------------
-- Guilds, channels, members
----------------------------------------------------------------------

function disFlip.getChannel(token, channel, callback)
    simple("Get channel", token, "GET", path("channels", channel), nil, callback)
end

function disFlip.getGuild(token, guild, withCounts, callback)
    if type(withCounts) == "function" then callback, withCounts = withCounts, nil end
    simple("Get guild", token, "GET", path("guilds", guild), nil, callback,
        { query = { with_counts = withCounts and true or nil } })
end

function disFlip.getGuildChannels(token, guild, callback)
    simple("Get guild channels", token, "GET", path("guilds", guild, "channels"), nil, callback)
end

function disFlip.getGuildRoles(token, guild, callback)
    simple("Get guild roles", token, "GET", path("guilds", guild, "roles"), nil, callback)
end

function disFlip.getMember(token, guild, user, callback)
    simple("Get member", token, "GET", path("guilds", guild, "members", user), nil, callback)
end

function disFlip.searchMembers(token, guild, query, limit, callback)
    if type(limit) == "function" then callback, limit = limit, nil end
    simple("Search members", token, "GET", path("guilds", guild, "members", "search"), nil, callback,
        { query = { query = query, limit = limit or 10 } })
end

-- Generic member edit (nick, roles, mute, deaf, channel_id, communication_disabled_until)
function disFlip.editMember(token, guild, user, data, reason, callback)
    reason, callback = reasonCb(reason, callback)
    simple("Edit member", token, "PATCH", path("guilds", guild, "members", user), data, callback, { reason = reason })
end

-- nick = nil resets the nickname
function disFlip.setNickname(token, guild, user, nick, reason, callback)
    reason, callback = reasonCb(reason, callback)
    disFlip.editMember(token, guild, user, { nick = nick == nil and NULL or tostring(nick) }, reason, callback)
end

function disFlip.addRole(token, guild, user, role, reason, callback)
    reason, callback = reasonCb(reason, callback)
    simple("Add role", token, "PUT", path("guilds", guild, "members", user, "roles", role), nil, callback, { reason = reason })
end

function disFlip.removeRole(token, guild, user, role, reason, callback)
    reason, callback = reasonCb(reason, callback)
    simple("Remove role", token, "DELETE", path("guilds", guild, "members", user, "roles", role), nil, callback, { reason = reason })
end

function disFlip.kickMember(token, guild, user, reason, callback)
    reason, callback = reasonCb(reason, callback)
    simple("Kick", token, "DELETE", path("guilds", guild, "members", user), nil, callback, { reason = reason })
end

-- opts: { delete_message_seconds = 0..604800, reason = "..." } (or just a reason string)
function disFlip.banMember(token, guild, user, opts, callback)
    if type(opts) == "function" then callback, opts = opts, nil end
    if type(opts) == "string" then opts = { reason = opts } end
    opts = opts or {}
    local body = json.object({})
    if opts.delete_message_seconds then body.delete_message_seconds = opts.delete_message_seconds end
    simple("Ban", token, "PUT", path("guilds", guild, "bans", user), body, callback, { reason = opts.reason })
end

function disFlip.unbanMember(token, guild, user, reason, callback)
    reason, callback = reasonCb(reason, callback)
    simple("Unban", token, "DELETE", path("guilds", guild, "bans", user), nil, callback, { reason = reason })
end

function disFlip.getBans(token, guild, opts, callback)
    if type(opts) == "function" then callback, opts = opts, nil end
    opts = opts or {}
    simple("Get bans", token, "GET", path("guilds", guild, "bans"), nil, callback,
        { query = { limit = opts.limit, before = opts.before, after = opts.after } })
end

-- Time a member out for `seconds` (max 28 days). seconds = nil / 0 removes the timeout.
function disFlip.timeoutMember(token, guild, user, seconds, reason, callback)
    reason, callback = reasonCb(reason, callback)
    local until_ = NULL
    if seconds and seconds > 0 then
        seconds = math.min(seconds, 28 * 86400)
        until_ = isoTime(os.time() + seconds)
    end
    disFlip.editMember(token, guild, user, { communication_disabled_until = until_ }, reason, callback)
end

-- DM channel with a user. callback(success, channel)
function disFlip.createDM(token, user, callback)
    simple("Create DM", token, "POST", "/users/@me/channels", { recipient_id = id(user) }, callback)
end

-- Open a DM and send a message to it. payload: string or table.
function disFlip.sendDM(token, user, payload, callback)
    disFlip.createDM(token, user, function(ok, data, status, headers)
        if not ok or not data.id then
            if callback then callback(false, data, status, headers) end
            return
        end
        disFlip.sendMessageEx(token, data.id, payload, callback)
    end)
end

-- Create a channel of any type. opts: name, type (see disFlip.channelTypes),
-- parent_id, topic, nsfw, bitrate, user_limit, position, rate_limit_per_user,
-- permission_overwrites, available_tags, ...
function disFlip.createChannelEx(token, guild, opts, callback)
    local body = copy(opts)
    body.name = tostring(body.name)
    body.type = body.type or 0
    if body.parent_id ~= nil then body.parent_id = tostring(body.parent_id) end
    local reason = body.reason
    body.reason = nil
    simple("Create channel", token, "POST", path("guilds", guild, "channels"), body, callback, { reason = reason })
end

function disFlip.createVoiceChannel(token, guild, name, category, callback)
    disFlip.createChannelEx(token, guild, { name = name, type = disFlip.channelTypes.GUILD_VOICE, parent_id = category }, callback)
end

function disFlip.createCategory(token, guild, name, callback)
    disFlip.createChannelEx(token, guild, { name = name, type = disFlip.channelTypes.GUILD_CATEGORY }, callback)
end

function disFlip.createForumChannel(token, guild, name, category, callback)
    disFlip.createChannelEx(token, guild, { name = name, type = disFlip.channelTypes.GUILD_FORUM, parent_id = category }, callback)
end

-- Modify a channel (name, topic, parent_id, position, permission_overwrites, archived, locked, ...).
-- Use disFlip.null to clear a field such as parent_id.
function disFlip.editChannel(token, channel, data, reason, callback)
    reason, callback = reasonCb(reason, callback)
    local body = copy(data)
    if body.parent_id ~= nil and body.parent_id ~= NULL then body.parent_id = tostring(body.parent_id) end
    simple("Edit channel", token, "PATCH", path("channels", channel), body, callback, { reason = reason })
end

----------------------------------------------------------------------
-- Threads
----------------------------------------------------------------------

-- Thread that is not attached to a message. opts: name, auto_archive_duration
-- (60, 1440, 4320, 10080), type (default PUBLIC_THREAD), invitable, rate_limit_per_user
function disFlip.startThread(token, channel, opts, callback)
    local body = copy(opts)
    body.name = tostring(body.name)
    body.type = body.type or disFlip.channelTypes.PUBLIC_THREAD
    local reason = body.reason
    body.reason = nil
    simple("Start thread", token, "POST", path("channels", channel, "threads"), body, callback, { reason = reason })
end

function disFlip.startThreadFromMessage(token, channel, message, opts, callback)
    if type(opts) == "string" then opts = { name = opts } end
    local body = copy(opts)
    body.name = tostring(body.name)
    local reason = body.reason
    body.reason = nil
    simple("Start thread", token, "POST", path("channels", channel, "messages", message, "threads"), body, callback, { reason = reason })
end

-- Post in a forum / media channel. opts: name, message (string or payload),
-- auto_archive_duration, rate_limit_per_user, applied_tags = { tag ids }
function disFlip.createForumPost(token, channel, opts, callback)
    local body = copy(opts)
    body.name = tostring(body.name)
    body.message = toPayload(body.message)
    local reason = body.reason
    body.reason = nil
    simple("Create forum post", token, "POST", path("channels", channel, "threads"), body, callback, { reason = reason })
end

function disFlip.joinThread(token, thread, callback)
    simple("Join thread", token, "PUT", path("channels", thread, "thread-members", "@me"), nil, callback)
end

function disFlip.leaveThread(token, thread, callback)
    simple("Leave thread", token, "DELETE", path("channels", thread, "thread-members", "@me"), nil, callback)
end

function disFlip.addThreadMember(token, thread, user, callback)
    simple("Add thread member", token, "PUT", path("channels", thread, "thread-members", user), nil, callback)
end

function disFlip.removeThreadMember(token, thread, user, callback)
    simple("Remove thread member", token, "DELETE", path("channels", thread, "thread-members", user), nil, callback)
end

function disFlip.getThreadMembers(token, thread, callback)
    simple("Get thread members", token, "GET", path("channels", thread, "thread-members"), nil, callback)
end

function disFlip.getActiveThreads(token, guild, callback)
    simple("Get active threads", token, "GET", path("guilds", guild, "threads", "active"), nil, callback)
end

-- kind: "public" or "private"; opts { before = ISO8601, limit }
function disFlip.getArchivedThreads(token, channel, kind, opts, callback)
    if type(opts) == "function" then callback, opts = opts, nil end
    opts = opts or {}
    simple("Get archived threads", token, "GET", path("channels", channel, "threads", "archived", kind or "public"), nil, callback,
        { query = { before = opts.before, limit = opts.limit } })
end

function disFlip.archiveThread(token, thread, locked, callback)
    if type(locked) == "function" then callback, locked = locked, nil end
    disFlip.editChannel(token, thread, { archived = true, locked = locked and true or nil }, callback)
end

----------------------------------------------------------------------
-- Webhooks. Execution needs no bot token, only the webhook id + token.
----------------------------------------------------------------------

function disFlip.createWebhook(token, channel, name, avatar, callback)
    if type(avatar) == "function" then callback, avatar = avatar, nil end
    simple("Create webhook", token, "POST", path("channels", channel, "webhooks"),
        { name = tostring(name), avatar = avatar }, callback)
end

function disFlip.getChannelWebhooks(token, channel, callback)
    simple("Get webhooks", token, "GET", path("channels", channel, "webhooks"), nil, callback)
end

function disFlip.deleteWebhook(token, webhook, callback)
    simple("Delete webhook", token, "DELETE", path("webhooks", webhook), nil, callback)
end

-- Webhook payload extras: username, avatar_url, tts, thread_name (forum). Options:
--   opts.wait = true       answer with the created message instead of 204
--   opts.thread_id = "..." post into this thread
function disFlip.executeWebhook(webhook, webhookToken, payload, opts, callback)
    if type(opts) == "function" then callback, opts = opts, nil end
    opts = opts or {}
    simple("Execute webhook", nil, "POST", path("webhooks", webhook, webhookToken), toPayload(payload), callback,
        { noAuth = true, noGlobal = true, query = { wait = opts.wait and true or nil, thread_id = opts.thread_id } })
end

function disFlip.editWebhookMessage(webhook, webhookToken, message, payload, callback)
    simple("Edit webhook message", nil, "PATCH", path("webhooks", webhook, webhookToken, "messages", message), toPayload(payload), callback,
        { noAuth = true, noGlobal = true })
end

function disFlip.deleteWebhookMessage(webhook, webhookToken, message, callback)
    simple("Delete webhook message", nil, "DELETE", path("webhooks", webhook, webhookToken, "messages", message), nil, callback,
        { noAuth = true, noGlobal = true })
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
