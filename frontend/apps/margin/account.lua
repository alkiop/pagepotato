--[[--
Signing in to BookOrbit: checks what the reader typed (or put in potato.txt)
and says which field is wrong in words they can act on.

BookOrbit has two sign-ins, an API key and a sync login (docs/bookorbit-api.md,
section 1). Both must work before anything is kept.
]]

local Url = require("apps/margin/bookorbit/url")

local Account = {}

--- Reads "server=", "key=", "username=" and "password=" lines. Returns the
-- fields signIn() takes, possibly incomplete, or nil when there are none.
function Account.parseFile(text)
    local names = { server = "server", key = "api_key", username = "ko_username", password = "ko_password" }
    local fields = {}
    for line in text:gsub("^\239\187\191", ""):gmatch("[^\r\n]+") do
        local name, value = line:match("^%s*(%a+)%s*=%s*(.-)%s*$")
        local field = name and names[name:lower()]
        if field and value ~= "" then fields[field] = value end
    end
    return next(fields) and fields or nil
end

-- Plain http is only guessed for addresses that can't be on the open internet.
local function isLocal(host)
    return host:match("^%d+%.%d+%.%d+%.%d+$") or not host:find(".", 1, true)
        or host:match("%.local$") or host:match("%.lan$") or host:match("%.home%.arpa$")
end

--- The addresses to try for what was typed, best first.
function Account.candidates(typed)
    typed = typed:gsub("%s+", "")
    if typed:match("^%a+://") then return { typed } end
    local list = { "https://" .. typed }
    local parsed = Url.parse(list[1])
    if parsed and isLocal(parsed.host) then table.insert(list, "http://" .. typed) end
    return list
end

local function fail(field, message) return nil, { field = field, message = message } end

local function explain(err, field, rejected)
    if err.code == "API_KEY_READ_ONLY" then
        return fail(field, "This key can only read. In BookOrbit, make a key with Read and write access and the book requests permission.")
    end
    if err.kind == "auth" or err.kind == "api_key" then return fail(field, rejected) end
    if err.kind == "sync_disabled" then
        return fail(field, "Syncing is turned off for this login. Turn it on in BookOrbit, then try again.")
    end
    if err.kind == "forbidden" and field == "api_key" then
        return fail(field, "This API key isn't allowed to request books. In BookOrbit, make a key with Read and write access and the book requests permission.")
    end
    if err.kind == "rate_limited" then
        local minutes = math.max(1, math.ceil((err.retry_after or 60) / 60))
        return fail(field, "Too many tries. Wait " .. minutes .. (minutes == 1 and " minute" or " minutes") .. ", then try again.")
    end
    if err.kind == "unsupported" then return fail("server", "This BookOrbit is too old for Potato. Update it, then try again.") end
    if err.kind == "network" or err.kind == "timeout" then
        return fail("server", "The connection dropped. Check Wi-Fi, then try again.")
    end
    return fail(field, "BookOrbit had a problem. Try again in a few minutes.")
end

--- fields: server, api_key, ko_username, ko_password (or ko_userkey, the stored
-- md5, to keep the password). Returns { name, changed },
-- or nil and { field, message }; the previous sign-in then stays as it was.
function Account.signIn(service, fields)
    for _, need in ipairs{
        { "server", "Enter the address you open BookOrbit with." }, { "api_key", "Enter your API key." },
        { "ko_username", "Enter your sync username." }, { "ko_password", "Enter your sync password." },
    } do
        if (fields[need[1]] or "") == "" and not (need[1] == "ko_password" and fields.ko_userkey) then return fail(need[1], need[2]) end
    end
    local key = fields.api_key:gsub("%s+", "")
    if not key:match("^bok_") then
        return fail("api_key", "API keys start with bok_. Copy the whole key from BookOrbit.")
    end

    local config = service.config
    local before = config:credentials()
    local function undo(...)
        config:signOut()
        if before.server_url then service:setServer(before.server_url) end
        if before.api_key then
            service:setCredentials({ api_key = before.api_key, ko_username = before.ko_user, ko_userkey = before.ko_key })
        end
        return ...
    end

    local reached, health_err
    for _, address in ipairs(Account.candidates(fields.server)) do
        if service:setServer(address) then
            reached, health_err = service.auth:health()
            if reached then break end
        end
    end
    if not reached then
        if not health_err then return undo(fail("server", "That doesn't look like a web address.")) end
        if health_err.kind == "network" or health_err.kind == "timeout" then
            return undo(fail("server", "Nothing answers at this address. Check it and your Wi-Fi, then try again."))
        end
        return undo(fail("server", "There is no BookOrbit at this address."))
    end

    service:setCredentials({ api_key = key, ko_username = fields.ko_username, ko_password = fields.ko_password,
        ko_userkey = fields.ko_userkey })
    local check = service.auth:validateAll()
    if check.key_error then return undo(explain(check.key_error, "api_key", "BookOrbit didn't accept this API key.")) end
    if check.koreader_error then
        return undo(explain(check.koreader_error, "ko_password", "BookOrbit didn't accept this username and password."))
    end
    if check.server_error then return undo(explain(check.server_error, "server")) end
    -- A secret store that refuses to write would only show after a restart.
    if not (config:hasKey() and config:hasKoreaderLogin()) then
        return undo(fail("api_key", "Your sign-in couldn't be saved on this device. Restart it, then try again."))
    end
    local changed = Account.remember(service, check.key.name)
    service.requests:setRights(check.key)
    service.store:save()
    return { name = check.key.name, changed = changed }
end

--- Notes who is signed in. When that is someone else than before, drops what the
-- last account left behind (queued changes, requests, positions) and returns true.
function Account.remember(service, name)
    local store = service.store
    local account = store:ns("account")
    local creds = service.config:credentials()
    local server_changed = account.server and account.server ~= creds.server_url
    local changed = server_changed or (account.user and account.user ~= creds.ko_user) or false
    if changed then
        for _, ns in ipairs{ "outbox", "requests", "sync", "books", "reading", "downloads", "waiting", "goals" } do
            store:replace(ns, {})
        end
        if server_changed then store:replace("library", {}) end
    end
    store:replace("account", { server = creds.server_url, user = creds.ko_user, name = name })
    store:save()
    return changed
end

return Account
