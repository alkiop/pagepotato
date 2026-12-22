-- In-memory transport for the Margin BookOrbit specs.
--
--     local fake = FakeTransport.new()
--     fake:on("GET", "/api/v1/auth/me", function(req) return { status = 200, body = { name = "Ann" } } end)
--
-- Paths are Lua patterns matched against the URL path (query stripped);
-- captures are passed to the handler after the request. A handler returns
-- { status, headers, body } where body is a table (encoded as JSON), a string,
-- or nil. Every request is recorded in fake.requests with the parsed query.

local Json = require("apps/margin/bookorbit/json")

local FakeTransport = {}
FakeTransport.__index = FakeTransport

local function parseQuery(query)
    local params = {}
    for pair in (query or ""):gmatch("[^&]+") do
        local key, value = pair:match("^([^=]*)=?(.*)$")
        local function decode(text)
            return (text:gsub("+", " "):gsub("%%(%x%x)", function(hex) return string.char(tonumber(hex, 16)) end))
        end
        key, value = decode(key), decode(value)
        if params[key] == nil then
            params[key] = value
        elseif type(params[key]) == "table" then
            table.insert(params[key], value)
        else
            params[key] = { params[key], value }
        end
    end
    return params
end

function FakeTransport.new()
    return setmetatable({ routes = {}, requests = {}, json = Json.cjson() }, FakeTransport)
end

function FakeTransport:on(method, pattern, handler)
    table.insert(self.routes, { method = method, pattern = "^" .. pattern .. "$", handler = handler })
    return self
end

--- Replaces every route for method + pattern.
function FakeTransport:replace(method, pattern, handler)
    local kept = {}
    for _, route in ipairs(self.routes) do
        if not (route.method == method and route.pattern == "^" .. pattern .. "$") then table.insert(kept, route) end
    end
    self.routes = kept
    return self:on(method, pattern, handler)
end

--- Makes every request fail at the transport level (offline).
function FakeTransport:setOffline(offline)
    self.offline = offline
end

function FakeTransport:last(method, pattern)
    for index = #self.requests, 1, -1 do
        local req = self.requests[index]
        if (not method or req.method == method) and (not pattern or req.path:match("^" .. pattern .. "$")) then
            return req
        end
    end
end

function FakeTransport:count(method, pattern)
    local count = 0
    for _, req in ipairs(self.requests) do
        if (not method or req.method == method) and (not pattern or req.path:match("^" .. pattern .. "$")) then
            count = count + 1
        end
    end
    return count
end

function FakeTransport:request(req)
    local path, query = req.url:match("^https?://[^/]+([^?]*)%??(.*)$")
    local record = {
        method = req.method,
        url = req.url,
        path = path,
        query = parseQuery(query),
        headers = req.headers or {},
        raw_body = req.body,
        body = req.body and self.json:decode(req.body) or nil,
    }
    table.insert(self.requests, record)
    if self.offline then return nil, "connection refused" end

    for _, route in ipairs(self.routes) do
        if route.method == req.method then
            local captures = { path:match(route.pattern) }
            if #captures > 0 then
                if captures[1] == path and not route.pattern:find("%(") then captures = {} end
                local response = route.handler(record, table.unpack and table.unpack(captures) or unpack(captures))
                if response == nil then return nil, "connection reset" end
                if response.transport_error then return nil, response.transport_error end
                local body = response.body
                if type(body) == "table" then body = self.json:encode(body) end
                local headers = {}
                for name, value in pairs(response.headers or {}) do headers[name:lower()] = value end
                if req.sink then
                    local chunks = response.chunks or (body and { body } or {})
                    for _, chunk in ipairs(chunks) do
                        local ok, err = req.sink(chunk)
                        if not ok then return nil, "aborted: " .. tostring(err) end
                    end
                    if response.cut then return nil, response.cut end
                    return { status = response.status or 200, headers = headers }
                end
                return { status = response.status or 200, headers = headers, body = body }
            end
        end
    end
    return { status = 404, headers = {}, body = self.json:encode({ message = "no fake route for " .. req.method .. " " .. path }) }
end

return FakeTransport
