--[[--
The shell: owns the BookOrbit service, the library index, the screen stack
(one tab root, at most one or two pushed screens) and when to sync.
]]

local Books = require("apps/margin/books")
local DataStorage = require("datastorage")
local Device = require("device")
local UIManager = require("ui/uimanager")
local kit = require("apps/margin/kit")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")

local SYNC_EVERY = 30 * 60

local App = { stack = {} }

function App:start()
    local system = require("apps/margin/system")
    local dir = G_reader_settings:readSetting("margin_books_dir")
        or (Device.home_dir or DataStorage:getFullDataDir()) .. "/Books"
    lfs.mkdir(dir)
    self.service = require("apps/margin/bookorbit/koreader_adapter").newService({
        download_dir = dir,
        secrets = system.secretStore(),
    })
    self.books = Books.new(self.service)

    -- Desktop only: sign in from the environment, so a restart needs no wizard.
    local dev = not system.is_android and os.getenv("POTATO_DEV_SERVER")
    if dev then
        self.service:setServer(dev)
        self.service:setCredentials({
            api_key = os.getenv("POTATO_DEV_KEY"),
            ko_username = os.getenv("POTATO_DEV_USER"), ko_password = os.getenv("POTATO_DEV_PASSWORD"),
        })
    end

    if self:signedIn() then
        self:go("home")
        UIManager:scheduleIn(1, function() self:sync("wake") end)
    else
        self:push(require("apps/margin/screens/setup"):new{})
    end
    UIManager:scheduleIn(SYNC_EVERY, function() self:tick() end)
end

function App:signedIn()
    return self.service.config:serverUrl() and self.service.config:hasKey() and self.service.config:hasKoreaderLogin()
end

--- Replaces everything with a tab root. The new screen goes up before the old
-- ones come down, so the stack is never empty (UIManager quits when it is).
function App:go(tab, args)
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

--- Tells the visible screen its data changed.
function App:refresh()
    local top = self.stack[#self.stack]
    if top and not self.reading and top.tab then top:update() end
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
    if kind == "auth" or kind == "api_key" or kind == "forbidden" then
        return "BookOrbit didn't accept your sign-in. Check it in Settings, Account."
    end
    if kind == "deferred" then return "Waiting for Wi-Fi." end
    if kind == "unsupported" then return err.message end
    if kind == "not_found" then return "BookOrbit no longer has this." end
    return "BookOrbit had a problem. Try again in a few minutes."
end

--- Opens a book, downloading it first if needed.
function App:open(book)
    if not book.path then
        local done, err = self:download(book)
        if not done then return kit.ask(self.explain(err), { { "OK" } }) end
        book = self.books:get(book.id) or book
    end
    self.reading = book
    require("apps/reader/readerui"):showReader(book.path)
end

function App:download(book)
    return self:busy("Downloading " .. book.title, function(set)
        local last = os.time()
        return self.service.delivery:downloadBook(book.id, { on_progress = function(got, total)
            if total and total > 0 and os.time() > last then
                last = os.time()
                set(string.format("Downloading %s, %d%%", book.title, math.floor(got / total * 100)))
            end
        end })
    end)
end

--- Called by the ReaderUI hook instead of showing the file manager.
function App:onReaderClosed()
    self.reading = nil
    self:go("home")
end

--- trigger: "manual" | "wake" | "timer". Blocks while it talks to the server;
-- the status line says so first.
function App:sync(trigger)
    if self.syncing or self.reading or not self:signedIn() then return end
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
            local _
            _, err = self.books:refresh()
        end
        self.syncing, self.sync_error = false, err
        if err then logger.warn("Potato: sync failed:", err.kind, err.message) end
        self:refresh()
    end)
end

function App:tick()
    self:sync("timer")
    UIManager:scheduleIn(SYNC_EVERY, function() self:tick() end)
end

return App
