--[[--
Server address, credentials and device identity for the BookOrbit service.

- The normalised server address lives in the non-secret store (it is local
  configuration, never committed anywhere).
- Credentials live in the secret store (secrets.lua): the API key, the
  KOReader sync username and md5(password).
- The device identity (a stable random deviceId, the device model and the
  pluginVersion string Margin reports) is generated once and kept in the store.
]]

local Errors = require("apps/margin/bookorbit/errors")
local Secrets = require("apps/margin/bookorbit/secrets")
local Url = require("apps/margin/bookorbit/url")

local Config = {}
Config.__index = Config

-- Reported to the server as `pluginVersion` (max 20 chars). Not semver on
-- purpose: it must never look like an official plugin release. See
-- docs/bookorbit-api.md section 2 for what the server does with it.
Config.CLIENT_VERSION = "margin-0.1"

local DEVICE_ID_PATTERN = "^[A-Za-z0-9_-]+$"

--- ctx: store, secrets, md5 (one-shot md5(string) -> hex), rng (function(n) -> 1..n), device_model.
function Config.new(ctx)
    local self = setmetatable({ ctx = ctx }, Config)
    self:ensureDevice()
    return self
end

local function randomHex(rng, length)
    local digits = "0123456789abcdef"
    local out = {}
    for i = 1, length do
        local index = rng(16)
        out[i] = digits:sub(index, index)
    end
    return table.concat(out)
end

function Config:ensureDevice()
    local device = self.ctx.store:ns("device")
    local changed = false
    if type(device.id) ~= "string" or #device.id > 100 or not device.id:match(DEVICE_ID_PATTERN) then
        device.id = "margin-" .. randomHex(self.ctx.rng, 24)
        changed = true
    end
    local model = tostring(self.ctx.device_model or "Boox"):sub(1, 100)
    if device.model ~= model then
        device.model = model
        changed = true
    end
    if changed then
        self.ctx.store:markDirty()
        self.ctx.store:save()
    end
end

function Config:device()
    local device = self.ctx.store:ns("device")
    return { id = device.id, model = device.model, plugin_version = Config.CLIENT_VERSION }
end

--- Sets the server address. Returns the normalised URL or nil, Error.
function Config:setServerUrl(input)
    local url = Url.normalizeServerUrl(input)
    if not url then
        return nil, Errors.new("invalid_input", { message = "not a valid http(s) server address" })
    end
    local config = self.ctx.store:ns("config")
    if config.server_url ~= url then
        config.server_url = url
        self.ctx.store:markDirty()
        self.ctx.store:save()
    end
    return url
end

function Config:serverUrl()
    return self.ctx.store:ns("config").server_url
end

--- Stores credentials. Any field left nil is left unchanged.
-- creds: api_key, ko_username, ko_password (plaintext, hashed here and dropped)
-- or ko_userkey (already md5 hex).
function Config:setCredentials(creds)
    local secrets = self.ctx.secrets
    if creds.api_key ~= nil then
        local key = tostring(creds.api_key):gsub("^%s+", ""):gsub("%s+$", "")
        if key == "" then
            return nil, Errors.new("invalid_input", { message = "API key is empty" })
        end
        secrets:set("api_key", key)
    end
    if creds.ko_username ~= nil then
        local user = tostring(creds.ko_username):gsub("^%s+", ""):gsub("%s+$", "")
        if user == "" then
            return nil, Errors.new("invalid_input", { message = "KOReader username is empty" })
        end
        secrets:set("ko_user", user)
    end
    if creds.ko_password ~= nil then
        if creds.ko_password == "" then
            return nil, Errors.new("invalid_input", { message = "KOReader password is empty" })
        end
        secrets:set("ko_key", self.ctx.md5(creds.ko_password))
    elseif creds.ko_userkey ~= nil then
        local key = tostring(creds.ko_userkey):lower()
        if not key:match("^%x+$") or #key ~= 32 then
            return nil, Errors.new("invalid_input", { message = "KOReader key must be 32 hex characters" })
        end
        secrets:set("ko_key", key)
    end
    return true
end

function Config:signOut()
    for name in pairs(Secrets.NAMES) do
        self.ctx.secrets:delete(name)
    end
end

--- What the HTTP client needs for one request. Read fresh every time so a
-- sign-out takes effect immediately.
function Config:credentials()
    local secrets = self.ctx.secrets
    return {
        server_url = self:serverUrl(),
        api_key = secrets:get("api_key"),
        ko_user = secrets:get("ko_user"),
        ko_key = secrets:get("ko_key"),
    }
end

function Config:hasKey()
    local value = self.ctx.secrets:get("api_key")
    return value ~= nil and value ~= ""
end

function Config:hasKoreaderLogin()
    local user, key = self.ctx.secrets:get("ko_user"), self.ctx.secrets:get("ko_key")
    return user ~= nil and user ~= "" and key ~= nil and key ~= ""
end

--- Adds the PluginDeviceDto fields every /koreader/plugin POST body carries.
function Config:withDevice(body)
    local device = self:device()
    body.deviceId = device.id
    body.deviceModel = device.model
    body.pluginVersion = device.plugin_version
    -- KOReader datetimes are device-local with no timezone; the server needs our
    -- clock to mint datetimes that are not in our future.
    body.deviceTime = self.ctx.clock.date("%Y-%m-%d %H:%M:%S")
    return body
end

return Config
