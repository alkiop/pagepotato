--[[--
Offline outbox: changes made without a connection are queued and replayed.

CLAUDE.md section 8: everything works on downloaded books, changes queue
locally and replay on reconnect. Each operation has a coalescing key
(progress:<hash>, request:<provider>:<id>, ...): queuing a newer change for the
same key replaces the older one, so the outbox holds only the latest intent per
book and the replay is idempotent. Handlers decide what "already done" means
(progress: the server holds something newer; requests: the request exists).

Failures are retried with exponential backoff and, after max_attempts, parked
as blocked: automatic drains skip blocked entries so they cannot hold up newer
ones, a manual sync retries everything. A non-transient error (a 4xx other
than 429) blocks an entry at once. An auth error stops the drain: nothing else
can succeed until the user signs in again.

Design follows the official plugin's bookorbit_lifecycle_outbox.lua (AGPL-3.0,
(c) BookOrbit contributors), simplified: entries live in the service's JSON
store instead of one file per generation.
]]

local Errors = require("apps/margin/bookorbit/errors")

local Outbox = {}
Outbox.__index = Outbox

Outbox.MAX_ATTEMPTS = 5
Outbox.RETRY_BASE_DELAY = 60
Outbox.RETRY_MAX_DELAY = 3600
Outbox.MAX_ENTRIES = 1000

function Outbox.new(ctx)
    return setmetatable({ ctx = ctx, handlers = {} }, Outbox)
end

function Outbox:entries()
    local state = self.ctx.store:ns("outbox")
    if type(state.entries) ~= "table" then state.entries = {} end
    if type(state.seq) ~= "number" then state.seq = 0 end
    return state.entries, state
end

--- Registers the replay function for a kind: handler(payload) -> true |
-- "dropped" | nil, Error.
function Outbox:register(kind, handler)
    self.handlers[kind] = handler
end

local function findIndex(entries, key)
    for index, entry in ipairs(entries) do
        if entry.key == key then return index end
    end
end

--- Queues an operation, replacing any queued one with the same key.
-- For progress, a queued item with a newer timestamp is kept (last write wins).
function Outbox:enqueue(kind, key, payload)
    local entries, state = self:entries()
    local index = findIndex(entries, key)
    if index then
        local existing = entries[index]
        if kind == "progress" and type(existing.payload) == "table" and type(payload) == "table"
                and (existing.payload.timestamp or 0) > (payload.timestamp or 0) then
            return existing
        end
        table.remove(entries, index)
    end
    if #entries >= Outbox.MAX_ENTRIES then
        -- Drop the oldest blocked entry first, else the oldest one.
        local victim = 1
        for i, entry in ipairs(entries) do
            if entry.blocked then victim = i break end
        end
        table.remove(entries, victim)
    end
    state.seq = state.seq + 1
    local entry = {
        id = state.seq,
        kind = kind,
        key = key,
        payload = payload,
        created_at = self.ctx.clock.now(),
        attempts = 0,
        next_at = 0,
    }
    table.insert(entries, entry)
    self.ctx.store:markDirty()
    self.ctx.store:save()
    return entry
end

function Outbox:remove(key)
    local entries = self:entries()
    local index = findIndex(entries, key)
    if index then
        table.remove(entries, index)
        self.ctx.store:markDirty()
        self.ctx.store:save()
        return true
    end
    return false
end

function Outbox:get(key)
    local entries = self:entries()
    local index = findIndex(entries, key)
    return index and entries[index] or nil
end

function Outbox:count()
    local entries = self:entries()
    local blocked = 0
    for _, entry in ipairs(entries) do
        if entry.blocked then blocked = blocked + 1 end
    end
    return #entries, blocked
end

function Outbox:retryDelay(attempts)
    local delay = Outbox.RETRY_BASE_DELAY * (2 ^ math.max(0, attempts - 1))
    return math.min(delay, Outbox.RETRY_MAX_DELAY)
end

--- Replays queued operations in order.
-- opts.manual: retry blocked entries and ignore backoff.
-- Returns { sent, dropped, failed, blocked, remaining, stopped_by = Error|nil }.
function Outbox:drain(opts)
    opts = opts or {}
    local now = self.ctx.clock.now()
    local entries = self:entries()
    local report = { sent = 0, dropped = 0, failed = 0, blocked = 0 }
    local snapshot = {}
    for _, entry in ipairs(entries) do table.insert(snapshot, entry) end

    for _, entry in ipairs(snapshot) do
        local eligible = opts.manual or (not entry.blocked and (entry.next_at or 0) <= now)
        local handler = self.handlers[entry.kind]
        if eligible and handler then
            local ok, outcome, err = pcall(handler, entry.payload)
            if not ok then
                err = Errors.new("invalid_response", { message = tostring(outcome) })
                outcome = nil
            end
            if outcome == true or outcome == "dropped" then
                self:remove(entry.key)
                if outcome == true then report.sent = report.sent + 1 else report.dropped = report.dropped + 1 end
            else
                err = err or Errors.new("invalid_response", { message = "handler returned nothing" })
                entry.attempts = (entry.attempts or 0) + 1
                entry.last_error = tostring(err)
                entry.last_attempt_at = now
                if Errors.isAuth(err) then
                    entry.next_at = now + self:retryDelay(entry.attempts)
                    self.ctx.store:markDirty()
                    self.ctx.store:save()
                    report.failed = report.failed + 1
                    report.stopped_by = err
                    break
                end
                if not err.transient or entry.attempts >= Outbox.MAX_ATTEMPTS then
                    entry.blocked = true
                    report.blocked = report.blocked + 1
                else
                    local delay = self:retryDelay(entry.attempts)
                    if err.kind == "rate_limited" and err.retry_after then delay = math.max(delay, err.retry_after) end
                    entry.next_at = now + delay
                    report.failed = report.failed + 1
                end
                self.ctx.store:markDirty()
                self.ctx.store:save()
            end
        end
    end
    report.remaining = #self:entries()
    return report
end

return Outbox
