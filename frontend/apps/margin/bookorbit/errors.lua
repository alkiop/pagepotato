--[[--
Typed errors for the Margin BookOrbit service.

Every failure the service returns is one of these tables, so callers (the
shell, the outbox, the setup wizard) can branch on `kind` instead of matching
messages. `transient` says whether retrying later can help.

Kinds:
- not_configured: no server URL or a missing credential
- invalid_input: a caller passed something the service refuses (bad URL, ...)
- network: transport failure (DNS, connection refused, TLS, reset)
- timeout: the request or stream took too long
- auth: 401, the credential is wrong, expired, revoked or lacks KOReader sync
- sync_disabled: 403 "Sync is disabled" on a KOReader route
- api_key: an API key error with an `errorCode` (API_KEY_READ_ONLY, ...)
- forbidden: any other 403 (usually a missing permission)
- rate_limited: 429, `retry_after` holds the seconds to wait (also on a 401 for a locked account)
- not_found: 404
- conflict: 409
- invalid_request: other 4xx
- server: 5xx
- invalid_response: the server answered something we cannot read
- unsupported: the server lacks a capability we need
- unsafe_redirect / too_many_redirects
- hash_mismatch / size_mismatch: a download did not verify
- deferred: the connectivity policy postponed the work (e.g. waiting for Wi-Fi)
- io: local filesystem failure
]]

local Errors = {}

local ErrorMT = {}
ErrorMT.__index = ErrorMT
ErrorMT.__tostring = function(err)
    local parts = { "bookorbit:" .. tostring(err.kind) }
    if err.status then table.insert(parts, "status=" .. tostring(err.status)) end
    if err.code then table.insert(parts, "code=" .. tostring(err.code)) end
    if err.retry_after then table.insert(parts, "retry_after=" .. tostring(err.retry_after)) end
    if err.message then table.insert(parts, tostring(err.message)) end
    return table.concat(parts, " ")
end

local TRANSIENT = {
    network = true,
    timeout = true,
    rate_limited = true,
    server = true,
    deferred = true,
}

function Errors.new(kind, fields)
    local err = {}
    for key, value in pairs(fields or {}) do err[key] = value end
    err.kind = kind
    if err.transient == nil then err.transient = TRANSIENT[kind] == true end
    return setmetatable(err, ErrorMT)
end

function Errors.is(value, kind)
    if getmetatable(value) ~= ErrorMT then return false end
    return kind == nil or value.kind == kind
end

-- Auth-class failures stop a whole sync run: nothing else will succeed.
function Errors.isAuth(value)
    return Errors.is(value) and (value.kind == "auth" or value.kind == "sync_disabled"
        or (value.kind == "api_key" and value.status == 401))
end

local function messageOf(body)
    if type(body) ~= "table" then return nil end
    local message = body.message
    if type(message) == "table" then message = table.concat(message, "; ") end
    if type(message) ~= "string" then message = body.error end
    if type(message) == "string" then return message end
end

local function headerValue(headers, name)
    if type(headers) ~= "table" then return nil end
    return headers[name] or headers[name:lower()]
end

--- Maps an HTTP status plus decoded error body to a typed error.
-- `route` is "ko" for KOReader-guarded routes, "key" for API key routes.
function Errors.fromHttp(status, body, headers, route)
    local fields = { status = status, message = messageOf(body) }
    local code = type(body) == "table" and (body.errorCode or body.code) or nil
    if type(code) == "string" then fields.code = code end
    fields.retry_after = type(body) == "table" and tonumber(body.retryAfterSeconds) or nil

    if status == 429 then
        fields.retry_after = tonumber(headerValue(headers, "retry-after")) or fields.retry_after or 60
        return Errors.new("rate_limited", fields)
    end
    if fields.code and fields.code:match("^API_KEYS?_") then
        return Errors.new("api_key", fields)
    end
    if status == 401 then return Errors.new("auth", fields) end
    if status == 403 then
        if route == "ko" and fields.message and fields.message:lower():find("sync is disabled", 1, true) then
            return Errors.new("sync_disabled", fields)
        end
        return Errors.new("forbidden", fields)
    end
    if status == 404 then return Errors.new("not_found", fields) end
    if status == 409 then return Errors.new("conflict", fields) end
    if status >= 500 then return Errors.new("server", fields) end
    return Errors.new("invalid_request", fields)
end

return Errors
