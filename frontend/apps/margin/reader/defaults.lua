--[[--
How books look, for every book: the reader changes it from the Aa panel or from
Settings and there are no per-book copies. Kept in KOReader's own global
settings, which its engine already reads.

    defaults.get(key), defaults.set(key, value)
        font (a face name), size, line_spacing, margins, align ("justify"|"left"),
        bold (bool), refresh_every (pages between full refreshes)
    defaults.LEVELS[key]   the values offered for the stepped ones, smallest first
    defaults.level(key)    where the current value sits in LEVELS
    defaults.fonts()       { { name, file, index } }, in the order to offer them
]]

local Defaults = {}

Defaults.LEVELS = {
    size = { 14, 16, 18, 20, 22, 24, 27, 30, 34, 39, 45 },
    line_spacing = { 80, 90, 106 },
    margins = { 18, 32, 54 },
    refresh_every = { 1, 6, 12, 30 },
}

local FIRST = { size = 20, line_spacing = 90, margins = 32, refresh_every = 6 }
local KEYS = { size = "copt_font_size", line_spacing = "copt_line_spacing", refresh_every = "full_refresh_count" }
local FONT_DIR = "./frontend/apps/margin/fonts"
-- The two ends of a page. The bottom one holds the footer.
local TOP, BOTTOM = 34, 46

--- Position of the level nearest to value.
function Defaults.nearest(levels, value)
    local best = 1
    for i, level in ipairs(levels) do
        if math.abs(level - value) < math.abs(levels[best] - value) then best = i end
    end
    return best
end

function Defaults.level(key) return Defaults.nearest(Defaults.LEVELS[key], Defaults.get(key)) end

--- Literata unless the reader chose a font, or has put Bookerly in the fonts folder.
local function defaultFont()
    return require("fontlist").fontnames["Bookerly"] and "Bookerly" or "Literata"
end

function Defaults.get(key)
    local G = G_reader_settings
    if key == "font" then return G:readSetting("margin_font") or defaultFont() end
    if key == "margins" then return (G:readSetting("copt_h_page_margins") or { FIRST.margins })[1] end
    if key == "align" then
        return (G:readSetting("style_tweaks") or {}).text_align_most_left and "left" or "justify"
    end
    if key == "bold" then return (G:readSetting("copt_font_base_weight") or 0) > 0 end
    return G:readSetting(KEYS[key]) or FIRST[key]
end

function Defaults.set(key, value)
    local G = G_reader_settings
    if key == "font" then
        G:saveSetting("margin_font", value)
        G:saveSetting("cre_font", value)
    elseif key == "margins" then
        G:saveSetting("copt_h_page_margins", { value, value })
    elseif key == "align" then
        local tweaks = G:readSetting("style_tweaks") or {}
        tweaks.text_align_most_left = value == "left" or nil
        tweaks.text_align_most_justify = value ~= "left" or nil
        G:saveSetting("style_tweaks", tweaks)
    elseif key == "bold" then
        G:saveSetting("copt_font_base_weight", value and 1 or 0)
    elseif key == "refresh_every" then
        require("ui/uimanager"):setRefreshRate(value, value)
    else
        G:saveSetting(KEYS[key], value)
    end
    local ReaderUI = package.loaded["apps/reader/readerui"]
    local open = ReaderUI and ReaderUI.instance
    if open and open.potato then open.potato:apply(key, value) end
end

--- Makes our fonts known to the book engine and fills in what was never set.
-- Has to run before the first book opens: the engine reads the font list once.
function Defaults.setup()
    local FontList = require("fontlist")
    if Defaults.ready then return end
    Defaults.ready = true
    FontList:getFontList()
    local known = #FontList.fontlist
    FontList:_readList(FONT_DIR, {})
    for i = known + 1, #FontList.fontlist do
        for _, face in ipairs(FontList.fontinfo[FontList.fontlist[i]] or {}) do
            FontList.fontnames[face.name] = FontList.fontnames[face.name] or {}
            table.insert(FontList.fontnames[face.name], face)
        end
    end

    local G = G_reader_settings
    local font = Defaults.get("font")
    G:saveSetting("cre_font", FontList.fontnames[font] and font or defaultFont())
    for _, key in ipairs({ "size", "line_spacing", "margins", "align", "bold" }) do Defaults.set(key, Defaults.get(key)) end
    Defaults.set("refresh_every", Defaults.get("refresh_every"))
    G:saveSetting("copt_t_page_margin", TOP)
    G:saveSetting("copt_b_page_margin", BOTTOM)
    G:saveSetting("copt_embedded_fonts", 0)
    G:makeTrue("cre_font_family_ignore_font_names")
    -- PDFs and comics: a whole page at a time, so nothing is cut in half.
    G:saveSetting("kopt_page_scroll", 0)
    G:saveSetting("kopt_zoom_mode_genus", 3) -- the page less its white edges
    G:saveSetting("kopt_zoom_mode_type", 2)
    -- Footnotes open in place; a held word gets the same sheet as a passage.
    G:makeTrue("footnote_link_in_popup")
    G:makeTrue("footnote_popup_use_book_font")
    G:makeFalse("followed_link_marker")
    G:makeTrue("highlight_action_on_single_word")
    -- Highlighter tints as quiet as the rest; each is still a clear gray without colour.
    local tints = {}
    for name, code in pairs({
        yellow = "#F0DC96", orange = "#F0C9A0", red = "#EBBDB2", green = "#BAD8C1",
        olive = "#D5DDA8", cyan = "#B5DADD", blue = "#BBD0E9", purple = "#D8C3E2",
    }) do tints[name] = { code = code } end
    G:saveSetting("highlight_custom_colors", tints)
    G:saveSetting("notification_sources_to_show_mask", 0)
end

--- A short list: ours first, then what the reader added to the fonts folder.
function Defaults.fonts()
    Defaults.setup()
    local cre = require("document/credocument"):engineInit()
    local mine, own = {}, { ["Literata"] = 1, ["Bitter"] = 2, ["Noto Serif"] = 3, ["Noto Sans"] = 4 }
    local out = {}
    for _, name in ipairs(cre.getFontFaces()) do
        local file, index = cre.getFontFaceFilenameAndFaceIndex(name)
        if file then
            local entry = { name = name, file = file, index = index }
            if own[name] then mine[own[name]] = entry
            elseif file:sub(1, 2) ~= "./" then table.insert(out, entry) end
        end
    end
    for i = 4, 1, -1 do
        if mine[i] then table.insert(out, 1, mine[i]) end
    end
    return out
end

return Defaults
