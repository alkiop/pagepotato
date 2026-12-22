-- luacheck: std +busted
local Build = require("helpers/build")
local FakeTransport = require("helpers/fake_transport")
local Store = require("apps/margin/bookorbit/store")
local Updater = require("apps/margin/updater")
local sha2 = require("ffi/sha2")

describe("Margin updater", function()
    it("compares <upstream>-margin.<n> versions", function()
        for _, case in ipairs{
            { "v2026.07.2-margin.1", "v2026.07.2-margin.0", true },
            { "v2026.07.2-margin.10", "v2026.07.2-margin.9", true },
            { "v2026.08-margin.0", "v2026.07.2-margin.9", true },
            { "v2026.10-margin.1", "v2026.9-margin.1", true },
            { "2026.07.2-margin.1", "v2026.07.2-margin.1", false },
            { "v2026.07.1-margin.5", "v2026.07.2-margin.0", false },
            { "v2026.07.2", "v2026.07.1-margin.0", false },
            { "v2026.08-margin.1", nil, false },
        } do
            assert.are.equal(case[3], Updater.isNewer(case[1], case[2]), tostring(case[1]) .. " > " .. tostring(case[2]))
        end
    end)

    it("words versions for the reader", function()
        assert.are.equal("2026.07.2, release 1", Updater.label("v2026.07.2-margin.1"))
        assert.are.equal("v2026.07.2", Updater.label("v2026.07.2"))
        assert.are.equal("Unknown", Updater.label(nil))
    end)

    it("picks the arm64 APK", function()
        local assets = { { name = "potato-arm.apk" }, { name = "potato-arm64.apk.sha256" }, { name = "Potato-ARM64-v8a.apk" } }
        assert.are.equal(assets[3], Updater.pickAsset({ assets = assets }))
        assert.is_nil(Updater.pickAsset({ assets = { assets[1], assets[2] } }))
        assert.is_nil(Updater.pickAsset({}))
    end)

    it("turns release notes into plain text", function()
        assert.are.equal("New\n\u{2022} Faster page turns, see notes\n\u{2022} Fixes",
            Updater.plainNotes("## New\r\n* **Faster** page turns, see [notes](https://x)\r\n- Fixes\r\n<!-- hidden -->"))
    end)

    it("only talks to GitHub over https", function()
        assert.is_true(Updater.allowedHost("https://release-assets.githubusercontent.com/x"))
        assert.is_false(Updater.allowedHost("http://github.com/x"))
        assert.is_false(Updater.allowedHost("https://github.com.evil.test/x"))
        assert.is_false(Updater.allowedHost("https://evilgithubusercontent.com/x"))
    end)

    describe("with a release", function()
        local fake, updater, dir, apk, release

        before_each(function()
            dir, apk = Build.tempdir(), string.rep("potato", 1000)
            local svc, parts = Build.service({ transport = FakeTransport.new() })
            fake = FakeTransport.new()
            release = { tag_name = "v2026.07.2-margin.3", body = "Notes", assets = { {
                name = "potato-arm64.apk", size = #apk, digest = "sha256:" .. sha2.sha256(apk),
                browser_download_url = "https://github.com/alkiop/pagepotato/releases/download/x/potato-arm64.apk",
            } } }
            fake:on("GET", "/repos/alkiop/pagepotato/releases/latest", function() return { status = 200, body = release } end)
            fake:on("GET", "/alkiop/.*", function()
                return { status = 302, body = "moved", headers = { Location = "https://release-assets.githubusercontent.com/potato" } }
            end)
            fake:on("GET", "/potato", function() return { status = 200, body = apk } end)
            updater = Updater.new({
                transport = fake, json = svc.ctx.json, fs = parts.fs, store = Store.new({}),
                sha256_stream = sha2.sha256, clock = function() return 5 end, dir = dir, version = "v2026.07.2-margin.0",
            })
        end)
        after_each(function() Build.rmrf(dir) end)

        it("finds, downloads through the redirect and verifies", function()
            local found = assert(updater:check())
            assert.are.equal("v2026.07.2-margin.3", updater:available().version)
            assert.are.equal(5, updater:state().checked_at)
            assert.are.equal(dir .. "/potato-update.apk", assert(updater:download(found)))
            updater.version = found.version
            assert.is_nil(updater:available())
        end)

        it("sends nothing about the device or the reader", function()
            updater:check()
            local req = fake:last("GET")
            assert.are.same({ ["user-agent"] = "Potato", accept = "application/vnd.github+json" }, req.headers)
            assert.are.same({}, req.query)
        end)

        it("throws away a download that does not match", function()
            local found = assert(updater:check())
            apk = string.rep("tomato", 1000)
            assert.are.same({ nil, "The download was damaged. Try again." }, { updater:download(found) })
            assert.is_nil(io.open(dir .. "/potato-update.apk"))
        end)

        it("says when there is nothing newer, no release, or no connection", function()
            release.tag_name = "v2026.07.2-margin.0"
            assert.is_false(updater:check())
            fake:replace("GET", "/repos/.*", function() return { status = 404, body = {} } end)
            assert.is_false(updater:check())
            assert.are.equal(updater.version, updater:state().newest)
            fake:setOffline(true)
            updater:state().newest = nil
            assert.is_nil((updater:check()))
            assert.is_nil(updater:state().newest)
        end)
    end)
end)
