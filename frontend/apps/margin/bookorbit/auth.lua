--[[--
Credential validation for setup and for the account screen.

Two credentials, checked separately so the setup wizard can say which one is
wrong (docs/bookorbit-api.md, section 1):

1. API key: GET /auth/me. Returns the user's display name and the key's
   permissions; Margin needs `book_request_access` to file requests.
2. KOReader sync login: GET /koreader/users/auth with x-auth-user/x-auth-key.

How the two are obtained is account.lua's part.
]]

local Errors = require("apps/margin/bookorbit/errors")

local Auth = {}
Auth.__index = Auth

Auth.KEY_PERMISSIONS = { "book_request_access" }

function Auth.new(ctx)
    return setmetatable({ ctx = ctx }, Auth)
end

--- Reachability check without credentials.
function Auth:health()
    local body, err = self.ctx.http:call("GET", "/health", { auth = "none" })
    if not body then return nil, err end
    return body
end

--- Validates the API key. Returns { id, username, name, permissions,
-- missing_permissions, authentication_method, rights } or nil, Error.
-- rights: approve (other people's requests), choose (a copy for one's own).
function Auth:validateKey()
    local body, err = self.ctx.http:call("GET", "/auth/me", { auth = "key" })
    if not body then return nil, err end
    if type(body) ~= "table" or (body.name == nil and body.username == nil) then
        return nil, Errors.new("invalid_response", { message = "auth/me returned no user" })
    end
    local have = {}
    for _, permission in ipairs(body.permissions or {}) do have[permission] = true end
    local missing = {}
    -- A superuser key carries every permission implicitly.
    if not body.isSuperuser then
        for _, permission in ipairs(Auth.KEY_PERMISSIONS) do
            if not have[permission] then table.insert(missing, permission) end
        end
    end
    local may_ask = #missing == 0
    return {
        id = body.id,
        username = body.username,
        name = body.name or body.username,
        permissions = body.permissions or {},
        missing_permissions = missing,
        authentication_method = body.authenticationMethod,
        rights = {
            approve = may_ask and (body.isSuperuser or have.manage_book_requests) or false,
            choose = may_ask and (body.isSuperuser or have.book_request_self_fulfill) or false,
        },
    }
end

--- Validates the KOReader sync login. Returns { username } or nil, Error
-- (auth, sync_disabled, rate_limited with retry_after, ...).
function Auth:validateKoreader()
    local body, err = self.ctx.http:call("GET", "/koreader/users/auth", { auth = "ko" })
    if not body then return nil, err end
    if body.authorized ~= "OK" then
        return nil, Errors.new("invalid_response", { message = "unexpected users/auth answer" })
    end
    return { username = body.username }
end

--- Full setup validation. Never stops at the first failure: the result says
-- what worked and what did not, so the wizard can point at the right field.
-- Returns { ok, key = {...} | nil, key_error, koreader = {...} | nil,
-- koreader_error, server = { version, capabilities, missing } | nil, server_error }.
function Auth:validateAll()
    local result = {}
    -- A BookOrbit plugin file has no key: such an account reads and syncs, but can't request.
    if self.ctx.config:hasKey() then result.key, result.key_error = self:validateKey() end
    result.koreader, result.koreader_error = self:validateKoreader()
    if result.koreader then
        local missing, cap_err = self.ctx.capabilities:missingRequired()
        if missing then
            result.server = {
                version = self.ctx.capabilities.cache and self.ctx.capabilities.cache.server_version,
                missing = missing,
            }
            if #missing > 0 then
                result.server_error = Errors.new("unsupported", {
                    message = "BookOrbit is too old for Margin; missing: " .. table.concat(missing, ", "),
                })
            end
        else
            result.server_error = cap_err
        end
    end
    if result.key and #result.key.missing_permissions > 0 and not result.key_error then
        result.key_error = Errors.new("forbidden", {
            message = "API key lacks permission: " .. table.concat(result.key.missing_permissions, ", "),
        })
    end
    -- auth/me doesn't say whether a key may write. Asking about any book does: BookOrbit wants write access for it.
    if result.key and not result.key_error then
        local answer, err = self.ctx.http:call("POST", "/book-requests/availability",
            { auth = "key", body = { items = { { title = "Potato", mediaKind = "ebook" } } } })
        if not answer and err.code == "API_KEY_READ_ONLY" then result.key_error = err end
    end
    result.ok = result.key_error == nil
        and result.koreader ~= nil and result.koreader_error == nil
        and result.server_error == nil
    return result
end

return Auth
