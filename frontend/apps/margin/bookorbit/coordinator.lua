--[[--
Sync job coordinator: serialises sync work and coalesces pending jobs.

Priorities: lifecycle (book open/close, wake) 300 > manual ("Sync now") 200 >
auto (the 30-minute timer) 100. While a job runs, a new job of the same family
replaces a queued one unless the queued one has a higher priority. Jobs know
nothing about widgets; the shell (M2) supplies them.

Ported from the official plugin's bookorbit_sync_coordinator.lua (AGPL-3.0,
(c) BookOrbit contributors).

A job: { family = "progress", run = function(done, job) ... end,
         async = false, priority = Coordinator.PRIORITY.auto, on_error = fn }.
A synchronous job (async = false) finishes when run returns. An async job
calls done() itself, or returns false from run to finish at once.
]]

local Coordinator = {}
Coordinator.__index = Coordinator

Coordinator.PRIORITY = {
    auto = 100,
    manual = 200,
    lifecycle = 300,
}

--- opts: now (function -> seconds), on_idle (called when the queue drains).
function Coordinator.new(opts)
    opts = opts or {}
    return setmetatable({
        now = opts.now or os.time,
        current = nil,
        pending = {},
        pending_count = 0,
        next_seq = 0,
        on_idle = opts.on_idle,
    }, Coordinator)
end

local function jobStatus(job, now)
    if not job then return nil end
    return {
        family = job.family,
        label = job.label or job.family,
        priority = job.priority,
        created_at = job.created_at,
        started_at = job.started_at,
        age = job.started_at and math.max(0, now - job.started_at) or nil,
    }
end

function Coordinator:isBusy()
    return self.current ~= nil
end

function Coordinator:queuedCount()
    return self.pending_count
end

function Coordinator:coalesce(job)
    local existing = self.pending[job.family]
    if existing and existing.priority > job.priority then
        return "kept", existing
    end
    if not existing then self.pending_count = self.pending_count + 1 end
    self.pending[job.family] = job
    return "queued", job
end

function Coordinator:nextPending()
    local best_family, best_job
    for family, job in pairs(self.pending) do
        if not best_job or job.priority > best_job.priority
                or (job.priority == best_job.priority and job.seq < best_job.seq) then
            best_family, best_job = family, job
        end
    end
    return best_family, best_job
end

function Coordinator:startNext()
    local family, job = self:nextPending()
    if not job then return end
    self.pending[family] = nil
    self.pending_count = self.pending_count - 1
    self:start(job)
end

function Coordinator:start(job)
    self.current = job
    job.started_at = self.now()
    local finished = false
    local function done()
        if finished then return end
        finished = true
        if self.current == job then
            self.current = nil
            self:startNext()
            if not self.current and self.on_idle then pcall(self.on_idle) end
        end
    end
    local ok, started = pcall(job.run, done, job)
    if not ok then
        if job.on_error then pcall(job.on_error, started) end
        done()
        return
    end
    if not job.async or started == false then done() end
end

function Coordinator:submit(job)
    assert(type(job) == "table", "sync job must be a table")
    assert(type(job.family) == "string" and job.family ~= "", "sync job family required")
    assert(type(job.run) == "function", "sync job run function required")
    self.next_seq = self.next_seq + 1
    job.seq = self.next_seq
    job.created_at = self.now()
    job.priority = job.priority or Coordinator.PRIORITY.auto
    job.label = job.label or job.family
    if self.current then return self:coalesce(job) end
    self:start(job)
    return "started", job
end

function Coordinator:status()
    local now = self.now()
    local _, next_job = self:nextPending()
    return {
        current = jobStatus(self.current, now),
        pending_count = self.pending_count,
        next = jobStatus(next_job, now),
    }
end

return Coordinator
