--[[-- What the patches in upstream files call. docs/core-patches.md lists them. ]]

local hooks = {}

--- False in stock mode: the escape hatch turns it on until the next restart of the app.
function hooks.active()
    return not hooks.stock and G_reader_settings:nilOrTrue("margin_enabled")
end

--- Reading sessions come from the statistics plugin's database; nothing else is needed.
function hooks.wantsPlugin(name)
    return not hooks.active() or name == "statistics"
end

--- Called by ReaderUI once its modules exist, before they read their settings.
function hooks.attachReader(ui)
    if hooks.active() then require("apps/margin/reader/reader").attach(ui) end
end

--[[ The escape hatch to KOReader's own menus, for debugging. Off until Settings,
About sets a PIN. Then: hold the title in the reader's top bar and enter the PIN. ]]

local PIN = "margin_escape_pin"

local function digest(pin) return require("ffi/sha2").sha256("potato:" .. pin) end

function hooks.escapeEnabled() return G_reader_settings:has(PIN) end
function hooks.enableEscape(pin) G_reader_settings:saveSetting(PIN, digest(pin)) end
function hooks.disableEscape() G_reader_settings:delSetting(PIN) end

--- Switches to stock mode until the app restarts. Returns false for a wrong PIN.
-- ui: the open book, which is reloaded with the stock menus.
function hooks.escape(pin, ui)
    if not hooks.escapeEnabled() or G_reader_settings:readSetting(PIN) ~= digest(pin) then return false end
    hooks.stock = true
    G_reader_settings:delSetting("notification_sources_to_show_mask")
    require("pluginloader").enabled_plugins = nil -- all of them this time
    ui:reloadDocument()
    return true
end

return hooks
