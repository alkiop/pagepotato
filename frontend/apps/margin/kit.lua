--[[-- The few widgets every screen is made of. See docs/design.md. ]]

local Blitbuffer = require("ffi/blitbuffer")
local BottomContainer = require("ui/widget/container/bottomcontainer")
local CenterContainer = require("ui/widget/container/centercontainer")
local Device = require("device")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local ImageWidget = require("ui/widget/imagewidget")
local InputContainer = require("ui/widget/container/inputcontainer")
local LeftContainer = require("ui/widget/container/leftcontainer")
local LineWidget = require("ui/widget/linewidget")
local OverlapGroup = require("ui/widget/overlapgroup")
local RenderText = require("ui/rendertext")
local TextBoxWidget = require("ui/widget/textboxwidget")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local theme = require("apps/margin/theme")
local util = require("util")
local Input = Device.input
local Screen = Device.screen

local kit = {}

function kit.face(style)
    local s = theme.style[style]
    return Font:getFace(s[1], s[2])
end

-- KOReader's TextWidget, borders and lines are grayscale only; these add colour.
local ColorText = TextWidget:extend{}

function ColorText:paintTo(bb, x, y)
    if not self.use_xtext then return TextWidget.paintTo(self, bb, x, y) end
    self:updateSize()
    if self._is_empty then return end
    self._xshaping = self._xshaping or self._xtext:shapeLine(self._shape_start, self._shape_end,
        self._shape_idx_to_substitute_with_ellipsis)
    local pen_x = 0
    for _, xglyph in ipairs(self._xshaping) do
        local glyph = RenderText:getGlyphByIndex(self.face.getFallbackFont(xglyph.font_num), xglyph.glyph, self.bold)
        bb:colorblitFromRGB32(glyph.bb, x + pen_x + glyph.l + xglyph.x_offset,
            y + self._baseline_h - glyph.t - xglyph.y_offset, 0, 0,
            glyph.bb:getWidth(), glyph.bb:getHeight(), self.fgcolor)
        pen_x = pen_x + xglyph.x_advance
    end
end

local ColorFrame = FrameContainer:extend{}

function ColorFrame:paintTo(bb, x, y)
    FrameContainer.paintTo(self, bb, x, y)
    if self.bordersize > 0 and not Blitbuffer.isColor8(self.color) then
        local size = self:getSize()
        bb:paintBorderRGB32(x, y, size.w, size.h, self.bordersize, self.color, self.radius, true)
    end
end

--- One line, truncated to width with an ellipsis.
function kit.text(str, style, opts)
    opts = opts or {}
    local Widget = opts.color and not Blitbuffer.isColor8(opts.color) and ColorText or TextWidget
    return Widget:new{
        text = str, face = kit.face(style), max_width = opts.width,
        fgcolor = opts.color or theme.black,
    }
end

--- Wrapped text, cut to opts.lines with an ellipsis.
function kit.para(str, style, width, opts)
    opts = opts or {}
    local args = {
        text = str, face = kit.face(style), width = width, alignment = opts.align or "left",
        fgcolor = opts.color or theme.black, line_height = opts.leading or 0.25,
    }
    local box = TextBoxWidget:new(args)
    if opts.lines and #box.vertical_string_list > opts.lines then
        args.height = opts.lines * box:getLineHeight()
        args.height_overflow_show_ellipsis = true
        box:free()
        box = TextBoxWidget:new(args)
    end
    return box
end

function kit.icon(name, size, opts)
    size = size or theme.u(20)
    return ImageWidget:new{
        file = theme.dir .. "icons/" .. name .. ".svg", width = size, height = size,
        alpha = true, is_icon = true, dim = opts and opts.dim,
    }
end

function kit.v(size) return VerticalSpan:new{ width = theme.gap[size] or size } end
function kit.h(size) return HorizontalSpan:new{ width = theme.gap[size] or size } end

-- Measuring a group and then adding to it is normal here; the stock groups keep
-- the old measurements and crash when painted.
local function growing(Group)
    local Growing = Group:extend{}
    function Growing:getSize()
        if self._offsets and #self._offsets ~= #self then self:resetLayout() end
        return Group.getSize(self)
    end
    return Growing
end
local Column, Row = growing(VerticalGroup), growing(HorizontalGroup)

function kit.col(items) items.align = items.align or "left"; return Column:new(items) end
function kit.row(items) items.align = items.align or "center"; return Row:new(items) end

function kit.rule(width, color, thickness)
    if color and not Blitbuffer.isColor8(color) then
        return FrameContainer:new{ bordersize = 0, padding = 0, background = color, kit.rect(width, thickness or theme.hairline) }
    end
    return LineWidget:new{
        background = color or theme.rule,
        dimen = Geom:new{ w = width, h = thickness or theme.hairline },
    }
end

--- Left and right content on one line of the given width.
function kit.spread(width, left, right, height)
    height = height or math.max(left:getSize().h, right:getSize().h)
    local dimen = Geom:new{ w = width, h = height }
    return OverlapGroup:new{
        dimen = dimen:copy(),
        LeftContainer:new{ dimen = dimen:copy(), left },
        require("ui/widget/container/rightcontainer"):new{ dimen = dimen:copy(), right },
    }
end

local Tappable = InputContainer:extend{}

function Tappable:init()
    local size = self[1]:getSize()
    self.dimen = Geom:new{ w = size.w, h = size.h }
    local function range() return self.dimen end
    if self.on_tap then self.ges_events.Tap = { GestureRange:new{ ges = "tap", range = range } } end
    if self.on_hold then self.ges_events.Hold = { GestureRange:new{ ges = "hold", range = range } } end
end
function Tappable:onTap(_, ges)
    if self.on_tap then self.on_tap(ges, self.dimen) return true end
end
function Tappable:onHold(_, ges)
    if self.on_hold then self.on_hold(ges, self.dimen) return true end
end

-- Never put one inside another: the outer one's gestures reach the inner one.
function kit.tap(widget, on_tap, on_hold)
    return Tappable:new{ on_tap = on_tap, on_hold = on_hold, widget }
end

--- A small mark in a full-size touch area. align = "left" or "right" keeps the mark on that edge.
function kit.target(widget, on_tap, width, align)
    local size = widget:getSize()
    local Container = align == "left" and LeftContainer
        or align == "right" and require("ui/widget/container/rightcontainer") or CenterContainer
    return kit.tap(Container:new{
        dimen = Geom:new{ w = width or math.max(size.w, theme.touch), h = math.max(size.h, theme.touch) },
        widget,
    }, on_tap)
end

--- A rounded outline around `widget`. opts: color, background, radius, thickness, pad_h, pad_v.
function kit.outline(widget, opts)
    opts = opts or {}
    return ColorFrame:new{
        background = opts.background or theme.white, color = opts.color or theme.black,
        bordersize = opts.thickness or theme.u(1), radius = opts.radius or theme.u(10), margin = 0,
        padding = 0, padding_left = opts.pad_h, padding_right = opts.pad_h,
        padding_top = opts.pad_v, padding_bottom = opts.pad_v, widget,
    }
end

--- An outlined pill. opts: icon (left), chevron, color (text and outline), on
-- (tinted), style, width (outer), height. The touch area is always full size.
function kit.pill(label, on_tap, opts)
    opts = opts or {}
    local height, line = opts.height or theme.u(34), theme.u(1)
    local color = opts.color or theme.black
    local row = kit.row{}
    if opts.icon then
        table.insert(row, kit.icon(opts.icon, theme.u(18)))
        table.insert(row, kit.h("s"))
    end
    table.insert(row, kit.text(label, opts.style or "body", { color = color,
        width = opts.width and opts.width - 2 * theme.gap.s }))
    if opts.chevron then
        table.insert(row, kit.h("s"))
        table.insert(row, kit.icon("down", theme.u(13)))
    end
    local width = opts.width or row:getSize().w + 2 * theme.gap.m
    local pill = kit.outline(CenterContainer:new{
        dimen = Geom:new{ w = width - 2 * line, h = height - 2 * line }, row,
    }, { color = color, background = opts.on and theme.blue_tint, radius = math.floor(height / 2) })
    return on_tap and kit.target(pill, on_tap) or pill
end

--- The primary action: a tinted blue pill, one per screen.
function kit.button(label, on_tap, width, icon)
    return kit.pill(label, on_tap, {
        on = true, color = theme.blue, style = "strong", width = width, height = theme.u(42), icon = icon,
    })
end

--- An action: an icon with a small word under it. opts: width; sub, a gray second line;
-- mark, a widget in place of the icon; on_hold.
function kit.action(icon, label, on_tap, opts)
    opts = opts or {}
    local size = theme.u(24)
    local col = kit.col{
        align = "center",
        CenterContainer:new{ dimen = Geom:new{ w = size, h = size }, opts.mark or kit.icon(icon, size) },
        kit.v("xs"), kit.text(label, "small", { width = opts.width }),
    }
    if opts.sub then table.insert(col, kit.text(opts.sub, "small", { width = opts.width, color = theme.secondary })) end
    return kit.tap(CenterContainer:new{
        dimen = Geom:new{ w = opts.width or col:getSize().w, h = col:getSize().h + 2 * theme.gap.s }, col,
    }, on_tap, opts.on_hold)
end

--- One outlined pill split into choices. items = { { key, label or icon= or mark= }, ... }.
-- mark is a widget. height defaults to a pill's.
function kit.segment(items, active, on_change, width, height)
    local line = theme.u(1)
    height = height or theme.u(34)
    local cells, tap_cells = kit.row{}, kit.row{}
    for _, item in ipairs(items) do
        local on = item[1] == active
        local mark = item.mark or item.icon and kit.icon(item.icon, height - theme.u(16))
            or kit.text(item[2], on and "strong" or "body", { color = on and theme.blue or theme.black })
        local w = width and math.floor((width - 2 * line) / #items) or mark:getSize().w + 2 * theme.gap.m
        table.insert(cells, FrameContainer:new{
            bordersize = 0, padding = 0, radius = math.floor(height / 2) - line,
            background = on and theme.blue_tint or theme.white,
            CenterContainer:new{ dimen = Geom:new{ w = w, h = height - 2 * line }, mark },
        })
        table.insert(tap_cells, kit.tap(require("ui/widget/rectspan"):new{ width = w, height = math.max(height, theme.touch) },
            function() if not on then on_change(item[1]) end end))
    end
    local size = tap_cells:getSize()
    local dimen = Geom:new{ w = size.w + 2 * line, h = size.h }
    return OverlapGroup:new{
        dimen = dimen,
        CenterContainer:new{ dimen = dimen:copy(), kit.outline(cells, { radius = math.floor(height / 2) }) },
        CenterContainer:new{ dimen = dimen:copy(), tap_cells },
    }
end

--- A rounded, outlined group of the given outer width. build(inner_width) -> content.
function kit.card(width, build, color)
    local pad, line = theme.gap.m, theme.u(1)
    local inner = width - 2 * (pad + line)
    local content = build(inner)
    return kit.outline(LeftContainer:new{ dimen = Geom:new{ w = inner, h = content:getSize().h }, content },
        { color = color, pad_h = pad, pad_v = pad })
end

--- A label left, a value or widget right, hairline below. The settings row.
function kit.item(width, label, value, on_tap, min_height)
    if type(value) == "string" then
        value = kit.text(value, "body", { color = theme.secondary, width = math.floor(width * 0.55) })
    end
    value = value or kit.h(0)
    if type(label) == "string" then
        label = kit.text(label, "body", { width = width - value:getSize().w - theme.gap.m })
    end
    local height = math.max(min_height or theme.u(50), label:getSize().h + 2 * theme.gap.s)
    local widget = kit.col{ kit.spread(width, label, value, height), kit.rule(width) }
    return on_tap and kit.tap(widget, on_tap) or widget
end

--- A row that opens a page: kit.item with a chevron at the end.
function kit.link(width, label, value, on_tap, min_height)
    local text = kit.text(value or "", "body", { color = theme.secondary, width = math.floor(width * 0.55) })
    return kit.item(width, label, kit.row{ text, kit.h("s"), kit.icon("forward", theme.u(14)) }, on_tap, min_height)
end

--- A small gray line, after an icon when `mark` names one.
function kit.marked(mark, str, width)
    local size = theme.u(13)
    local text = kit.text(str, "small", { width = width - (mark and size + theme.gap.xs or 0), color = theme.secondary })
    return mark and kit.row{ kit.icon(mark, size), kit.h("xs"), text } or text
end

--- A book-like row of a paged list: optional cover, title over a gray line, a value or widget right.
-- opts: lead, title, subtitle (or a widget), mark (a small icon before the subtitle), right.
function kit.entry(width, height, opts, on_tap, on_hold)
    local right = opts.right or kit.h(0)
    if type(right) == "string" then right = kit.text(right, "small", { color = theme.secondary }) end
    local lead = opts.lead and kit.row{ opts.lead, kit.h("m") } or kit.h(0)
    local text_w = width - lead:getSize().w - right:getSize().w - theme.gap.m
    local text = kit.col{ kit.text(opts.title, "book_m", { width = text_w }) }
    table.insert(text, type(opts.subtitle) == "table" and opts.subtitle or kit.marked(opts.mark, opts.subtitle or "", text_w))
    return kit.tap(kit.col{
        kit.spread(width, kit.row{ lead, text }, right, height - theme.hairline), kit.rule(width),
    }, on_tap, on_hold)
end

--- An outlined bar filled from the left.
function kit.progress(width, fraction, color, height)
    height, color = height or theme.u(8), color or theme.blue
    local line, radius = theme.hairline * 2, math.floor(height / 2)
    local done = math.floor(width * math.max(0, math.min(1, fraction or 0)) + 0.5)
    return OverlapGroup:new{
        dimen = Geom:new{ w = width, h = height },
        kit.outline(kit.rect(width - 2 * line, height - 2 * line), { color = color, thickness = line, radius = radius }),
        -- Over the outline, so no gap shows between them.
        done > 0 and FrameContainer:new{
            bordersize = 0, padding = 0, background = color, radius = radius, kit.rect(math.max(done, height), height),
        } or nil,
    }
end

function kit.rect(w, h) return require("ui/widget/rectspan"):new{ width = w, height = h } end

--- Cover art fitted to the bottom left of w x h, or a typographic stand-in.
function kit.cover(book, path, w, h)
    local line = theme.hairline
    local inner_w, inner_h = w - 2 * line, h - 2 * line
    local art
    if path then
        art = ImageWidget:new{ file = path, width = inner_w, height = inner_h, stretch_limit_percentage = 12 }
        if not pcall(art.getSize, art) then art = nil end
    end
    if not art and w < theme.u(60) then -- no room for words, and the row has them already
        art = CenterContainer:new{
            dimen = Geom:new{ w = inner_w, h = inner_h },
            kit.text(util.splitToChars(book.title or "")[1] or "", "book_m", { color = theme.secondary }),
        }
    elseif not art then
        local pad = math.floor(w * 0.09)
        local style = w > theme.u(130) and "book_l" or w > theme.u(95) and "prose" or "caption"
        art = FrameContainer:new{
            bordersize = 0, padding = 0, background = theme.white,
            CenterContainer:new{
                dimen = Geom:new{ w = inner_w, h = inner_h },
                kit.col{
                    align = "center",
                    kit.para(book.title or "", style, inner_w - 2 * pad, { lines = 4, align = "center" }),
                    kit.v("s"),
                    kit.para(table.concat(book.authors or {}, ", "), "small", inner_w - 2 * pad,
                        { lines = 2, align = "center", color = theme.secondary }),
                },
            },
        }
    end
    local framed = FrameContainer:new{ bordersize = line, color = theme.border, padding = 0, margin = 0, art }
    return BottomContainer:new{ dimen = Geom:new{ w = w, h = h }, LeftContainer:new{
        dimen = Geom:new{ w = w, h = framed:getSize().h }, framed,
    } }
end

--- A book on a shelf: its cover over a title that always takes two lines, then `foot`.
function kit.book(book, path, w, h, foot)
    local title = kit.para(book.title or "", "caption", w, { lines = 2, leading = 0.15 })
    return kit.col{
        kit.cover(book, path, w, h),
        kit.v("s"),
        require("ui/widget/container/topcontainer"):new{ dimen = Geom:new{ w = w, h = 2 * title:getLineHeight() }, title },
        foot,
    }
end

--- Full-screen base. Subclasses implement build(width, height) -> widget for
-- the content area and call self:update() when their data changes.
-- `tab` puts the header (heading() and subtitle(), or `title`) on top and the tab
-- bar at the bottom; `title` with no tab adds a back bar;
-- neither gives the whole page to build().
kit.Screen = InputContainer:extend{ covers_fullscreen = true }

function kit.Screen:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = Screen:getWidth(), h = Screen:getHeight() }
    self.ges_events.Swipe = { GestureRange:new{ ges = "swipe", range = self.dimen } }
    if Device:hasKeys() then
        self.key_events.NextPage = { { Input.group.PgFwd } }
        self.key_events.PrevPage = { { Input.group.PgBack } }
        self.key_events.Back = { { Input.group.Back } }
    end
    if self.setup then self:setup() end
    self:layout()
    if self.tab then self:tickClock() end
end

-- Keeps the header's clock right while this screen is the one on show.
function kit.Screen:tickClock()
    self.tick = function()
        if UIManager:getTopmostVisibleWidget() == self and not require("apps/margin/app").asleep then
            self:layout()
            UIManager:setDirty(self, "ui", Geom:new{ x = 0, y = 0, w = self.dimen.w, h = theme.top + self.head:getSize().h })
        end
        UIManager:scheduleIn(61 - tonumber(os.date("%S")), self.tick)
    end
    UIManager:scheduleIn(61 - tonumber(os.date("%S")), self.tick)
end
function kit.Screen:onHomePressed() require("apps/margin/app"):home(self) end
function kit.Screen:onCloseWidget() if self.tick then UIManager:unschedule(self.tick) end end

function kit.Screen:layout()
    local inner = self.dimen.w - 2 * theme.margin
    local head, foot = kit.v(0), kit.v(0)
    if self.tab then
        head = kit.header(self, inner)
        foot = kit.tabs(self.dimen.w, self.tab)
    elseif self.title then
        head = kit.col{
            kit.row{
                kit.tap(LeftContainer:new{ dimen = Geom:new{ w = theme.touch, h = theme.u(56) }, kit.icon("back") },
                    function() self:onBack() end),
                kit.text(self.title or "", "title", { width = inner - theme.touch }),
            },
        }
    end
    head = kit.col{ kit.v(theme.top), head }
    local height = self.dimen.h - head:getSize().h - foot:getSize().h
    local content = self:build(inner, height)
    if self[1] then self[1]:free() end
    self[1] = FrameContainer:new{
        background = theme.white, bordersize = 0, padding = 0, margin = 0,
        dimen = self.dimen:copy(), width = self.dimen.w, height = self.dimen.h,
        kit.col{
            kit.row{ kit.h(theme.margin), head },
            require("ui/widget/container/topcontainer"):new{
                dimen = Geom:new{ w = self.dimen.w, h = height },
                kit.row{ align = "top", kit.h(theme.margin), content },
            },
            foot,
        },
    }
end

function kit.Screen:update(refresh)
    self:layout()
    UIManager:setDirty(self, refresh or "ui")
end

function kit.Screen:onShow() UIManager:setDirty(self, self.tab and "full" or "flashui"); return true end
function kit.Screen:onNextPage() if self.turn then self:turn(1) end; return true end
function kit.Screen:onPrevPage() if self.turn then self:turn(-1) end; return true end
function kit.Screen:onSwipe(_, ges)
    if ges.direction == "south" and ges.pos.y < self.dimen.h / 8 then require("apps/margin/app"):quick()
    elseif ges.direction == "west" then self:onNextPage()
    elseif ges.direction == "east" then self:onPrevPage() end
    return true
end
function kit.Screen:onResume() require("apps/margin/app"):wake(self) end
function kit.Screen:onRequestSuspend() require("apps/margin/app").asleep = true end
function kit.Screen:onBack()
    require("apps/margin/app"):back()
    return true
end

kit.TABS = { { "home", "Home" }, { "library", "Library" }, { "goals", "Goals" }, { "store", "Store" } }

function kit.tabs(width, active)
    local cell, height, bar = math.floor((width - 2 * theme.margin) / #kit.TABS), theme.u(60), theme.u(3)
    local row = kit.row{}
    for _, tab in ipairs(kit.TABS) do
        local on = tab[1] == active
        table.insert(row, kit.tap(kit.col{
            kit.rule(cell, on and theme.blue or theme.white, bar),
            CenterContainer:new{ dimen = Geom:new{ w = cell, h = height - bar }, kit.col{
                align = "center",
                kit.icon("tab-" .. tab[1] .. (on and "-on" or ""), theme.u(22)),
                kit.v(theme.u(2)),
                kit.text(tab[2], on and "small_strong" or "small", { color = on and theme.blue or theme.black }),
            } },
        }, function()
            if not on then require("apps/margin/app"):go(tab[1]) end
        end))
    end
    return kit.row{ kit.h(theme.margin), kit.col{ kit.rule(cell * #kit.TABS, theme.border, theme.u(1)), row, kit.v("s") } }
end

--- A battery outline filled to `percent`.
function kit.battery(percent)
    local w, h, line = theme.u(22), theme.u(12), theme.hairline * 2
    local gap = line
    local room = w - 2 * (line + gap)
    return kit.row{
        kit.outline(LeftContainer:new{
            dimen = Geom:new{ w = w - 2 * line, h = h - 2 * line },
            kit.row{ kit.h(gap), kit.rule(math.floor(room * percent / 100), theme.black, h - 2 * (line + gap)) },
        }, { thickness = line, radius = theme.u(2) }),
        kit.rule(line, theme.black, math.floor(h / 2)),
    }
end

--- The header of a tab: title over subtitle; status, search and menu on the right.
-- A screen's own pill, from action(), goes before the status.
function kit.header(screen, width)
    local app = require("apps/margin/app")
    local clock = require("datetime").secondsToHour(os.time(), G_reader_settings:isTrue("twelve_hour_clock"))
    local status = kit.row{
        kit.icon(require("ui/network/manager"):isConnected() and "wifi" or "wifi-off", theme.u(17)), kit.h("s"),
        kit.battery(Device:getPowerDevice():getCapacity()), kit.h("s"), kit.text(clock, "small"),
    }
    local right = kit.row{
        screen.action and kit.row{ screen:action(), kit.h("m") } or kit.h(0),
        kit.target(status, function() app:quick() end), kit.h("s"),
        kit.target(kit.icon("search", theme.u(22)), function() app:search() end),
        kit.target(kit.icon("menu", theme.u(22)), function() app:push(require("apps/margin/screens/settings"):new{}) end, nil, "right"),
    }
    local room = width - right:getSize().w - theme.gap.m
    local left = kit.col{
        kit.text(screen.heading and screen:heading() or screen.title, "title", { width = room }),
        kit.text(screen.subtitle and screen:subtitle() or kit.today(), "small", { width = room, color = theme.secondary }),
    }
    screen.head = kit.spread(width, left, right, theme.u(72))
    return screen.head
end

function kit.today() return (os.date("%A, %d %B"):gsub(" 0", " ")) end

--- A bold section heading with an optional quiet action at the right end.
function kit.section(width, label, action, on_tap)
    local right = kit.h(0)
    if action then
        right = kit.row{ kit.text(action, "body"), kit.h("xs"), kit.icon("forward", theme.u(14)) }
        right = kit.target(right, on_tap, nil, "right")
    end
    return kit.spread(width, kit.text(label, "strong"), right, theme.touch)
end

--- "< Page 3 of 12 >". Nothing when there is one page.
function kit.pager(width, page, pages, turn)
    if pages <= 1 then return kit.v(theme.touch) end
    local function side(icon, enabled, step)
        return kit.target(kit.icon(icon, nil, { dim = not enabled }), function() if enabled then turn(step) end end, theme.u(64))
    end
    return CenterContainer:new{ dimen = Geom:new{ w = width, h = theme.touch }, kit.row{
        side("back", page > 1, -1), kit.text("Page " .. page .. " of " .. pages, "body"), side("forward", page < pages, 1),
    } }
end

--- How long ago a time was: "Just now", "5 min ago", "Today at 14:05", "12 Dec".
function kit.ago(at)
    if not at then return "Never" end
    local minutes = math.floor((os.time() - at) / 60)
    if minutes < 1 then return "Just now" end
    if minutes < 60 then return minutes .. " min ago" end
    if os.date("%x", at) == os.date("%x") then
        return "Today at " .. require("datetime").secondsToHour(at, G_reader_settings:isTrue("twelve_hour_clock"))
    end
    return (os.date("%d %b", at):gsub("^0", ""))
end

--- A settings row that is one of several choices; the current one has a check.
function kit.choice(width, label, on, on_tap)
    return kit.item(width, label, on and kit.icon("check") or kit.h(0), on_tap)
end

--- Gray explanatory text under or between settings rows.
function kit.note(width, text)
    return kit.col{ kit.v("m"), kit.para(text, "small", width, { color = theme.secondary }), kit.v("m") }
end

--- `top` and `bottom` content at the two ends of the given height.
function kit.fill(height, top, bottom)
    return kit.col{ top, kit.v(math.max(0, height - top:getSize().h - bottom:getSize().h)), bottom }
end

--- A paged column of equally tall rows for a kit.Screen, with the pager at its foot.
-- row(item) -> widget. Keeps its place in screen.page and turns with keys and swipes.
function kit.list(screen, width, height, items, row)
    local content = kit.col{}
    if #items == 0 then return content end
    local room = height - theme.touch - theme.gap.m
    local first = row(items[1])
    local per_page = math.max(1, math.floor(room / first:getSize().h))
    local pages = math.ceil(#items / per_page)
    screen.page = math.max(1, math.min(screen.page or 1, pages))
    screen.turn = function(_, step)
        local page = math.max(1, math.min(screen.page + step, pages))
        if page ~= screen.page then
            screen.page = page
            screen:update()
        end
    end
    local start = (screen.page - 1) * per_page
    for i = start + 1, math.min(#items, start + per_page) do
        table.insert(content, i == 1 and first or row(items[i]))
    end
    if pages == 1 then return content end
    return kit.fill(height - theme.gap.m, content, kit.pager(width, screen.page, pages, function(step) screen:turn(step) end))
end

local PARTICLES = { le = true, la = true, de = true, du = true, da = true, di = true, del = true, der = true, den = true,
    van = true, von = true, st = true, ["st."] = true }

--- "Ursula K. Le Guin" gives "Le Guin".
function kit.surname(name)
    local rest, surname = name:match("^(.-)(%S*)%s*$")
    while true do
        local before, word = rest:match("^(.-)(%S+)%s*$")
        if not word or not PARTICLES[word:lower()] then return surname end
        rest, surname = before, word .. " " .. surname
    end
end

--- A page with nothing on it yet: the potato, a line, a plain sentence, and maybe a button.
-- opts: note, button = { label, fn }.
function kit.empty(width, height, line, opts)
    opts = opts or {}
    local col = kit.col{
        align = "center",
        kit.icon("potato-reading", theme.u(130)), kit.v("m"),
        kit.para(line, "book_l", math.floor(width * 0.8), { align = "center" }),
    }
    if opts.note then
        table.insert(col, kit.v("s"))
        table.insert(col, kit.para(opts.note, "prose", math.floor(width * 0.75), { align = "center", color = theme.secondary }))
    end
    if opts.button then
        table.insert(col, kit.v("l"))
        table.insert(col, kit.button(opts.button[1], opts.button[2]))
    end
    return CenterContainer:new{ dimen = Geom:new{ w = width, h = math.floor(height * 0.9) }, col }
end

--- "-", a bar, "+". value runs 0..max; on_change(value) is called with the new one.
local Slider = InputContainer:extend{}

function Slider:init()
    local bar_w = self.width - 2 * theme.touch
    local function side(Container, label, step)
        return kit.tap(Container:new{ dimen = Geom:new{ w = theme.touch, h = theme.touch }, kit.text(label, "title") },
            function() self:set(self.value + step) end)
    end
    local bar = CenterContainer:new{
        dimen = Geom:new{ w = bar_w, h = theme.touch },
        kit.progress(bar_w, self.value / self.max, theme.blue, theme.u(14)),
    }
    self[1] = kit.row{ side(LeftContainer, "\u{2212}", -1), bar, side(require("ui/widget/container/rightcontainer"), "+", 1) }
    local size = self[1]:getSize()
    self.dimen = Geom:new{ w = size.w, h = size.h }
    -- Containers don't record where they are painted; this widget does.
    self.bar = function() return Geom:new{ x = self.dimen.x + theme.touch, y = self.dimen.y, w = bar_w, h = size.h } end
    for _, ges in ipairs{ "tap", "swipe", "pan_release" } do
        self.ges_events["Set_" .. ges] = { GestureRange:new{ ges = ges, range = self.bar }, event = "SetFrom" }
    end
end
function Slider:set(value)
    value = math.max(0, math.min(self.max, value))
    if value ~= self.value then self.on_change(value) end
end
function Slider:onSetFrom(_, ges)
    local pos = ges.end_pos or ges.pos
    local bar = self.bar()
    self:set(math.floor((pos.x - bar.x) / bar.w * self.max + 0.5))
    return true
end

function kit.slider(width, value, max, on_change)
    return Slider:new{ width = width, value = value, max = max, on_change = on_change }
end

--- A sheet from the bottom edge, or the top one. build(width) returns the content.
local Sheet = InputContainer:extend{}

function Sheet:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = Screen:getWidth(), h = Screen:getHeight() }
    self.ges_events.TapClose = { GestureRange:new{ ges = "tap", range = self.dimen } }
    if Device:hasKeys() then self.key_events.Close = { { Input.group.Back } } end
    self:layout()
end
function Sheet:layout()
    local width = self.dimen.w
    if self.frame then self.frame:free() end
    local edge = kit.rule(width, theme.black, theme.u(1))
    local content = kit.row{ kit.h(theme.margin), self.build(width - 2 * theme.margin, self), kit.h(theme.margin) }
    self.frame = FrameContainer:new{
        background = theme.white, bordersize = 0, padding = 0, margin = 0,
        self.at_top and kit.col{ kit.v("l"), content, kit.v("l"), edge } or kit.col{ edge, kit.v("l"), content, kit.v("l") },
    }
    if self.at_top then self[1] = self.frame return end
    self[1] = BottomContainer:new{
        dimen = Geom:new{ w = width, h = self.dimen.h - (self.lift and self.lift() or 0) }, self.frame,
    }
end
function Sheet:update()
    local before = self.frame.dimen
    self:layout()
    UIManager:setDirty(self.below or self, function()
        return "ui", before and before:combine(self.frame.dimen) or self.frame.dimen
    end)
    UIManager:setDirty(self, "ui")
end
function Sheet:onShow() UIManager:setDirty(self, function() return "ui", self.frame.dimen end); return true end
function Sheet:onCloseWidget() UIManager:setDirty(nil, function() return "ui", self.frame.dimen end) end
function Sheet:onTapClose(_, ges)
    if ges.pos:notIntersectWith(self.frame.dimen) then self:onClose() end
    return true
end
function Sheet:onHomePressed() return self:onClose() end
function Sheet:onClose()
    UIManager:close(self)
    if self.on_close then self.on_close() end
    return true
end

function kit.sheet(build, on_close, at_top)
    local sheet = Sheet:new{ build = build, on_close = on_close, at_top = at_top }
    UIManager:show(sheet)
    return sheet
end

--- One line of text entry above the keyboard. on_done gets the trimmed text, never an empty one
-- unless opts.optional.
-- opts: hint, text, action (the button's word); for forms also label (above the
-- field), note (below it), secret (masked, kept untrimmed), lines (default 1),
-- on_leave(text) when closed without the button.
function kit.prompt(opts, on_done)
    local input
    local masked = opts.secret
    local sheet = Sheet:new{
        is_always_active = true, -- the keyboard is the top window; taps beside it still reach us
        lift = function() return input:getKeyboardDimen().h end,
        on_close = function()
            input:onCloseKeyboard()
            if opts.on_leave then opts.on_leave(input:getText()) end
        end,
        build = function(width, sheet)
            local function done()
                local text = input:getText()
                if not opts.secret then text = util.trim(text) end
                if text == "" and not opts.optional then return end
                opts.on_leave = nil
                sheet:onClose()
                on_done(text)
            end
            local button = kit.button(opts.action, done)
            local input_w = width - button:getSize().w - theme.gap.l
            if input then -- "Show" was tapped
                input.text_type = masked and "password" or nil
                input:setText(input:getText(), true)
            else
                input = require("ui/widget/inputtext"):new{
                    parent = sheet, text = opts.text or "", hint = opts.hint, width = input_w, face = kit.face("body"),
                    bordersize = 0, padding = 0, margin = 0, enter_callback = done,
                    text_type = masked and "password" or nil, show_password_toggle = false,
                }
                if opts.lines then
                    input.height = opts.lines * input.height
                    input:setText(opts.text or "", true)
                end
            end
            local field = kit.row{
                align = "bottom",
                kit.col{ input, kit.v("xs"), kit.rule(input_w, theme.black, theme.u(1)) }, kit.h("l"), button,
            }
            if not opts.label then return field end
            local toggle = opts.secret and kit.target(kit.text(masked and "Show" or "Hide", "body"), function()
                masked = not masked
                sheet:update()
            end) or kit.row{}
            if opts.keys then
                table.insert(toggle, kit.target(kit.text("Clear", "body"), function() input:setText("") end))
                table.insert(toggle, kit.h("m"))
            end
            for _, key in ipairs(opts.keys or {}) do -- the keyboard hides these behind holds and layers
                table.insert(toggle, kit.target(kit.text(key, "book_l"), function() input:addChars(key) end))
            end
            return kit.col{
                kit.spread(width, kit.text(opts.label, "strong", { width = input_w }), toggle, theme.touch),
                kit.v("s"), field,
                kit.v(opts.note and "m" or 0),
                opts.note and kit.para(opts.note, "small", width, { color = theme.secondary }) or kit.v(0),
            }
        end,
        onKeyboardClosed = function(self) self:onClose() end,
    }
    UIManager:show(sheet)
    input:onShowKeyboard()
    return sheet
end

--- A sentence and up to two words. actions = { { label, fn }, ... }, primary last.
-- choice(width, sheet), if any, returns a widget to show between them.
function kit.ask(message, actions, choice)
    return kit.sheet(function(width, sheet)
        local buttons = kit.row{}
        for i, action in ipairs(actions) do
            local function run()
                sheet:onClose()
                if action[2] then action[2]() end
            end
            if i > 1 then table.insert(buttons, kit.h("l")) end
            table.insert(buttons, i == #actions and kit.button(action[1], run)
                or kit.target(kit.text(action[1], "body"), run))
        end
        return kit.col{
            kit.para(message, "body", width), kit.v("l"),
            choice and kit.col{ choice(width, sheet), kit.v("l") } or kit.v(0),
            kit.spread(width, kit.h(0), buttons),
        }
    end)
end

--- Static "work is happening" line; returns set(text) and close().
function kit.busy(message)
    local box
    local function show(text)
        local old = box
        box = Sheet:new{ build = function(width) return kit.para(text, "body", width) end }
        box.onTapClose = function() return true end
        UIManager:show(box)
        if old then UIManager:close(old) end
        UIManager:forceRePaint()
    end
    show(message)
    return show, function() UIManager:close(box) end
end

return kit
