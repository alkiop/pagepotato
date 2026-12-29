--[[--
System access for the UI: Wi-Fi, permissions, secrets, home app, updates.

Every function returns a value, or nil plus a sentence that can be shown to the
reader. On Android the work is done by org.margin.system.SystemBridge in the
launcher fork; elsewhere an in-memory fake keeps the UI usable in the emulator.

Things the caller should know (details in docs/system-access.md):
- wifi.connect() returning true means Android accepted the network, not that it
  is connected: poll wifi.current(). A wrong password never shows up as an error
  here, the network just doesn't become current; forget() it before retrying.
- wifi.forget() only works for networks added by this app. `saved` can also be true
  for networks saved in Android's settings: those connect without a password.
- wifi scanning and names need permissions.has("location") and locationEnabled().
- permissions.request(), requestHome() and openSettings() return as soon as the
  system screen is opened: check has()/isDefaultHome() again on the Resume event.
- Pressing Home while the app runs broadcasts the UIManager event "HomePressed".
]]

local is_android, android = pcall(require, "android")

local call
if is_android then
    local function encode(value)
        return (tostring(value):gsub("[^%w]", function(c) return ("%%%02X"):format(c:byte()) end))
    end
    -- Percent-encoding both ways keeps JNI's modified UTF-8 away from emoji in names and passwords.
    call = function(method, ...)
        local request = method
        for _, arg in ipairs({...}) do request = request .. "&" .. encode(arg) end
        local reply = android.jni:context(android.app.activity.vm, function(jni)
            local jstring = jni.env[0].NewStringUTF(jni.env, request)
            local result = jni:to_string(jni:callObjectMethod(android.app.activity.clazz,
                "systemCall", "(Ljava/lang/String;)Ljava/lang/String;", jstring))
            jni.env[0].DeleteLocalRef(jni.env, jstring)
            return result
        end)
        local decoded = require("rapidjson").decode((reply:gsub("%%(%x%x)", function(hex)
            return string.char(tonumber(hex, 16))
        end)))
        if decoded.error then return nil, decoded.error end
        return decoded.value
    end
else
    local enabled, current, timeout, home = true, "Home Wi-Fi", 10, false
    local saved = { ["Home Wi-Fi"] = true }
    local granted = { storage = true } -- the launcher insists on it before Potato starts
    local secrets = {}
    local networks = {
        { ssid = "Cafe Guest", level = 2, secured = false },
        { ssid = "Home Wi-Fi", level = 3, secured = true },
        { ssid = "Home Wi-Fi", level = 4, secured = true },
        { ssid = "Neighbour 5G", level = 1, secured = true },
        { ssid = "Library", level = 3, secured = true },
        { ssid = "", level = 4, secured = true },
    }
    local fake = {
        wifiEnabled = function() return enabled end,
        wifiSetEnabled = function(on)
            enabled = on
            current = on and saved["Home Wi-Fi"] and "Home Wi-Fi" or nil
            return true
        end,
        wifiScan = function()
            if not enabled then return nil, "Wi-Fi is off." end
            return true
        end,
        wifiResults = function()
            local list = {}
            for i, n in ipairs(enabled and networks or {}) do
                list[i] = { ssid = n.ssid, level = n.level, secured = n.secured,
                    connected = n.ssid == current, saved = saved[n.ssid] == true }
            end
            return list
        end,
        wifiConnect = function(ssid, password)
            if not enabled then return nil, "Wi-Fi is off." end
            for _, n in ipairs(networks) do
                if n.ssid == ssid then
                    if n.secured and not password and not saved[ssid] then
                        return nil, "This network needs a password."
                    end
                    if password and #password < 8 then
                        return nil, "Wi-Fi passwords have at least 8 characters."
                    end
                    saved[ssid], current = true, ssid
                    return true
                end
            end
            return nil, "This network is not in range."
        end,
        wifiForget = function(ssid)
            if not saved[ssid] then return nil, "This network is not saved." end
            saved[ssid] = nil
            if current == ssid then current = nil end
            return true
        end,
        wifiCurrent = function() return current end,
        metered = function() return false end,
        secretGet = function(name) return secrets[name] end,
        secretSet = function(name, value) secrets[name] = value; return true end,
        secretDelete = function(name) secrets[name] = nil; return true end,
        isHome = function() return home end,
        requestHome = function() home = true; return true end,
        hasPermission = function(kind) return granted[kind] == true end,
        requestPermission = function(kind) granted[kind] = true; return true end,
        locationEnabled = function() return true end,
        openSettings = function() return true end,
        installApk = function() return nil, "Updates can only be installed on the device." end,
        takeHomePress = function() return false end,
        version = function() return "v2026.07.2-margin.0" end,
        getTimeout = function() return timeout end,
        setTimeout = function(minutes) timeout = minutes; return true end,
    }
    call = function(method, ...) return fake[method](...) end
end

local PERMISSIONS = { storage = true, write_settings = true, location = true, install = true }
local SETTINGS = { location = true, home = true, apps = true, main = true }

local system = {
    is_android = is_android,
    wifi = {},
    secrets = {},
    permissions = {},
}

function system.wifi.isEnabled() return call("wifiEnabled") end
function system.wifi.setEnabled(on) return call("wifiSetEnabled", on and true or false) end
function system.wifi.startScan() return call("wifiScan") end

--- One entry per network name, strongest first; hidden networks are left out.
function system.wifi.scanResults()
    local raw, err = call("wifiResults")
    if not raw then return nil, err end
    local by_ssid, list = {}, {}
    for _, ap in ipairs(raw) do
        local known = by_ssid[ap.ssid]
        if known then
            known.level = math.max(known.level, ap.level)
        elseif ap.ssid ~= "" then
            by_ssid[ap.ssid] = ap
            table.insert(list, ap)
        end
    end
    table.sort(list, function(a, b)
        if a.level ~= b.level then return a.level > b.level end
        return a.ssid < b.ssid
    end)
    return list
end

function system.wifi.connect(ssid, password)
    if password == "" then password = nil end
    return call("wifiConnect", ssid, password)
end

function system.wifi.forget(ssid) return call("wifiForget", ssid) end

function system.wifi.current()
    local ssid, err = call("wifiCurrent")
    if not ssid then return nil, err end
    return { ssid = ssid }
end

function system.isMetered() return call("metered") end

function system.secrets.get(name) return call("secretGet", name) end
function system.secrets.set(name, value)
    if value == nil then return system.secrets.delete(name) end
    assert(type(value) == "string", "secrets are strings")
    return call("secretSet", name, value)
end
function system.secrets.delete(name) return call("secretDelete", name) end

--- Backend for bookorbit/secrets.lua's interface (method-style calls).
function system.secretStore()
    local NAMES = require("apps/margin/bookorbit/secrets").NAMES
    local function forward(fn)
        return function(_, name, value)
            assert(NAMES[name], "unknown secret name: " .. tostring(name))
            return fn(name, value)
        end
    end
    return {
        kind = is_android and "android-keystore" or "fake",
        persistent = is_android,
        get = forward(system.secrets.get),
        set = forward(system.secrets.set),
        delete = forward(system.secrets.delete),
    }
end

function system.isDefaultHome() return call("isHome") end
--- True once after each press of Home; device.lua asks on Resume.
function system.takeHomePress() return call("takeHomePress") end
function system.requestHome() return call("requestHome") end

--- kind: "storage", "write_settings", "location" or "install".
function system.permissions.has(kind)
    assert(PERMISSIONS[kind], "unknown permission: " .. tostring(kind))
    return call("hasPermission", kind)
end
function system.permissions.request(kind)
    assert(PERMISSIONS[kind], "unknown permission: " .. tostring(kind))
    return call("requestPermission", kind)
end

function system.locationEnabled() return call("locationEnabled") end

--- kind: "location", "home", "apps" or "main".
function system.openSettings(kind)
    assert(SETTINGS[kind], "unknown settings screen: " .. tostring(kind))
    return call("openSettings", kind)
end

function system.installApk(path) return call("installApk", path) end
function system.version() return call("version") end

--- Minutes until the screen sleeps; math.huge when it never does, which Android keeps as the longest time it can count.
function system.getScreenTimeout()
    local minutes, err = call("getTimeout")
    if not minutes then return nil, err end
    return minutes >= 35791 and math.huge or minutes
end
function system.setScreenTimeout(minutes)
    assert(type(minutes) == "number" and minutes > 0, "timeout must be a positive number of minutes")
    return call("setTimeout", minutes)
end

return system
