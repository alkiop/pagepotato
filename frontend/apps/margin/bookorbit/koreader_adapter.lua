--[[--
Builds the BookOrbit service from KOReader's own modules (device only).

Not covered by the busted specs: it needs the KOReader runtime. The specs build
the service with tools/margin/spec/helpers/build.lua instead.

Secrets use the in-memory placeholder (secrets.lua): nothing is written to disk
until the Keystore-backed store exists, so the device asks again after a restart.
]]

local DataStorage = require("datastorage")
local Service = require("apps/margin/bookorbit/service")
local Json = require("apps/margin/bookorbit/json")
local Secrets = require("apps/margin/bookorbit/secrets")
local Transport = require("apps/margin/bookorbit/transport_luasocket")

local Adapter = {}

--- Minutes read on this device per day, from the statistics plugin's database.
local function localMinutes(since)
    local path = DataStorage:getSettingsDir() .. "/statistics.sqlite3"
    if require("libs/libkoreader-lfs").attributes(path, "size") == nil then return {} end
    local conn = require("lua-ljsqlite3/init").open(path)
    local ok, rows = pcall(conn.exec, conn, string.format([[
        SELECT date(start_time, 'unixepoch', 'localtime') AS day, sum(duration)
        FROM page_stat_data WHERE start_time >= %d GROUP BY day;]], since))
    conn:close()
    local out = {}
    for i, day in ipairs(ok and rows and rows[1] or {}) do
        out[day] = math.floor(tonumber(rows[2][i]) / 60 + 0.5)
    end
    return out
end

-- Once: signing out builds a new service around the same input.
local collect
local function collectTaps(Device)
    collect = collect or require("apps/margin/taps").keep(Device.input.input, require("ffi").C.ETIME)
    return collect
end

--- opts: download_dir (required), secrets (default placeholder), store_path,
-- is_metered (function), policy (see delivery.lua).
function Adapter.newService(opts)
    local Device = require("device")
    local NetworkMgr = require("ui/network/manager")
    local sha2 = require("ffi/sha2")
    local socketutil = require("socketutil")
    local fs = require("apps/margin/bookorbit/fs").new({ lfs = require("libs/libkoreader-lfs") })
    local json = Json.rapidjson()
    return Service.new({
        transport = Transport.new({
            set_timeout = function(block, total) socketutil:set_timeout(block, total) end,
            reset_timeout = function() socketutil:reset_timeout() end,
            reach = Transport.knock,
            before = Device:isAndroid() and collectTaps(Device) or nil,
        }),
        json = json,
        md5 = sha2.md5,
        md5_stream = sha2.md5,
        secrets = opts.secrets or Secrets.placeholder(),
        store = require("apps/margin/bookorbit/store").new({
            fs = fs, json = json, path = opts.store_path or (DataStorage:getSettingsDir() .. "/margin_bookorbit.json"),
        }),
        fs = fs,
        device_model = Device.model,
        download_dir = opts.download_dir,
        network = { isOnline = function() return NetworkMgr:isConnected() end, isMetered = opts.is_metered },
        policy = opts.policy,
        local_minutes = localMinutes,
        logger = require("logger"),
    })
end

return Adapter
