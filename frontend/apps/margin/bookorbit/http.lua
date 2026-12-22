--[[--
HTTP client for the BookOrbit service.

Sits on an injected transport (see transport_luasocket.lua for the real one and
tools/margin/spec/helpers/fake_transport.lua for the test one). The transport
contract is small:

    transport:request{
        method = "GET", url = "https://...", headers = { ... },
        body = "string or nil",
        sink = function(chunk) return true end,  -- optional, streams the body
        timeout = { block = seconds, total = seconds },
    }
    -> { status = 200, headers = { ["lower-case"] = "value" }, body = "..." }
    -> nil, "error message" (or "timeout")

With a sink the body is streamed and `body` is not returned; a sink that returns
nil, err stops the transfer.

This module adds the base URL, the BookOrbit auth schemes, JSON, redirect
handling (same host only, like the official plugin) and typed errors.
]]

local Errors = require("apps/margin/bookorbit/errors")
local Url = require("apps/margin/bookorbit/url")

local MAX_REDIRECTS = 5
-- The server's body limit is 1 MiB; stay under it like the official plugin.
local MAX_BODY_BYTES = 900 * 1024

local Http = {}
Http.__index = Http

Http.TIMEOUT = {
    default = { block = 10, total = 30 },
    file = { block = 15, total = 600 },
}

--- opts: transport, json, credentials = function() -> {server_url, api_key,
-- ko_user, ko_key}, logger (optional, needs :dbg).
function Http.new(opts)
    assert(opts.transport, "http needs a transport")
    assert(opts.json, "http needs a json codec")
    assert(type(opts.credentials) == "function", "http needs a credentials function")
    return setmetatable({
        transport = opts.transport,
        json = opts.json,
        credentials = opts.credentials,
        logger = opts.logger,
        user_agent = opts.user_agent,
    }, Http)
end

local function isRedirect(status)
    return status == 301 or status == 302 or status == 303 or status == 307 or status == 308
end

function Http:dbg(...)
    if self.logger and self.logger.dbg then self.logger.dbg("Margin/BookOrbit:", ...) end
end

--- Builds the headers for one auth scheme. Returns nil, Error when the
-- credential is missing. Never logs the values.
function Http:authHeaders(auth, creds, token)
    local headers = {}
    if auth == "session" then
        assert(token, "session requests need a token")
        headers["authorization"] = "Bearer " .. token
    elseif auth == "key" then
        if not creds.api_key or creds.api_key == "" then
            return nil, Errors.new("not_configured", { message = "API key missing" })
        end
        -- Exactly one credential per request: a second one makes the server answer 401.
        headers["authorization"] = "Bearer " .. creds.api_key
    elseif auth == "ko" then
        if not creds.ko_user or creds.ko_user == "" or not creds.ko_key or creds.ko_key == "" then
            return nil, Errors.new("not_configured", { message = "KOReader sync login missing" })
        end
        headers["x-auth-user"] = creds.ko_user
        headers["x-auth-key"] = creds.ko_key
    end
    return headers
end

--- Performs one request.
-- opts: method, path (relative to /api/v1), query, body (table, sent as JSON),
-- auth ("key" | "ko" | "none" | "session" with token), headers, sink, timeout, raw (keep the body as
-- a string), accept_status (extra non-2xx statuses treated as success, e.g. {304}).
-- Returns { status, headers, body } or nil, Error.
function Http:request(opts)
    local creds = self.credentials() or {}
    if not creds.server_url then
        return nil, Errors.new("not_configured", { message = "server address missing" })
    end
    local method = opts.method or "GET"
    local auth = opts.auth or "ko"

    local headers, auth_err = self:authHeaders(auth, creds, opts.token)
    if not headers then return nil, auth_err end
    headers["accept"] = opts.accept or "application/json"
    if self.user_agent then headers["user-agent"] = self.user_agent end
    for name, value in pairs(opts.headers or {}) do headers[name:lower()] = value end

    local body
    if opts.body ~= nil then
        local encoded, encode_err = self.json:encode(opts.body)
        if not encoded then
            return nil, Errors.new("invalid_input", { message = "cannot encode body: " .. tostring(encode_err) })
        end
        if #encoded > MAX_BODY_BYTES then
            return nil, Errors.new("invalid_input", { message = "body too large" })
        end
        body = encoded
        headers["content-type"] = "application/json"
        headers["content-length"] = tostring(#encoded)
    end

    local initial_url = creds.server_url .. Url.query(opts.path, opts.query)
    local url = initial_url
    for redirects = 0, MAX_REDIRECTS do
        local response, transport_err = self.transport:request({
            method = method,
            url = url,
            headers = headers,
            body = body,
            sink = opts.sink,
            timeout = opts.timeout or Http.TIMEOUT.default,
        })
        if not response then
            local message = tostring(transport_err or "network error")
            self:dbg("transport error on", method, opts.path, message)
            if message:lower():find("timeout", 1, true) then
                return nil, Errors.new("timeout", { message = message })
            end
            return nil, Errors.new("network", { message = message })
        end

        local status = tonumber(response.status)
        if not status then
            return nil, Errors.new("network", { message = "no HTTP status" })
        end
        if isRedirect(status) and body == nil and (method == "GET" or method == "HEAD") then
            if redirects >= MAX_REDIRECTS then
                return nil, Errors.new("too_many_redirects")
            end
            local location = response.headers and response.headers["location"]
            local next_url = Url.safeRedirect(initial_url, url, location)
            if not next_url then return nil, Errors.new("unsafe_redirect") end
            url = next_url
        else
            return self:finish(status, response, opts, auth)
        end
    end
    return nil, Errors.new("too_many_redirects")
end

function Http:finish(status, response, opts, auth)
    local accepted = status >= 200 and status < 300
    for _, extra in ipairs(opts.accept_status or {}) do
        if status == extra then accepted = true end
    end
    local raw = response.body
    if not accepted then
        local decoded = raw and raw ~= "" and self.json:decode(raw) or nil
        return nil, Errors.fromHttp(status, decoded, response.headers, auth)
    end
    if opts.sink or opts.raw then
        return { status = status, headers = response.headers or {}, body = raw }
    end
    if raw == nil or raw == "" or raw == "null" then
        return { status = status, headers = response.headers or {}, body = {} }
    end
    local decoded, decode_err = self.json:decode(raw)
    if decoded == nil then
        return nil, Errors.new("invalid_response", { status = status, message = tostring(decode_err) })
    end
    return { status = status, headers = response.headers or {}, body = decoded }
end

--- Shorthand returning only the decoded body.
function Http:call(method, path, opts)
    opts = opts or {}
    opts.method = method
    opts.path = path
    local response, err = self:request(opts)
    if not response then return nil, err end
    return response.body, nil, response
end

return Http
