--[[--
Signing in to BookOrbit: checks what the reader typed (or put in a sign-in
file) and says what is wrong in words they can act on.

BookOrbit wants two sign-ins, an API key and a sync login (docs/bookorbit-api.md,
section 1). login() gets both with the reader's BookOrbit password, signIn()
starts from an API key, and useFile() from a file. The password and the session
it opens stay in local variables: never stored, never logged.

They return user = { name, username, changed, no_key }, or nil and
{ field, reason, message }; the previous sign-in then stays as it was.
]]

local Url = require("apps/margin/bookorbit/url")

local Account = {}

local PROVISION = "bookorbit.koplugin/bookorbit_provision.lua"

-- What Potato's own API key may do, as far as the account may.
local KEY_PERMISSIONS = { "koreader_sync", "book_request_access", "manage_book_requests", "book_request_self_fulfill" }

local SYNC_SCOPE = "In BookOrbit, make a key with Read and write access, KOReader sync and the book requests permission."
local ASK_OR_FILE = " Ask whoever runs your library to allow it, or use a sign-in file."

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

--- Reads the sign-in BookOrbit puts in its KOReader plugin. It is Lua from
-- outside, so it is matched, never run. Returns signIn() fields or nil.
function Account.parseProvision(text)
    local function value(name)
        local quoted = text:gsub("\\\\", "\1"):gsub('\\"', "\2"):match("%f[%w_]" .. name .. '%s*=%s*"([^"\r\n]*)"')
        return quoted and quoted:gsub("\2", '"'):gsub("\1", "\\")
    end
    local server, username, userkey = value("server_url"), value("username"), value("userkey")
    if not server or (username or "") == "" or not userkey or #userkey ~= 32 or userkey:find("%X") then return nil end
    return { server = server, ko_username = username, ko_userkey = userkey }
end

--- One file out of a zip, or nil. The specs replace it: they have no libarchive.
function Account.readZip(path, name)
    local reader = require("ffi/archiver").Reader:new()
    if not reader:open(path) then return nil end
    local text
    for entry in reader:iterate() do
        if entry.path == name then
            text = reader:extractToMemory(name)
            break
        end
    end
    reader:close()
    return text
end

--- Looks for a sign-in file: potato.txt first, then the plugin BookOrbit makes.
-- Returns { path, kind = "txt" | "zip", fields }, or nil and "none" or "unreadable".
function Account.findFile(fs, dirs)
    local reason = "none"
    local function look(kind, pattern, read)
        for _, dir in ipairs(dirs) do
            for _, name in ipairs(fs:list(dir)) do
                if name:lower():match(pattern) then
                    local path = dir .. "/" .. name
                    local fields = read(path)
                    if fields and fields.server and (fields.api_key or fields.ko_userkey) then
                        return { path = path, kind = kind, fields = fields }
                    end
                    reason = "unreadable"
                end
            end
        end
    end
    local found = look("txt", "^potato%.txt$", function(path) return Account.parseFile(fs:read(path) or "") end)
        or look("zip", "^bookorbit%.koplugin.*%.zip$", function(path)
            return Account.parseProvision(Account.readZip(path, PROVISION) or "")
        end)
    if found then return found end
    return nil, reason
end

-- Addresses that can't be on the open internet. Only these may use plain http.
local function isLocal(host)
    local a, b = host:match("^(%d+)%.(%d+)%.%d+%.%d+$")
    if a then
        a, b = tonumber(a), tonumber(b)
        return a == 10 or a == 127 or a == 192 and b == 168 or a == 172 and b >= 16 and b <= 31
            or a == 169 and b == 254 or a == 100 and b >= 64 and b <= 127
    end
    if host:sub(1, 1) == "[" then return host == "[::1]" or host:match("^%[f[cd]") or host:match("^%[fe80:") end
    return not host:find(".", 1, true) or host:match("%.local$") or host:match("%.lan$") or host:match("%.home%.arpa$")
        or host:match("%.ts%.net$") -- Tailscale encrypts underneath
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

local function fail(field, message, reason) return nil, { field = field, message = message, reason = reason } end

local function wait(err)
    local minutes = math.max(1, math.ceil((err.retry_after or 60) / 60))
    return "Wait " .. minutes .. (minutes == 1 and " minute" or " minutes") .. ", then try again."
end

local function unreachable(service, message)
    local network = service.ctx.network
    if network and network.isOnline and not network.isOnline() then
        return fail("server", "This device isn't connected. Connect to Wi-Fi, then try again.", "offline")
    end
    return fail("server", message)
end

-- What went wrong, whichever step it was. `rejected` is the sentence for a wrong credential in `field`.
local function explain(service, err, field, rejected)
    if err.code == "API_KEY_READ_ONLY" then return fail(field, "This key can only read. " .. SYNC_SCOPE) end
    if err.kind == "forbidden" and (err.message or ""):find("Password change required", 1, true) then
        return fail(nil, "Your account still has its first password. Choose your own in BookOrbit, then sign in here with that.",
            "default_password")
    end
    if (err.kind == "auth" or err.kind == "api_key") and rejected then return fail(field, rejected) end
    if err.kind == "sync_disabled" then
        return fail(field, "Syncing is turned off for this login. Turn it on in BookOrbit, then try again.")
    end
    if err.kind == "forbidden" and field == "api_key" then
        return fail(field, "This API key isn't allowed to request books. " .. SYNC_SCOPE)
    end
    if err.kind == "rate_limited" then return fail(field, "Too many tries. " .. wait(err)) end
    if err.kind == "unsupported" then return fail("server", "This BookOrbit is too old for Potato. Update it, then try again.") end
    if err.kind == "network" or err.kind == "timeout" then
        return unreachable(service, "The connection dropped. Check Wi-Fi, then try again.")
    end
    return fail(field, "BookOrbit had a problem. Try again in a few minutes.")
end

--- Finds BookOrbit at the typed address and makes it the server. Returns true, or nil and what to say.
local function reach(service, typed)
    local health_err
    for _, address in ipairs(Account.candidates(typed)) do
        local parsed = Url.parse(address)
        if parsed and parsed.scheme == "http" and not isLocal(parsed.host) then
            return fail("server", "An address with http:// would send your sign-in unprotected over the internet. Use one with https://.")
        end
        if parsed and parsed.host:match("^[%d.]+$") and not parsed.host:match("^%d+%.%d+%.%d+%.%d+$") then
            return fail("server", "This address is missing a part. With numbers it has four, like 192.168.1.5:3000.")
        end
        if service:setServer(address) then
            local reached
            reached, health_err = service.auth:health()
            if reached then return true end
        end
    end
    if not health_err then return fail("server", "That doesn't look like a web address.") end
    if health_err.kind == "network" or health_err.kind == "timeout" then
        return unreachable(service, "Nothing answers at this address. Check it and your Wi-Fi, then try again.")
    end
    return fail("server", "There is no BookOrbit at this address.")
end

--- Runs `attempt`; when it fails, puts the sign-in that was there back.
local function keepPrevious(service, attempt)
    local before = service.config:credentials()
    local ok, user, err = pcall(attempt)
    if ok and user then return user end
    service:signOut()
    if before.server_url then service:setServer(before.server_url) end
    if before.api_key then service:setCredentials({ api_key = before.api_key }) end
    if before.ko_user and before.ko_key then
        service:setCredentials({ ko_username = before.ko_user, ko_userkey = before.ko_key })
    end
    if not ok then error(user, 0) end
    return nil, err
end

local function missing(fields, needs)
    for _, need in ipairs(needs) do
        if (fields[need[1]] or ""):match("^%s*$") then return fail(need[1], need[2]) end
    end
end

local function randomPassword(fs)
    local source = assert(fs:open("/dev/urandom", "rb"))
    local bytes = source:read(16)
    source:close()
    return (bytes:gsub(".", function(char) return ("%02x"):format(char:byte()) end))
end

--- The account's sync login: the one it has, or a new one. An existing one is
-- never changed, so the reader's other devices stay signed in.
-- ask(method, path, opts) sends a request with the session or the API key.
-- Returns setCredentials() fields; or nil, an Error, and a reason when the reader has to help.
local function syncLogin(service, ask, account_name, sync_password)
    local login, err = ask("GET", "/koreader/credentials")
    if not login then return nil, err end
    if login.username then
        if sync_password then return { ko_username = login.username, ko_password = sync_password } end
        local origin = service.config:serverUrl():gsub("/api/v1$", "")
        local zip
        zip, err = ask("GET", "/koreader/plugin-package", { query = { origin = origin }, raw = true, accept = "application/zip" })
        -- 400: a login from before BookOrbit kept what the package needs. 503: a server without the plugin's files.
        if not zip and err.status ~= 400 and err.status ~= 503 then return nil, err end
        local fields
        if zip then
            local fs, path = service.ctx.fs, (service.store.path or os.tmpname()) .. ".zip"
            if not fs:writeAtomic(path, zip) then return nil, { kind = "io" } end
            local ok, text = pcall(Account.readZip, path, PROVISION)
            fs:remove(path)
            fields = ok and text and Account.parseProvision(text)
        end
        if not fields then return nil, err or {}, "need_sync_password" end
        return { ko_username = fields.ko_username, ko_userkey = fields.ko_userkey }
    end

    -- BookOrbit wants 3 to 100 characters, and they travel in a header.
    local base = (account_name or ""):gsub("[^%w._-]", ""):sub(1, 80)
    if #base < 3 then base = "reader" .. base end
    local password = randomPassword(service.ctx.fs)
    for _, name in ipairs{ base, base .. "-potato", base .. "-" .. password:sub(1, 8) } do
        local made
        made, err = ask("POST", "/koreader/credentials", { body = { username = name, password = password } })
        if made then return { ko_username = name, ko_password = password } end
        if err.kind ~= "conflict" or not (err.message or ""):find("taken", 1, true) then break end
    end
    return nil, err
end

local function needSyncPassword(sync_password)
    return fail(nil, sync_password and "BookOrbit didn't accept this sync password. Check it, then try again."
        or "BookOrbit can't pass on the password your e-readers sync with. Enter it once here.", "need_sync_password")
end

--- Stores the credentials, checks them against the server and notes who this is.
-- opts.may_lack_requests: the account can't request books, which is no reason to turn it away.
local function finish(service, creds, opts)
    local config = service.config
    if not service:setCredentials(creds) then return fail(nil, "This sign-in is damaged. Make a new one in BookOrbit.") end
    local check = service.auth:validateAll()
    if check.key_error and not (opts.may_lack_requests and check.key and #check.key.missing_permissions > 0) then
        return explain(service, check.key_error, "api_key", "BookOrbit didn't accept this API key.")
    end
    if check.koreader_error then
        if opts.sync_password and check.koreader_error.kind == "auth" then return needSyncPassword(true) end
        return explain(service, check.koreader_error, opts.typed_sync and "ko_password" or nil,
            "BookOrbit didn't accept this username and password.")
    end
    if check.server_error then return explain(service, check.server_error, "server") end
    -- A secret store that refuses to write would only show after a restart.
    if not config:hasKoreaderLogin() or creds.api_key and not config:hasKey() then
        return fail(nil, "Your sign-in couldn't be saved on this device. Restart it, then try again.")
    end

    local name, username
    if check.key then
        name, username = check.key.name, check.key.username
    else
        local home = service.catalog:dashboard() or {}
        name, username = home.displayName, home.username
    end
    name = name or username or config:credentials().ko_user
    local changed = Account.remember(service, name)
    if check.key then service.requests:setRights(check.key) else service.store:replace("requests", {}) end
    service.store:save()
    return { name = name, username = username, changed = changed, no_key = not check.key or nil }
end

--- Signs in with an API key. fields: server, api_key, and optionally the sync
-- login as ko_username with ko_password or ko_userkey (its md5); without it the
-- server is asked, as in login(). fields.sync_password as there.
function Account.signIn(service, fields)
    local _, err = missing(fields, { { "server", "Enter the address you open BookOrbit with." }, { "api_key", "Enter your API key." } })
    if err then return nil, err end
    local typed_sync = fields.ko_username or fields.ko_password
    if typed_sync then
        _, err = missing(fields, { { "ko_username", "Enter your sync username." },
            not fields.ko_userkey and { "ko_password", "Enter your sync password." } or nil })
        if err then return nil, err end
    end
    local key = fields.api_key:gsub("%s+", "")
    if not key:match("^bok_") then
        return fail("api_key", "API keys start with bok_. Copy the whole key from BookOrbit.")
    end

    return keepPrevious(service, function()
        local reached, why = reach(service, fields.server)
        if not reached then return nil, why end
        local creds = { ko_username = fields.ko_username, ko_password = fields.ko_password, ko_userkey = fields.ko_userkey }
        if not typed_sync then
            service:setCredentials({ api_key = key })
            local function ask(method, path, opts)
                opts = opts or {}
                opts.auth = "key"
                return service.http:call(method, path, opts)
            end
            local me, failed, reason = service.auth:validateKey()
            if me then creds, failed, reason = syncLogin(service, ask, me.username, fields.sync_password) end
            if reason then return needSyncPassword() end
            if failed then
                if failed.kind == "forbidden" then
                    return fail("api_key", "This API key isn't allowed to sync. " .. SYNC_SCOPE, "no_sync_permission")
                end
                return explain(service, failed, "api_key", "BookOrbit didn't accept this API key.")
            end
        end
        creds.api_key = key
        return finish(service, creds, { typed_sync = typed_sync, sync_password = fields.sync_password })
    end)
end

-- Why BookOrbit made no API key, in words and as a reason.
local function explainKey(service, err)
    if err.code == "API_KEYS_DISABLED" then
        return fail(nil, "API keys are turned off on this BookOrbit, and Potato needs one." .. ASK_OR_FILE, "keys_not_allowed")
    elseif err.code == "API_KEY_LIMIT_REACHED" then
        return fail(nil, "Your account has as many API keys as BookOrbit allows. Delete one you don't use there, then try again.", "key_limit")
    elseif err.code == "API_KEY_EXPIRY_EXCEEDS_CAP" then
        local days = (err.message or ""):match("%d+")
        return fail(nil, "API keys on this BookOrbit stop working after " .. (days and days .. " days" or "a while")
            .. ", and Potato needs one that doesn't." .. ASK_OR_FILE, "key_limit")
    elseif err.code == "API_KEY_OWNER_NOT_PERMITTED" or err.kind == "forbidden" and (err.message or ""):find("api_keys", 1, true) then
        return fail(nil, "Your account isn't allowed to make API keys, and Potato needs one." .. ASK_OR_FILE, "keys_not_allowed")
    end
    return explain(service, err)
end

--- Everything login() does with an open session. note_key(id) is called once a key exists.
local function setUpAccount(service, session, sync_password, label, note_key)
    local account = session.user
    local holds = {}
    for _, permission in ipairs(account.permissions or {}) do holds[permission] = true end
    local function may(permission) return account.isSuperuser or holds["*"] or holds[permission] end
    local function ask(method, path, opts)
        opts = opts or {}
        opts.auth, opts.token = "session", session.accessToken
        return service.http:call(method, path, opts)
    end

    if account.isDefaultPassword then
        return explain(service, { kind = "forbidden", message = "Password change required" })
    end
    if not may("koreader_sync") then
        return fail(nil, "Your account isn't allowed to sync with e-readers, and Potato can't show your books without that. "
            .. "Ask whoever runs your library to allow KOReader sync.", "no_sync_permission")
    end
    if not may("api_keys") then return explainKey(service, { code = "API_KEY_OWNER_NOT_PERMITTED" }) end

    local permissions = {}
    for _, permission in ipairs(KEY_PERMISSIONS) do
        if may(permission) then table.insert(permissions, permission) end
    end
    local made, err = ask("POST", "/api-keys", { body = {
        name = label, access = "write", expiresInDays = service.ctx.json.null, permissions = permissions,
    } })
    if not made then return explainKey(service, err) end
    note_key(type(made.key) == "table" and made.key.id)

    local creds, failed, reason = syncLogin(service, ask, account.username, sync_password)
    if reason then return needSyncPassword() end
    if not creds then return explain(service, failed) end
    creds.api_key = made.token
    return finish(service, creds, { sync_password = sync_password, may_lack_requests = not may("book_request_access") })
end

--- Signs in with a BookOrbit username and password: makes an API key for this
-- device and finds or makes the sync login. sync_password: the reader's answer
-- after the reason "need_sync_password".
function Account.login(service, fields, sync_password)
    local _, err = missing(fields, { { "server", "Enter the address you open BookOrbit with." },
        { "username", "Enter your BookOrbit username." } })
    if err then return nil, err end
    if (fields.password or "") == "" then return fail("password", "Enter your BookOrbit password.") end

    return keepPrevious(service, function()
        local reached, why = reach(service, fields.server)
        if not reached then return nil, why end
        local http = service.http
        local no_passwords = "This BookOrbit doesn't take passwords. Use a sign-in file or an API key."
        local options = http:call("GET", "/auth/login-options", { auth = "none" })
        if options and options.passwordLoginEnabled == false then return fail(nil, no_passwords, "password_login_off") end

        local label = ("Potato on " .. service:device().model):sub(1, 100)
        local session, refused = http:call("POST", "/auth/login", { auth = "none", body = {
            username = fields.username:match("^%s*(.-)%s*$"), password = fields.password, clientKind = "native", deviceLabel = label,
        } })
        if not session then
            if refused.code == "password_auth_disabled" then return fail(nil, no_passwords, "password_login_off") end
            if refused.code == "account_locked" then
                return fail(nil, "BookOrbit locked your account after too many wrong passwords. " .. wait(refused), "locked")
            end
            if refused.kind == "not_found" then refused.kind = "unsupported" end
            local wrong = "BookOrbit didn't accept this username and password."
            -- BookOrbit answers the same for an account that has no password.
            if options and options.oidcProviders and #options.oidcProviders > 0 then
                wrong = wrong .. " If you sign in there with another service, use a sign-in file or an API key."
            end
            return explain(service, refused, "password", wrong)
        end
        if type(session.accessToken) ~= "string" or type(session.user) ~= "table" then
            return explain(service, { kind = "invalid_response" })
        end

        local key_id
        local user, failed = setUpAccount(service, session, sync_password, label, function(id) key_id = id end)
        if not user and key_id then
            http:call("DELETE", "/api-keys/" .. tostring(key_id), { auth = "session", token = session.accessToken })
        end
        http:call("POST", "/auth/logout", { auth = "none", body = { refreshToken = session.refreshToken } })
        if failed and failed.field == "api_key" then failed.field = nil end -- the reader typed no key
        return user, failed
    end)
end

--- Signs in with what findFile() found. BookOrbit's plugin has no API key, so
-- requests stay off (user.no_key) until the reader signs in with their account.
function Account.useFile(service, found)
    if found.kind == "txt" then
        local user, err = Account.signIn(service, found.fields)
        -- The page that shows this has no row for the sync login.
        if err and (err.field == "ko_username" or err.field == "ko_password") then err.field = nil end
        return user, err
    end
    return keepPrevious(service, function()
        local reached, why = reach(service, found.fields.server)
        if not reached then return nil, why end
        service:signOut() -- the last sign-in's API key may be someone else's
        return finish(service, { ko_username = found.fields.ko_username, ko_userkey = found.fields.ko_userkey }, {})
    end)
end

--- Notes who is signed in. When that is someone else than before, drops what the
-- last account left behind (queued changes, requests, positions) and returns true.
-- Downloads are forgotten too: their highlights and pages are the last reader's, and a sync would send them.
function Account.remember(service, name)
    local store = service.store
    local account = store:ns("account")
    local creds = service.config:credentials()
    local server_changed = account.server and account.server ~= creds.server_url
    local someone_else = account.user and account.user ~= creds.ko_user
    local changed = server_changed or someone_else or false
    if changed then
        for _, ns in ipairs{ "outbox", "requests", "sync", "books", "reading", "downloads", "waiting", "goals", "library" } do
            store:replace(ns, {})
        end
    end
    -- A blank name would leave nothing to greet.
    name = (name or ""):match("^%s*(%S.-)%s*$") or creds.ko_user
    store:replace("account", { server = creds.server_url, user = creds.ko_user, name = name,
        since = someone_else and service.ctx.clock.now() or account.since })
    store:save()
    return changed
end

return Account
