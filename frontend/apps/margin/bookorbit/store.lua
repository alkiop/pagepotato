--[[--
Persistent, non-secret state for the BookOrbit service.

One JSON document split into namespaces (config, device, books, library,
outbox, requests, ...). Written atomically through fs.lua. Secrets never go
here: they live in the secret store (secrets.lua).

Without a path the store is memory-only, which is what most unit specs use.
]]

local Store = {}
Store.__index = Store

--- opts: fs, json, path (optional; memory-only when nil), logger (optional).
function Store.new(opts)
    opts = opts or {}
    local self = setmetatable({
        fs = opts.fs,
        json = opts.json,
        path = opts.path,
        logger = opts.logger,
        data = {},
        dirty = false,
    }, Store)
    self:load()
    return self
end

function Store:load()
    if not self.path or not self.fs then return end
    local text = self.fs:read(self.path)
    if not text or text == "" then return end
    local decoded = self.json:decode(text)
    if type(decoded) == "table" then
        self.data = decoded
    elseif self.logger and self.logger.warn then
        self.logger.warn("Margin/BookOrbit: state file unreadable, starting fresh")
    end
end

--- Returns the namespace table, creating it. Callers mutate it, then save().
function Store:ns(name)
    local value = self.data[name]
    if type(value) ~= "table" then
        value = {}
        self.data[name] = value
    end
    return value
end

function Store:replace(name, value)
    self.data[name] = value
    self.dirty = true
end

function Store:markDirty()
    self.dirty = true
end

function Store:save()
    self.dirty = false
    if not self.path or not self.fs then return true end
    local encoded, err = self.json:encode(self.data)
    if not encoded then return nil, err end
    return self.fs:writeAtomic(self.path, encoded)
end

return Store
