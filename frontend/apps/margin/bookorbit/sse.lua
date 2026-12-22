--[[--
Minimal line-based Server-Sent Events parser.

LuaSocket has no SSE client, so the metadata search stream
(GET /metadata-fetch/stream) is read through an ordinary streaming HTTP request
whose body chunks are fed here. Follows the WHATWG event-stream rules that
matter for BookOrbit (NestJS @Sse output): `event:`, `data:` (multi-line
joined with "\n"), `id:`, comment lines starting with ":", and LF, CRLF or CR
line endings, with chunk boundaries anywhere (even inside a CRLF).
]]

local Sse = {}
Sse.__index = Sse

--- on_event({ event = "message", data = "...", id = "..." }) is called per
-- dispatched event. Returning false from it stops the parser (and the stream).
function Sse.new(on_event)
    return setmetatable({
        on_event = on_event,
        buffer = "",
        data = nil,
        event = nil,
        id = nil,
        last_id = nil,
        stopped = false,
        pending_cr = false,
    }, Sse)
end

function Sse:dispatch()
    if self.data == nil then
        self.event = nil
        return
    end
    local event = { event = self.event or "message", data = self.data, id = self.last_id }
    self.data, self.event = nil, nil
    if self.on_event(event) == false then self.stopped = true end
end

function Sse:line(line)
    if line == "" then
        self:dispatch()
        return
    end
    if line:sub(1, 1) == ":" then return end
    local field, value = line:match("^([^:]*):?(.*)$")
    if value:sub(1, 1) == " " then value = value:sub(2) end
    if not line:find(":", 1, true) then value = "" end
    if field == "data" then
        self.data = self.data and (self.data .. "\n" .. value) or value
    elseif field == "event" then
        self.event = value
    elseif field == "id" then
        if not value:find("\0", 1, true) then self.last_id = value end
    end
end

--- Feeds a chunk. Returns false once a handler asked to stop.
function Sse:feed(chunk)
    if self.stopped then return false end
    local text = self.buffer .. chunk
    local start = 1
    if self.pending_cr then
        -- A chunk ended in CR: a leading LF here belongs to that line ending.
        if text:sub(1, 1) == "\n" then start = 2 end
        self.pending_cr = false
    end
    while not self.stopped do
        local cr, lf = text:find("\r", start, true), text:find("\n", start, true)
        local stop
        if cr and (not lf or cr < lf) then stop = cr else stop = lf end
        if not stop then break end
        local line = text:sub(start, stop - 1)
        if text:sub(stop, stop) == "\r" then
            if stop == #text then
                self.pending_cr = true
                start = stop + 1
            elseif text:sub(stop + 1, stop + 1) == "\n" then
                start = stop + 2
            else
                start = stop + 1
            end
        else
            start = stop + 1
        end
        self:line(line)
    end
    self.buffer = text:sub(start)
    return not self.stopped
end

--- End of stream: a final event without a trailing blank line is dropped, as
-- the spec requires.
function Sse:finish()
    self.buffer = ""
    self.data, self.event = nil, nil
end

return Sse
