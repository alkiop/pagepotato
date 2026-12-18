--[[--
Server capability detection (GET /koreader/plugin/version).

Same rules as the official plugin's bookorbit_capabilities.lua (AGPL-3.0,
(c) BookOrbit contributors): the list is cached per server and login, a
definitive 4xx answer counts as "no capabilities", and transient failures
(timeouts, 5xx) leave the answer unknown so one bad moment never parks Margin
on a fallback path for the whole session.
]]

local Errors = require("apps/margin/bookorbit/errors")

local Capabilities = {}
Capabilities.__index = Capabilities

-- Capabilities Margin's own code paths rely on. A server without them is too old
-- (they are all present in BookOrbit 3.13): sync refuses with an "Update
-- BookOrbit" error instead of half working.
Capabilities.REQUIRED = {
    "catalogBulkManifest",
    "readAloudDeliveryVariants",
    "annotationPendingBooks",
    "sidecarState",
}

function Capabilities.new(ctx)
    return setmetatable({ ctx = ctx, cache = nil }, Capabilities)
end

local function cacheKey(ctx)
    local creds = ctx.config:credentials()
    return tostring(creds.server_url) .. "|" .. tostring(creds.ko_user)
end

function Capabilities:reset()
    self.cache = nil
end

--- Fetches the version info. Returns { serverVersion, pluginVersion,
-- capabilities = { name = true } } or nil, Error.
function Capabilities:fetch()
    local device = self.ctx.config:device()
    local headers = {}
    if device.id and #device.id <= 100 and device.id:match("^[A-Za-z0-9-]+$") then
        headers["x-bookorbit-device-id"] = device.id
        headers["x-bookorbit-plugin-version"] = device.plugin_version
    end
    local body, err = self.ctx.http:call("GET", "/koreader/plugin/version", { auth = "ko", headers = headers })
    if not body then
        if not err.transient and not Errors.isAuth(err) and err.status and err.status < 500 then
            self:remember({})
        end
        return nil, err
    end
    return self:remember(body)
end

function Capabilities:remember(body)
    local names = {}
    for _, name in ipairs(body.capabilities or {}) do
        if type(name) == "string" then names[name] = true end
    end
    self.cache = {
        key = cacheKey(self.ctx),
        names = names,
        server_version = body.serverVersion,
    }
    local stored = self.ctx.store:ns("capabilities")
    stored.server_version = body.serverVersion
    stored.list = body.capabilities or {}
    self.ctx.store:markDirty()
    return { serverVersion = body.serverVersion, pluginVersion = body.pluginVersion, capabilities = names }
end

--- true when advertised, false when the server answered without it, nil when unknown.
function Capabilities:supports(feature)
    if not self.cache or self.cache.key ~= cacheKey(self.ctx) then
        local info = self:fetch()
        if not info then
            if self.cache and self.cache.key == cacheKey(self.ctx) then
                return self.cache.names[feature] == true
            end
            return nil
        end
    end
    return self.cache.names[feature] == true
end

--- Records a confirmed "unsupported" seen on a feature's own route (a 404).
function Capabilities:markUnsupported(feature)
    if self.cache and self.cache.key == cacheKey(self.ctx) then
        self.cache.names[feature] = nil
    end
end

--- Returns the list of REQUIRED capabilities the server lacks (empty when fine),
-- or nil, Error when the answer is unknown.
function Capabilities:missingRequired()
    if not self.cache or self.cache.key ~= cacheKey(self.ctx) then
        local info, err = self:fetch()
        if not info then return nil, err end
    end
    local missing = {}
    for _, name in ipairs(Capabilities.REQUIRED) do
        if not self.cache.names[name] then table.insert(missing, name) end
    end
    return missing
end

return Capabilities
