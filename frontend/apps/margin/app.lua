--[[--
The shell: owns the BookOrbit service, the library index, the screen stack
(one tab root, at most one or two pushed screens) and when to sync.
]]

local Books = require("apps/margin/books")
local DataStorage = require("datastorage")
local Device = require("device")
local NetworkMgr = require("ui/network/manager")
local Policy = require("apps/margin/policy")
local UIManager = require("ui/uimanager")
local kit = require("apps/margin/kit")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local system = require("apps/margin/system")

local App = { stack = {} }

function App:start()
    local dir = G_reader_settings:readSetting("margin_books_dir")
        or (Device.home_dir or DataStorage:getFullDataDir()) .. "/Books"
    lfs.mkdir(dir)
    self.service = require("apps/margin/bookorbit/koreader_adapter").newService({
        download_dir = dir,
        secrets = system.secretStore(),
        is_metered = function() return self:isMetered() end,
        policy = { allowDownload = function(info)
            return Policy.allowDownload(info, self:isMetered(), self.service.store:ns("settings").large_on_metered)
        end },
    })
    self.service.ctx.local_books = require("apps/margin/reader/sync").provider(self.service)
    require("apps/margin/reader/reader").prepare()
    self.books = Books.new(self.service)
    self.updater = require("apps/margin/updater").new({
        transport = self.service.http.transport, json = self.service.ctx.json, fs = self.service.ctx.fs,
        store = self.service.store, sha256_stream = require("ffi/sha2").sha256, clock = os.time,
        dir = DataStorage:getFullDataDir() .. "/margin", version = system.version(),
    })

    -- Desktop only: sign in from the environment, so a restart needs no wizard.
    local dev = not system.is_android and os.getenv("POTATO_DEV_SERVER")
    if dev then
        self.service:setServer(dev)
        self.service:setCredentials({
            api_key = os.getenv("POTATO_DEV_KEY"),
            ko_username = os.getenv("POTATO_DEV_USER"), ko_password = os.getenv("POTATO_DEV_PASSWORD"),
        })
    end

    if self:signedIn() and not self:settingUp() then
        self:go("home")
        UIManager:scheduleIn(1, function() self:syncWhenOnline() end)
    else
        self:go("setup")
    end
    UIManager:scheduleIn(Policy.SYNC_EVERY, function() self:tick() end)
end

--- True from signing in until the reader has seen their library, also across a restart.
function App:settingUp() return self.service.store:ns("setup").pending == true end

function App:isMetered() return system.isMetered() == true end

--- Without an API key (signed in with BookOrbit's plugin file) everything works but requests.
function App:signedIn()
    return self.service.config:serverUrl() and self.service.config:hasKoreaderLogin()
end

--- Replaces everything with a tab root. The new screen goes up before the old
-- ones come down, so the stack is never empty (UIManager quits when it is).
function App:go(tab, args)
    if self.reading then -- signed out from the settings over an open book
        self.reading = nil
        require("apps/reader/readerui").instance:onClose()
    end
    local old = self.stack
    local screen = require("apps/margin/screens/" .. tab):new(args or {})
    self.stack = { screen }
    UIManager:show(screen)
    for i = #old, 1, -1 do UIManager:close(old[i]) end
end

function App:push(screen)
    table.insert(self.stack, screen)
    UIManager:show(screen)
end

function App:back()
    if #self.stack < 2 then
        if self.stack[1] and self.stack[1].tab and self.stack[1].tab ~= "home" then self:go("home") end
        return
    end
    UIManager:close(table.remove(self.stack), "flashui")
    self:refresh()
end

--- The Home button. Every window hears it, top first; sheets and the open book close themselves.
function App:home(screen)
    if screen ~= self.stack[#self.stack] or self.reading or not self:signedIn() or self:settingUp() then return end
    if screen.tab ~= "home" then UIManager:nextTick(function() self:go("home") end) end
end

--- The header's search icon.
function App:search() self:go("library", { search = true }) end

--- Light, Wi-Fi and sync, from the header's status icons or a swipe down from the top.
function App:quick()
    if self:signedIn() and not self:settingUp() then require("apps/margin/screens/quick").show(self) end
end

--- Tells the visible screen its data changed. Pushed screens that show books set `live`.
function App:refresh()
    local top = self.stack[#self.stack]
    if top and not self.reading and (top.tab or top.live) then top:update() end
    require("apps/margin/screens/quick").refresh()
end

--- Shows `message`, runs fn (which may block on the network), hides it.
function App:busy(message, fn)
    local set, close = kit.busy(message)
    local ok, a, b = pcall(fn, set)
    close()
    if not ok then
        logger.err("Potato:", a)
        return nil, { kind = "internal" }
    end
    return a, b
end

--- What went wrong, in the words of docs/design.md.
function App.explain(err)
    local kind = err and err.kind
    if kind == "network" or kind == "timeout" then return "Can't reach your library. Check Wi-Fi, then try again." end
    if err and err.code == "API_KEY_READ_ONLY" then
        return "Your API key can only read. In BookOrbit, make one with Read and write access and the book requests permission, or tap your name in Settings and sign in again."
    end
    if kind == "not_configured" then return "This needs your BookOrbit account. Tap your name in Settings and sign in with your password." end
    if kind == "forbidden" and (err.message or ""):find("book_request_access", 1, true) then
        return "Your BookOrbit account isn't allowed to request books. Ask whoever runs your library to allow it."
    end
    if kind == "auth" or kind == "api_key" or kind == "forbidden" then
        return "BookOrbit didn't accept your sign-in. Tap your name in Settings and sign in again."
    end
    if kind == "deferred" then return "Waiting for Wi-Fi." end
    if kind == "unsupported" then return "This BookOrbit is too old for Potato. Update it, then try again." end
    if kind == "not_found" then return "BookOrbit doesn't have this any more, or your account can't open it." end
    if kind == "io" then return "Can't save to this device. Check the free space in Settings, Storage." end
    return "BookOrbit had a problem. Try again in a few minutes."
end

--- Opens a book, downloading it first if needed.
function App:open(book)
    if not book.path then
        local path = self:download(book)
        if not path then return end
        book = self.books:get(book.id) or book
        book.path = path
    end
    self.books:markOpened(book.id)
    self.reading = book
    require("apps/reader/readerui"):showReader(book.path)
end

--- Returns the local path, or nil after telling the reader what went wrong.
-- A book too large for a metered network is kept for the next sync on Wi-Fi.
function App:download(book, force)
    if not system.permissions.has("storage") then
        kit.ask("Books are kept on this device. Android needs your permission for that once. Allow it, then open the book again.", {
            { "Cancel" }, { "Allow", function()
                local ok, err = system.permissions.request("storage")
                if not ok then kit.ask(err, { { "OK" } }) end
            end },
        })
        return
    end
    local done, err = self:busy("Downloading " .. book.title, function(set)
        local last = os.time()
        return self.service.delivery:downloadBook(book.id, { force = force, on_progress = function(got, total)
            if total and total > 0 and os.time() > last then
                last = os.time()
                set(string.format("Downloading %s, %d%%", book.title, math.floor(got / total * 100)))
            end
        end })
    end)
    if done then return done.path end
    if err.kind == "deferred" then
        self.service.store:ns("waiting")[tostring(book.id)] = book.title
        self.service.store:save()
        kit.ask("This is a large book and your connection may cost money. It will download when you're on Wi-Fi.", {
            { "Download now", function() if self:download(book, true) then self:refresh() end end }, { "OK" },
        })
        return
    end
    -- "unsupported" is about the book here, not the server, and says which.
    kit.ask(err.kind == "unsupported" and err.message or self.explain(err), { { "OK" } })
end

--- Called by the ReaderUI hook instead of showing the file manager.
function App:onReaderClosed()
    local book = self.reading
    self.reading = nil
    if self.service then self:go("home") else self:start() end
    -- Home is up; what the book left behind is sent after it shows.
    require("apps/margin/reader/reader").closed(book)
end

--- The visible screen passes on Android's Resume event.
function App:wake(screen)
    if screen ~= self.stack[#self.stack] then return end
    self.asleep = false
    self:refresh()
    self:syncWhenOnline()
end

--- After waking, Wi-Fi needs a moment: looks for it for half a minute, then
-- leaves it to the timer.
function App:syncWhenOnline(tries)
    tries = tries or 6
    if self.online_job then UIManager:unschedule(self.online_job) end
    self.online_job = nil
    if NetworkMgr:isConnected() then return self:sync("wake") end
    if tries == 0 then return end
    self.online_job = function() self:syncWhenOnline(tries - 1) end
    UIManager:scheduleIn(5, self.online_job)
end

--- trigger: "manual" | "wake" | "timer". Blocks while it talks to the server;
-- the status line says so first.
function App:sync(trigger)
    if self.syncing or self.reading or not self:signedIn() or self:settingUp() then return end
    if not Policy.shouldSync(trigger, self.service.store:ns("sync").last_sync_at, os.time(), self:isMetered()) then return end
    self.syncing, self.sync_error = true, nil
    self:refresh()
    UIManager:forceRePaint()
    UIManager:nextTick(function()
        local ok, report, err = pcall(self.service.sync.sweep, self.service.sync, { manual = trigger == "manual" })
        if not ok then
            logger.err("Potato: sync crashed:", report)
            report, err = nil, { kind = "internal" }
        end
        if report then
            local requests = report.requests
            if requests then
                self.books:setRequests(requests.items)
                for _, item in ipairs(requests.fulfilled) do self.books:markNew(item.fulfilled_book_id) end
            end
            local _
            _, err = self.books:refresh()
            self:deliverWaiting()
            if report.user and not self.service.store:ns("account").name then
                require("apps/margin/account").remember(self.service, report.user.name)
            end
        end
        self.syncing, self.sync_error = false, err
        if err then logger.warn("Potato: sync failed:", err.kind, err.message) end
        self:refresh()
        if not err and Policy.shouldCheckUpdate(self.updater:state().checked_at, os.time(), self:isMetered()) then
            UIManager:nextTick(function() self.updater:check() end)
        end
    end)
end

--- Books the reader asked for on a metered network, now that there may be another one.
function App:deliverWaiting()
    if self:isMetered() then return end
    local waiting = self.service.store:ns("waiting")
    for id in pairs(waiting) do
        local done, err = self.service.delivery:downloadBook(tonumber(id))
        if done or not err.transient then waiting[id] = nil end
    end
    self.service.store:save()
end

function App:tick()
    if not self.asleep then self:sync("timer") end
    UIManager:scheduleIn(Policy.SYNC_EVERY, function() self:tick() end)
end

return App
