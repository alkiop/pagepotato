--[[--
LuaSocket transport for the BookOrbit HTTP client (see http.lua for the contract).

Works with plain LuaSocket (integration specs) and with KOReader's LuaSocket and
LuaSec (on the device, through koreader_adapter.lua, which plugs socketutil's
timeouts in via the `set_timeout` / `reset_timeout` hooks).

The total timeout is enforced in the body sink against `clock`, so a server that
trickles bytes (an SSE stream that never ends) cannot hold the caller forever;
the block timeout bounds each individual socket read.
]]

local ltn12 = require("ltn12")

local Transport = {}
Transport.__index = Transport

--- opts:
-- http: the socket.http module (default require("socket.http"))
-- clock: function() -> seconds (default socket.gettime)
-- set_timeout(block, total) / reset_timeout(): hooks around each request
-- before(): runs ahead of each request
-- reach(origin): Transport.knock, or nil to skip looking whether the server is there
function Transport.new(opts)
    opts = opts or {}
    local socket = require("socket")
    return setmetatable({
        http = opts.http or require("socket.http"),
        clock = opts.clock or socket.gettime,
        set_timeout = opts.set_timeout,
        reset_timeout = opts.reset_timeout,
        before = opts.before,
        reach = opts.reach,
        reached = {},
    }, Transport)
end

local REACH_AGAIN = 30 -- seconds an answer counts as proof that the server is there

--- Whether anything listens at `origin` ("https://host:port"): true, or nil and why not.
-- Under Android's five seconds for an app that doesn't answer a touch.
function Transport.knock(origin)
    local socket = require("socket")
    local parts = require("socket.url").parse(origin)
    local conn = socket.tcp()
    conn:settimeout(4)
    local ok, why = conn:connect(parts.host, tonumber(parts.port) or (parts.scheme == "https" and 443 or 80))
    conn:close()
    return ok and true, why
end

local function lowerHeaders(headers)
    local result = {}
    for name, value in pairs(headers or {}) do
        result[tostring(name):lower()] = value
    end
    return result
end

function Transport:request(req)
    if self.before then self.before() end
    local origin = req.url:match("^%a+://[^/?#]+")
    -- A server that is off or out of reach: find out fast, without waiting as long as for a slow answer.
    if self.reach and origin and (self.reached[origin] or -math.huge) < self.clock() - REACH_AGAIN then
        local ok, why = self.reach(origin)
        if not ok then return nil, why end
    end
    local timeout = req.timeout or {}
    local block = timeout.block or 10
    local total = timeout.total or 60
    local deadline = total > 0 and (self.clock() + total) or nil

    local chunks = {}
    local timed_out = false
    local sink_err
    local user_sink = req.sink
    local function sink(chunk)
        -- ltn12 signals the end of the body with nil; user sinks only see data.
        if chunk == nil or chunk == "" then return 1 end
        if deadline and self.clock() > deadline then
            timed_out = true
            return nil, "timeout"
        end
        if user_sink then
            local ok, why = user_sink(chunk)
            if not ok then
                sink_err = why or "aborted"
                return nil, sink_err
            end
            return 1
        end
        table.insert(chunks, chunk)
        return 1
    end

    local headers = {}
    for name, value in pairs(req.headers or {}) do headers[name] = value end
    local source
    if req.body then
        source = ltn12.source.string(req.body)
        headers["content-length"] = tostring(#req.body)
    end

    local previous_timeout = self.http.TIMEOUT
    if self.set_timeout then self.set_timeout(block, total) else self.http.TIMEOUT = block end
    local ok, result, status, response_headers = pcall(self.http.request, {
        url = req.url,
        method = req.method or "GET",
        headers = headers,
        source = source,
        sink = sink,
        redirect = false,
    })
    if self.reset_timeout then self.reset_timeout() else self.http.TIMEOUT = previous_timeout end

    if timed_out then return nil, "timeout" end
    if not ok then return nil, tostring(result) end
    if result == nil then
        if sink_err and type(status) == "string" and status == sink_err then
            return nil, "aborted: " .. tostring(sink_err)
        end
        -- LuaSec reports a read that timed out this way (see socketutil.lua).
        if status == "wantread" or status == "wantwrite" then return nil, "timeout" end
        return nil, tostring(status or "network error")
    end
    if type(status) ~= "number" then
        return nil, tostring(status or "network error")
    end
    if origin then self.reached[origin] = self.clock() end
    return {
        status = status,
        headers = lowerHeaders(response_headers),
        body = (not user_sink) and table.concat(chunks) or nil,
    }
end

return Transport
