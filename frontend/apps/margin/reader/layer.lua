--[[-- What lies over the page: a toolbar at the top edge, a sheet at the bottom one,
or a small bar beside some text. A tap on the page puts it away, and so does holding a word, which then gets selected.

    Layer.show(ui, { top = function(screen_width) .. end, bottom = function(width) .. end,
        beside = { boxes = { screen rectangles }, actions = { { icon, label, fn }, ... } },
        on_close = .. })
]]

local BottomContainer = require("ui/widget/container/bottomcontainer")
local Device = require("device")
local Event = require("ui/event")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local InputContainer = require("ui/widget/container/inputcontainer")
local OverlapGroup = require("ui/widget/overlapgroup")
local UIManager = require("ui/uimanager")
local kit = require("apps/margin/kit")
local theme = require("apps/margin/theme")
local Input = Device.input
local Screen = Device.screen

local Layer = InputContainer:extend{}

function Layer:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = Screen:getWidth(), h = Screen:getHeight() }
    self.ges_events.TapOut = { GestureRange:new{ ges = "tap", range = self.dimen } }
    self.ges_events.HoldOut = { GestureRange:new{ ges = "hold", range = self.dimen } }
    if Device:hasKeys() then
        self.key_events.Close = { { Input.group.Back } }
        self.key_events.PressMenu = { { "Menu" } }
        self.key_events.TurnForward = { { Input.group.PgFwd } }
        self.key_events.TurnBack = { { Input.group.PgBack } }
    end
    self:layout()
end

--- The small bar: above the text, else below it, never on it unless it fills the page.
function Layer:bar()
    local row = kit.row{}
    for i, action in ipairs(self.beside.actions) do
        if i > 1 then table.insert(row, kit.rule(theme.hairline, theme.rule, theme.u(36))) end
        table.insert(row, kit.action(action[1], action[2], function()
            self:onClose()
            action[3]()
        end, { width = theme.u(88) }))
    end
    local bar = kit.outline(row, { radius = theme.u(12) })
    local size, gap = bar:getSize(), theme.gap.m
    local text
    for _, box in ipairs(self.beside.boxes) do
        text = text and text:combine(Geom:new(box)) or Geom:new{ x = box.x, y = box.y, w = box.w, h = box.h }
    end
    text = text or Geom:new{ x = 0, y = 0, w = self.dimen.w, h = 0 }
    local y = text.y - gap - size.h
    if y < gap then y = text.y + text.h + gap end
    y = math.min(y, self.dimen.h - gap - size.h)
    local x = text.x + math.floor((text.w - size.w) / 2)
    bar.overlap_offset = { math.max(theme.margin, math.min(x, self.dimen.w - theme.margin - size.w)), y }
    return bar
end

function Layer:layout()
    local width = self.dimen.w
    local edge = kit.rule(width, theme.black, theme.u(1))
    local function frame(content)
        return FrameContainer:new{ background = theme.white, bordersize = 0, padding = 0, margin = 0, content }
    end
    if self[1] then self[1]:free() end
    self.head = self.top and frame(kit.col{ self.top(width, self), edge })
    self.foot = self.bottom and frame(kit.col{
        edge, kit.v("l"),
        kit.row{ kit.h(theme.margin), self.bottom(width - 2 * theme.margin, self), kit.h(theme.margin) }, kit.v("l"),
    })
    self.float = self.beside and self:bar()
    self[1] = OverlapGroup:new{
        dimen = self.dimen:copy(),
        self.head or kit.v(0),
        self.foot and BottomContainer:new{ dimen = self.dimen:copy(), self.foot } or kit.v(0),
        self.float or kit.v(0),
    }
end

local PARTS = { "head", "foot", "float" }

--- Refreshes the bars and nothing between them. `before`: what they covered last.
function Layer:refresh(before)
    for _, part in ipairs(PARTS) do
        local old = before and before[part]
        if self[part] or old then
            UIManager:setDirty(self, function()
                local now = self[part] and self[part].dimen
                return "ui", old and now and old:combine(now) or now or old
            end)
        end
    end
end

function Layer:covered()
    local out = {}
    for _, part in ipairs(PARTS) do out[part] = self[part] and self[part].dimen end
    return out
end

function Layer:update()
    local before = self:covered()
    self:layout()
    -- The page has to come back where a taller sheet was.
    UIManager:setDirty(self.ui.dialog, "ui", before.foot or before.head)
    self:refresh(before)
end

function Layer:onShow() self:refresh(); return true end

function Layer:covers(pos)
    for _, dimen in pairs(self:covered()) do
        if pos:intersectWith(dimen) then return true end
    end
end

function Layer:onTapOut(_, ges) return self:covers(ges.pos) or self:onClose() end

--- Holding a word selects it, whatever is in the way.
function Layer:onHoldOut(_, ges)
    if self:covers(ges.pos) then return true end
    self:onClose()
    return self.ui:handleEvent(Event:new("Gesture", ges))
end

function Layer:onClose()
    if self.closed then return true end
    self.closed = true
    UIManager:close(self)
    for _, dimen in pairs(self:covered()) do UIManager:setDirty(self.ui.dialog, "ui", dimen) end
    if self.on_close then self.on_close() end
    return true
end

function Layer:onHomePressed() return self:onClose() end
function Layer:onPressMenu() return self:onClose() end
function Layer:onTurnForward() self:onClose(); self.ui:handleEvent(Event:new("GotoViewRel", 1)); return true end
function Layer:onTurnBack() self:onClose(); self.ui:handleEvent(Event:new("GotoViewRel", -1)); return true end

function Layer.show(ui, opts)
    opts.ui = ui
    local layer = Layer:new(opts)
    UIManager:show(layer)
    return layer
end

return Layer
