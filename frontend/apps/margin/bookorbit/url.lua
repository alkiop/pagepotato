--[[--
URL helpers for the BookOrbit service: server address normalisation, query
strings and redirect safety.

The normalisation and redirect rules follow the official BookOrbit KOReader
plugin (bookorbit_api.lua, AGPL-3.0, (c) BookOrbit contributors) so a server
address that works there works here.
]]

local Url = {}

local function trim(value)
    return (value:gsub("^%s+", ""):gsub("%s+$", ""))
end

function Url.encode(value)
    return (tostring(value):gsub("[^A-Za-z0-9%-%._~]", function(char)
        return string.format("%%%02X", char:byte())
    end))
end

function Url.parse(value)
    local scheme, authority = tostring(value or ""):match("^(https?)://([^/%?#]+)")
    if not scheme or not authority or authority:find("@", 1, true) then return nil end
    local host, port
    if authority:sub(1, 1) == "[" then
        host, port = authority:match("^(%b[]):?(%d*)$")
    else
        host, port = authority:match("^([^:]+):?(%d*)$")
    end
    if not host or host == "" then return nil end
    port = port ~= "" and tonumber(port) or (scheme == "https" and 443 or 80)
    if not port then return nil end
    return { scheme = scheme, authority = authority, host = host:lower(), port = port }
end

--- "https://books.example.com/" -> "https://books.example.com/api/v1".
-- Also accepts addresses ending in /api/v1 or /api/v1/koreader.
-- Returns nil for anything that is not a plain http(s) address.
function Url.normalizeServerUrl(input)
    if type(input) ~= "string" then return nil end
    local url = trim(input)
    if url == "" or url:find("[%s%c%?#]") then return nil end
    local parsed = Url.parse(url)
    if not parsed or parsed.port < 1 or parsed.port > 65535 then return nil end
    url = url:gsub("/+$", "")
    url = url:gsub("/api/v1/koreader$", "/api/v1")
    if not url:match("/api/v1$") then
        url = url .. "/api/v1"
    end
    return url
end

--- Builds "path?a=1&b=2" with keys sorted, so requests are deterministic.
-- Array values become repeated keys; nil and "" values are left out.
function Url.query(path, params)
    if not params then return path end
    local keys = {}
    for key, value in pairs(params) do
        if value ~= nil and value ~= "" then table.insert(keys, key) end
    end
    if #keys == 0 then return path end
    table.sort(keys)
    local parts = {}
    for _, key in ipairs(keys) do
        local value = params[key]
        if type(value) == "table" then
            for _, item in ipairs(value) do
                table.insert(parts, Url.encode(key) .. "=" .. Url.encode(item))
            end
        else
            if type(value) == "boolean" then value = value and "true" or "false" end
            table.insert(parts, Url.encode(key) .. "=" .. Url.encode(value))
        end
    end
    if #parts == 0 then return path end
    return path .. (path:find("?", 1, true) and "&" or "?") .. table.concat(parts, "&")
end

local function absoluteUrl(base, location)
    if location:match("^https?://") then return location end
    local parsed = Url.parse(base)
    if not parsed then return nil end
    if location:sub(1, 2) == "//" then return parsed.scheme .. ":" .. location end
    local origin = parsed.scheme .. "://" .. parsed.authority
    if location:sub(1, 1) == "/" then return origin .. location end
    if location:sub(1, 1) == "?" then return (base:gsub("[?#].*$", "")) .. location end
    local directory = base:gsub("[?#].*$", ""):match("^(.*)/") or origin
    return directory .. "/" .. location
end

--- Resolves a redirect, or returns nil when following it would leak the
-- credentials: only the same host is allowed, and only an http -> https upgrade
-- may change the scheme or port.
function Url.safeRedirect(initial_url, current_url, location)
    if type(location) ~= "string" or location == "" then return nil end
    local resolved = absoluteUrl(current_url, (location:gsub("%s", "")))
    local initial, current, target = Url.parse(initial_url), Url.parse(current_url), Url.parse(resolved)
    if not initial or not current or not target or target.host ~= initial.host then return nil end
    if target.scheme == current.scheme and target.port == current.port then return resolved end
    if current.scheme == "http" and target.scheme == "https" then return resolved end
    return nil
end

return Url
