-- dsBot: convenient wrapper around disFlip (lib.lua)
-- GMod loads this file BEFORE lib.lua (alphabetical order), so nothing here may
-- use the disFlip global while the file loads, only inside functions.

dsBot = {}
dsBot.__index = dsBot

local dsBot_mt = {}

-- Protected "p__" fields (token, router, early hooks) live here instead of in the bot
-- table: a field stored in the table itself could be overwritten without __newindex
-- ever being called. They can be read (bot.p__token) but not assigned.
local protected = setmetatable({}, { __mode = "k" })

local function isProtected(key)
    return type(key) == "string" and string.find(key, "^p__") ~= nil
end

function dsBot_mt.__index(self, key)
    if isProtected(key) then
        local p = protected[self]
        return p and p[key]
    end
    -- rawget: dsBot has this very metatable, plain dsBot[key] would recurse forever
    return rawget(dsBot, key)
end

function dsBot_mt.__newindex(self, key, value)
    if isProtected(key) then
        error("[DisFlip] You cannot overwrite bot protected key: " .. key, 2)
    end
    rawset(self, key, value)
end

-- dsBot(token)           bot for any number of guilds
-- dsBot(token, guildId)  bot with a default guild (used by createChannel, GetGuildMembers, Kick ...)
function dsBot_mt.__call(_, token, guild)
    if type(token) ~= "string" or token:gsub("^Bot ", ""):find("^%s*$") then
        error("[DisFlip] dsBot(token, guildId): the bot token has to be a non-empty string, got " .. type(token), 2)
    end
    if guild ~= nil and type(guild) ~= "string" and type(guild) ~= "number" then
        error("[DisFlip] dsBot(token, guildId): the guild id has to be a string, got " .. type(guild), 2)
    end
    local self = setmetatable({}, dsBot_mt)
    protected[self] = { p__token = token, p__hooks = {}, p__awaits = {}, p__router = disFlip.createRouter(token) }
    rawset(self, "guild", guild and tostring(guild) or nil)
    rawset(self, "commandDefs", {})
    local ok = self:Auth()
    if ok == false then
        error("[DisFlip] dsBot: can't auth(), Discord rejected the token", 2)
    end
    -- ok == nil: the answer is still on its way (Discord asked us to wait). The
    -- bot is usable, bot.user / bot.id are filled in when it arrives.
    if disFlip.debug then
        print("[DisFlip] bot " .. (ok and "authorized" or "created, authorization pending") .. (guild and (" for guild " .. tostring(guild)) or ""))
    end
    return self
end

----------------------------------------------------------------------
-- Auth and identity
----------------------------------------------------------------------

-- Returns true if the token is valid and false if Discord rejected it. Also fills bot.user.
-- Returns nil if the answer has not arrived yet (the request had to wait for a
-- rate limit); bot.user / bot.id are then filled in later.
-- An optional callback(success) is called with the final result.
function dsBot:Auth(callback)
    local ok = nil
    disFlip.auth(self.p__token, function(success, res)
        if success and res then
            ok = true
            self.user = res
            self.id = res.id
        else
            ok = false
            print("[DisFlip] auth failed: " .. util.TableToJSON(res or {}))
        end
        if callback then callback(ok) end
    end)
    return ok
end

-- The default guild, or an error if the bot has none (use bot:Guild(id))
function dsBot:_guild()
    if not self.guild then
        error("[DisFlip] this bot has no default guild: pass one to dsBot(token, guildId) or use bot:Guild(id):Method()", 3)
    end
    return self.guild
end

-- A view of this bot bound to another guild: bot:Guild("123"):Kick(user)
-- It shares token, gateway, hooks and cache with the bot.
function dsBot:Guild(id)
    local parent = self
    id = tostring(id)
    return setmetatable({ guild = id }, {
        __index = function(_, key) return parent[key] end,
        __newindex = function(t, key, value)
            if key == "guild" then rawset(t, key, value) else parent[key] = value end
        end
    })
end

----------------------------------------------------------------------
-- Wrappers: thin forwards to disFlip.* with the bot token filled in.
-- Every one accepts the optional trailing callback(success, data, status) of the function it wraps.
----------------------------------------------------------------------

local function wrap(fn)
    return function(self, ...) return disFlip[fn](self.p__token, ...) end
end

local function wrapGuild(fn)
    return function(self, ...) return disFlip[fn](self.p__token, self:_guild(), ...) end
end

-- messages
function dsBot:SendMsg(channel, msg, embed, callback)
    disFlip.sendMessage(self.p__token, channel, msg, embed, callback)
end
dsBot.Send = wrap("sendMessageEx")           -- (channel, payload, cb)
dsBot.Reply = wrap("replyMessage")           -- (channel, message, payload, cb)
dsBot.GetMessage = wrap("getMessage")        -- (channel, message, cb)
dsBot.GetMessages = wrap("getMessages")      -- (channel, {limit, before, after, around}, cb)
dsBot.EditMsg = wrap("editMessage")          -- (channel, message, payload, cb)
dsBot.DeleteMsg = wrap("deleteMessage")      -- (channel, message, reason?, cb)
dsBot.BulkDelete = wrap("bulkDelete")        -- (channel, ids, reason?, cb)
dsBot.Crosspost = wrap("crosspostMessage")
dsBot.React = wrap("addReaction")            -- (channel, message, emoji, cb)
dsBot.Unreact = wrap("removeReaction")
dsBot.GetReactions = wrap("getReactions")
dsBot.Pin = wrap("pinMessage")
dsBot.Unpin = wrap("unpinMessage")
dsBot.GetPins = wrap("getPins")
dsBot.Typing = wrap("triggerTyping")
dsBot.CreateDM = wrap("createDM")            -- (user, cb)
dsBot.SendDM = wrap("sendDM")                -- (user, payload, cb)

function dsBot:FormatEmbed(title, desc, color, footer)
    return disFlip.formatEmbed(title, desc, color, footer)
end

function dsBot:Embed(base) return disFlip.embed(base) end

-- channels
function dsBot:createChannel(name, category, access, callback)
    disFlip.createChannel(self.p__token, self:_guild(), name, category, access, callback)
end

function dsBot:deleteChannel(channel, callback)
    disFlip.deleteChannel(self.p__token, channel, callback)
end

function dsBot:CreateChannel(opts, callback)
    disFlip.createChannelEx(self.p__token, self:_guild(), opts, callback)
end
function dsBot:CreateVoiceChannel(name, category, callback)
    disFlip.createVoiceChannel(self.p__token, self:_guild(), name, category, callback)
end
function dsBot:CreateCategory(name, callback)
    disFlip.createCategory(self.p__token, self:_guild(), name, callback)
end
function dsBot:CreateForumChannel(name, category, callback)
    disFlip.createForumChannel(self.p__token, self:_guild(), name, category, callback)
end
dsBot.EditChannel = wrap("editChannel")      -- (channel, data, reason?, cb)
dsBot.GetChannel = wrap("getChannel")
dsBot.GetGuildChannels = wrapGuild("getGuildChannels")

-- threads
dsBot.StartThread = wrap("startThread")                  -- (channel, opts, cb)
dsBot.StartThreadFromMessage = wrap("startThreadFromMessage")
dsBot.CreateForumPost = wrap("createForumPost")
dsBot.JoinThread = wrap("joinThread")
dsBot.LeaveThread = wrap("leaveThread")
dsBot.AddThreadMember = wrap("addThreadMember")
dsBot.RemoveThreadMember = wrap("removeThreadMember")
dsBot.GetActiveThreads = wrapGuild("getActiveThreads")
dsBot.GetArchivedThreads = wrap("getArchivedThreads")
dsBot.ArchiveThread = wrap("archiveThread")

-- guild and members (use the default guild, or bot:Guild(id):Method())
dsBot.GetGuild = wrapGuild("getGuild")                   -- (withCounts?, cb)
dsBot.GetRoles = wrapGuild("getGuildRoles")
dsBot.GetMember = wrapGuild("getMember")                 -- (user, cb)
dsBot.SearchMembers = wrapGuild("searchMembers")
dsBot.EditMember = wrapGuild("editMember")               -- (user, data, reason?, cb)
dsBot.SetNickname = wrapGuild("setNickname")
dsBot.AddRole = wrapGuild("addRole")                     -- (user, role, reason?, cb)
dsBot.RemoveRole = wrapGuild("removeRole")
dsBot.Kick = wrapGuild("kickMember")                     -- (user, reason?, cb)
dsBot.Ban = wrapGuild("banMember")                       -- (user, {delete_message_seconds, reason}, cb)
dsBot.Unban = wrapGuild("unbanMember")
dsBot.GetBans = wrapGuild("getBans")
dsBot.Timeout = wrapGuild("timeoutMember")               -- (user, seconds, reason?, cb)

-- legacy: callback(members) with members[id] = { username, roles = {names} }
function dsBot:GetGuildMembers(callback)
    disFlip.getGuildMembers(self.p__token, self:_guild(), callback)
end

-- every member, paginated 1000 at a time: callback(success, memberList, status)
function dsBot:ListGuildMembers(opts, callback)
    disFlip.listGuildMembers(self.p__token, self:_guild(), opts, callback)
end

-- more messages and reactions
dsBot.SendLong = wrap("sendLong")                        -- (channel, text | payload, cb) splits above 2000 characters
dsBot.RemoveUserReaction = wrap("removeUserReaction")    -- (channel, message, emoji, user, cb)
dsBot.RemoveAllReactions = wrap("removeAllReactions")    -- (channel, message, emoji?, cb)
dsBot.GetThreadMembers = wrap("getThreadMembers")

-- users, roles, invites, emojis, audit log
dsBot.GetUser = wrap("getUser")                          -- (user, cb)
dsBot.GetBotGuilds = wrap("getBotGuilds")                -- ({limit, before, after}, cb)
dsBot.LeaveGuild = wrap("leaveGuild")                    -- (guild, cb)
dsBot.CreateRole = wrapGuild("createRole")               -- ({name, permissions, color, hoist, reason}, cb)
dsBot.EditRole = wrapGuild("editRole")                   -- (role, opts, cb)
dsBot.DeleteRole = wrapGuild("deleteRole")               -- (role, reason?, cb)
dsBot.GetEmojis = wrapGuild("getEmojis")
dsBot.CreateEmoji = wrapGuild("createEmoji")             -- (name, dataUri, reason?, cb)
dsBot.DeleteEmoji = wrapGuild("deleteEmoji")             -- (emoji, reason?, cb)
dsBot.GetAuditLog = wrapGuild("getAuditLog")             -- ({user_id, action_type, before, limit}, cb)
dsBot.EditGuild = wrapGuild("editGuild")                 -- (data, reason?, cb)
dsBot.MoveMember = wrapGuild("moveMember")               -- (user, voiceChannel|nil, reason?, cb)
dsBot.GetGuildInvites = wrapGuild("getGuildInvites")
dsBot.CreateInvite = wrap("createInvite")                -- (channel, {max_age, max_uses}, cb)
dsBot.GetChannelInvites = wrap("getChannelInvites")
dsBot.DeleteInvite = wrap("deleteInvite")                -- (code, reason?, cb)

-- webhooks
dsBot.CreateWebhook = wrap("createWebhook")              -- (channel, name, avatar?, cb)
dsBot.GetChannelWebhooks = wrap("getChannelWebhooks")
dsBot.DeleteWebhook = wrap("deleteWebhook")
-- executing a webhook needs no bot token, only its id and token
function dsBot:ExecuteWebhook(webhook, webhookToken, payload, opts, callback)
    return disFlip.executeWebhook(webhook, webhookToken, payload, opts, callback)
end
function dsBot:EditWebhookMessage(webhook, webhookToken, message, payload, callback)
    return disFlip.editWebhookMessage(webhook, webhookToken, message, payload, callback)
end
function dsBot:DeleteWebhookMessage(webhook, webhookToken, message, callback)
    return disFlip.deleteWebhookMessage(webhook, webhookToken, message, callback)
end

-- legacy reading
function dsBot:ReadMessages(channel, callback)
    return disFlip.msgRead(self.p__token, channel, callback)
end

-- legacy polling version, prefer bot:WaitFor("MESSAGE_CREATE", ...) with the gateway
-- (deprecated, see disFlip.awaitMsg). The poll timer is removed by bot:Shutdown().
function dsBot:AwaitMessage(channel, callback)
    local name = disFlip.awaitMsg(self.p__token, channel, callback)
    self.p__awaits[name] = true
    return name
end

----------------------------------------------------------------------
-- Gateway
----------------------------------------------------------------------

-- bot:initWss(intents)
-- bot:initWss(intents, { cache = true, presence = {...}, syncCommands = true | "guildId" })
--   cache         keep guilds, channels, roles and members up to date (bot.con.cache)
--   syncCommands  register the commands defined with SlashCommand when the bot is ready
--                 (true: global, a guild id: only that guild)
--
-- Calling it again replaces the connection: the old gateway is closed and every hook
-- added with bot:AddHook (before or after the first initWss) is registered on the new
-- one. Hooks added directly with bot.con:AddHook belong to the old connection and are lost.
function dsBot:initWss(intents, opts)
    opts = opts or {}
    if intents ~= nil and type(intents) ~= "number" then
        error("[DisFlip] initWss: intents must be a number (add up disFlip.intents.*), got " .. type(intents), 2)
    end
    if self.con then
        self.con:close()
        self.con = nil -- never keep a closed gateway around, even if the new one cannot start
    end
    local con = disFlip.startGateway(self.p__token, intents, opts)
    if not con then return nil end
    self.con = con

    -- every hook added through the bot, also those added after an earlier initWss
    for _, h in ipairs(self.p__hooks) do con:AddHook(h.event, h.id, h.fn) end

    self:_router():attach(con)

    if opts.syncCommands then
        local target = opts.syncCommands ~= true and tostring(opts.syncCommands) or nil
        local bot = self
        con:AddHook("READY", "__disflip_sync", function()
            con:RemoveHook("READY", "__disflip_sync")
            bot:SyncCommands(target)
        end)
    end
    return con
end

-- Add a handler for a gateway event. Several handlers per event are allowed.
-- Returns an id for RemoveHook. May be called before initWss.
-- Hooks are remembered by the bot so they survive a second initWss.
--   bot:AddHook("MESSAGE_CREATE", fn)                       one handler
--   bot:AddHook("MESSAGE_CREATE", "id", fn)                 with your own id (replaces the same id)
--   bot:AddHook({ "GUILD_MEMBER_ADD", "GUILD_MEMBER_REMOVE" }, fn)   one handler, several events
--   bot:AddHook("MESSAGE_CREATE", { fn1, fn2 })             a list of handlers (removed together)
-- Event names are case-insensitive. An error inside a handler is logged with its name and
-- never stops the other handlers or the gateway.
local hookSeq = 0

local function storeHook(self, event, hid, fn)
    local found
    for _, h in ipairs(self.p__hooks) do
        if h.event == event and h.id == hid then h.fn, found = fn, true end
    end
    if not found then table.insert(self.p__hooks, { event = event, id = hid, fn = fn }) end
    if self.con then self.con:AddHook(event, hid, fn) end
end

function dsBot:AddHook(name, a, b)
    local id, fn = a, b
    if type(a) == "function" or (type(a) == "table" and b == nil) then fn, id = a, nil end
    if type(fn) ~= "function" and type(fn) ~= "table" then error("[DisFlip] AddHook needs a function (or a list of functions)", 2) end
    if type(fn) == "table" then
        if #fn == 0 then error("[DisFlip] AddHook got an empty list of functions", 2) end
        for i, f in ipairs(fn) do
            if type(f) ~= "function" then error("[DisFlip] AddHook: item " .. i .. " of the handler list is not a function", 2) end
        end
    end
    if type(name) ~= "table" and (type(name) ~= "string" or name == "") then
        error("[DisFlip] AddHook: the event name must be a non-empty string like \"MESSAGE_CREATE\", got " .. type(name), 2)
    end
    local hid = id
    if hid == nil then
        -- a counter that only goes up: the id of a removed hook is never issued again
        hookSeq = hookSeq + 1
        hid = "bot" .. hookSeq .. ":" .. (type(name) == "table" and "multi" or tostring(name))
    end
    for _, ev in ipairs(type(name) == "table" and name or { name }) do
        storeHook(self, disFlip.normalizeEventName(ev, 3), hid, fn)
    end
    return hid
end

-- bot:AddHooks({ MESSAGE_CREATE = fn, READY = { fn1, fn2 } }) -> { EVENT = id }
function dsBot:AddHooks(map)
    if type(map) ~= "table" then error("[DisFlip] AddHooks needs a table { EVENT = function | list }", 2) end
    local ids = {}
    for event, fn in pairs(map) do ids[event] = self:AddHook(event, fn) end
    return ids
end

function dsBot:RemoveHook(name, idOrFn)
    if type(name) == "table" then
        local any = false
        for _, ev in ipairs(name) do if self:RemoveHook(ev, idOrFn) then any = true end end
        return any
    end
    if type(name) == "string" and name ~= "*" then name = name:upper() end
    local removed = false
    for i = #self.p__hooks, 1, -1 do
        local h = self.p__hooks[i]
        if h.event == name and (h.id == idOrFn or h.fn == idOrFn) then
            table.remove(self.p__hooks, i)
            removed = true
        end
    end
    if self.con and self.con:RemoveHook(name, idOrFn) then removed = true end
    return removed
end

-- The same handlers as gateway:OnMessage & co., usable before initWss and kept over a second
-- initWss. They receive objects with methods: msg:Reply("pong"), member:Kick() ...
--   bot:OnMessage(function(msg) if msg.content == "!ping" then msg:Reply("pong") end end)
--   bot:OnMessage(function(msg, cmd, args) ... end, { prefix = "!" })
-- options: ignoreSelf (default true), ignoreBots, prefix; see disFlip.eventHandlers
local function onEvent(self, kind, fn, opts)
    local bot = self
    local src = setmetatable({}, { __index = function(_, key)
        if key == "token" then return bot.p__token end
        if key == "user" then return bot.user end
    end })
    local id_
    for _, h in ipairs(disFlip.eventHandlers(kind, src, fn, opts)) do
        id_ = self:AddHook(h.event, id_, h.fn)
    end
    return id_
end

function dsBot:OnMessage(fn, opts) return onEvent(self, "message", fn, opts) end
function dsBot:OnMessageUpdate(fn, opts) return onEvent(self, "messageUpdate", fn, opts) end
function dsBot:OnMemberJoin(fn) return onEvent(self, "memberJoin", fn) end
function dsBot:OnMemberLeave(fn) return onEvent(self, "memberLeave", fn) end
function dsBot:OnReaction(fn, opts) return onEvent(self, "reaction", fn, opts) end

-- Wait for the next event matching filter (function(data) -> bool, or a table of
-- fields that must be equal). callback(data) or callback(nil, "timeout").
-- Inside a coroutine, leave the callback out: data = bot:WaitFor(...)
function dsBot:WaitFor(event, filter, timeout, callback)
    if not self.con then error("[DisFlip] call bot:initWss() before WaitFor", 2) end
    return self.con:WaitFor(event, filter, timeout, callback)
end

-- status: online | idle | dnd | invisible; activity: text, disFlip.activity(...) or a list
function dsBot:SetPresence(status, activity, opts)
    if not self.con then error("[DisFlip] call bot:initWss() before SetPresence", 2) end
    return self.con:setPresence(status, activity, opts)
end

function dsBot:RequestGuildMembers(guild, opts, callback)
    if not self.con then error("[DisFlip] call bot:initWss() before RequestGuildMembers", 2) end
    return self.con:requestGuildMembers(guild or self:_guild(), opts, callback)
end

-- Close the gateway only (the bot goes offline, REST keeps working).
function dsBot:Close()
    if self.con then self.con:close() end
end

-- Stop everything this bot started, so no timer or request is left behind:
--   * the gateway is closed (no reconnect), pending WaitFor / RequestGuildMembers get "closed"
--   * the interaction router is detached and its auto-defer timers are removed
--   * AwaitMessage poll timers are removed
--   * requests of this bot that are still waiting in the rate limit queue are cancelled
-- Returns how many queued requests were cancelled. Hooks and command definitions are kept,
-- so bot:initWss() can start the bot again. Safe to call twice.
function dsBot:Shutdown()
    if self.con then
        self.con:close()
        self.con = nil
    end
    self:_router():shutdown()
    for name in pairs(self.p__awaits) do
        timer.Remove(name)
        self.p__awaits[name] = nil
    end
    return disFlip.cancelQueued(self.p__token)
end

-- Cache accessors (need initWss(intents, { cache = true }))
function dsBot:Cache() return self.con and self.con.cache end

function dsBot:CachedGuild(id) local c = self:Cache(); return c and c:getGuild(id or self.guild) end
function dsBot:CachedChannel(id) local c = self:Cache(); return c and c:getChannel(id) end
function dsBot:CachedRole(guild, id)
    local c = self:Cache()
    if id == nil then guild, id = self.guild, guild end
    return c and c:getRole(guild, id)
end
function dsBot:CachedMember(guild, id)
    local c = self:Cache()
    if id == nil then guild, id = self.guild, guild end
    return c and c:getMember(guild, id)
end

----------------------------------------------------------------------
-- Interactions
----------------------------------------------------------------------

function dsBot:_router() return self.p__router end

-- Discord keeps command names unique per type (a slash, a user and a message command may
-- share a name), so definitions are stored per type + name.
local function commandKey(kind, name) return tostring(kind) .. ":" .. tostring(name) end

-- Router settings: bot:Router().autoDefer = false, bot:Router().errorReply = "oops"
function dsBot:Router() return self:_router() end

-- Define a slash command and its handler.
--   bot:SlashCommand("echo", "Repeat text", {
--       disFlip.option("string", "text", "What to say", { required = true })
--   }, function(ctx) ctx:Reply(ctx:GetOption("text")) end)
-- The definition is sent to Discord by bot:SyncCommands() (or initWss's syncCommands option).
-- extra: default_member_permissions, contexts, ... (see disFlip.slashCommand)
function dsBot:SlashCommand(name, description, options, handler, extra)
    if type(options) == "function" then
        -- options left out: SlashCommand(name, description, handler, extra?)
        options, handler, extra = nil, options, handler
    end
    local def = disFlip.slashCommand(name, description, options, extra)
    self.commandDefs[commandKey(1, name)] = def
    if handler then self:_router():command(name, handler) end
    return def
end

-- Handler for a path without defining a command, e.g. subcommands:
--   bot:Command("admin ban", function(ctx) ... end)
-- (the command itself still has to be defined with SlashCommand / disFlip.slashCommand)
function dsBot:Command(path, handler)
    self:_router():command(path, handler)
end

function dsBot:UserCommand(name, handler, extra)
    self.commandDefs[commandKey(2, name)] = disFlip.userCommand(name, extra)
    self:_router():userCommand(name, handler)
end

function dsBot:MessageCommand(name, handler, extra)
    self.commandDefs[commandKey(3, name)] = disFlip.messageCommand(name, extra)
    self:_router():messageCommand(name, handler)
end

-- custom_id handlers: exact id, "prefix*" or a function(custom_id) -> bool
function dsBot:OnComponent(customId, handler) self:_router():component(customId, handler) end
function dsBot:OnModal(customId, handler) self:_router():modal(customId, handler) end
function dsBot:OnAutocomplete(command, handler) self:_router():autocomplete(command, handler) end

-- Send all commands defined with SlashCommand/UserCommand/MessageCommand to Discord.
-- This replaces the existing command list of that scope. guild = nil: global commands.
-- callback(success, commands, status)
function dsBot:SyncCommands(guild, callback)
    if type(guild) == "function" then callback, guild = guild, nil end
    local list = {}
    for _, def in pairs(self.commandDefs) do list[#list + 1] = def end
    table.sort(list, function(a, b)
        if a.name ~= b.name then return a.name < b.name end
        return (a.type or 1) < (b.type or 1)
    end)
    disFlip.registerCommands(self.p__token, self.applicationId, list, guild, function(ok, data, status, headers)
        if not ok and not callback then
            print("[DisFlip] SyncCommands failed: HTTP " .. tostring(status) .. " " .. disFlip.json.encode(data))
        end
        if callback then callback(ok, data, status, headers) end
    end)
end

function dsBot:GetCommands(guild, callback)
    disFlip.getCommands(self.p__token, self.applicationId, guild, callback)
end

function dsBot:DeleteCommand(commandId, guild, callback)
    disFlip.deleteCommand(self.p__token, self.applicationId, commandId, guild, callback)
end

setmetatable(dsBot, dsBot_mt)
