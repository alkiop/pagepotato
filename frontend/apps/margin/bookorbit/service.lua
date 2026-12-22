--[[--
Margin's BookOrbit service: one entry point for auth, catalogue, delivery,
progress, highlights, reading sessions, status/rating and requests.

No UI and no KOReader requires: every dependency is injected, so the specs run
under plain busted with a fake transport. koreader_adapter.lua builds the
real dependencies on the device. See docs/margin-service.md for the API.

    local Service = require("apps/margin/bookorbit/service")
    local svc = Service.new({
        transport = ..., json = ..., md5 = ..., md5_stream = ...,
        secrets = ..., store = ..., fs = ..., clock = ..., rng = ...,
        device_model = "Go Color 7 (Gen II)", download_dir = "/sdcard/Books",
        network = { isOnline = fn, isMetered = fn }, policy = { allowDownload = fn },
        local_books = provider (see sync.lua), logger = logger,
    })
    svc:setServer("https://books.example.com")
    svc:setCredentials({ api_key = "bok_...", ko_username = "me", ko_password = "..." })
    local check = svc.auth:validateAll()
]]

local Annotations = require("apps/margin/bookorbit/annotations")
local Auth = require("apps/margin/bookorbit/auth")
local Capabilities = require("apps/margin/bookorbit/capabilities")
local Catalog = require("apps/margin/bookorbit/catalog")
local Config = require("apps/margin/bookorbit/config")
local Coordinator = require("apps/margin/bookorbit/coordinator")
local Delivery = require("apps/margin/bookorbit/delivery")
local Goals = require("apps/margin/bookorbit/goals")
local Http = require("apps/margin/bookorbit/http")
local Outbox = require("apps/margin/bookorbit/outbox")
local Progress = require("apps/margin/bookorbit/progress")
local Requests = require("apps/margin/bookorbit/requests")
local States = require("apps/margin/bookorbit/states")
local Stats = require("apps/margin/bookorbit/stats")
local Store = require("apps/margin/bookorbit/store")
local Sync = require("apps/margin/bookorbit/sync")

local Service = {}
Service.__index = Service

local function defaultClock()
    local ok, socket = pcall(require, "socket")
    local gettime = ok and socket.gettime or os.time
    return {
        now = os.time,
        date = os.date,
        monotonic = gettime,
    }
end

local function defaultRng()
    math.randomseed(os.time() + math.floor((os.clock() * 1000000) % 1000000))
    return function(n) return math.random(n) end
end

function Service.new(deps)
    assert(deps.transport, "service needs a transport")
    assert(deps.json, "service needs a json codec")
    assert(deps.md5 and deps.md5_stream, "service needs md5 (one-shot) and md5_stream")
    assert(deps.secrets, "service needs a secret store")

    local clock = deps.clock or defaultClock()
    clock.monotonic = clock.monotonic or clock.now
    local ctx = {
        json = deps.json,
        md5 = deps.md5,
        md5_stream = deps.md5_stream,
        secrets = deps.secrets,
        fs = deps.fs or require("apps/margin/bookorbit/fs").new(),
        clock = clock,
        rng = deps.rng or defaultRng(),
        device_model = deps.device_model,
        download_dir = deps.download_dir,
        network = deps.network,
        policy = deps.policy,
        local_books = deps.local_books,
        local_minutes = deps.local_minutes, -- fn(since) -> { ["2026-12-22"] = minutes read here }
        logger = deps.logger,
    }
    ctx.store = deps.store or Store.new({ fs = ctx.fs, json = ctx.json })
    ctx.config = Config.new(ctx)
    ctx.http = Http.new({
        transport = deps.transport,
        json = ctx.json,
        logger = deps.logger,
        user_agent = "Margin/" .. Config.CLIENT_VERSION,
        credentials = function() return ctx.config:credentials() end,
    })
    ctx.capabilities = Capabilities.new(ctx)
    ctx.outbox = Outbox.new(ctx)
    ctx.auth = Auth.new(ctx)
    ctx.catalog = Catalog.new(ctx)
    ctx.delivery = Delivery.new(ctx)
    ctx.progress = Progress.new(ctx)
    ctx.annotations = Annotations.new(ctx)
    ctx.stats = Stats.new(ctx)
    ctx.states = States.new(ctx)
    ctx.requests = Requests.new(ctx)
    ctx.goals = Goals.new(ctx)
    ctx.sync = Sync.new(ctx)
    ctx.coordinator = Coordinator.new({ now = clock.now })

    ctx.outbox:register("progress", function(payload) return ctx.progress:replay(payload) end)
    ctx.outbox:register("request", function(payload) return ctx.requests:replay(payload) end)
    ctx.outbox:register("read_status", function(payload)
        local ok, err = ctx.catalog:setReadStatus(payload.book_id, payload.status)
        return ok and true, err
    end)

    local self = setmetatable({ ctx = ctx }, Service)
    for _, name in ipairs({ "config", "http", "capabilities", "outbox", "auth", "catalog", "delivery",
            "progress", "annotations", "stats", "states", "requests", "goals", "sync", "coordinator", "store" }) do
        self[name] = ctx[name]
    end
    return self
end

function Service:setServer(url)
    local normalized, err = self.config:setServerUrl(url)
    if normalized then self.capabilities:reset() end
    return normalized, err
end

function Service:setCredentials(creds)
    local ok, err = self.config:setCredentials(creds)
    if ok then self.capabilities:reset() end
    return ok, err
end

function Service:signOut()
    self.config:signOut()
    self.capabilities:reset()
end

function Service:device()
    return self.config:device()
end

--- Runs a sync through the coordinator. trigger: "open" | "close" | "wake" |
-- "timer" | "manual". fn(service) does the work; returns the coordinator's
-- answer ("started" | "queued" | "kept") and the job.
function Service:schedule(trigger, family, fn)
    local priority = Coordinator.PRIORITY.auto
    if trigger == "open" or trigger == "close" or trigger == "wake" then
        priority = Coordinator.PRIORITY.lifecycle
    elseif trigger == "manual" then
        priority = Coordinator.PRIORITY.manual
    end
    return self.coordinator:submit({
        family = family or trigger,
        priority = priority,
        run = function() fn(self) end,
        on_error = function(err)
            if self.ctx.logger and self.ctx.logger.warn then
                self.ctx.logger.warn("Margin/BookOrbit: sync job failed:", tostring(err))
            end
        end,
    })
end

--- One-screen status for the shell and diagnostics. Never includes secrets.
function Service:status()
    local entries, blocked = self.outbox:count()
    local sync_state = self.store:ns("sync")
    return {
        server_url = self.config:serverUrl(),
        has_key = self.config:hasKey(),
        has_koreader_login = self.config:hasKoreaderLogin(),
        secret_store = self.ctx.secrets.kind,
        secrets_persistent = self.ctx.secrets.persistent == true,
        device = self.config:device(),
        outbox = { entries = entries, blocked = blocked },
        last_sync_at = sync_state.last_sync_at,
        coordinator = self.coordinator:status(),
    }
end

Service.Http = Http

return Service
