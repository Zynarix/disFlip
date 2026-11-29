-- disFlip: Discord REST + Gateway library for Garry's Mod (reqwest + gwsockets)
-- https://github.com/Zynarix/disFlip
--
-- Layout of this file (search for the title between the "-----" lines):
--   Constants -> Small helpers / JSON / Misc string helpers -> Request layer
--   -> REST (messages, reactions, guilds, threads, webhooks, ...) -> Legacy API
--   -> Embed builder -> Components -> Gateway (cache, connection, event objects)
--   -> Interactions (commands, responses, context, router) -> Utilities
-- Documentation: README.md

pcall(require, "reqwest")
pcall(require, "gwsockets")

-- Discord requires bots to identify as "DiscordBot ($url, $versionNumber)"
local userAgent = "DiscordBot (https://github.com/Zynarix/disFlip, 1.0)"
local api = "https://discord.com/api/v10"
local wss = "wss://gateway.discord.gg/?v=10&encoding=json"

if not reqwest then
    return print("[DisFlip] reqwest not found: install gmsv_reqwest (see README, Requirements)")
end

-- The REST half of the library works without gwsockets, only the Gateway needs it.
local hasGateway = GWSockets ~= nil
if not hasGateway then
    print("[DisFlip] gwsockets not found: the Gateway is disabled, REST still works (see README, Requirements)")
end

local disFlip = {}

disFlip.apiBase = api
disFlip.userAgent = userAgent

-- Set to true to print every request/response and gateway event.
-- Failures that have no callback to report to are always printed.
disFlip.debug = false

-- How many times a request is retried after HTTP 429 before the 429 is reported.
disFlip.maxRetries = 5

-- At most this many requests wait in one rate limit bucket. A request that does not
-- fit is failed at once (status 0, data.error = "queue_full") instead of growing
-- memory without bound while Discord is limiting the bot.
disFlip.maxQueueSize = 1000

-- Set to false to silence the notes about deprecated functions.
disFlip.deprecationWarnings = true

----------------------------------------------------------------------
-- Constants
-- Plain tables, change them if Discord does. Nothing here talks to the network.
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

-- Discord limits for message payloads. Plain numbers, change them if Discord does.
disFlip.limits = {
    content = 2000,
    embeds = 10,
    embedTotal = 6000,       -- characters over all embeds of one message
    embedTitle = 256, embedDescription = 4096, embedFields = 25, embedFieldName = 256,
    embedFieldValue = 1024, embedFooter = 2048, embedAuthor = 256,
    actionRows = 5,          -- 40 top level components with the IS_COMPONENTS_V2 flag
    rowButtons = 5,
    stickers = 3,
    reason = 512,
    username = 80,           -- webhook username
}

-- What to do with a payload that breaks a limit:
--   "warn"     print a warning once per problem and send it as it is (Discord answers 400)
--   "truncate" print a warning and cut the content (and embed texts) to fit
--   "error"    raise an error
--   "off"      do not check
disFlip.limitMode = "warn"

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

disFlip.activityTypes = { PLAYING = 0, STREAMING = 1, LISTENING = 2, WATCHING = 3, CUSTOM = 4, COMPETING = 5 }

disFlip.interactionTypes = { PING = 1, APPLICATION_COMMAND = 2, MESSAGE_COMPONENT = 3, AUTOCOMPLETE = 4, MODAL_SUBMIT = 5 }

disFlip.callbackTypes = {
    PONG = 1,
    MESSAGE = 4,             -- CHANNEL_MESSAGE_WITH_SOURCE
    DEFERRED_MESSAGE = 5,    -- "thinking...", edit the answer later
    DEFERRED_UPDATE = 6,     -- components only: acknowledge, edit the message later
    UPDATE_MESSAGE = 7,      -- components only: edit the message the component is on
    AUTOCOMPLETE = 8,
    MODAL = 9
}

disFlip.commandTypes = { CHAT_INPUT = 1, USER = 2, MESSAGE = 3 }

disFlip.commandOptionTypes = {
    SUB_COMMAND = 1, SUB_COMMAND_GROUP = 2, STRING = 3, INTEGER = 4, BOOLEAN = 5, USER = 6,
    CHANNEL = 7, ROLE = 8, MENTIONABLE = 9, NUMBER = 10, ATTACHMENT = 11
}

disFlip.componentTypes = {
    ACTION_ROW = 1, BUTTON = 2, STRING_SELECT = 3, TEXT_INPUT = 4, USER_SELECT = 5, ROLE_SELECT = 6,
    MENTIONABLE_SELECT = 7, CHANNEL_SELECT = 8, LABEL = 18
}

disFlip.buttonStyles = { PRIMARY = 1, SECONDARY = 2, SUCCESS = 3, DANGER = 4, LINK = 5 }

disFlip.messageFlags = { SUPPRESS_EMBEDS = 4, EPHEMERAL = 64, SUPPRESS_NOTIFICATIONS = 4096, IS_COMPONENTS_V2 = 32768 }

local CT, OT = disFlip.componentTypes, disFlip.commandOptionTypes

----------------------------------------------------------------------
-- Small helpers
----------------------------------------------------------------------

local function now()
    return (SysTime and SysTime()) or CurTime()
end

-- Every line the library prints starts with "[DisFlip]".
local function say(...)
    local parts = {}
    for i = 1, select("#", ...) do parts[i] = tostring((select(i, ...))) end
    print("[DisFlip] " .. table.concat(parts, " "))
end

-- Printed only with disFlip.debug = true.
local function dlog(...)
    if disFlip.debug then say(...) end
end

-- Always printed, used when something fails and nobody can be told through a callback.
local warn = say

-- Error report that cannot be swallowed: ErrorNoHalt shows where it came from in GMod.
local function reportError(msg)
    if ErrorNoHalt then ErrorNoHalt(msg) else print(msg) end
end

-- Optional function(err, label, traceback) called whenever user code (a callback,
-- hook or command handler) raises an error. Errors inside it are ignored.
disFlip.onError = nil

local function tracebackHandler(e)
    return { err = tostring(e), trace = debug.traceback("", 2) }
end

-- Run user code without letting its errors break the library. The error is
-- logged with ErrorNoHalt (including where it happened); `label` says what
-- was running ("callback", "hook MESSAGE_CREATE", ...).
local function safeCallNamed(label, fn, ...)
    local args, n = { ... }, select("#", ...)
    local ok, res = xpcall(function() return fn(unpack(args, 1, n)) end, tracebackHandler)
    if not ok then
        reportError("[DisFlip] error in " .. label .. ": " .. res.err .. res.trace .. "\n")
        local handler = disFlip.onError
        if type(handler) == "function" then pcall(handler, res.err, label, res.trace) end
    end
    return ok
end

local function safeCall(fn, ...)
    return safeCallNamed("callback", fn, ...)
end

-- Printed once per process, used for deprecation notes.
local warnedOnce, warnedCount = {}, 0
local function warnOnce(key, ...)
    if warnedOnce[key] then return end
    if warnedCount >= 200 then warnedOnce, warnedCount = {}, 0 end -- never grow without bound
    warnedOnce[key] = true
    warnedCount = warnedCount + 1
    say(...)
end

-- Note about a deprecated function, once per process (disFlip.deprecationWarnings = false hides it).
local function deprecated(name, ...)
    if disFlip.deprecationWarnings == false then return end
    warnOnce("deprecated:" .. name, ...)
end

-- Cut a string to at most `max` characters (not bytes: a UTF-8 sequence is never cut in half).
local function clip(s, max)
    s = tostring(s)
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

local function copy(t)
    local out = {}
    for k, v in pairs(t or {}) do out[k] = v end
    return out
end

local function strlen(s)
    -- characters, not bytes
    return #tostring(s):gsub("[\128-\191]", "")
end

local function isoTime(ts)
    return os.date("!%Y-%m-%dT%H:%M:%SZ", ts)
end

disFlip.isoTime = isoTime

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

-- Replace every invalid UTF-8 sequence (a half cut character, stray continuation
-- bytes, overlong forms, surrogates, code points above U+10FFFF) by U+FFFD.
-- Discord answers HTTP 400 to a body that is not valid UTF-8, and strings coming from
-- the game (player names, chat text cut by byte) are not guaranteed to be valid.
local REPLACEMENT = "\239\191\189"

local function sanitizeUtf8(s)
    if not s:find("[\128-\255]") then return s end
    local out, n, i, len = {}, 0, 1, #s
    local from = 1 -- start of the pending valid run
    while i <= len do
        local b = s:byte(i)
        local size = 1
        if b >= 128 then
            local b2 = s:byte(i + 1)
            local ok = false
            if b >= 194 and b <= 223 then
                size, ok = 2, b2 ~= nil and b2 >= 128 and b2 <= 191
            elseif b >= 224 and b <= 239 then
                local b3 = s:byte(i + 2)
                size = 3
                if b2 and b3 and b3 >= 128 and b3 <= 191 then
                    if b == 224 then ok = b2 >= 160 and b2 <= 191        -- no overlong forms
                    elseif b == 237 then ok = b2 >= 128 and b2 <= 159    -- no surrogates
                    else ok = b2 >= 128 and b2 <= 191 end
                end
            elseif b >= 240 and b <= 244 then
                local b3, b4 = s:byte(i + 2), s:byte(i + 3)
                size = 4
                if b2 and b3 and b4 and b3 >= 128 and b3 <= 191 and b4 >= 128 and b4 <= 191 then
                    if b == 240 then ok = b2 >= 144 and b2 <= 191        -- no overlong forms
                    elseif b == 244 then ok = b2 >= 128 and b2 <= 143    -- up to U+10FFFF
                    else ok = b2 >= 128 and b2 <= 191 end
                end
            end
            if not ok then
                -- one replacement character per invalid byte, resume right after it
                if i > from then n = n + 1; out[n] = s:sub(from, i - 1) end
                n = n + 1; out[n] = REPLACEMENT
                i = i + 1
                from = i
                size = 0
            end
        end
        i = i + size
    end
    if n == 0 then return s end
    if from <= len then n = n + 1; out[n] = s:sub(from) end
    return table.concat(out)
end

disFlip.sanitizeUtf8 = sanitizeUtf8

local function encodeString(s)
    s = sanitizeUtf8(s)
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
    if depth > 64 then error("[DisFlip] disFlip.json.encode: structure too deep (cyclic?)", 0) end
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

----------------------------------------------------------------------
-- Request layer: unified callbacks, 429 handling, per-bucket queue
----------------------------------------------------------------------

local routeBuckets = {}    -- routeKey -> bucket
local sharedBuckets = {}   -- "<discord bucket hash>:<major id>" -> bucket
local bucketSeq = 0
local globalStates = {}   -- token id -> { blockedUntil, windowStart, count }
local tokenIds = {}       -- bare token -> small number used in bucket keys
local tokenSeq = 0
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
    -- the top-level resource of a webhook route is the webhook id AND its token
    -- (interaction followups all use the application id with a per-interaction token)
    if segs[1] == "webhooks" and segs[2] and segs[3] then
        major = "webhooks/" .. segs[2] .. "/" .. segs[3]
    end
    return method .. " /" .. table.concat(out, "/"), major or "global"
end

-- Buckets and the global limit belong to a token (a bot), not to the process:
-- two bots in one server must not slow each other down. Requests without a
-- token (webhooks, interactions) share id 0.
local function tokenIdOf(token)
    if token == nil then return 0 end
    local key = bareToken(token)
    local id_ = tokenIds[key]
    if not id_ then
        tokenSeq = tokenSeq + 1
        id_ = tokenSeq
        tokenIds[key] = id_
    end
    return id_
end

local function globalFor(tokenId)
    local g = globalStates[tokenId]
    if not g then
        g = { blockedUntil = 0, windowStart = 0, count = 0 }
        globalStates[tokenId] = g
    end
    return g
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
        local g = globalFor(job.tokenId)
        if g.blockedUntil > t then
            wait = math.max(wait, g.blockedUntil - t)
        end
        if t - g.windowStart >= 1 then
            g.windowStart, g.count = t, 0
        end
        -- urgent (blocking) jobs ignore our own soft limit, never Discord's announced ones
        if g.count >= GLOBAL_PER_SECOND and not job.urgent then
            wait = math.max(wait, g.windowStart + 1 - t)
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
        local shareKey = hash .. ":" .. job.major .. ":" .. job.tokenId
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
                local g = globalFor(job.tokenId)
                g.blockedUntil = math.max(g.blockedUntil, now() + retry)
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
    headers["User-Agent"] = disFlip.userAgent or userAgent
    -- Discord keeps at most 512 characters of the reason
    if job.reason then headers["X-Audit-Log-Reason"] = disFlip.urlEncode(clip(job.reason, 512)) end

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

    if not job.noGlobal then
        local g = globalFor(job.tokenId)
        g.count = g.count + 1
    end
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
--   opts.blocking ask reqwest to block until the answer. The request skips the
--                 queue and our own 45/s limit, but still waits (and then
--                 completes asynchronously) if Discord announced a rate limit.
--   callback(success: boolean, data: table, status: number, headers: table)
function disFlip.request(token, opts, callback)
    if type(opts) ~= "table" then error("[DisFlip] disFlip.request: opts must be a table, got " .. type(opts), 2) end
    if callback ~= nil and type(callback) ~= "function" then
        error("[DisFlip] disFlip.request: the callback must be a function, got " .. type(callback), 2)
    end
    if type(opts.path) ~= "string" or opts.path:sub(1, 1) ~= "/" then
        error("[DisFlip] disFlip.request: opts.path must be a string starting with '/', got " .. tostring(opts.path), 2)
    end
    if not opts.noAuth and (type(token) ~= "string" or bareToken(token):find("^%s*$")) then
        error("[DisFlip] disFlip.request: a bot token (a non-empty string) is required, got " .. type(token), 2)
    end
    local method = (opts.method or "GET"):upper()
    local path = opts.path
    if opts.query then path = path .. disFlip.buildQuery(opts.query) end
    local routeKey, major = routeOf(method, path)

    local job = {
        token = token,
        method = method,
        path = path,
        url = (disFlip.apiBase or api) .. path,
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
        tokenId = tokenIdOf(opts.noAuth and nil or token),
        callback = callback,
    }

    pruneBuckets()
    local bucket = getBucket(routeKey .. "@" .. major .. "#" .. job.tokenId)
    if bucket.merged then bucket = bucket.merged end

    if job.blocking then
        -- The legacy functions that return a value need the answer before they
        -- return, so a blocking request is not queued behind others: it is sent
        -- right away unless Discord itself told us to wait (a 429 or an empty bucket).
        job.urgent = true
        if waitTime(bucket, job) <= 0 then
            bucket.inflight = bucket.inflight + 1
            if bucket.remaining ~= nil then bucket.remaining = bucket.remaining - 1 end
            job.syncPump = true
            send(bucket, job)
            job.syncPump = nil
            return
        end
        job.urgent = nil
    end

    if #bucket.queue >= (disFlip.maxQueueSize or math.huge) then
        local msg = "request queue is full (" .. #bucket.queue .. " waiting for " .. bucket.key .. ")"
        if not job.callback then warn(job.method .. " " .. job.path .. " dropped: " .. msg) end
        finishJob(job, false, { error = "queue_full", message = msg }, 0, {})
        return
    end
    bucket.queue[#bucket.queue + 1] = job
    job.syncPump = true
    pump(bucket)
    job.syncPump = nil
end

-- Fail every request of this token that is still waiting in a queue (requests
-- already sent are not affected). Returns how many were cancelled. Used by bot:Shutdown.
function disFlip.cancelQueued(token)
    local id_, n, seen = tokenIdOf(token), 0, {}
    for _, b in pairs(routeBuckets) do
        if not seen[b] then
            seen[b] = true
            for i = #b.queue, 1, -1 do
                local job = b.queue[i]
                if job.tokenId == id_ then
                    table.remove(b.queue, i)
                    n = n + 1
                    finishJob(job, false, { error = "cancelled", message = "request cancelled" }, 0, {})
                end
            end
        end
    end
    return n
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

----------------------------------------------------------------------
-- REST
-- Every helper goes through disFlip.request. The trailing callback is optional:
-- callback(success, data, status, headers).
----------------------------------------------------------------------

-- Convenience: GET/POST/... helper with a REST path.
local function call(token, method, path, body, callback, extra)
    local opts = extra or {}
    opts.method = method
    opts.path = path
    opts.body = body
    disFlip.request(token, opts, callback)
end

-- REST path from parts. Every part has to be a plain id / name: a missing id or one
-- with "/", "?" or spaces would silently hit another endpoint, so it is an error.
local function path(...)
    local parts = {}
    for i = 1, select("#", ...) do
        local v = (select(i, ...))
        if v == nil or v == "" then
            error("[DisFlip] missing id in REST path (argument " .. i .. " of " .. select("#", ...) .. " is " .. tostring(v) .. ")", 3)
        end
        v = tostring(v)
        if not v:find("^[%w_%.@:%%%-]+$") then
            error("[DisFlip] invalid id '" .. v .. "': ids are digits (as a string), names contain only letters, digits and _ - . @", 3)
        end
        parts[i] = v
    end
    return "/" .. table.concat(parts, "/")
end

-- Builds a request callback for the legacy functions: failures are printed
-- (as before) unless a callback is there to take them.
local function legacyLog(label, hasCallback)
    return function(ok, data, status)
        if ok then
            dlog(label .. " OK, HTTP " .. tostring(status))
        elseif not hasCallback then
            warn(label .. " failed: HTTP " .. tostring(status) .. " " .. json.encode(data))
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

local function embedChars(e)
    local n = 0
    if type(e.title) == "string" then n = n + strlen(e.title) end
    if type(e.description) == "string" then n = n + strlen(e.description) end
    if type(e.footer) == "table" and e.footer.text then n = n + strlen(e.footer.text) end
    if type(e.author) == "table" and e.author.name then n = n + strlen(e.author.name) end
    if type(e.fields) == "table" then
        for _, f in ipairs(e.fields) do
            n = n + strlen(f.name or "") + strlen(f.value or "")
        end
    end
    return n
end

-- Check a message payload (a table, a string is always fine unless it is too long) against
-- the Discord limits. Returns a list of readable problems, empty when the payload is fine.
function disFlip.validatePayload(p)
    local L, problems = disFlip.limits, {}
    if type(p) == "string" then p = { content = p } end
    if type(p) ~= "table" then return problems end
    if type(p.content) == "string" and strlen(p.content) > L.content then
        problems[#problems + 1] = "content has " .. strlen(p.content) .. " characters, the limit is " .. L.content ..
            " (use disFlip.splitMessage / disFlip.sendLong)"
    end
    local embeds = p.embeds or (p.embed and { p.embed })
    if type(embeds) == "table" then
        if #embeds > L.embeds then
            problems[#problems + 1] = "a message holds at most " .. L.embeds .. " embeds, got " .. #embeds
        end
        local total = 0
        for i, e in ipairs(embeds) do
            if type(e) == "table" then
                local n = embedChars(e)
                total = total + n
                local pre = "embed " .. i .. ": "
                if type(e.title) == "string" and strlen(e.title) > L.embedTitle then
                    problems[#problems + 1] = pre .. "title is longer than " .. L.embedTitle
                end
                if type(e.description) == "string" and strlen(e.description) > L.embedDescription then
                    problems[#problems + 1] = pre .. "description is longer than " .. L.embedDescription
                end
                if type(e.fields) == "table" then
                    if #e.fields > L.embedFields then
                        problems[#problems + 1] = pre .. "has " .. #e.fields .. " fields, the limit is " .. L.embedFields
                    end
                    for _, f in ipairs(e.fields) do
                        if strlen(f.name or "") > L.embedFieldName or strlen(f.value or "") > L.embedFieldValue then
                            problems[#problems + 1] = pre .. "a field name/value is too long (" .. L.embedFieldName .. "/" .. L.embedFieldValue .. ")"
                            break
                        end
                    end
                end
            end
        end
        if total > L.embedTotal then
            problems[#problems + 1] = "the embeds hold " .. total .. " characters together, the limit is " .. L.embedTotal
        end
    end
    local comps = p.components
    if type(comps) == "table" then
        local v2 = type(p.flags) == "number" and math.floor(p.flags / 32768) % 2 == 1
        local max = v2 and 40 or L.actionRows
        if #comps > max then
            problems[#problems + 1] = "a message holds at most " .. max .. " top level components, got " .. #comps
        end
        for i, row in ipairs(comps) do
            if type(row) == "table" and row.type == 1 and type(row.components) == "table" and #row.components > L.rowButtons then
                problems[#problems + 1] = "component row " .. i .. " has " .. #row.components .. " items, the limit is " .. L.rowButtons
            end
        end
    end
    if type(p.sticker_ids) == "table" and #p.sticker_ids > L.stickers then
        problems[#problems + 1] = "at most " .. L.stickers .. " stickers per message"
    end
    if type(p.username) == "string" and strlen(p.username) > L.username then
        problems[#problems + 1] = "webhook username is longer than " .. L.username
    end
    return problems
end

-- Applies disFlip.limitMode. Returns the (possibly cut) payload.
local function enforceLimits(out)
    local mode = disFlip.limitMode
    if mode == "off" or mode == false then return out end
    local problems = disFlip.validatePayload(out)
    if #problems == 0 then return out end
    local text = table.concat(problems, "; ")
    if mode == "error" then error("[DisFlip] message payload breaks a Discord limit: " .. text, 4) end
    warnOnce("limit:" .. text, "message payload breaks a Discord limit: " .. text)
    if mode == "truncate" then
        local L = disFlip.limits
        if type(out.content) == "string" then out.content = clip(out.content, L.content) end
        if type(out.embeds) == "table" then
            local list = {}
            for i, e in ipairs(out.embeds) do
                if i > L.embeds then break end
                if type(e) == "table" then
                    e = copy(e)
                    if type(e.title) == "string" then e.title = clip(e.title, L.embedTitle) end
                    if type(e.description) == "string" then e.description = clip(e.description, L.embedDescription) end
                end
                list[#list + 1] = e
            end
            out.embeds = list
        end
    end
    return out
end

-- Split a long text into pieces of at most `limit` characters (default 2000, the message
-- limit) at line breaks, then spaces, only if needed in the middle of a word. UTF-8
-- characters are never cut. Returns a list of strings (at least one).
function disFlip.splitMessage(text, limit)
    text = tostring(text == nil and "" or text)
    limit = tonumber(limit) or disFlip.limits.content
    if limit < 1 then error("[DisFlip] splitMessage: limit must be at least 1", 2) end
    local parts = {}
    while strlen(text) > limit do
        local head = clip(text, limit)
        local nextChar = text:sub(#head + 1, #head + 1)
        -- prefer the last line break, else the last space, if it is in the second half
        local pos = head:match(".*()\n") or head:match(".*() ")
        if nextChar == "\n" or nextChar == " " then
            -- the piece ends exactly at a break
            parts[#parts + 1] = head
            text = text:sub(#head + 2)
        elseif pos and pos > #head / 2 then
            parts[#parts + 1] = text:sub(1, pos - 1)
            text = text:sub(pos + 1)
        else
            parts[#parts + 1] = head
            text = text:sub(#head + 1)
        end
    end
    if text ~= "" or #parts == 0 then parts[#parts + 1] = text end
    return parts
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
    -- escape_mentions = true: nobody is pinged by text in this message
    if out.escape_mentions then
        if type(out.content) == "string" then out.content = disFlip.escapeMentions(out.content) end
        if out.allowed_mentions == nil then out.allowed_mentions = disFlip.noMentions end
        out.escape_mentions = nil
    end
    if out.allowed_mentions == nil and disFlip.defaultAllowedMentions then
        out.allowed_mentions = disFlip.defaultAllowedMentions
    end
    return enforceLimits(out)
end

-- Optional middle argument: f(x?, callback?) called as f(callback) leaves x nil.
-- Used for (reason?, callback?) and (ephemeral?, callback?).
local function optional(a, b)
    if type(a) == "function" then return nil, a end
    return a, b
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
    p.message_reference = { message_id = tostring(message), channel_id = tostring(channel), fail_if_not_exists = false }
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
    reason, callback = optional(reason, callback)
    simple("Delete message", token, "DELETE", path("channels", channel, "messages", message), nil, callback, { reason = reason })
end

-- Delete many messages. Ids are de-duplicated, messages older than two weeks
-- (which the API refuses) are skipped, and more than 100 ids are split into
-- several requests. callback(success, { deleted = n, skipped = { ids } }, status)
function disFlip.bulkDelete(token, channel, ids, reason, callback)
    reason, callback = optional(reason, callback)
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

-- What the reaction endpoints want: the unicode emoji itself or "name:id".
-- Accepts <:name:id> (copied from message content) as well.
local function reactionEmoji(emoji)
    if emoji == nil or tostring(emoji) == "" then error("[DisFlip] an emoji is required", 3) end
    local e = disFlip.parseEmoji(emoji)
    if e then return e.name .. ":" .. e.id end
    return tostring(emoji)
end

----------------------------------------------------------------------
-- Reactions, pins, typing
----------------------------------------------------------------------

-- emoji: a unicode emoji ("👍") or "name:id" for custom emoji
function disFlip.addReaction(token, channel, message, emoji, callback)
    simple("Add reaction", token, "PUT",
        path("channels", channel, "messages", message, "reactions", disFlip.urlEncode(reactionEmoji(emoji)), "@me"), nil, callback)
end

-- Remove the bot's own reaction
function disFlip.removeReaction(token, channel, message, emoji, callback)
    simple("Remove reaction", token, "DELETE",
        path("channels", channel, "messages", message, "reactions", disFlip.urlEncode(reactionEmoji(emoji)), "@me"), nil, callback)
end

function disFlip.removeUserReaction(token, channel, message, emoji, user, callback)
    simple("Remove user reaction", token, "DELETE",
        path("channels", channel, "messages", message, "reactions", disFlip.urlEncode(reactionEmoji(emoji)), user), nil, callback)
end

function disFlip.removeAllReactions(token, channel, message, emoji, callback)
    if type(emoji) == "function" then callback, emoji = emoji, nil end
    local p = path("channels", channel, "messages", message, "reactions")
    if emoji then p = p .. "/" .. disFlip.urlEncode(reactionEmoji(emoji)) end
    simple("Remove reactions", token, "DELETE", p, nil, callback)
end

-- Users that reacted: opts { limit, after }
function disFlip.getReactions(token, channel, message, emoji, opts, callback)
    if type(opts) == "function" then callback, opts = opts, nil end
    opts = opts or {}
    simple("Get reactions", token, "GET",
        path("channels", channel, "messages", message, "reactions", disFlip.urlEncode(reactionEmoji(emoji))), nil, callback,
        { query = { limit = opts.limit, after = opts.after } })
end

function disFlip.pinMessage(token, channel, message, reason, callback)
    reason, callback = optional(reason, callback)
    simple("Pin message", token, "PUT", path("channels", channel, "messages", "pins", message), nil, callback, { reason = reason })
end

function disFlip.unpinMessage(token, channel, message, reason, callback)
    reason, callback = optional(reason, callback)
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
    reason, callback = optional(reason, callback)
    simple("Edit member", token, "PATCH", path("guilds", guild, "members", user), data, callback, { reason = reason })
end

-- nick = nil resets the nickname
function disFlip.setNickname(token, guild, user, nick, reason, callback)
    reason, callback = optional(reason, callback)
    disFlip.editMember(token, guild, user, { nick = nick == nil and NULL or tostring(nick) }, reason, callback)
end

function disFlip.addRole(token, guild, user, role, reason, callback)
    reason, callback = optional(reason, callback)
    simple("Add role", token, "PUT", path("guilds", guild, "members", user, "roles", role), nil, callback, { reason = reason })
end

function disFlip.removeRole(token, guild, user, role, reason, callback)
    reason, callback = optional(reason, callback)
    simple("Remove role", token, "DELETE", path("guilds", guild, "members", user, "roles", role), nil, callback, { reason = reason })
end

function disFlip.kickMember(token, guild, user, reason, callback)
    reason, callback = optional(reason, callback)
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
    reason, callback = optional(reason, callback)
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
    reason, callback = optional(reason, callback)
    local until_ = NULL
    if seconds and seconds > 0 then
        seconds = math.min(seconds, 28 * 86400)
        until_ = isoTime(os.time() + seconds)
    end
    disFlip.editMember(token, guild, user, { communication_disabled_until = until_ }, reason, callback)
end

-- DM channel with a user. callback(success, channel)
function disFlip.createDM(token, user, callback)
    simple("Create DM", token, "POST", "/users/@me/channels", { recipient_id = tostring(user) }, callback)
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
    reason, callback = optional(reason, callback)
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

----------------------------------------------------------------------
-- More REST: users, roles, invites, emojis, audit log, long messages
----------------------------------------------------------------------

function disFlip.getUser(token, user, callback)
    simple("Get user", token, "GET", path("users", user), nil, callback)
end

-- Guilds the bot is in. opts { limit, before, after, with_counts }
function disFlip.getBotGuilds(token, opts, callback)
    if type(opts) == "function" then callback, opts = opts, nil end
    opts = opts or {}
    simple("Get guilds", token, "GET", "/users/@me/guilds", nil, callback,
        { query = { limit = opts.limit, before = opts.before, after = opts.after, with_counts = opts.with_counts and true or nil } })
end

function disFlip.leaveGuild(token, guild, callback)
    simple("Leave guild", token, "DELETE", path("users", "@me", "guilds", guild), nil, callback)
end

-- Role. opts: name, permissions (number/name list/string), color, hoist, mentionable, icon
local function roleBody(opts)
    local body = copy(opts)
    body.reason = nil
    if body.name ~= nil then body.name = tostring(body.name) end
    if type(body.permissions) == "table" then body.permissions = disFlip.permissionString(unpack(body.permissions))
    elseif type(body.permissions) == "number" then body.permissions = string.format("%.0f", body.permissions) end
    if body.color ~= nil then body.color = disFlip.color(body.color) end
    return body
end

function disFlip.createRole(token, guild, opts, callback)
    opts = opts or {}
    simple("Create role", token, "POST", path("guilds", guild, "roles"), roleBody(opts), callback, { reason = opts.reason })
end

function disFlip.editRole(token, guild, role, opts, callback)
    opts = opts or {}
    simple("Edit role", token, "PATCH", path("guilds", guild, "roles", role), roleBody(opts), callback, { reason = opts.reason })
end

function disFlip.deleteRole(token, guild, role, reason, callback)
    reason, callback = optional(reason, callback)
    simple("Delete role", token, "DELETE", path("guilds", guild, "roles", role), nil, callback, { reason = reason })
end

-- Invites. opts: max_age (seconds, 0 = never), max_uses, temporary, unique
function disFlip.createInvite(token, channel, opts, callback)
    if type(opts) == "function" then callback, opts = opts, nil end
    local body = json.object(copy(opts))
    local reason = body.reason
    body.reason = nil
    simple("Create invite", token, "POST", path("channels", channel, "invites"), body, callback, { reason = reason })
end

function disFlip.getChannelInvites(token, channel, callback)
    simple("Get invites", token, "GET", path("channels", channel, "invites"), nil, callback)
end

function disFlip.getGuildInvites(token, guild, callback)
    simple("Get invites", token, "GET", path("guilds", guild, "invites"), nil, callback)
end

function disFlip.deleteInvite(token, code, reason, callback)
    reason, callback = optional(reason, callback)
    simple("Delete invite", token, "DELETE", path("invites", code), nil, callback, { reason = reason })
end

function disFlip.getEmojis(token, guild, callback)
    simple("Get emojis", token, "GET", path("guilds", guild, "emojis"), nil, callback)
end

-- image: a data URI ("data:image/png;base64,....")
function disFlip.createEmoji(token, guild, name, image, reason, callback)
    reason, callback = optional(reason, callback)
    simple("Create emoji", token, "POST", path("guilds", guild, "emojis"), { name = tostring(name), image = image, roles = json.array({}) }, callback, { reason = reason })
end

function disFlip.deleteEmoji(token, guild, emoji, reason, callback)
    reason, callback = optional(reason, callback)
    simple("Delete emoji", token, "DELETE", path("guilds", guild, "emojis", emoji), nil, callback, { reason = reason })
end

-- Audit log. opts { user_id, action_type, before, limit }
function disFlip.getAuditLog(token, guild, opts, callback)
    if type(opts) == "function" then callback, opts = opts, nil end
    opts = opts or {}
    simple("Get audit log", token, "GET", path("guilds", guild, "audit-logs"), nil, callback,
        { query = { user_id = opts.user_id, action_type = opts.action_type, before = opts.before, after = opts.after, limit = opts.limit } })
end

-- Edit the guild (name, verification_level, ...)
function disFlip.editGuild(token, guild, data, reason, callback)
    reason, callback = optional(reason, callback)
    simple("Edit guild", token, "PATCH", path("guilds", guild), data, callback, { reason = reason })
end

-- Move a member into a voice channel (nil / null disconnects them)
function disFlip.moveMember(token, guild, user, channel, reason, callback)
    reason, callback = optional(reason, callback)
    disFlip.editMember(token, guild, user, { channel_id = channel == nil and NULL or tostring(channel) }, reason, callback)
end

function disFlip.getWebhook(webhook, webhookToken, callback)
    simple("Get webhook", nil, "GET", path("webhooks", webhook, webhookToken), nil, callback, { noAuth = true, noGlobal = true })
end

function disFlip.getWebhookMessage(webhook, webhookToken, message, callback)
    simple("Get webhook message", nil, "GET", path("webhooks", webhook, webhookToken, "messages", message), nil, callback,
        { noAuth = true, noGlobal = true })
end

-- Send a text of any length: it is split with splitMessage and the pieces are sent one
-- after the other (in order). callback(success, listOfMessages, status) after the last piece.
-- payload may be a string or a table; embeds and components go with the LAST piece.
function disFlip.sendLong(token, channel, payload, callback)
    if type(payload) == "string" or type(payload) == "number" then payload = { content = tostring(payload) } end
    payload = copy(payload)
    local parts = disFlip.splitMessage(payload.content or "")
    local sent, i = {}, 0
    local function nextPart()
        i = i + 1
        local p
        if i == #parts then p = payload else p = { content = parts[i] } end
        p.content = parts[i]
        if i == #parts and parts[i] == "" then p.content = nil end
        disFlip.sendMessageEx(token, channel, p, function(ok, data, status, headers)
            if not ok then
                if callback then callback(false, data, status, headers) end
                return
            end
            sent[#sent + 1] = data
            if i >= #parts then
                if callback then callback(true, sent, status, headers) end
            else
                nextPart()
            end
        end)
    end
    nextPart()
end

----------------------------------------------------------------------
-- Legacy API
-- Original function names and signatures; every one keeps working. An optional
-- trailing callback was added where there was none.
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
    call(token, "POST", path("channels", channel, "messages"), enforceLimits(payload), chain("Send message", callback))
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
    call(token, "POST", path("guilds", guild, "channels"), body, chain("Create channel", callback))
end

-- Delete channel
function disFlip.deleteChannel(token, channel, callback, reason)
    if type(callback) == "string" then callback, reason = reason, callback end
    call(token, "DELETE", path("channels", channel), nil, chain("Delete channel", callback), { reason = reason })
end

-- Read messages. The legacy callback gets the plain message list; use
-- disFlip.getMessages for the (success, data, status) style.
-- The request is sent without waiting in the queue, so the returned list is
-- normally complete. If Discord asked us to wait (HTTP 429 / empty bucket) the
-- answer cannot be had synchronously: the returned table is then filled in
-- place as soon as the reply arrives (and the callback is called).
function disFlip.msgRead(token, channel, callback)
    local ret = {}
    disFlip.request(token, {
        blocking = true,
        path = path("channels", channel, "messages"),
        query = { limit = 50 }
    }, function(ok, data, status)
        if ok then
            for i = 1, #data do ret[i] = data[i] end
            if callback then callback(ret) end
        else
            warn("Read messages error: HTTP " .. tostring(status))
        end
    end)
    return ret
end

-- Await new message (legacy: polling. Prefer bot:WaitFor with the Gateway.)
-- Calls callback(newMessages) once and stops. Returns the timer name, pass it
-- to timer.Remove to cancel.
function disFlip.awaitMsg(token, chan, callback)
    deprecated("awaitMsg", "disFlip.awaitMsg is deprecated: it polls the REST API once a second. " ..
        "Use the gateway instead: gateway:WaitFor(\"MESSAGE_CREATE\", { channel_id = ... }, timeout, callback) " ..
        "(bot:WaitFor). Set disFlip.deprecationWarnings = false to hide this note.")
    if type(callback) ~= "function" then error("[DisFlip] awaitMsg: the callback must be a function", 2) end
    local newest
    local busy = false
    local name = "disFlipMsgAwait" .. tostring(chan) .. tostring(math.Round(CurTime(), 0)) .. "_" .. tostring(math.random(1, 1e9))

    local function poll()
        if busy then return end
        busy = true
        local query = { limit = 50 }
        if newest then query.after = newest end
        disFlip.request(token, { path = path("channels", chan, "messages"), query = query }, function(ok, data, status)
            busy = false
            if not ok then
                warn("Await messages error: HTTP " .. tostring(status))
                -- missing access / unknown channel / bad token will not fix themselves
                if status == 401 or status == 403 or status == 404 then timer.Remove(name) end
                return
            end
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
    -- a poll that never finds anything must not run (and use requests) forever
    local polls, maxPolls = 0, disFlip.awaitMaxPolls
    timer.Create(name, 1, 0, function()
        polls = polls + 1
        if maxPolls and polls > maxPolls then
            timer.Remove(name)
            warn("awaitMsg for channel " .. tostring(chan) .. " gave up after " .. maxPolls .. " polls")
            return
        end
        poll()
    end)
    return name
end

-- awaitMsg stops by itself after this many one second polls (nil = never)
disFlip.awaitMaxPolls = 3600

----------------------------------------------------------------------
-- Guild members (legacy shape) with ?after= pagination
----------------------------------------------------------------------

-- Fetch every member of a guild (1000 per page, ?after=<last id>).
--   opts.limit   page size, 1..1000 (default 1000)
--   opts.after   start after this user id
--   opts.single  fetch one page only
--   opts.maxPages safety limit (default 1000)
--   opts.blocking make the first page blocking (later pages never are)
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
            blocking = opts.blocking and pages == 1, -- never chain blocking requests, they freeze the server
            path = path("guilds", guild, "members"),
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
        -- block only when everything fitted into the one (blocking) page
        local single = #members < 1000
        disFlip.request(token, { blocking = single, path = path("guilds", guild, "roles") }, function(ok2, roles, status2)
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
-- Embed builder
--   local e = disFlip.embed():setTitle("Hi"):addField("a", "b", true)
-- The builder is the embed table itself, it can be passed anywhere an embed
-- is accepted (sendMessage, payload.embeds = { e1, e2 }). formatEmbed stays.
----------------------------------------------------------------------

local EMBED_LIMITS = { title = 256, description = 4096, footer = 2048, author = 256, fieldName = 256, fieldValue = 1024, fields = 25, total = 6000 }
disFlip.embedLimits = EMBED_LIMITS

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
        error("[DisFlip] an embed can have at most " .. EMBED_LIMITS.fields .. " fields", 2)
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
    local function add(s) if s then n = n + strlen(s) end end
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
-- Components
----------------------------------------------------------------------

-- label text of text inputs / selects that go into a modal (kept out of the JSON)
local labelOf = setmetatable({}, { __mode = "k" })

local function emojiOf(e)
    if e == nil then return nil end
    if type(e) == "table" then return e end
    e = tostring(e)
    local name, eid = e:match("^(.-):(%d+)$")
    if name then return { name = name, id = eid } end
    return { name = e }
end

-- Button. For link buttons (style "LINK") the third argument is the url, otherwise the custom_id.
--   disFlip.button("Click me", "PRIMARY", "btn_click")
--   disFlip.button("Docs", "LINK", "https://discord.com/developers/docs")
-- opts: emoji, disabled
function disFlip.button(label, style, idOrUrl, opts)
    opts = opts or {}
    if type(style) == "string" then
        local s = disFlip.buttonStyles[style:upper()]
        if not s then error("[DisFlip] unknown button style: " .. style, 2) end
        style = s
    end
    style = style or 1
    if idOrUrl == nil or idOrUrl == "" then error("[DisFlip] a button needs a custom_id (or a url for link buttons)", 2) end
    local b = { type = CT.BUTTON, style = style }
    if label ~= nil then b.label = clip(label, 80) end
    if style == 5 then
        b.url = tostring(idOrUrl)
    else
        if #tostring(idOrUrl) > 100 then error("[DisFlip] custom_id is longer than 100 characters", 2) end
        b.custom_id = tostring(idOrUrl)
    end
    if opts.emoji then b.emoji = emojiOf(opts.emoji) end
    if opts.disabled then b.disabled = true end
    return b
end

function disFlip.selectOption(label, value, description, opts)
    opts = opts or {}
    local o = { label = clip(label, 100), value = tostring(value == nil and label or value) }
    if description then o.description = clip(description, 100) end
    if opts.emoji then o.emoji = emojiOf(opts.emoji) end
    if opts.default then o.default = true end
    return o
end

local function selectBase(kind, customId, opts)
    opts = opts or {}
    if #tostring(customId) > 100 then error("[DisFlip] custom_id is longer than 100 characters", 3) end
    local s = { type = kind, custom_id = tostring(customId) }
    if opts.min_values and (opts.min_values < 0 or opts.min_values > 25) then error("[DisFlip] min_values must be between 0 and 25", 3) end
    if opts.max_values and (opts.max_values < 1 or opts.max_values > 25) then error("[DisFlip] max_values must be between 1 and 25", 3) end
    if opts.min_values and opts.max_values and opts.min_values > opts.max_values then error("[DisFlip] min_values is larger than max_values", 3) end
    if opts.placeholder then opts = copy(opts); opts.placeholder = clip(opts.placeholder, 150) end
    for _, k in ipairs({ "placeholder", "min_values", "max_values", "disabled", "required", "default_values" }) do
        if opts[k] ~= nil then s[k] = opts[k] end
    end
    if opts.label then labelOf[s] = opts.label end
    return s
end

-- String select menu. options: list of disFlip.selectOption(...) or plain strings.
-- opts: placeholder, min_values, max_values, disabled, required (modals), label (modals)
function disFlip.stringSelect(customId, options, opts)
    local s = selectBase(CT.STRING_SELECT, customId, opts)
    s.options = {}
    for i, o in ipairs(options or {}) do
        if type(o) == "table" then s.options[i] = o else s.options[i] = disFlip.selectOption(o, o) end
    end
    if #s.options == 0 or #s.options > 25 then error("[DisFlip] a string select needs 1 to 25 options", 2) end
    return s
end

function disFlip.userSelect(customId, opts) return selectBase(CT.USER_SELECT, customId, opts) end
function disFlip.roleSelect(customId, opts) return selectBase(CT.ROLE_SELECT, customId, opts) end
function disFlip.mentionableSelect(customId, opts) return selectBase(CT.MENTIONABLE_SELECT, customId, opts) end
function disFlip.channelSelect(customId, opts)
    local s = selectBase(CT.CHANNEL_SELECT, customId, opts)
    if opts and opts.channel_types then s.channel_types = opts.channel_types end
    return s
end

-- Text input for modals. style: "short" (one line) or "paragraph".
-- opts: min_length, max_length, required (default true), value, placeholder
function disFlip.textInput(customId, label, style, opts)
    opts = opts or {}
    if style == nil or style == "short" then style = 1 elseif style == "paragraph" then style = 2 end
    if style ~= 1 and style ~= 2 then error("[DisFlip] text input style must be \"short\" or \"paragraph\"", 2) end
    if #tostring(customId) > 100 then error("[DisFlip] custom_id is longer than 100 characters", 2) end
    if opts.max_length and (opts.max_length < 1 or opts.max_length > 4000) then
        error("[DisFlip] text input max_length must be between 1 and 4000", 2)
    end
    if opts.min_length and (opts.min_length < 0 or opts.min_length > 4000 or (opts.max_length and opts.min_length > opts.max_length)) then
        error("[DisFlip] text input min_length must be between 0 and max_length (at most 4000)", 2)
    end
    if opts.placeholder then opts = copy(opts); opts.placeholder = clip(opts.placeholder, 100) end
    if opts.value then opts = copy(opts); opts.value = clip(opts.value, opts.max_length or 4000) end
    local t = { type = CT.TEXT_INPUT, custom_id = tostring(customId), style = style }
    for _, k in ipairs({ "min_length", "max_length", "required", "value", "placeholder" }) do
        if opts[k] ~= nil then t[k] = opts[k] end
    end
    labelOf[t] = label
    return t
end

-- Layout row: up to 5 buttons or exactly one select
function disFlip.actionRow(...)
    local items = { ... }
    if #items == 1 and type(items[1]) == "table" and items[1].type == nil and items[1][1] ~= nil then items = items[1] end
    if #items == 0 then error("[DisFlip] an action row cannot be empty", 2) end
    local buttons, selects = 0, 0
    for _, c in ipairs(items) do
        if c.type == CT.BUTTON then buttons = buttons + 1 else selects = selects + 1 end
    end
    if selects > 1 or (selects == 1 and buttons > 0) or buttons > 5 then
        error("[DisFlip] an action row holds up to 5 buttons or a single select menu", 2)
    end
    local row = { type = CT.ACTION_ROW, components = {} }
    for i, c in ipairs(items) do
        row.components[i] = c
        local label = labelOf[c]
        if label and c.type == CT.TEXT_INPUT and c.label == nil then
            -- text inputs directly in an action row still carry their own label
            c = copy(c)
            c.label = clip(label, 45)
            row.components[i] = c
        end
    end
    return row
end

-- Label wrapper used in modals: a text/select component with a title and description
function disFlip.label(label, component, description)
    local l = { type = CT.LABEL, label = clip(label, 45), component = component }
    if description then l.description = clip(description, 100) end
    return l
end

-- Modal response data. Pass text inputs / selects directly, they are wrapped in labels
-- (the text given to textInput becomes the label), or pass your own labels / rows.
--   disFlip.modal("report", "Bug report", {
--       disFlip.textInput("what", "What happened?", "paragraph", { max_length = 500 }),
--       disFlip.textInput("where", "Where?")
--   })
function disFlip.modal(customId, title, components)
    if #tostring(customId) > 100 then error("[DisFlip] custom_id is longer than 100 characters", 2) end
    local out = {}
    for i, c in ipairs(components or {}) do
        if c.type == CT.LABEL or c.type == CT.ACTION_ROW then
            out[i] = c
        else
            out[i] = disFlip.label(labelOf[c] or c.custom_id, c)
        end
    end
    if #out == 0 or #out > 5 then error("[DisFlip] a modal holds 1 to 5 components", 2) end
    return { custom_id = tostring(customId), title = clip(title, 45), components = out }
end

-- Values of a submitted modal: { custom_id = "text" | { "selected", ... } }
function disFlip.modalValues(data)
    local out = {}
    local function walk(list)
        for _, c in ipairs(list or {}) do
            if c.custom_id then
                if c.value ~= nil then out[c.custom_id] = c.value
                elseif c.values ~= nil then out[c.custom_id] = c.values end
            end
            if c.component then walk({ c.component }) end
            if c.components then walk(c.components) end
        end
    end
    walk(data and data.components)
    return out
end

----------------------------------------------------------------------
-- Gateway
----------------------------------------------------------------------

-- Activity for setPresence. disFlip.activity("with Lua", "PLAYING")
-- A CUSTOM activity shows `name` as the status text.
function disFlip.activity(name, kind, url)
    if type(kind) == "string" then kind = disFlip.activityTypes[kind:upper()] end
    kind = kind or 0
    if kind == 4 then return { name = "Custom Status", type = 4, state = tostring(name) } end
    return { name = tostring(name), type = kind, url = url }
end

-- Tunables (also overridden by tests)
disFlip.reconnectBase = 1       -- first reconnect delay in seconds, doubled each attempt
disFlip.reconnectMax = 60       -- upper bound of the delay
disFlip.reconnectJitter = 0.2   -- random extra of up to 20 percent
disFlip.helloTimeout = 30       -- seconds to wait for HELLO after connecting
-- gwsockets does not report the close code, so Discord's fatal codes (4004, 4013, 4014 ...)
-- cannot be seen. They are always sent right after IDENTIFY, so the bot gives up when the
-- connection was closed this many times in a row after IDENTIFY without ever getting READY.
disFlip.maxIdentifyFailures = 5
disFlip.random = function() return math.random() end

-- Close codes after which reconnecting cannot work (bad token, bad intents ...)
local FATAL_CLOSE = {
    [4004] = "authentication failed: the token is wrong",
    [4010] = "invalid shard",
    [4011] = "sharding required",
    [4012] = "invalid API version",
    [4013] = "invalid intents, check https://discord.com/developers/docs/topics/gateway#gateway-intents",
    [4014] = "disallowed intents: enable the privileged intent in the Developer Portal"
}
-- Close codes after which the session is gone and the bot has to identify again
local NO_RESUME_CLOSE = { [4007] = true, [4009] = true }

function disFlip.formGatewayMsg(op, data)
    -- "d" is always present: heartbeats carry null until the first event arrived
    return json.encode({ op = op, d = data == nil and NULL or data })
end

-- Delay in seconds before reconnect attempt number `attempt` (0, 1, 2 ...)
function disFlip.gatewayBackoff(attempt)
    local delay = math.min(disFlip.reconnectMax, disFlip.reconnectBase * 2 ^ attempt)
    return delay * (1 + disFlip.reconnectJitter * disFlip.random())
end

----------------------------------------------------------------------
-- Cache (optional): guilds, channels, roles and members
-- gw = disFlip.startGateway(token, intents, { cache = true }); gw.cache:getGuild(id)
----------------------------------------------------------------------

local Cache = {}
Cache.__index = Cache

local GUILD_COLLECTIONS = {
    channels = true, threads = true, roles = true, members = true, presences = true, voice_states = true,
    stage_instances = true, guild_scheduled_events = true, emojis = true, stickers = true, soundboard_sounds = true
}

-- Upper bounds so a huge guild cannot eat the server's memory. When a limit is hit the
-- oldest-looking (arbitrary) entries are dropped: the cache is a convenience, never the
-- source of truth. Set a limit to nil for "unlimited". Per guild: members, channels.
-- cache.cacheMembers = false stores no members at all (roles/channels/guilds stay).
disFlip.cacheLimits = { members = 25000, channels = 5000, guilds = 5000 }

function disFlip.createCache(opts)
    opts = opts or {}
    local c = setmetatable({ guilds = {}, channelGuild = {}, unavailable = {}, counts = {} }, Cache)
    c.cacheMembers = opts.members ~= false
    c.limits = {}
    for k, v in pairs(disFlip.cacheLimits) do c.limits[k] = v end
    for k, v in pairs(opts.limits or {}) do c.limits[k] = v end
    return c
end

-- number of entries of a guild collection, counted on the side (no pairs() on every insert)
local function bump(self, gid, kind, delta)
    local c = self.counts[gid]
    if not c then c = { members = 0, channels = 0 }; self.counts[gid] = c end
    c[kind] = c[kind] + delta
end

-- store t[key] = value, evicting an arbitrary other entry when over the limit
local function put(self, gid, kind, t, key, value, limit)
    if t[key] == nil then
        bump(self, gid, kind, 1)
        local c = self.counts[gid]
        if limit and c[kind] > limit then
            local victim = next(t)
            if victim == key then victim = next(t, victim) end
            if victim ~= nil then
                t[victim] = nil
                bump(self, gid, kind, -1)
                if kind == "channels" then self.channelGuild[victim] = nil end
            end
        end
    end
    t[key] = value
end

local function drop(self, gid, kind, t, key)
    if t[key] ~= nil then
        t[key] = nil
        bump(self, gid, kind, -1)
    end
end

local function guildEntry(self, gid)
    local g = self.guilds[gid]
    if not g then
        g = { id = gid, channels = {}, roles = {}, members = {} }
        self.guilds[gid] = g
    end
    return g
end

local function storeChannel(self, gid, ch)
    if not (gid and ch and ch.id) then return end
    ch.guild_id = ch.guild_id or gid
    put(self, gid, "channels", guildEntry(self, gid).channels, ch.id, ch, self.limits.channels)
    self.channelGuild[ch.id] = gid
end

local function storeMember(self, gid, m)
    if not self.cacheMembers then return end
    if not (gid and m and m.user and m.user.id) then return end
    put(self, gid, "members", guildEntry(self, gid).members, m.user.id, m, self.limits.members)
end

function Cache:handle(name, d)
    if type(d) ~= "table" then return end
    if name == "READY" then
        -- READY always starts a new session: whatever was cached during an earlier one
        -- may be gone now (left guilds, deleted channels) and Discord will not say so.
        -- GUILD_CREATE refills the cache for every guild the bot is still in.
        self:clear()
        self.user = d.user
        for _, g in ipairs(d.guilds or {}) do
            if g.id then self.unavailable[g.id] = true end
        end
    elseif name == "GUILD_CREATE" then
        local gid = d.id
        if not gid then return end
        local entry = { id = gid, channels = {}, roles = {}, members = {} }
        for k, v in pairs(d) do
            if not GUILD_COLLECTIONS[k] then entry[k] = v end
        end
        if not self.guilds[gid] and self.limits.guilds and self:guildCount() >= self.limits.guilds then
            -- too many guilds: forget an arbitrary one instead of growing forever
            local victim = next(self.guilds)
            if victim ~= nil then self:_forgetGuild(victim) end
        end
        self.counts[gid] = nil
        self.guilds[gid] = entry
        self.unavailable[gid] = nil
        for _, ch in ipairs(d.channels or {}) do storeChannel(self, gid, ch) end
        for _, th in ipairs(d.threads or {}) do storeChannel(self, gid, th) end
        for _, r in ipairs(d.roles or {}) do entry.roles[r.id] = r end
        for _, m in ipairs(d.members or {}) do storeMember(self, gid, m) end
    elseif name == "GUILD_UPDATE" then
        local entry = guildEntry(self, d.id)
        for k, v in pairs(d) do
            if not GUILD_COLLECTIONS[k] then entry[k] = v end
        end
        for _, r in ipairs(d.roles or {}) do entry.roles[r.id] = r end
    elseif name == "GUILD_DELETE" then
        local entry = self.guilds[d.id]
        if d.unavailable then
            -- an outage, the bot is still a member
            if entry then entry.unavailable = true end
            self.unavailable[d.id] = true
        elseif entry then
            self:_forgetGuild(d.id)
            self.unavailable[d.id] = nil
        end
    elseif name == "CHANNEL_CREATE" or name == "CHANNEL_UPDATE" or name == "THREAD_CREATE" or name == "THREAD_UPDATE" then
        storeChannel(self, d.guild_id, d)
    elseif name == "THREAD_LIST_SYNC" then
        for _, th in ipairs(d.threads or {}) do storeChannel(self, d.guild_id, th) end
    elseif name == "CHANNEL_DELETE" or name == "THREAD_DELETE" then
        local gid = d.guild_id or self.channelGuild[d.id]
        local entry = gid and self.guilds[gid]
        if entry then drop(self, gid, "channels", entry.channels, d.id) end
        self.channelGuild[d.id] = nil
    elseif name == "GUILD_ROLE_CREATE" or name == "GUILD_ROLE_UPDATE" then
        if d.guild_id and d.role then guildEntry(self, d.guild_id).roles[d.role.id] = d.role end
    elseif name == "GUILD_ROLE_DELETE" then
        local entry = self.guilds[d.guild_id]
        if entry then entry.roles[d.role_id] = nil end
    elseif name == "GUILD_MEMBER_ADD" then
        storeMember(self, d.guild_id, d)
    elseif name == "GUILD_MEMBER_UPDATE" then
        local entry = d.guild_id and guildEntry(self, d.guild_id)
        local uid = d.user and d.user.id
        if entry and uid then
            local m = entry.members[uid]
            if m then
                for k, v in pairs(d) do m[k] = v end
            elseif self.cacheMembers then
                put(self, d.guild_id, "members", entry.members, uid, d, self.limits.members)
            end
        end
    elseif name == "GUILD_MEMBER_REMOVE" then
        local entry = self.guilds[d.guild_id]
        if entry and d.user then drop(self, d.guild_id, "members", entry.members, d.user.id) end
    elseif name == "GUILD_MEMBERS_CHUNK" then
        for _, m in ipairs(d.members or {}) do storeMember(self, d.guild_id, m) end
    end
end

function Cache:_forgetGuild(gid)
    local entry = self.guilds[gid]
    if entry then
        for cid in pairs(entry.channels) do
            if self.channelGuild[cid] == gid then self.channelGuild[cid] = nil end
        end
    end
    self.guilds[gid] = nil
    self.counts[gid] = nil
end

function Cache:getGuild(gid) return self.guilds[tostring(gid)] end

function Cache:getChannel(cid)
    cid = tostring(cid)
    local gid = self.channelGuild[cid]
    local g = gid and self.guilds[gid]
    return g and g.channels[cid]
end

function Cache:getRole(gid, rid)
    local g = self.guilds[tostring(gid)]
    return g and g.roles[tostring(rid)]
end

function Cache:getMember(gid, uid)
    local g = self.guilds[tostring(gid)]
    return g and g.members[tostring(uid)]
end

function Cache:guildCount()
    local n = 0
    for _ in pairs(self.guilds) do n = n + 1 end
    return n
end

function Cache:clear()
    self.guilds, self.channelGuild, self.unavailable, self.counts = {}, {}, {}, {}
end

----------------------------------------------------------------------
-- Gateway connection
----------------------------------------------------------------------

local Gateway = {}
Gateway.__index = Gateway
local gatewaySeq, hookSeq, nonceSeq, waitSeq = 0, 0, 0, 0

local function timerName(self, what) return "DisFlip" .. what .. "_" .. self.id end

function Gateway:_stopTimers()
    timer.Remove(timerName(self, "HB"))
    timer.Remove(timerName(self, "HBFirst"))
    timer.Remove(timerName(self, "Hello"))
end

function Gateway:_clearSession()
    self.sid, self.resu, self.seq = nil, "", nil
end

-- Send an op to the gateway. d may be nil (sent as null).
function Gateway:send(op, d)
    if not self.ws then return false end
    self.ws:write(disFlip.formGatewayMsg(op, d))
    return true
end

-- GWSockets objects are passed around as "con" in old code: keep these working
function Gateway:write(msg)
    if not self.ws then return false end
    self.ws:write(msg)
    return true
end

function Gateway:IsValid() return not self.stopped end
function Gateway:isConnected() return self.ready == true end

function Gateway:_fire(name, d)
    local list = self.hooks[name]
    if list then
        local snapshot = {}
        for i, h in ipairs(list) do snapshot[i] = h end
        for _, h in ipairs(snapshot) do safeCallNamed("hook " .. name .. " (" .. tostring(h.id) .. ")", h.fn, d, name) end
    end
    -- legacy styles: con.callback[name] = fn and con[name] = fn
    local legacy = self.callback[name]
    if type(legacy) == "function" then safeCallNamed("hook " .. name, legacy, d, name) end
    local direct = rawget(self, name)
    if type(direct) == "function" then safeCallNamed("hook " .. name, direct, d, name) end
    local all = self.hooks["*"]
    if all and name ~= "*" then
        local snapshot = {}
        for i, h in ipairs(all) do snapshot[i] = h end
        for _, h in ipairs(snapshot) do safeCallNamed("hook * (" .. tostring(h.id) .. ")", h.fn, d, name) end
    end
end

-- Events Discord sends plus the ones the library adds (GATEWAY_DISCONNECT, GATEWAY_FATAL).
-- Only used to warn about typos in hook names; an unlisted event still works.
local KNOWN_EVENTS = {}
for name in ([[READY RESUMED RECONNECT APPLICATION_COMMAND_PERMISSIONS_UPDATE AUTO_MODERATION_RULE_CREATE
AUTO_MODERATION_RULE_UPDATE AUTO_MODERATION_RULE_DELETE AUTO_MODERATION_ACTION_EXECUTION CHANNEL_CREATE
CHANNEL_UPDATE CHANNEL_DELETE CHANNEL_PINS_UPDATE THREAD_CREATE THREAD_UPDATE THREAD_DELETE THREAD_LIST_SYNC
THREAD_MEMBER_UPDATE THREAD_MEMBERS_UPDATE ENTITLEMENT_CREATE ENTITLEMENT_UPDATE ENTITLEMENT_DELETE GUILD_CREATE
GUILD_UPDATE GUILD_DELETE GUILD_AUDIT_LOG_ENTRY_CREATE GUILD_BAN_ADD GUILD_BAN_REMOVE GUILD_EMOJIS_UPDATE
GUILD_STICKERS_UPDATE GUILD_INTEGRATIONS_UPDATE GUILD_MEMBER_ADD GUILD_MEMBER_REMOVE GUILD_MEMBER_UPDATE
GUILD_MEMBERS_CHUNK GUILD_ROLE_CREATE GUILD_ROLE_UPDATE GUILD_ROLE_DELETE GUILD_SCHEDULED_EVENT_CREATE
GUILD_SCHEDULED_EVENT_UPDATE GUILD_SCHEDULED_EVENT_DELETE GUILD_SCHEDULED_EVENT_USER_ADD
GUILD_SCHEDULED_EVENT_USER_REMOVE GUILD_SOUNDBOARD_SOUND_CREATE GUILD_SOUNDBOARD_SOUND_UPDATE
GUILD_SOUNDBOARD_SOUND_DELETE GUILD_SOUNDBOARD_SOUNDS_UPDATE INTEGRATION_CREATE INTEGRATION_UPDATE
INTEGRATION_DELETE INTERACTION_CREATE INVITE_CREATE INVITE_DELETE MESSAGE_CREATE MESSAGE_UPDATE MESSAGE_DELETE
MESSAGE_DELETE_BULK MESSAGE_REACTION_ADD MESSAGE_REACTION_REMOVE MESSAGE_REACTION_REMOVE_ALL
MESSAGE_REACTION_REMOVE_EMOJI MESSAGE_POLL_VOTE_ADD MESSAGE_POLL_VOTE_REMOVE PRESENCE_UPDATE
STAGE_INSTANCE_CREATE STAGE_INSTANCE_UPDATE STAGE_INSTANCE_DELETE SUBSCRIPTION_CREATE SUBSCRIPTION_UPDATE
SUBSCRIPTION_DELETE TYPING_START USER_UPDATE VOICE_CHANNEL_EFFECT_SEND VOICE_STATE_UPDATE VOICE_SERVER_UPDATE
WEBHOOKS_UPDATE GATEWAY_DISCONNECT GATEWAY_FATAL]]):gmatch("%S+") do
    KNOWN_EVENTS[name] = true
end
disFlip.knownEvents = KNOWN_EVENTS

-- "message_create" -> "MESSAGE_CREATE"; "*" stays. Errors for anything that is not a name.
local function eventName(name, level)
    if type(name) ~= "string" or name == "" then
        error("[DisFlip] an event name must be a non-empty string like \"MESSAGE_CREATE\", got " .. type(name), level or 3)
    end
    if name == "*" then return name end
    name = name:upper()
    if not KNOWN_EVENTS[name] then
        warnOnce("event:" .. name, "unknown gateway event name '" .. name .. "', check for a typo (hooks for it are still registered)")
    end
    return name
end
disFlip.normalizeEventName = eventName

-- AddHook(event, fn) -> id      or      AddHook(event, id, fn) -> id
-- Several hooks per event are allowed, they run in the order they were added.
-- An existing hook with the same id is replaced. Event "*" receives everything.
-- Shortcuts:
--   AddHook({ "GUILD_MEMBER_ADD", "GUILD_MEMBER_REMOVE" }, fn)   one handler for several events
--   AddHook("MESSAGE_CREATE", { fn1, fn2, fn3 })                  a list of handlers
-- With a list the returned id belongs to the whole group: RemoveHook(event, id) removes
-- every handler of the group. Event names are case-insensitive.
function Gateway:AddHook(event, a, b)
    local hid, fn
    if type(a) == "function" or (type(a) == "table" and b == nil) then
        hid, fn = nil, a
    else
        hid, fn = a, b
    end
    if type(fn) ~= "function" and type(fn) ~= "table" then error("[DisFlip] AddHook needs a function (or a list of functions)", 2) end
    if hid == nil then
        -- anonymous hook: a nil id must never match (and replace) another hook
        hookSeq = hookSeq + 1
        hid = "hook" .. hookSeq
    end
    if type(event) == "table" then
        for _, ev in ipairs(event) do self:AddHook(ev, hid, fn) end
        return hid
    end
    event = eventName(event, 2)
    local fns, group = fn, nil
    if type(fn) == "function" then fns = { fn } else group = hid end
    if #fns == 0 then error("[DisFlip] AddHook got an empty list of functions", 2) end
    local list = self.hooks[event]
    if not list then
        list = {}
        self.hooks[event] = list
    end
    for i, f in ipairs(fns) do
        if type(f) ~= "function" then error("[DisFlip] AddHook: item " .. i .. " of the handler list is not a function", 2) end
        local id_ = group and (hid .. "#" .. i) or hid
        local found = false
        for _, h in ipairs(list) do
            if h.id == id_ then h.fn, h.group, found = f, group, true end
        end
        if not found then list[#list + 1] = { id = id_, fn = f, group = group } end
    end
    return hid
end
Gateway.on = Gateway.AddHook

-- AddHooks({ MESSAGE_CREATE = fn, READY = { fn1, fn2 } }) -> { MESSAGE_CREATE = id, ... }
function Gateway:AddHooks(map)
    if type(map) ~= "table" then error("[DisFlip] AddHooks needs a table { EVENT = function | list }", 2) end
    local ids = {}
    for event, fn in pairs(map) do ids[event] = self:AddHook(event, fn) end
    return ids
end

-- RemoveHook(event, idOrFunction) -> true if something was removed.
-- The id of a group (AddHook with a list) removes the whole group.
function Gateway:RemoveHook(event, idOrFn)
    if type(event) == "table" then
        local any = false
        for _, ev in ipairs(event) do if self:RemoveHook(ev, idOrFn) then any = true end end
        return any
    end
    if type(event) == "string" and event ~= "*" then event = event:upper() end
    local list = self.hooks[event]
    if not list then return false end
    local removed = false
    for i = #list, 1, -1 do
        local h = list[i]
        if h.id == idOrFn or h.fn == idOrFn or (h.group ~= nil and h.group == idOrFn) then
            table.remove(list, i)
            removed = true
        end
    end
    if #list == 0 then self.hooks[event] = nil end
    return removed
end

function Gateway:ClearHooks(event)
    if event then self.hooks[event] = nil else self.hooks = {} end
end

local function matches(filter, d)
    if filter == nil then return true end
    if type(filter) == "function" then
        local ok, res = pcall(filter, d)
        if not ok then
            warn("WaitFor filter raised an error: " .. tostring(res))
            return false
        end
        return res and true or false
    end
    if type(filter) == "table" then
        if type(d) ~= "table" then return false end
        for k, v in pairs(filter) do
            if d[k] ~= v then return false end
        end
        return true
    end
    return false
end

-- Wait for the next event that passes `filter` (function(data) -> bool, a table
-- of fields that have to be equal, or nil). callback(data) is called once, or
-- callback(nil, "timeout") after `timeout` seconds (default 60).
-- Inside a coroutine the callback can be left out: WaitFor then yields and
-- returns data, or nil, "timeout". Returns a handle with :cancel().
function Gateway:WaitFor(event, filter, timeout, callback)
    if type(timeout) == "function" and callback == nil then callback, timeout = timeout, nil end
    timeout = timeout or 60
    local co
    if callback == nil then
        co = coroutine.running()
        if not co then error("[DisFlip] WaitFor needs a callback outside of a coroutine", 2) end
        callback = function(...)
            local ok, err = coroutine.resume(co, ...)
            if not ok then
                -- an error in the user's coroutine after the wait must not vanish
                reportError("[DisFlip] error in coroutine after WaitFor: " .. debug.traceback(co, tostring(err)) .. "\n")
            end
        end
    end
    if self.stopped then
        -- a closed gateway never fires again: answer right away instead of leaking a timer
        if co then return nil, "closed" end
        safeCall(callback, nil, "closed")
        return { cancel = function() end }
    end
    event = disFlip.normalizeEventName(event, 2)
    waitSeq = waitSeq + 1
    local hid, tname, done = "__wait" .. waitSeq, "DisFlipWait_" .. waitSeq, false
    local self_ = self
    local function finish(data, err)
        if done then return end
        done = true
        self_.waits[hid] = nil
        self_:RemoveHook(event, hid)
        timer.Remove(tname)
        safeCall(callback, data, err)
    end
    self:AddHook(event, hid, function(d)
        if matches(filter, d) then finish(d) end
    end)
    timer.Create(tname, timeout, 1, function() finish(nil, "timeout") end)
    self.waits[hid] = { event = event, callback = callback, cancelTimer = function() timer.Remove(tname) end }
    local handle = {}
    function handle.cancel()
        if done then return end
        done = true
        self_.waits[hid] = nil
        self_:RemoveHook(event, hid)
        timer.Remove(tname)
    end
    if co then return coroutine.yield() end
    return handle
end

function Gateway:_startHeartbeat()
    local gen = self.gen
    local first = self.hbint * disFlip.random()
    local first_name, name = timerName(self, "HBFirst"), timerName(self, "HB")
    timer.Create(first_name, first, 1, function()
        if self.gen ~= gen or not self.ws then return end
        self:_heartbeatTick()
        timer.Create(name, self.hbint, 0, function()
            if self.gen ~= gen or not self.ws then
                timer.Remove(name)
                return
            end
            self:_heartbeatTick()
        end)
    end)
end

function Gateway:_heartbeatTick()
    if not self.hbAcked then
        -- no ACK since the last heartbeat: zombied connection
        warn("Gateway heartbeat was not acknowledged, reconnecting")
        self:_drop("heartbeat not acknowledged")
        return
    end
    self.hbAcked = false
    self.hbSentAt = now()
    self:send(disFlip.op.heartbeat, self.seq)
end

function Gateway:_onHello(d)
    if type(d) ~= "table" or not d.heartbeat_interval then return end
    self.gotHello = true
    timer.Remove(timerName(self, "Hello"))
    self.hbint = d.heartbeat_interval / 1000
    self:_startHeartbeat()

    if self.sid and self.seq ~= nil then
        dlog("resuming session " .. tostring(self.sid) .. " at seq " .. tostring(self.seq))
        self:send(disFlip.op.resume, { token = self.token, session_id = self.sid, seq = self.seq })
    else
        self:_clearSession()
        local ident = {
            token = self.token,
            properties = {
                os = system.IsWindows() and "windows" or "linux",
                browser = "DisFlip",
                device = "DisFlip",
            },
            large_threshold = 250,
            intents = self.intents
        }
        if self.presence then ident.presence = self.presence end
        if self.shard then ident.shard = self.shard end
        self.identifying = true
        self:send(disFlip.op.identify, ident)
    end
end

function Gateway:_onChunk(d)
    local p = d.nonce and self.pendingMembers[d.nonce]
    if not p then return end
    for _, m in ipairs(d.members or {}) do p.members[#p.members + 1] = m end
    if (d.chunk_index or 0) + 1 >= (d.chunk_count or 1) then
        self.pendingMembers[d.nonce] = nil
        timer.Remove("DisFlipRGM_" .. d.nonce)
        safeCall(p.cb, true, p.members)
    end
end

function Gateway:_dispatch(name, d)
    if not name then return end
    if name == "READY" and type(d) == "table" then
        self.sid = d.session_id
        self.resu = d.resume_gateway_url or ""
        self.identifying, self.identFails = false, 0
        self.user = d.user
        self.applicationId = d.application and d.application.id or (d.user and d.user.id)
        self.ready = true
        self.attempts = 0
    elseif name == "RESUMED" then
        self.ready = true
        self.attempts = 0
    elseif name == "GUILD_MEMBERS_CHUNK" and type(d) == "table" then
        self:_onChunk(d)
    end

    local cache = self.cache
    local removal = name:find("_DELETE$") or name:find("_REMOVE$")
    if cache and not removal then cache:handle(name, d) end
    self:_fire(name, d)
    if cache and removal then cache:handle(name, d) end
end

function Gateway:_onMessage(msg)
    local data = json.decode(msg)
    if type(data) ~= "table" or data.op == nil then return end
    local opc = tonumber(data.op)
    local op = disFlip.op

    if opc == op.dispatch then
        if data.s then self.seq = data.s end
        self:_dispatch(data.t, data.d)
    elseif opc == op.heartbeat then
        -- the server asks for a heartbeat right now
        self:send(op.heartbeat, self.seq)
    elseif opc == op.heartbeatAck then
        self.hbAcked = true
        if self.hbSentAt then self.latency = now() - self.hbSentAt end
    elseif opc == op.hello then
        self:_onHello(data.d)
    elseif opc == op.reconnect then
        dlog("gateway asked to reconnect")
        self:_drop("reconnect requested by Discord")
    elseif opc == op.invalidSession then
        local resumable = data.d == true
        dlog("invalid session, resumable: " .. tostring(resumable))
        if not resumable then self:_clearSession() end
        -- Discord wants a random pause of one to five seconds
        self:_drop("invalid session", nil, 1 + 4 * disFlip.random())
    end
end

-- The connection is gone (we dropped it or Discord did). Decide what happens next.
function Gateway:_lost(code, reason, delay)
    self:_stopTimers()
    self.ready = false
    local wasIdentifying = self.identifying
    self.identifying = false
    self.ws = nil
    self.gen = self.gen + 1 -- late callbacks of the old socket are ignored from now on
    code = tonumber(code)
    if code and NO_RESUME_CLOSE[code] then self:_clearSession() end
    local fatal = code and FATAL_CLOSE[code]
    if wasIdentifying and not delay then
        -- closed after IDENTIFY and before READY (not Discord's op 9 pause)
        self.identFails = (self.identFails or 0) + 1
        if not fatal and self.identFails >= disFlip.maxIdentifyFailures then
            fatal = "the connection was closed " .. self.identFails .. " times right after IDENTIFY: " ..
                "most likely the token is wrong (4004) or the intents are invalid / not enabled in the " ..
                "Developer Portal (4013, 4014). Giving up so the token is not reset by Discord"
        end
    end
    local reconnect = not self.stopped and not fatal
    dlog("disconnected: " .. tostring(code) .. " " .. tostring(reason))
    self:_fire("GATEWAY_DISCONNECT", { code = code, reason = reason, willReconnect = reconnect })
    if fatal then
        self.stopped = true
        warn("Gateway closed" .. (code and (" (" .. tostring(code) .. ")") or "") .. ": " .. fatal)
        self:_fire("GATEWAY_FATAL", { code = code, reason = fatal })
    elseif reconnect then
        self:_scheduleReconnect(delay)
    end
end

function Gateway:_scheduleReconnect(delay)
    if self.stopped then return end
    if not delay then
        delay = disFlip.gatewayBackoff(self.attempts)
        self.attempts = self.attempts + 1
    end
    dlog("reconnecting in " .. string.format("%.1f", delay) .. "s")
    local name = timerName(self, "Reconnect")
    timer.Create(name, delay, 1, function()
        if self.stopped then return end
        self:connect()
    end)
end

-- Throw the current socket away and reconnect (resuming if the session is known)
function Gateway:_drop(reason, code, delay)
    local ws = self.ws
    if ws then
        -- closeNow: the close handshake of close() would send code 1000 and end the session
        local fn = ws.closeNow or ws.close
        pcall(fn, ws)
    end
    self:_lost(code, reason, delay)
end

function Gateway:connect()
    if self.stopped then return end
    self:_stopTimers()
    timer.Remove(timerName(self, "Reconnect"))
    self.gen = self.gen + 1
    local gen = self.gen
    local url = self.url
    if self.sid and self.resu ~= "" then
        url = self.resu
        if not url:find("?", 1, true) then url = url:gsub("/*$", "") .. "/?v=10&encoding=json" end
    end

    local ws = GWSockets.createWebSocket(url)
    self.ws = ws
    self.hbAcked = true
    self.gotHello = false
    self.hbSentAt = nil
    ws:setHeader("User-Agent", disFlip.userAgent or userAgent)

    local gw = self
    local function current() return gw.ws == ws and gw.gen == gen and not gw.stopped end

    function ws:onConnected()
        if current() then dlog("connected to the gateway") end
    end
    function ws:onMessage(msg)
        if current() then gw:_onMessage(msg) end
    end
    function ws:onError(err)
        if gw.ws == ws then dlog("socket error: " .. tostring(err)) end
    end
    function ws:onDisconnected(code, reason)
        if gw.ws == ws and gw.gen == gen then gw:_lost(code, reason) end
    end

    timer.Create(timerName(self, "Hello"), disFlip.helloTimeout, 1, function()
        if gw.gen == gen and gw.ws == ws and not gw.gotHello then
            gw:_drop("no HELLO received")
        end
    end)

    if ws.open then ws:open() else ws:connect() end
end

-- Fail every pending requestGuildMembers and cancel every WaitFor of this gateway.
function Gateway:_cancelPending(reason)
    for nonce, p in pairs(self.pendingMembers) do
        self.pendingMembers[nonce] = nil
        timer.Remove("DisFlipRGM_" .. nonce)
        safeCall(p.cb, false, p.members, reason)
    end
    for hid, w in pairs(self.waits) do
        self.waits[hid] = nil
        w.cancelTimer()
        self:RemoveHook(w.event, hid)
        safeCall(w.callback, nil, reason)
    end
end

-- Stop for good: closes the connection (the bot goes offline), no reconnect.
-- Every timer of the gateway is removed, pending WaitFor / requestGuildMembers
-- callbacks are called with (nil|false, "closed"). Safe to call twice.
function Gateway:close()
    local ws = self.ws
    local already = self.stopped and not ws
    self.stopped = true
    self:_stopTimers()
    timer.Remove(timerName(self, "Reconnect"))
    self:_cancelPending("closed")
    if already then return end
    self.ready = false
    self.ws = nil
    self.gen = self.gen + 1
    if ws then pcall(ws.close, ws) end
    self:_fire("GATEWAY_DISCONNECT", { reason = "closed", willReconnect = false })
end

Gateway.Shutdown = Gateway.close

-- Presence (op 3). status: online | idle | dnd | invisible | offline.
-- activities: a string (Playing <text>), an activity table, a list of them, or nil.
function Gateway:setPresence(status, activities, opts)
    opts = opts or {}
    if type(activities) == "string" then
        activities = { disFlip.activity(activities) }
    elseif type(activities) == "table" and activities[1] == nil and next(activities) ~= nil then
        activities = { activities }
    end
    local p = {
        since = opts.since or NULL,
        activities = json.array(activities or {}),
        status = status or "online",
        afk = opts.afk and true or false
    }
    self.presence = p -- also used when the bot has to identify again
    return self:send(disFlip.op.presenceUpdate, p)
end

-- Request members of a guild (op 8). Needs the GUILD_MEMBERS intent.
-- opts: query (name prefix), limit (0 = all), user_ids = { ... }, presences, timeout
-- callback(success, members) is called after the last GUILD_MEMBERS_CHUNK.
function Gateway:requestGuildMembers(guild, opts, callback)
    if type(opts) == "function" then callback, opts = opts, nil end
    opts = opts or {}
    nonceSeq = nonceSeq + 1
    local nonce = "df" .. self.id .. "x" .. nonceSeq
    local d = { guild_id = tostring(guild), nonce = nonce }
    if opts.user_ids then
        local ids = {}
        for i, u in ipairs(opts.user_ids) do ids[i] = tostring(u) end
        d.user_ids = json.array(ids)
    else
        d.query = opts.query or ""
        d.limit = opts.limit or 0
    end
    if opts.presences then d.presences = true end

    if callback then
        self.pendingMembers[nonce] = { members = {}, cb = callback }
        timer.Create("DisFlipRGM_" .. nonce, opts.timeout or 30, 1, function()
            local p = self.pendingMembers[nonce]
            self.pendingMembers[nonce] = nil
            if p then safeCall(p.cb, false, p.members, "timeout") end
        end)
    end
    local sent = self:send(disFlip.op.requestGuildMembers, d)
    if not sent and callback then
        self.pendingMembers[nonce] = nil
        timer.Remove("DisFlipRGM_" .. nonce)
        safeCall(callback, false, {}, "not connected")
    end
    return sent, nonce
end

-- Start the gateway connection.
--   token    bot token (with or without the "Bot " prefix)
--   ints     intents mask, default disFlip.intents.ALL
--   opts     { cache = true, presence = {...}, shard = {id, count}, url = "wss://..." }
-- Returns a gateway object (stable across reconnects). The old style still works:
--   con["MESSAGE_CREATE"] = function(data) end   and   con.callback.MESSAGE_CREATE = fn
function disFlip.startGateway(token, ints, opts)
    if not hasGateway then
        warn("gwsockets not found, can't start the gateway")
        return nil
    end
    opts = opts or {}
    if ints ~= nil and type(ints) ~= "number" then
        error("[DisFlip] startGateway: intents must be a number (add up disFlip.intents.*), got " .. type(ints), 2)
    end
    if type(token) ~= "string" or bareToken(token):find("^%s*$") then
        error("[DisFlip] startGateway: a bot token (a non-empty string) is required, got " .. type(token), 2)
    end
    gatewaySeq = gatewaySeq + 1
    local gw = setmetatable({
        id = gatewaySeq,
        token = bareToken(token),
        intents = ints or disFlip.intents.ALL,
        url = opts.url or wss,
        hbint = 0,
        resu = "",
        callback = {},
        hooks = {},
        pendingMembers = {},
        waits = {},
        attempts = 0,
        gen = 0,
        shard = opts.shard,
        presence = opts.presence
    }, Gateway)
    if opts.cache then
        -- opts.cache = true, or { members = false, limits = { members = 1000 } }
        gw.cache = disFlip.createCache(type(opts.cache) == "table" and opts.cache or nil)
    end
    gw:connect()
    return gw
end

disFlip.Gateway = Gateway

----------------------------------------------------------------------
-- Event objects: message:Reply(), member:Kick() ...
-- They are the plain event data (every Discord field is still there) with methods
-- added, so old code that reads msg.content keeps working.
----------------------------------------------------------------------

local objectTokens = setmetatable({}, { __mode = "k" }) -- object -> bot token (kept out of the data)

local function tokenOf(obj)
    local t = objectTokens[obj]
    if not t then error("[DisFlip] this object is not bound to a bot token", 3) end
    return t
end

local Message = {}
Message.__index = Message
local Member = {}
Member.__index = Member
local Reaction = {}
Reaction.__index = Reaction

local function bind(mt, token, data)
    if type(data) ~= "table" then return data end
    local obj = setmetatable(copy(data), mt)
    objectTokens[obj] = token
    return obj
end

-- Wrap a MESSAGE_CREATE / MESSAGE_UPDATE payload.
function disFlip.wrapMessage(token, data) return bind(Message, token, data) end
-- Wrap a GUILD_MEMBER_ADD / GUILD_MEMBER_UPDATE payload (the member with guild_id).
function disFlip.wrapMember(token, data) return bind(Member, token, data) end
-- Wrap a MESSAGE_REACTION_ADD / MESSAGE_REACTION_REMOVE payload.
function disFlip.wrapReaction(token, data) return bind(Reaction, token, data) end

-- Reply in the same channel as a reply (shows the quoted message). payload: string or table.
-- Replies never ping the author unless payload.mention_author = true.
function Message:Reply(payload, callback)
    local p = payload
    if type(p) == "string" or type(p) == "number" then p = { content = tostring(p) } else p = copy(p) end
    if p.mention_author == nil then p.mention_author = false end
    return disFlip.replyMessage(tokenOf(self), self.channel_id, self.id, p, callback)
end
-- Message in the same channel without quoting.
function Message:Send(payload, callback)
    return disFlip.sendMessageEx(tokenOf(self), self.channel_id, payload, callback)
end
function Message:Edit(payload, callback)
    return disFlip.editMessage(tokenOf(self), self.channel_id, self.id, payload, callback)
end
function Message:Delete(reason, callback)
    return disFlip.deleteMessage(tokenOf(self), self.channel_id, self.id, reason, callback)
end
function Message:React(emoji, callback)
    return disFlip.addReaction(tokenOf(self), self.channel_id, self.id, emoji, callback)
end
function Message:Unreact(emoji, callback)
    return disFlip.removeReaction(tokenOf(self), self.channel_id, self.id, emoji, callback)
end
function Message:Pin(reason, callback)
    return disFlip.pinMessage(tokenOf(self), self.channel_id, self.id, reason, callback)
end
function Message:Unpin(reason, callback)
    return disFlip.unpinMessage(tokenOf(self), self.channel_id, self.id, reason, callback)
end
function Message:Crosspost(callback)
    return disFlip.crosspostMessage(tokenOf(self), self.channel_id, self.id, callback)
end
-- Thread on this message. opts: a name or { name, auto_archive_duration, reason }
function Message:StartThread(opts, callback)
    return disFlip.startThreadFromMessage(tokenOf(self), self.channel_id, self.id, opts, callback)
end
function Message:Typing(callback)
    return disFlip.triggerTyping(tokenOf(self), self.channel_id, callback)
end
-- Send a DM to the author
function Message:DMAuthor(payload, callback)
    if not (self.author and self.author.id) then
        if callback then callback(false, { message = "message has no author" }, 0) end
        return
    end
    return disFlip.sendDM(tokenOf(self), self.author.id, payload, callback)
end
function Message:IsBot() return self.author ~= nil and self.author.bot == true end
function Message:IsDM() return self.guild_id == nil end
-- Is the user (id string, default: anybody) mentioned?
function Message:Mentions(userId)
    for _, u in ipairs(self.mentions or {}) do
        if userId == nil or u.id == tostring(userId) then return true end
    end
    return false
end
-- msg:Command("!") for "!ban 123 spam" -> "ban", { "123", "spam" }, "123 spam".
-- Returns nil if the content has no such prefix.
function Message:Command(prefix)
    prefix = prefix or "!"
    local c = self.content or ""
    if c:sub(1, #prefix) ~= prefix then return nil end
    local rest = c:sub(#prefix + 1)
    local name, args = rest:match("^(%S+)%s*(.*)$")
    if not name then return nil end
    local list = {}
    for word in args:gmatch("%S+") do list[#list + 1] = word end
    return name:lower(), list, args
end
-- Unix time (seconds) the message was created at
function Message:CreatedAt() return disFlip.snowflakeToTimestamp(self.id) end
-- Link to the message
function Message:Link()
    return "https://discord.com/channels/" .. tostring(self.guild_id or "@me") .. "/" .. tostring(self.channel_id) .. "/" .. tostring(self.id)
end

function Member:UserId() return self.user and self.user.id end
function Member:Mention() return disFlip.mentionUser(self:UserId()) end
function Member:SendDM(payload, callback)
    return disFlip.sendDM(tokenOf(self), self:UserId(), payload, callback)
end
function Member:Kick(reason, callback)
    return disFlip.kickMember(tokenOf(self), self.guild_id, self:UserId(), reason, callback)
end
function Member:Ban(opts, callback)
    return disFlip.banMember(tokenOf(self), self.guild_id, self:UserId(), opts, callback)
end
function Member:AddRole(role, reason, callback)
    return disFlip.addRole(tokenOf(self), self.guild_id, self:UserId(), role, reason, callback)
end
function Member:RemoveRole(role, reason, callback)
    return disFlip.removeRole(tokenOf(self), self.guild_id, self:UserId(), role, reason, callback)
end
function Member:Timeout(seconds, reason, callback)
    return disFlip.timeoutMember(tokenOf(self), self.guild_id, self:UserId(), seconds, reason, callback)
end
function Member:SetNickname(nick, reason, callback)
    return disFlip.setNickname(tokenOf(self), self.guild_id, self:UserId(), nick, reason, callback)
end

-- the emoji as the reaction endpoints want it: a unicode emoji or "name:id"
function Reaction:EmojiString()
    local e = self.emoji
    if not e then return nil end
    if e.id then return tostring(e.name) .. ":" .. tostring(e.id) end
    return e.name
end
function Reaction:Remove(callback)
    return disFlip.removeUserReaction(tokenOf(self), self.channel_id, self.message_id, self:EmojiString(), self.user_id, callback)
end
function Reaction:GetMessage(callback)
    return disFlip.getMessage(tokenOf(self), self.channel_id, self.message_id, callback)
end
function Reaction:Reply(payload, callback)
    return disFlip.replyMessage(tokenOf(self), self.channel_id, self.message_id, payload, callback)
end

-- Handlers for gateway:OnMessage & co. `src` is anything with .token and .user (a gateway,
-- or the bot wrapper before its gateway exists). Returns a list of { event, fn }; the
-- first entry is the main event. Used by Gateway:OnX and by dsBot:OnX.
--   message / messageUpdate options:
--     ignoreSelf  skip messages written by this bot (default true, avoids answering itself)
--     ignoreBots  skip every bot account (default false)
--     prefix      only messages starting with it; the handler gets (msg, commandName, args, argString)
--   reaction options: ignoreSelf (default true), removals (also report removed reactions)
local function messageFilter(src, fn, opts)
    opts = opts or {}
    local ignoreSelf = opts.ignoreSelf ~= false
    return function(d)
        if type(d) ~= "table" then return end
        local author = d.author
        local me = src.user
        if ignoreSelf and author and me and author.id == me.id then return end
        if opts.ignoreBots and author and author.bot then return end
        local msg = disFlip.wrapMessage(src.token, d)
        if opts.prefix then
            local name, args, argString = msg:Command(opts.prefix)
            if not name then return end
            return fn(msg, name, args, argString)
        end
        return fn(msg)
    end
end

function disFlip.eventHandlers(kind, src, fn, opts)
    if type(fn) ~= "function" then error("[DisFlip] handler for " .. tostring(kind) .. " needs a function", 3) end
    opts = opts or {}
    if kind == "message" then
        return { { event = "MESSAGE_CREATE", fn = messageFilter(src, fn, opts) } }
    elseif kind == "messageUpdate" then
        return { { event = "MESSAGE_UPDATE", fn = messageFilter(src, fn, opts) } }
    elseif kind == "memberJoin" then
        return { { event = "GUILD_MEMBER_ADD", fn = function(d) fn(disFlip.wrapMember(src.token, d)) end } }
    elseif kind == "memberLeave" then
        -- GUILD_MEMBER_REMOVE carries { guild_id, user } only
        return { { event = "GUILD_MEMBER_REMOVE", fn = function(d) fn(disFlip.wrapMember(src.token, d)) end } }
    elseif kind == "reaction" then
        local function handler(removed)
            return function(d)
                if type(d) ~= "table" then return end
                local me = src.user
                if opts.ignoreSelf ~= false and me and d.user_id == me.id then return end
                fn(disFlip.wrapReaction(src.token, d), removed)
            end
        end
        local list = { { event = "MESSAGE_REACTION_ADD", fn = handler(false) } }
        if opts.removals then list[2] = { event = "MESSAGE_REACTION_REMOVE", fn = handler(true) } end
        return list
    end
    error("[DisFlip] unknown event handler kind: " .. tostring(kind), 2)
end

local function addHandlers(gw, kind, fn, opts)
    local id_
    for _, h in ipairs(disFlip.eventHandlers(kind, gw, fn, opts)) do
        id_ = gw:AddHook(h.event, id_, h.fn)
    end
    return id_
end

-- gw:OnMessage(function(msg) ... end, opts?) -> hook id
function Gateway:OnMessage(fn, opts) return addHandlers(self, "message", fn, opts) end
function Gateway:OnMessageUpdate(fn, opts) return addHandlers(self, "messageUpdate", fn, opts) end
function Gateway:OnMemberJoin(fn) return addHandlers(self, "memberJoin", fn) end
function Gateway:OnMemberLeave(fn) return addHandlers(self, "memberLeave", fn) end
-- fn(reaction, removed)
function Gateway:OnReaction(fn, opts) return addHandlers(self, "reaction", fn, opts) end

disFlip.Message, disFlip.Member, disFlip.Reaction = Message, Member, Reaction

----------------------------------------------------------------------
-- Interactions: slash commands, components, modals
----------------------------------------------------------------------

----------------------------------------------------------------------
-- Application commands
----------------------------------------------------------------------

local optionKinds = {
    subcommand = 1, sub_command = 1, group = 2, subcommandgroup = 2, sub_command_group = 2,
    string = 3, integer = 4, int = 4, boolean = 5, bool = 5, user = 6, channel = 7, role = 8,
    mentionable = 9, number = 10, float = 10, attachment = 11
}

-- Discord rejects a command whose required options come after optional ones, at
-- EVERY nesting level (the options of subcommands and groups too). Subcommands
-- and groups themselves keep their order. Returns a new list; option tables that
-- hold nested options are copied, the caller's tables are not changed.
local function sortOptions(options)
    local req, opt = {}, {}
    for _, o in ipairs(options or {}) do
        if type(o) == "table" and type(o.options) == "table" and #o.options > 0 then
            o = copy(o)
            o.options = sortOptions(o.options)
        end
        if o.required then req[#req + 1] = o else opt[#opt + 1] = o end
    end
    for _, o in ipairs(opt) do req[#req + 1] = o end
    return req
end

-- Command option. kind: a name ("string", "integer", "boolean", "user", "channel", "role",
-- "mentionable", "number", "attachment", "subcommand", "group") or a number.
-- opts: required, choices ({ {name=, value=} } or plain values), min_value, max_value,
--       min_length, max_length, channel_types, autocomplete, options (for subcommands)
function disFlip.option(kind, name, description, opts)
    opts = opts or {}
    if type(kind) == "string" then
        local k = optionKinds[kind:lower()]
        if not k then error("[DisFlip] unknown option type: " .. kind, 2) end
        kind = k
    end
    name = tostring(name)
    if #name > 32 or name:find("[%u%s]") then
        error("[DisFlip] option name '" .. name .. "' must be lowercase, without spaces and at most 32 characters", 2)
    end
    if name == "" then error("[DisFlip] an option needs a name", 2) end
    local o = {
        type = kind,
        name = name,
        description = clip(description or name, 100)
    }
    if opts.required then o.required = true end
    if opts.choices then
        if opts.autocomplete then error("[DisFlip] option '" .. name .. "': choices and autocomplete cannot be combined", 2) end
        if kind ~= OT.STRING and kind ~= OT.INTEGER and kind ~= OT.NUMBER then
            error("[DisFlip] option '" .. name .. "': only string, integer and number options can have choices", 2)
        end
        if #opts.choices > 25 then error("[DisFlip] option '" .. name .. "': at most 25 choices, got " .. #opts.choices, 2) end
        o.choices = {}
        for i, c in ipairs(opts.choices) do
            local choice
            if type(c) == "table" then choice = copy(c) else choice = { name = tostring(c), value = c } end
            choice.name = clip(choice.name, 100)
            if kind == OT.STRING and type(choice.value) ~= "string" then
                error("[DisFlip] option '" .. name .. "': choice " .. i .. " needs a string value", 2)
            elseif kind ~= OT.STRING and type(choice.value) ~= "number" then
                error("[DisFlip] option '" .. name .. "': choice " .. i .. " needs a number value", 2)
            end
            if type(choice.value) == "string" and #choice.value > 100 then
                error("[DisFlip] option '" .. name .. "': choice " .. i .. " value is longer than 100 characters", 2)
            end
            o.choices[i] = choice
        end
    end
    if opts.autocomplete and kind ~= OT.STRING and kind ~= OT.INTEGER and kind ~= OT.NUMBER then
        error("[DisFlip] option '" .. name .. "': only string, integer and number options can use autocomplete", 2)
    end
    for _, k in ipairs({ "min_value", "max_value", "min_length", "max_length", "channel_types", "autocomplete", "options" }) do
        if opts[k] ~= nil then o[k] = opts[k] end
    end
    if o.options then
        if #o.options > 25 then error("[DisFlip] option '" .. name .. "': at most 25 sub options, got " .. #o.options, 2) end
        o.options = sortOptions(o.options)
    end
    return o
end

-- Slash command definition.
--   disFlip.slashCommand("ping", "Replies with pong", { disFlip.option("string", "text", "Echo", { required = true }) })
-- extra: default_member_permissions (permission string), contexts, integration_types, nsfw, ...
function disFlip.slashCommand(name, description, options, extra)
    name = tostring(name)
    if #name > 32 or name:find("[%u%s]") then
        error("[DisFlip] command name '" .. name .. "' must be lowercase, without spaces and at most 32 characters", 2)
    end
    if name == "" then error("[DisFlip] a command needs a name", 2) end
    if description == nil or description == "" then error("[DisFlip] slash commands need a description", 2) end
    if options and #options > 25 then error("[DisFlip] command '" .. name .. "': at most 25 options, got " .. #options, 2) end
    local cmd = copy(extra)
    cmd.type = 1
    cmd.name = name
    cmd.description = clip(description, 100)
    if options and #options > 0 then cmd.options = sortOptions(options) end
    if type(cmd.default_member_permissions) == "number" then
        cmd.default_member_permissions = string.format("%.0f", cmd.default_member_permissions)
    end
    return cmd
end

-- Right click menu commands: no description, no options
-- Names may contain capitals and spaces ("Report message") but only up to 32 characters.
local function menuName(name, level)
    name = tostring(name)
    if name == "" or strlen(name) > 32 then
        error("[DisFlip] a context menu command name needs 1 to 32 characters, got '" .. name .. "'", level or 3)
    end
    return name
end

function disFlip.userCommand(name, extra)
    local cmd = copy(extra)
    cmd.type, cmd.name = 2, menuName(name)
    if type(cmd.default_member_permissions) == "number" then
        cmd.default_member_permissions = string.format("%.0f", cmd.default_member_permissions)
    end
    return cmd
end

function disFlip.messageCommand(name, extra)
    local cmd = copy(extra)
    cmd.type, cmd.name = 3, menuName(name)
    if type(cmd.default_member_permissions) == "number" then
        cmd.default_member_permissions = string.format("%.0f", cmd.default_member_permissions)
    end
    return cmd
end

-- Check a list of commands against Discord's rules before they are sent. Returns a list of
-- readable problems (empty when fine): duplicate names per type, more than 100 slash
-- commands or 5 user / 5 message commands.
function disFlip.validateCommands(commands)
    local problems, seen, count = {}, {}, { [1] = 0, [2] = 0, [3] = 0 }
    for _, c in ipairs(commands or {}) do
        local kind = c.type or 1
        local key = kind .. ":" .. tostring(c.name)
        if seen[key] then problems[#problems + 1] = "command '" .. tostring(c.name) .. "' is defined twice" end
        seen[key] = true
        count[kind] = (count[kind] or 0) + 1
    end
    if count[1] > 100 then problems[#problems + 1] = "at most 100 slash commands, got " .. count[1] end
    if count[2] > 15 then problems[#problems + 1] = "at most 15 user commands, got " .. count[2] end
    if count[3] > 15 then problems[#problems + 1] = "at most 15 message commands, got " .. count[3] end
    return problems
end

-- A command given as a plain table gets the same option ordering as one built
-- with slashCommand (nested options included).
local function normalizeCommand(cmd)
    if type(cmd) ~= "table" or type(cmd.options) ~= "table" or #cmd.options == 0 then return cmd end
    cmd = copy(cmd)
    cmd.options = sortOptions(cmd.options)
    return cmd
end

-- id of the application that belongs to the token (cached)
local appIds = {}
function disFlip.resolveApplicationId(token, appId, callback)
    if appId then return callback(true, tostring(appId)) end
    local key = bareToken(token)
    if appIds[key] then return callback(true, appIds[key]) end
    disFlip.request(token, { path = "/applications/@me" }, function(ok, data, status)
        if ok and data.id then
            appIds[key] = tostring(data.id)
            callback(true, appIds[key])
        else
            callback(false, data, status)
        end
    end)
end

local function commandsPath(appId, guild, tail)
    local p = "/applications/" .. tostring(appId)
    if guild then p = p .. "/guilds/" .. tostring(guild) end
    return p .. "/commands" .. (tail and ("/" .. tostring(tail)) or "")
end

-- Replace ALL commands of a scope with `commands` (bulk overwrite).
-- guild = nil registers global commands (up to an hour until clients see changes),
-- a guild id registers guild commands (instant, good for testing).
-- appId may be nil, it is looked up with /applications/@me.
function disFlip.registerCommands(token, appId, commands, guild, callback)
    if type(guild) == "function" then callback, guild = guild, nil end
    disFlip.resolveApplicationId(token, appId, function(ok, id_, status)
        if not ok then
            if callback then callback(false, id_, status) end
            return
        end
        local list = {}
        for i, c in ipairs(commands or {}) do list[i] = normalizeCommand(c) end
        for _, problem in ipairs(disFlip.validateCommands(list)) do
            warnOnce("commands:" .. problem, "registerCommands: " .. problem)
        end
        call(token, "PUT", commandsPath(id_, guild), json.array(list), chain("Register commands", callback))
    end)
end

-- Create or update a single command (same name = overwritten)
function disFlip.registerCommand(token, appId, command, guild, callback)
    if type(guild) == "function" then callback, guild = guild, nil end
    disFlip.resolveApplicationId(token, appId, function(ok, id_, status)
        if not ok then
            if callback then callback(false, id_, status) end
            return
        end
        call(token, "POST", commandsPath(id_, guild), normalizeCommand(command), chain("Register command", callback))
    end)
end

function disFlip.getCommands(token, appId, guild, callback)
    if type(guild) == "function" then callback, guild = guild, nil end
    disFlip.resolveApplicationId(token, appId, function(ok, id_, status)
        if not ok then
            if callback then callback(false, id_, status) end
            return
        end
        call(token, "GET", commandsPath(id_, guild), nil, chain("Get commands", callback))
    end)
end

function disFlip.deleteCommand(token, appId, commandId, guild, callback)
    if type(guild) == "function" then callback, guild = guild, nil end
    disFlip.resolveApplicationId(token, appId, function(ok, id_, status)
        if not ok then
            if callback then callback(false, id_, status) end
            return
        end
        call(token, "DELETE", commandsPath(id_, guild, commandId), nil, chain("Delete command", callback))
    end)
end

----------------------------------------------------------------------
-- Interaction responses (no bot token needed, the interaction token authorizes them)
----------------------------------------------------------------------

local function interactionIds(interaction)
    if type(interaction) ~= "table" or not interaction.id or not interaction.token then
        error("[DisFlip] expected an INTERACTION_CREATE payload with id and token", 3)
    end
    return tostring(interaction.id), tostring(interaction.token), tostring(interaction.application_id or "")
end

local function hookExtra() return { noAuth = true, noGlobal = true } end

-- Low level: POST /interactions/{id}/{token}/callback
function disFlip.interactionCallback(interaction, kind, data, callback)
    local iid, itoken = interactionIds(interaction)
    local body = { type = kind }
    if data ~= nil then body.data = data end
    call(nil, "POST", path("interactions", iid, itoken, "callback"), body, chain("Interaction response", callback), hookExtra())
end

local function flagged(payload, ephemeral)
    local p = toPayload(payload)
    if ephemeral then p.flags = (p.flags or 0) + (((p.flags or 0) % 128 >= 64) and 0 or 64) end
    return p
end

-- Respond with a message. ephemeral = only the invoking user sees it.
function disFlip.interactionReply(interaction, payload, ephemeral, callback)
    if type(ephemeral) == "function" then callback, ephemeral = ephemeral, nil end
    disFlip.interactionCallback(interaction, 4, flagged(payload, ephemeral), callback)
end

-- Acknowledge now, answer later (within 15 minutes) with interactionEditOriginal / interactionFollowup
function disFlip.interactionDefer(interaction, ephemeral, callback)
    if type(ephemeral) == "function" then callback, ephemeral = ephemeral, nil end
    disFlip.interactionCallback(interaction, 5, ephemeral and { flags = 64 } or nil, callback)
end

function disFlip.interactionDeferUpdate(interaction, callback)
    disFlip.interactionCallback(interaction, 6, nil, callback)
end

-- Components: edit the message the component belongs to
function disFlip.interactionUpdate(interaction, payload, callback)
    disFlip.interactionCallback(interaction, 7, toPayload(payload), callback)
end

function disFlip.interactionModal(interaction, modal, callback)
    disFlip.interactionCallback(interaction, 9, modal, callback)
end

-- choices: list of { name =, value = } or plain strings (max 25)
function disFlip.interactionAutocomplete(interaction, choices, callback)
    local list = {}
    if type(choices) == "table" and #choices > 25 then
        warnOnce("autocomplete25", "autocomplete answers hold at most 25 choices, the rest is dropped " ..
            "(use disFlip.filterChoices(list, typedText) to pick the matching ones)")
    end
    for i, c in ipairs(choices or {}) do
        if i > 25 then break end
        if type(c) == "table" then
            list[i] = { name = clip(c.name, 100), value = type(c.value) == "string" and clip(c.value, 100) or c.value }
        else
            local text = tostring(c)
            list[i] = { name = clip(text, 100), value = type(c) == "number" and c or clip(text, 100) }
        end
    end
    disFlip.interactionCallback(interaction, 8, { choices = json.array(list) }, callback)
end

-- The choices that match what the user typed, for autocomplete. choices: plain strings,
-- numbers or { name, value }. Names that START with the text come first, then names that
-- contain it (case-insensitive). At most `max` (default 25) are returned.
function disFlip.filterChoices(choices, typed, max)
    max = math.min(tonumber(max) or 25, 25)
    typed = tostring(typed == nil and "" or typed):lower()
    local starts, contains = {}, {}
    for _, c in ipairs(choices or {}) do
        local name = type(c) == "table" and tostring(c.name) or tostring(c)
        local low = name:lower()
        if typed == "" or low:sub(1, #typed) == typed then
            starts[#starts + 1] = c
        elseif low:find(typed, 1, true) then
            contains[#contains + 1] = c
        end
    end
    local out = {}
    for _, c in ipairs(starts) do if #out < max then out[#out + 1] = c end end
    for _, c in ipairs(contains) do if #out < max then out[#out + 1] = c end end
    return out
end

function disFlip.interactionEditOriginal(interaction, payload, callback)
    local _, itoken, appId = interactionIds(interaction)
    call(nil, "PATCH", path("webhooks", appId, itoken, "messages", "@original"), toPayload(payload), chain("Edit response", callback), hookExtra())
end

function disFlip.interactionDeleteOriginal(interaction, callback)
    local _, itoken, appId = interactionIds(interaction)
    call(nil, "DELETE", path("webhooks", appId, itoken, "messages", "@original"), nil, chain("Delete response", callback), hookExtra())
end

function disFlip.interactionGetOriginal(interaction, callback)
    local _, itoken, appId = interactionIds(interaction)
    call(nil, "GET", path("webhooks", appId, itoken, "messages", "@original"), nil, chain("Get response", callback), hookExtra())
end

-- Additional message after the first response
function disFlip.interactionFollowup(interaction, payload, ephemeral, callback)
    if type(ephemeral) == "function" then callback, ephemeral = ephemeral, nil end
    local _, itoken, appId = interactionIds(interaction)
    call(nil, "POST", path("webhooks", appId, itoken), flagged(payload, ephemeral), chain("Followup", callback), hookExtra())
end

function disFlip.interactionEditFollowup(interaction, message, payload, callback)
    local _, itoken, appId = interactionIds(interaction)
    call(nil, "PATCH", path("webhooks", appId, itoken, "messages", message), toPayload(payload), chain("Edit followup", callback), hookExtra())
end

function disFlip.interactionDeleteFollowup(interaction, message, callback)
    local _, itoken, appId = interactionIds(interaction)
    call(nil, "DELETE", path("webhooks", appId, itoken, "messages", message), nil, chain("Delete followup", callback), hookExtra())
end

----------------------------------------------------------------------
-- Interaction context: one object per interaction with friendly methods
----------------------------------------------------------------------

local Ctx = {}
Ctx.__index = Ctx

local function flattenOptions(options, out, types, state)
    for _, o in ipairs(options or {}) do
        if o.type == OT.SUB_COMMAND_GROUP then
            state.group = o.name
            flattenOptions(o.options, out, types, state)
        elseif o.type == OT.SUB_COMMAND then
            state.subcommand = o.name
            flattenOptions(o.options, out, types, state)
        else
            out[o.name] = o.value
            types[o.name] = o.type
            if o.focused then state.focused = { name = o.name, value = o.value, type = o.type } end
        end
    end
end

-- Build a context from an INTERACTION_CREATE payload.
function disFlip.newContext(token, interaction)
    local ctx = setmetatable({}, Ctx)
    ctx.token = token
    ctx.interaction = interaction
    ctx.id = interaction.id
    ctx.type = interaction.type
    ctx.application_id = interaction.application_id
    ctx.guild_id = interaction.guild_id
    ctx.channel_id = interaction.channel_id or (interaction.channel and interaction.channel.id)
    ctx.channel = interaction.channel
    ctx.member = interaction.member
    ctx.user = (interaction.member and interaction.member.user) or interaction.user
    ctx.locale = interaction.locale
    ctx.message = interaction.message
    ctx.permissions = interaction.member and interaction.member.permissions
    ctx.app_permissions = interaction.app_permissions
    ctx.data = interaction.data or {}
    ctx.name = ctx.data.name
    ctx.commandType = ctx.data.type
    ctx.targetId = ctx.data.target_id
    ctx.customId = ctx.data.custom_id
    ctx.values = ctx.data.values
    ctx.componentType = ctx.data.component_type
    ctx.options, ctx.optionTypes = {}, {}
    local state = {}
    flattenOptions(ctx.data.options, ctx.options, ctx.optionTypes, state)
    ctx.subcommand, ctx.group, ctx.focused = state.subcommand, state.group, state.focused
    ctx.resolved = ctx.data.resolved or {}
    if ctx.type == disFlip.interactionTypes.MODAL_SUBMIT then ctx.fields = disFlip.modalValues(ctx.data) end
    ctx.acked, ctx.deferred, ctx.ackPending = false, false, false
    return ctx
end

-- "name", "name sub" or "name group sub": the key command handlers are registered under
function Ctx:CommandPath()
    local p = self.name or ""
    if self.group then p = p .. " " .. self.group end
    if self.subcommand then p = p .. " " .. self.subcommand end
    return p
end

function Ctx:GetOption(name, default)
    local v = self.options[name]
    if v == nil then return default end
    return v
end

-- Resolved user / member / channel / role / attachment of an option
function Ctx:GetResolved(name)
    local v, t, r = self.options[name], self.optionTypes[name], self.resolved
    if v == nil then return nil end
    if t == OT.USER then
        local u = r.users and r.users[v]
        local m = r.members and r.members[v]
        return u, m
    elseif t == OT.CHANNEL then return r.channels and r.channels[v]
    elseif t == OT.ROLE then return r.roles and r.roles[v]
    elseif t == OT.ATTACHMENT then return r.attachments and r.attachments[v]
    elseif t == OT.MENTIONABLE then
        return (r.users and r.users[v]) or (r.roles and r.roles[v]), r.members and r.members[v]
    end
end

-- Target of a user / message context menu command
function Ctx:GetTarget()
    local id_ = self.targetId
    if not id_ then return nil end
    local r = self.resolved
    if r.messages and r.messages[id_] then return r.messages[id_] end
    return r.users and r.users[id_], r.members and r.members[id_]
end

function Ctx:HasPermission(flag) return disFlip.hasPermission(self.permissions, flag) end

local function ack(self)
    self.acked = true
    self.ackPending = true
    local tname = "DisFlipAD_" .. tostring(self.id)
    timer.Remove(tname)
    if self.router then self.router.timers[tname] = nil end
end

-- The callback request has to be finished before anything is sent to the
-- /webhooks/... routes (edit original, followups), otherwise Discord can answer
-- 404 "Unknown Webhook". Calls made in between wait here.
local function ackDone(self, callback)
    return function(ok, data, status, ...)
        self.ackPending = false
        local waiting = self.afterAck
        self.afterAck = nil
        if callback then
            safeCall(callback, ok, data, status, ...)
        elseif not ok then
            warn("Interaction response error: HTTP " .. tostring(status) .. " " .. json.encode(data))
        end
        for _, fn in ipairs(waiting or {}) do fn() end
    end
end

local function afterAck(self, fn)
    if self.ackPending then
        self.afterAck = self.afterAck or {}
        self.afterAck[#self.afterAck + 1] = fn
    else
        fn()
    end
end

-- Send the first answer; a later call becomes a followup. After Defer() the first
-- Reply replaces the "thinking..." message. payload: string or message table.
-- Whether a message is ephemeral is decided by the callback that acknowledged the
-- interaction: Discord ignores flags when the original is edited. If the
-- interaction was deferred publicly (also by the auto-defer) and ephemeral = true
-- is asked for, the public "thinking..." message is deleted and the answer is
-- sent as an ephemeral followup instead.
function Ctx:Reply(payload, ephemeral, callback)
    ephemeral, callback = optional(ephemeral, callback)
    if not self.acked then
        ack(self)
        return disFlip.interactionReply(self.interaction, payload, ephemeral, ackDone(self, callback))
    end
    local ctx = self
    if self.deferred and not self.answered then
        self.answered = true
        if ephemeral and not self.deferEphemeral and not self.updateDefer then
            afterAck(self, function()
                disFlip.interactionDeleteOriginal(ctx.interaction, function()
                    disFlip.interactionFollowup(ctx.interaction, payload, true, callback)
                end)
            end)
            return
        end
        afterAck(self, function() disFlip.interactionEditOriginal(ctx.interaction, payload, callback) end)
        return
    end
    afterAck(self, function() disFlip.interactionFollowup(ctx.interaction, payload, ephemeral, callback) end)
end

-- Acknowledge, answer later with Reply / Edit / Followup
function Ctx:Defer(ephemeral, callback)
    ephemeral, callback = optional(ephemeral, callback)
    if self.acked then
        if callback then callback(false, { message = "interaction already acknowledged" }, 0) end
        return
    end
    ack(self)
    self.deferred = true
    self.deferEphemeral = ephemeral and true or false
    disFlip.interactionDefer(self.interaction, ephemeral, ackDone(self, callback))
end

-- Components and modals opened from a message: acknowledge without any visible change
function Ctx:DeferUpdate(callback)
    if self.acked then
        if callback then callback(false, { message = "interaction already acknowledged" }, 0) end
        return
    end
    ack(self)
    self.deferred, self.answered, self.updateDefer = true, true, true
    disFlip.interactionDeferUpdate(self.interaction, ackDone(self, callback))
end

-- Components: edit the message the component is on
function Ctx:Update(payload, callback)
    if not self.acked then
        ack(self)
        self.answered = true
        return disFlip.interactionUpdate(self.interaction, payload, ackDone(self, callback))
    end
    local ctx = self
    afterAck(self, function() disFlip.interactionEditOriginal(ctx.interaction, payload, callback) end)
end

-- Edit the original response (or, for components, the message the component is on)
function Ctx:Edit(payload, callback)
    if not self.acked and self.type == disFlip.interactionTypes.MESSAGE_COMPONENT then
        return self:Update(payload, callback)
    end
    local ctx = self
    afterAck(self, function() disFlip.interactionEditOriginal(ctx.interaction, payload, callback) end)
end
Ctx.EditOriginal = Ctx.Edit

function Ctx:Delete(callback)
    local ctx = self
    afterAck(self, function() disFlip.interactionDeleteOriginal(ctx.interaction, callback) end)
end

-- Extra message. Before the first response it is sent as the response itself.
function Ctx:Followup(payload, ephemeral, callback)
    ephemeral, callback = optional(ephemeral, callback)
    if not self.acked then return self:Reply(payload, ephemeral, callback) end
    local ctx = self
    afterAck(self, function() disFlip.interactionFollowup(ctx.interaction, payload, ephemeral, callback) end)
end

function Ctx:EditFollowup(message, payload, callback)
    local ctx = self
    afterAck(self, function() disFlip.interactionEditFollowup(ctx.interaction, message, payload, callback) end)
end

function Ctx:DeleteFollowup(message, callback)
    local ctx = self
    afterAck(self, function() disFlip.interactionDeleteFollowup(ctx.interaction, message, callback) end)
end

-- Show a modal (disFlip.modal(...)). Has to be the first response.
function Ctx:Modal(modal, callback)
    if self.acked then
        if callback then callback(false, { message = "a modal has to be the first response" }, 0) end
        return
    end
    ack(self)
    return disFlip.interactionModal(self.interaction, modal, ackDone(self, callback))
end

function Ctx:Autocomplete(choices, callback)
    if self.acked then return end
    ack(self)
    return disFlip.interactionAutocomplete(self.interaction, choices, ackDone(self, callback))
end

-- Answer an autocomplete with the entries of `choices` that match what the user has typed
function Ctx:AutocompleteFrom(choices, callback)
    local typed = self.focused and self.focused.value
    return self:Autocomplete(disFlip.filterChoices(choices, typed), callback)
end

-- Shortcuts for the resolved objects of an option
function Ctx:GetUser(name) local u, m = self:GetResolved(name); return u, m end
function Ctx:GetChannel(name) return (self:GetResolved(name)) end
function Ctx:GetRole(name) return (self:GetResolved(name)) end
function Ctx:GetAttachment(name) return (self:GetResolved(name)) end

function Ctx:IsGuild() return self.guild_id ~= nil end

-- Guards for handlers. They answer the user (ephemeral) and return false when the check
-- fails, so a handler can stop: if not ctx:RequireGuild() then return end
function Ctx:RequireGuild(message)
    if self.guild_id then return true end
    self:Reply(message or "This only works in a server.", true)
    return false
end

-- The invoking member must have the permission (name or number, see disFlip.permissions).
function Ctx:RequirePermission(flag, message)
    if self:HasPermission(flag) then return true end
    self:Reply(message or ("You need the " .. tostring(flag) .. " permission for this."), true)
    return false
end

-- Send an ordinary message into the channel of the interaction (needs the bot token)
function Ctx:Send(payload, callback)
    if not self.channel_id then
        if callback then callback(false, { message = "no channel" }, 0) end
        return
    end
    return disFlip.sendMessageEx(self.token, self.channel_id, payload, callback)
end

----------------------------------------------------------------------
-- Router: dispatches INTERACTION_CREATE to handlers
----------------------------------------------------------------------

local Router = {}
Router.__index = Router

local function newTable() return { exact = {}, list = {} } end

local function addHandler(tbl, key, fn)
    if type(fn) ~= "function" then error("[DisFlip] handler must be a function", 3) end
    if type(key) == "function" then
        tbl.list[#tbl.list + 1] = { match = key, fn = fn }
    elseif type(key) == "string" and key:sub(-1) == "*" then
        local prefix = key:sub(1, -2)
        tbl.list[#tbl.list + 1] = { match = function(id_) return id_:sub(1, #prefix) == prefix end, fn = fn }
    else
        tbl.exact[tostring(key)] = fn
    end
end

local function findHandler(tbl, key)
    if key == nil then return nil end
    local fn = tbl.exact[key]
    if fn then return fn end
    for _, h in ipairs(tbl.list) do
        local ok, hit = pcall(h.match, key)
        if ok and hit then return h.fn end
    end
end

-- Router for one bot. Options: autoDefer (seconds, default 2.5, false to disable),
-- errorReply (text shown if a handler fails before answering).
function disFlip.createRouter(token, opts)
    opts = opts or {}
    local r = setmetatable({
        token = token,
        commands = newTable(), components = newTable(), modals = newTable(), autocompletes = newTable(),
        timers = {}, -- names of the auto-defer timers that are still waiting
        autoDefer = opts.autoDefer == nil and 2.5 or opts.autoDefer,
        errorReply = opts.errorReply == nil and "Something went wrong while running this command." or opts.errorReply,
    }, Router)
    return r
end

-- Slash command handler. key: "name", "name sub" or "name group sub"; a function(path) matcher also works.
function Router:command(key, fn) addHandler(self.commands, key, fn); return self end
-- Component handler. key: exact custom_id, "prefix*" or a matcher function.
function Router:component(key, fn) addHandler(self.components, key, fn); return self end
function Router:modal(key, fn) addHandler(self.modals, key, fn); return self end
-- Right click menu commands live in their own namespace: a slash command, a user command
-- and a message command may have the same name.
function Router:userCommand(name, fn) addHandler(self.commands, "user:" .. tostring(name), fn); return self end
function Router:messageCommand(name, fn) addHandler(self.commands, "message:" .. tostring(name), fn); return self end
-- Autocomplete handler for a command path
function Router:autocomplete(key, fn) addHandler(self.autocompletes, key, fn); return self end

function Router:clear()
    self.commands, self.components, self.modals, self.autocompletes = newTable(), newTable(), newTable(), newTable()
end

local IT = disFlip.interactionTypes

function Router:handle(interaction)
    if type(interaction) ~= "table" or not interaction.id or not interaction.token then return false end
    local ctx = disFlip.newContext(self.token, interaction)
    local fn
    if interaction.type == IT.APPLICATION_COMMAND then
        if ctx.commandType == 2 then
            fn = findHandler(self.commands, "user:" .. tostring(ctx.name))
        elseif ctx.commandType == 3 then
            fn = findHandler(self.commands, "message:" .. tostring(ctx.name))
        else
            fn = findHandler(self.commands, ctx:CommandPath()) or findHandler(self.commands, ctx.name)
        end
    elseif interaction.type == IT.MESSAGE_COMPONENT then
        fn = findHandler(self.components, ctx.customId)
    elseif interaction.type == IT.AUTOCOMPLETE then
        fn = findHandler(self.autocompletes, ctx:CommandPath()) or findHandler(self.autocompletes, ctx.name)
    elseif interaction.type == IT.MODAL_SUBMIT then
        fn = findHandler(self.modals, ctx.customId)
    else
        return false
    end

    if not fn then
        dlog("no handler for interaction type " .. tostring(interaction.type) .. " " .. tostring(ctx.name or ctx.customId))
        if self.onUnhandled then safeCall(self.onUnhandled, ctx) end
        return false
    end

    local needsAck = interaction.type ~= IT.AUTOCOMPLETE
    if self.autoDefer and needsAck then
        -- an interaction has to be answered within 3 seconds: if the handler is still
        -- busy (e.g. waiting for a REST call) acknowledge for it, its Reply then edits
        local tname = "DisFlipAD_" .. tostring(ctx.id)
        self.timers[tname] = true
        ctx.router = self
        timer.Create(tname, self.autoDefer, 1, function()
            self.timers[tname] = nil
            if not ctx.acked then
                if interaction.type == IT.MESSAGE_COMPONENT or interaction.type == IT.MODAL_SUBMIT and interaction.message then
                    ctx:DeferUpdate()
                else
                    ctx:Defer()
                end
            end
        end)
    end

    local label = "handler of interaction " .. tostring(ctx.name or ctx.customId or interaction.type)
    local ok = safeCallNamed(label, fn, ctx)
    if not ok and not ctx.acked and self.errorReply and needsAck then
        ctx:Reply(self.errorReply, true)
    end
    return true
end

-- Listen to INTERACTION_CREATE on a gateway (returns the hook id)
function Router:attach(gw)
    self.gateway = gw
    local router = self
    self.hookId = gw:AddHook("INTERACTION_CREATE", "__disflip_router", function(d) router:handle(d) end)
    return self.hookId
end

function Router:detach()
    if self.gateway then self.gateway:RemoveHook("INTERACTION_CREATE", "__disflip_router") end
    self.gateway = nil
end

-- Detach and remove every timer that is still waiting (auto-defer). Handlers stay registered.
function Router:shutdown()
    self:detach()
    for name in pairs(self.timers) do timer.Remove(name) end
    self.timers = {}
end

disFlip.Router = Router
disFlip.Context = Ctx

----------------------------------------------------------------------
-- Utilities
-- Snowflakes, permissions, mentions, text formatting, colours.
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

-- Discord timestamp markdown. ts: unix time in seconds. style: t T d D f F R s S
-- (default f) or a name: shortTime, longTime, shortDate, longDate, shortDateTime
-- (default), longDateTime, relative. Invalid input raises an error.
local TIMESTAMP_STYLES = {
    shortTime = "t", longTime = "T", shortDate = "d", longDate = "D",
    shortDateTime = "f", longDateTime = "F", relative = "R"
}
function disFlip.timestampTag(ts, style)
    ts = tonumber(ts)
    if not ts or ts ~= ts or ts == math.huge or ts == -math.huge then
        error("[DisFlip] timestampTag: ts must be a unix time in seconds, got " .. tostring(ts), 2)
    end
    style = TIMESTAMP_STYLES[style] or style or "f"
    if not tostring(style):find("^[tTdDfFRsS]$") then
        error("[DisFlip] timestampTag: unknown style '" .. tostring(style) .. "', use one of t T d D f F R", 2)
    end
    return "<t:" .. string.format("%.0f", ts) .. ":" .. style .. ">"
end

-- Custom emoji markdown for message content: <:name:id> (or <a:name:id>)
function disFlip.emojiTag(name, id, animated)
    return "<" .. (animated and "a" or "") .. ":" .. name .. ":" .. tostring(id) .. ">"
end

-- Parse "<:name:id>", "<a:name:id>" or "name:id". Returns { name, id, animated } or
-- nil for a plain unicode emoji.
function disFlip.parseEmoji(s)
    s = tostring(s or "")
    local anim, name, eid = s:match("^<(a?):([%w_]+):(%d+)>$")
    if not name then
        name, eid = s:match("^([%w_]+):(%d+)$")
        anim = ""
    end
    if not name then return nil end
    return { name = name, id = eid, animated = anim == "a" }
end

-- Ids mentioned in a text: { users = {...}, roles = {...}, channels = {...}, everyone = bool }
function disFlip.parseMentions(text)
    text = tostring(text or "")
    local out = { users = {}, roles = {}, channels = {}, everyone = false }
    for id_ in text:gmatch("<@!?(%d+)>") do out.users[#out.users + 1] = id_ end
    for id_ in text:gmatch("<@&(%d+)>") do out.roles[#out.roles + 1] = id_ end
    for id_ in text:gmatch("<#(%d+)>") do out.channels[#out.channels + 1] = id_ end
    out.everyone = text:find("@everyone", 1, true) ~= nil or text:find("@here", 1, true) ~= nil
    return out
end

local ZWSP = "\226\128\139" -- U+200B zero width space

-- Make a text harmless: @everyone / @here and <@user>, <@&role> mentions no longer
-- ping anybody (a zero width space is inserted after the "@"). Use it for text
-- that comes from players. Pass opts { users = false } / { roles = false } /
-- { everyone = false } to leave one kind alone.
function disFlip.escapeMentions(text, opts)
    text = tostring(text == nil and "" or text)
    opts = opts or {}
    if opts.everyone ~= false then
        text = text:gsub("@(everyone)", "@" .. ZWSP .. "%1"):gsub("@(here)", "@" .. ZWSP .. "%1")
    end
    if opts.roles ~= false then text = text:gsub("<@&", "<@" .. ZWSP .. "&") end
    if opts.users ~= false then text = text:gsub("<@(!?%d)", "<@" .. ZWSP .. "%1") end
    return text
end

-- Escape markdown so the text is shown literally: * _ ~ ` | > \ [ ] ( ) and a
-- heading / list / quote marker at the start of a line. opts.links = false keeps [] ().
function disFlip.escapeMarkdown(text, opts)
    text = tostring(text == nil and "" or text)
    opts = opts or {}
    text = text:gsub("[\\%*_~`|>]", "\\%0")
    if opts.links ~= false then text = text:gsub("[%[%]%(%)]", "\\%0") end
    -- "# title", "- item", "+ item", "1. item" at a line start
    text = text:gsub("^([#%-%+]+) ", "\\%1 "):gsub("\n([#%-%+]+) ", "\n\\%1 ")
    text = text:gsub("^(%d+)%. ", "%1\\. "):gsub("\n(%d+)%. ", "\n%1\\. ")
    return text
end

-- Text from a player, safe to put into a message: markdown and mentions escaped.
function disFlip.safeText(text)
    return disFlip.escapeMentions(disFlip.escapeMarkdown(text))
end

function disFlip.bold(s) return "**" .. tostring(s) .. "**" end
function disFlip.italic(s) return "*" .. tostring(s) .. "*" end
function disFlip.underline(s) return "__" .. tostring(s) .. "__" end
function disFlip.strike(s) return "~~" .. tostring(s) .. "~~" end
function disFlip.spoiler(s) return "||" .. tostring(s) .. "||" end
function disFlip.quote(s) return (tostring(s):gsub("^", "> "):gsub("\n", "\n> ")) end
function disFlip.inlineCode(s)
    s = tostring(s)
    -- a backtick inside needs a longer fence
    return s:find("`", 1, true) and ("`` " .. s .. " ``") or ("`" .. s .. "`")
end
-- Code block; a ``` inside the text cannot close the block early.
function disFlip.codeBlock(s, lang)
    s = tostring(s):gsub("```", "`" .. ZWSP .. "``")
    return "```" .. (lang or "") .. "\n" .. s .. "\n```"
end
-- Masked link. The url is wrapped in <> so no embed is created when preview = false.
function disFlip.hyperlink(text, url, preview)
    return "[" .. tostring(text) .. "](" .. (preview and tostring(url) or ("<" .. tostring(url) .. ">")) .. ")"
end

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

_G.disFlip = disFlip
