--[[--
Reading progress sync (kosync-compatible routes plus the plugin bulk push).

- GET  /koreader/syncs/progress/:hash   one book's server position
- PUT  /koreader/syncs/progress         push one book
- POST /koreader/plugin/progress        push up to 100 books at once

The comparison rules (same place, own device, reset, newer) are ported from the
official plugin's bookorbit_progress_sync.lua (AGPL-3.0, (c) BookOrbit
contributors). This module returns decisions as data; the reader overlay (M3)
turns `prompt` into the "Jump to the newer position?" dialog.

Offline: a failed push is queued in the outbox (key progress:<hash>), newest
position wins locally, and on replay BookOrbit is the source of truth: if the
server already holds a newer position from another device, the queued one is
dropped and reported as a conflict (CLAUDE.md section 8).
]]

local Progress = {}
Progress.__index = Progress

Progress.BULK_LIMIT = 100

function Progress.new(ctx)
    return setmetatable({ ctx = ctx }, Progress)
end

local function round4(value)
    if type(value) ~= "number" then return value end
    return math.floor(value * 10000 + 0.5) / 10000
end

--- A reset made on the web is served as a web position at the start of the book.
function Progress.isReset(remote)
    return remote.device == "web" and remote.device_id == "bookorbit-web" and remote.percentage == 0
        and (remote.progress == "1" or remote.progress == "/body/DocFragment[1]/body")
end

--- Fetches the server position. Returns a table with `has_remote = false` when
-- the server knows nothing, else { has_remote = true, percentage, progress,
-- device, device_id, device_name, timestamp }; or nil, Error.
function Progress:fetch(hash)
    local body, err = self.ctx.http:call("GET", "/koreader/syncs/progress/" .. tostring(hash), { auth = "ko" })
    if not body then
        if err.kind == "not_found" then return { has_remote = false } end
        return nil, err
    end
    if type(body.percentage) ~= "number" then return { has_remote = false } end
    return {
        has_remote = true,
        percentage = round4(body.percentage),
        progress = body.progress,
        device = body.device,
        device_id = body.device_id,
        device_name = body.device_name,
        timestamp = tonumber(body.timestamp),
    }
end

--- Pure comparison of a server position against the local one.
-- local_state: percentage (0..1), progress (xpointer/page string),
-- last_change (unix time of the last local page turn, 0 when none),
-- compared_since_open (bool: this book's position was already reconciled since it
-- was opened), page_count (optional, for percentage-only positions).
-- Returns { action = "none" | "prompt", reason, newer = bool, reset = bool, remote }.
function Progress:compare(remote, local_state)
    local device = self.ctx.config:device()
    if not remote or not remote.has_remote then
        return { action = "none", reason = "no_remote" }
    end
    local local_pct = round4(local_state.percentage or 0)
    local last_change = local_state.last_change or 0

    if remote.device_id == device.id and last_change > 0 then
        return { action = "none", reason = "own_device", remote = remote }
    end
    -- Same place: equal percentage or position, or within one page when the
    -- server only has a percentage (a different copy, a web or audio position).
    if local_pct == remote.percentage or (remote.progress ~= nil and remote.progress == local_state.progress) then
        return { action = "none", reason = "same_place", remote = remote }
    end
    if (remote.progress == nil or remote.progress == "") and type(local_state.page_count) == "number"
            and local_state.page_count > 0 then
        if math.abs(remote.percentage - local_pct) <= 1 / local_state.page_count + 0.0001 then
            return { action = "none", reason = "same_place", remote = remote }
        end
    end

    local reset = Progress.isReset(remote)
    local newer
    if remote.timestamp ~= nil and (last_change > 0 or reset) then
        newer = remote.timestamp > last_change
            or (remote.percentage > local_pct and not local_state.compared_since_open)
    else
        newer = remote.percentage > local_pct
    end
    -- A reset is authoritative: BookOrbit wins conflicts (CLAUDE.md section 8).
    return { action = "prompt", reason = reset and "reset" or (newer and "remote_newer" or "remote_behind"),
        newer = newer or reset, reset = reset, remote = remote }
end

--- Fetch + compare in one call, for "on book open".
function Progress:check(hash, local_state)
    local remote, err = self:fetch(hash)
    if not remote then return nil, err end
    return self:compare(remote, local_state)
end

--- Pushes one position now. Returns the server answer or nil, Error.
function Progress:push(hash, percentage, progress, timestamp)
    local device = self.ctx.config:device()
    return self.ctx.http:call("PUT", "/koreader/syncs/progress", {
        auth = "ko",
        body = {
            document = hash,
            percentage = round4(percentage),
            progress = progress,
            device = device.model,
            device_id = device.id,
            timestamp = timestamp or self.ctx.clock.now(),
        },
    })
end

--- Remembers the newest position sent, so a sweep does not resend it.
function Progress:markPushed(hash, timestamp)
    local book = self.ctx.sync:bookState(hash)
    book.progressPushedAt = math.max(book.progressPushedAt or 0, timestamp)
    self.ctx.store:markDirty()
end

--- Pushes now, or queues for later when the push fails transiently.
-- Returns { sent = true } | { queued = true, error = Error } | nil, Error.
function Progress:pushOrQueue(hash, percentage, progress, timestamp)
    timestamp = timestamp or self.ctx.clock.now()
    local item = { hash = hash, percentage = percentage, progress = progress, timestamp = timestamp }
    local online = not self.ctx.network or not self.ctx.network.isOnline or self.ctx.network.isOnline()
    if online then
        local body, err = self:push(hash, percentage, progress, timestamp)
        if body then
            self:markPushed(hash, timestamp)
            local queued = self.ctx.outbox:get("progress:" .. hash)
            if queued and (queued.payload.timestamp or 0) <= timestamp then
                self.ctx.outbox:remove(queued.key)
            end
            return { sent = true }
        end
        if not err.transient then return nil, err end
        self.ctx.outbox:enqueue("progress", "progress:" .. hash, item)
        return { queued = true, error = err }
    end
    self.ctx.outbox:enqueue("progress", "progress:" .. hash, item)
    return { queued = true }
end

--- Bulk push. items: { hash, percentage, progress?, timestamp? }.
-- Returns { accepted = { hash = true }, unmatched = { hash, ... } } or nil, Error.
function Progress:pushBulk(items)
    local accepted, unmatched = {}, {}
    for start = 1, #items, Progress.BULK_LIMIT do
        local batch = {}
        for index = start, math.min(#items, start + Progress.BULK_LIMIT - 1) do
            local item = items[index]
            table.insert(batch, {
                hash = item.hash,
                percentage = round4(item.percentage),
                progress = item.progress,
                timestamp = item.timestamp,
            })
        end
        local body, err = self.ctx.http:call("POST", "/koreader/plugin/progress", {
            auth = "ko", body = self.ctx.config:withDevice({ items = batch }),
        })
        if not body then return nil, err end
        for _, result in ipairs(body.results or {}) do
            if result.accepted then accepted[result.hash] = true end
        end
        for _, hash in ipairs(body.unmatched or {}) do table.insert(unmatched, hash) end
    end
    return { accepted = accepted, unmatched = unmatched }
end

--- Outbox handler for queued progress. Last write wins locally (the outbox keeps
-- only the newest item per book); the server is the source of truth: a newer
-- server position from another device drops the queued one.
function Progress:replay(item)
    local remote, err = self:fetch(item.hash)
    if not remote then return nil, err end
    local device = self.ctx.config:device()
    if remote.has_remote and remote.device_id ~= device.id and remote.timestamp
            and remote.timestamp > (item.timestamp or 0) then
        local conflicts = self.ctx.store:ns("progress_conflicts")
        conflicts[item.hash] = { remote = remote, dropped = item }
        self.ctx.store:markDirty()
        return "dropped"
    end
    local body, push_err = self:push(item.hash, item.percentage, item.progress, item.timestamp)
    if not body then return nil, push_err end
    self:markPushed(item.hash, item.timestamp or 0)
    return true
end

--- Positions dropped during replay because the server was newer, keyed by hash.
-- The reader offers the server position on the book's next open.
function Progress:conflicts()
    return self.ctx.store:ns("progress_conflicts")
end

function Progress:clearConflict(hash)
    self.ctx.store:ns("progress_conflicts")[hash] = nil
    self.ctx.store:markDirty()
end

return Progress
