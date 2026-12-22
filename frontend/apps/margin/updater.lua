--[[--
App updates from GitHub Releases. Versions are `<upstream>-margin.<n>`.

The request carries nothing about the reader or the device: no version, model
or identifier, only a fixed user agent, which GitHub requires.
]]

local Url = require("apps/margin/bookorbit/url")

local Updater = {}
Updater.__index = Updater

Updater.LATEST = "https://api.github.com/repos/alkiop/pagepotato/releases/latest"
local READ_BLOCK = 256 * 1024
local MAX_REDIRECTS = 5

--- deps: transport, json, fs, store, sha256_stream (function() -> update(chunk) / digest()),
-- dir (where the download goes; Android's installer must be able to read it), version (installed), clock (function -> seconds).
function Updater.new(deps)
    return setmetatable(deps, Updater)
end

---------------------------------------------------------------------------
-- Pure parts
---------------------------------------------------------------------------

local function parse(version)
    local upstream, n = tostring(version or ""):match("^v?([%d%.]+)%-margin%.(%d+)$")
    if not upstream then return nil end
    local parts = {}
    for part in upstream:gmatch("%d+") do table.insert(parts, tonumber(part)) end
    return parts, tonumber(n)
end

--- A version as the reader sees it: "2026.07.2, release 1".
function Updater.label(version)
    local upstream, n = tostring(version or ""):match("^v?([%d%.]+)%-margin%.(%d+)$")
    return upstream and upstream .. ", release " .. n or tostring(version or "Unknown")
end

--- true when version a is newer than b. A version that can't be read is never newer.
function Updater.isNewer(a, b)
    local a_parts, a_n = parse(a)
    local b_parts, b_n = parse(b)
    if not a_parts or not b_parts then return false end
    for i = 1, math.max(#a_parts, #b_parts) do
        local x, y = a_parts[i] or 0, b_parts[i] or 0
        if x ~= y then return x > y end
    end
    return a_n > b_n
end

--- The arm64 APK of a release, or nil.
function Updater.pickAsset(release)
    for _, asset in ipairs(release.assets or {}) do
        local name = tostring(asset.name):lower()
        if name:match("%.apk$") and (name:find("arm64", 1, true) or name:find("aarch64", 1, true)) then return asset end
    end
end

--- Release notes as plain text: GitHub's markdown without its marks.
function Updater.plainNotes(body)
    if type(body) ~= "string" then return "" end
    local text = body:gsub("\r", ""):gsub("<!%-%-.-%-%->", "")
        :gsub("!%b[]%b()", ""):gsub("(%b[])%b()", function(label) return label:sub(2, -2) end)
        :gsub("[%*_][%*_]([^\n]-)[%*_][%*_]", "%1"):gsub("`", "")
    text = ("\n" .. text):gsub("\n#+ *", "\n"):gsub("\n *[%*%-] +", "\n\u{2022} "):gsub("\n\n\n+", "\n\n")
    return (text:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function allowedHost(url)
    local parsed = Url.parse(url)
    if not parsed or parsed.scheme ~= "https" then return false end
    return parsed.host == "github.com" or parsed.host == "api.github.com"
        or parsed.host:match("%.githubusercontent%.com$") ~= nil
end
Updater.allowedHost = allowedHost

---------------------------------------------------------------------------
-- Network
---------------------------------------------------------------------------

-- new_sink() is called for every hop, so a redirect's body never ends up in the file.
function Updater:get(url, new_sink, timeout)
    for _ = 0, MAX_REDIRECTS do
        if not self.allowedHost(url) then return nil, "refused address" end
        local sink = new_sink and new_sink()
        local response, err = self.transport:request({
            method = "GET", url = url, timeout = timeout or { block = 15, total = 30 },
            headers = { ["user-agent"] = "Potato", accept = sink and "application/octet-stream" or "application/vnd.github+json" },
            sink = sink,
        })
        if not response then return nil, err end
        local status = response.status
        if status == 301 or status == 302 or status == 303 or status == 307 or status == 308 then
            url = response.headers["location"] or ""
        else
            return response
        end
    end
    return nil, "too many redirects"
end

function Updater:state() return self.store:ns("updates") end

--- The newer version found by the last check, or nil.
function Updater:available()
    local found = self:state().found
    return found and Updater.isNewer(found.version, self.version) and found or nil
end

--- Asks GitHub. Returns the newer version, false when this is the newest, or nil and a sentence.
function Updater:check()
    local state = self:state()
    state.checked_at = self.clock()
    self.store:save()
    local response = self:get(self.LATEST)
    if not response then return nil, "Can't check for updates. Check Wi-Fi, then try again." end
    -- GitHub answers 404 when nothing has been released yet.
    if response.status ~= 200 and response.status ~= 404 then
        return nil, "GitHub can't be asked right now. Try again later."
    end
    local release = response.status == 200 and self.json:decode(response.body) or {}
    local asset = Updater.pickAsset(release)
    state.found = asset and Updater.isNewer(release.tag_name, self.version) and {
        version = release.tag_name, notes = Updater.plainNotes(release.body),
        url = asset.browser_download_url, size = tonumber(asset.size),
        sha256 = type(asset.digest) == "string" and asset.digest:match("^sha256:(%x+)$") or nil,
    } or nil
    state.newest = not state.found and self.version or nil -- only an answer from GitHub says so
    self.store:save()
    return state.found or false
end

--- Downloads and verifies an update. Returns the APK's path, or nil and a sentence.
function Updater:download(found, on_progress)
    local fs = self.fs
    fs:mkdirp(self.dir)
    local path = self.dir .. "/potato-update.apk"
    if self:verify(path, found) then return path end
    local out, write_failed
    local response = self:get(found.url, function()
        if out then out:close() end
        out = fs:open(path, "wb")
        write_failed = not out
        local got = 0
        return function(chunk)
            if not out or not out:write(chunk) then
                write_failed = true
                return nil, "write failed"
            end
            got = got + #chunk
            if on_progress and found.size then on_progress(got, found.size) end
            return true
        end
    end, { block = 15, total = 1800 })
    if out and not out:close() then write_failed = true end
    local complete = response and response.status == 200
    if complete and not write_failed and self:verify(path, found) then return path end
    fs:remove(path)
    if write_failed then return nil, "The update couldn't be saved. Free some storage, then try again." end
    if complete then return nil, "The download was damaged. Try again." end
    return nil, "The update couldn't be downloaded. Check Wi-Fi, then try again."
end

--- Size and, when GitHub gave one, SHA-256. Android itself checks the signature.
function Updater:verify(path, found)
    local size = self.fs:size(path)
    if not size or (found.size and size ~= found.size) then return false end
    if not found.sha256 then return found.size ~= nil end
    local file = self.fs:open(path, "rb")
    if not file then return false end
    local append = self.sha256_stream()
    while true do
        local block = file:read(READ_BLOCK)
        if not block then break end
        append(block)
    end
    file:close()
    return append() == found.sha256:lower()
end

return Updater
