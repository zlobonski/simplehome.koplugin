--[[--
Centered Reading Calendar Modal for Simple Home v2.
- Matches Simple Home's 2px solid-bordered, 6px-radius centered shadcn modal
- Live queries KOReader's statistics.sqlite3 per month & per day
- Working Prev/Next month navigation (down to earliest stats month, up to current month)
- High-contrast accessible double-ring selection halo (2px white gap + 2px black ring)
  unmistakably visible on empty, light, mid, AND solid-black dates
- No Less/More legend clutter; clean monthly active-days & total duration summary
- Zero-waste full-width day footer:
    * 0 books: "Dec 19   No reading logged"
    * 1 book:  Single straight line "Dec 6 · Animal Farm   52m · 36 pg"
    * 2+ books: Full-width date/total header + top 2 book rows + tappable "+N more ›"
      drilling into a paginated full-day breakdown list inside the same modal
--]]--

local Blitbuffer = require("ffi/blitbuffer")
local CenterContainer = require("ui/widget/container/centercontainer")
local DataStorage = require("datastorage")
local Device = require("device")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local InputContainer = require("ui/widget/container/inputcontainer")
local LeftContainer = require("ui/widget/container/leftcontainer")
local LineWidget = require("ui/widget/linewidget")
local RightContainer = require("ui/widget/container/rightcontainer")
local SQ3 = require("lua-ljsqlite3/init")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local Widget = require("ui/widget/widget")
local lfs = require("libs/libkoreader-lfs")
local _ = require("gettext")

local UIKit = require("simplehome_uikit")
local Screen = Device.screen

local MONTH_NAMES = {
    _("January"), _("February"), _("March"), _("April"),
    _("May"), _("June"), _("July"), _("August"),
    _("September"), _("October"), _("November"), _("December"),
}

local MONTH_SHORT = {
    _("Jan"), _("Feb"), _("Mar"), _("Apr"),
    _("May"), _("Jun"), _("Jul"), _("Aug"),
    _("Sep"), _("Oct"), _("Nov"), _("Dec"),
}

local function booksPerDetailPage()
    return (UIKit.logicalHeight() < 480) and 4 or 7
end

local function formatCompactMin(sec)
    sec = tonumber(sec) or 0
    if sec <= 0 then return "0m" end
    if sec < 60 then return "1m" end
    local mins = math.floor(sec / 60 + 0.5)
    if mins < 60 then
        return string.format("%dm", mins)
    end
    local h = math.floor(mins / 60)
    local m = mins % 60
    if m == 0 then
        return string.format("%dh", h)
    end
    return string.format("%dh %dm", h, m)
end

local function daysInMonth(year, month)
    -- Day 0 of next month gives last day of current month
    local ny, nm = year, month + 1
    if nm > 12 then ny = ny + 1; nm = 1 end
    local ts = os.time({ year = ny, month = nm, day = 0, hour = 12 })
    return tonumber(os.date("%d", ts)) or 30
end

local function firstDayOffset(year, month, week_start)
    -- os.date("%w") returns 0=Sun, 1=Mon, ..., 6=Sat
    local ts = os.time({ year = year, month = month, day = 1, hour = 12 })
    local w = tonumber(os.date("%w", ts)) or 0
    if week_start == "sunday" then
        return w
    end
    -- Monday-first: Mon=0, Tue=1, ..., Sun=6
    return (w + 6) % 7
end

-- ---------------------------------------------------------------------------
-- Live SQLite Queries against KOReader statistics.sqlite3
-- ---------------------------------------------------------------------------
local function getEarliestYearMonth()
    local now_t = os.date("*t")
    local cur_y, cur_m = now_t.year, now_t.month
    local db_path = DataStorage:getSettingsDir() .. "/statistics.sqlite3"
    if lfs.attributes(db_path, "mode") ~= "file" then
        return cur_y, cur_m
    end
    local ok, conn = pcall(SQ3.open, db_path)
    if not ok or not conn then
        return cur_y, cur_m
    end
    local min_y, min_m = cur_y, cur_m
    pcall(function()
        local ym = conn:rowexec([[
            SELECT strftime('%Y-%m', MIN(start_time), 'unixepoch', 'localtime')
            FROM page_stat_data
            WHERE duration > 0;
        ]])
        if type(ym) == "string" then
            local y, m = ym:match("^(%d%d%d%d)%-(%d%d)$")
            if y and m then
                min_y, min_m = tonumber(y), tonumber(m)
            end
        end
    end)
    pcall(conn.close, conn)
    return min_y, min_m
end

local function queryMonthReadingLog(year, month)
    local log = {} -- log[day_num] = { total_sec, total_pages, books = { { title, sec, pages }, ... } }
    local active_days = 0
    local month_sec = 0

    local db_path = DataStorage:getSettingsDir() .. "/statistics.sqlite3"
    if lfs.attributes(db_path, "mode") ~= "file" then
        return log, active_days, month_sec
    end
    local ok, conn = pcall(SQ3.open, db_path)
    if not ok or not conn then
        return log, active_days, month_sec
    end

    local ym = string.format("%04d-%02d", year, month)
    pcall(function()
        local sql = string.format([[
            SELECT CAST(strftime('%%d', p.start_time, 'unixepoch', 'localtime') AS INTEGER) AS d,
                   COALESCE(b.title, 'Untitled') AS title,
                   SUM(p.duration) AS dur,
                   COUNT(DISTINCT p.page) AS pgs
            FROM page_stat_data p
            LEFT JOIN book b ON b.id = p.id_book
            WHERE strftime('%%Y-%%m', p.start_time, 'unixepoch', 'localtime') = '%s'
              AND p.duration > 0
            GROUP BY d, p.id_book
            ORDER BY d ASC, dur DESC;
        ]], ym)
        local res = conn:exec(sql)
        if res and res[1] then
            for i = 1, #res[1] do
                local d = tonumber(res[1][i])
                local title = tostring(res[2][i] or _("Untitled"))
                local dur = tonumber(res[3][i]) or 0
                local pgs = tonumber(res[4][i]) or 0
                if d and dur > 0 then
                    if not log[d] then
                        log[d] = { total_sec = 0, total_pages = 0, books = {} }
                        active_days = active_days + 1
                    end
                    log[d].total_sec = log[d].total_sec + dur
                    log[d].total_pages = log[d].total_pages + pgs
                    month_sec = month_sec + dur
                    table.insert(log[d].books, {
                        title = title,
                        sec = dur,
                        pages = pgs,
                    })
                end
            end
        end
    end)

    pcall(conn.close, conn)
    return log, active_days, month_sec
end

-- ---------------------------------------------------------------------------
-- Widget: CalendarDayCell (monochrome E-Ink heat cell + accessible double-ring)
-- ---------------------------------------------------------------------------
local CalendarDayCell = Widget:extend{
    day = 1,
    total_sec = 0,
    is_today = false,
    is_selected = false,
    cell_w = 48,
    cell_h = 44,
}

function CalendarDayCell:init()
    self.dimen = Geom:new{ w = self.cell_w, h = self.cell_h }
    local mins = (self.total_sec or 0) / 60
    self._heat = 0 -- 0=none, 1=light (<20m), 2=mid (20-39m), 3=dark (>=40m)
    if mins >= 40 then
        self._heat = 3
    elseif mins >= 20 then
        self._heat = 2
    elseif self.total_sec > 0 then
        self._heat = 1
    end

    local fg
    if self._heat == 3 then
        fg = UIKit.COLOR.BG
    elseif self._heat > 0 then
        fg = UIKit.COLOR.INK
    else
        fg = UIKit.COLOR.QUIET
    end

    self._lbl = TextWidget:new{
        text = tostring(self.day),
        face = UIKit.face(self._heat > 0 and "semibold" or "light", 13),
        fgcolor = fg,
    }
end

function CalendarDayCell:getSize()
    return self.dimen
end

function CalendarDayCell:paintTo(bb, x, y)
    local w, h = self.cell_w, self.cell_h
    -- Inset inner box by 4px so the accessible double-ring halo fits cleanly inside cell bounds
    local inset = Screen:scaleBySize(3)
    local ix, iy = x + inset, y + inset
    local iw, ih = w - 2 * inset, h - 2 * inset
    local r = Screen:scaleBySize(4)

    -- Accessible double-ring selection halo (unmistakable even on solid-black heat=3 dates!)
    if self.is_selected then
        local outer_r = Screen:scaleBySize(6)
        local ring_w = math.max(2, Screen:scaleBySize(2))
        bb:paintRoundedRect(x, y, w, h, UIKit.COLOR.BG, outer_r)
        bb:paintBorder(x, y, w, h, ring_w, UIKit.COLOR.INK, outer_r, true)
    end

    -- Heat fill inside the inner day square
    if self._heat == 3 then
        bb:paintRoundedRect(ix, iy, iw, ih, UIKit.COLOR.INK, r)
    elseif self._heat == 2 then
        bb:paintRoundedRect(ix, iy, iw, ih, UIKit.COLOR.LINE, r)
    elseif self._heat == 1 then
        bb:paintRoundedRect(ix, iy, iw, ih, Blitbuffer.COLOR_GRAY_D, r)
    elseif self.is_today and not self.is_selected then
        -- Subtle crisp outline on Today when empty & unselected
        bb:paintBorder(ix, iy, iw, ih, math.max(1, Screen:scaleBySize(1)), UIKit.COLOR.MUTED, r, true)
    end

    if self.is_today and not self.is_selected and self._heat > 0 and self._heat < 3 then
        bb:paintBorder(ix, iy, iw, ih, math.max(1, Screen:scaleBySize(1)), UIKit.COLOR.INK, r, true)
    end

    local lsz = self._lbl:getSize()
    local lx = x + math.floor((w - lsz.w) / 2)
    local ly = y + math.floor((h - lsz.h) / 2)
    self._lbl:paintTo(bb, lx, ly)
end

-- ---------------------------------------------------------------------------
-- Main Centered CalendarDialog Widget
-- ---------------------------------------------------------------------------
local CalendarDialog = InputContainer:extend{
    week_start = "monday", -- "monday" | "sunday"
    on_close = nil,
}

function CalendarDialog:init()
    self.screen_w = Screen:getWidth()
    self.screen_h = Screen:getHeight()
    self.dimen = Geom:new{ x = 0, y = 0, w = self.screen_w, h = self.screen_h }

    self.modal_w = UIKit.modalWidth(0.80, 0.92)
    self._disposables = {}

    local now_t = os.date("*t")
    self.today_year = now_t.year
    self.today_month = now_t.month
    self.today_day = now_t.day

    self.cur_year = self.today_year
    self.cur_month = self.today_month
    self.min_year, self.min_month = getEarliestYearMonth()

    self.show_all_books = false
    self.detail_page = 1

    self:_loadMonth(self.today_day)

    if Device:hasKeys() or Device:isAndroid() then
        self.key_events = {
            Back     = { { Device.input.group.Back } },
            PrevMon  = { { "LPgBack" }, { "RPgBack" } },
            NextMon  = { { "LPgFwd" },  { "RPgFwd" } },
        }
    end

    self.ges_events = {
        TapOutside = {
            GestureRange:new{
                ges = "tap",
                range = function() return self.dimen end,
            },
        },
        SwipeMonth = {
            GestureRange:new{
                ges = "swipe",
                range = function() return self.dimen end,
            },
        },
    }

    self:rebuild()
end

function CalendarDialog:onScreenResize(dimen)
    self.screen_w = Screen:getWidth()
    self.screen_h = Screen:getHeight()
    self.dimen = Geom:new{ x = 0, y = 0, w = self.screen_w, h = self.screen_h }
    self.modal_w = UIKit.modalWidth(0.80, 0.92)
    self:rebuild()
    UIManager:setDirty("all", "ui")
end

function CalendarDialog:_freeDisposables()
    if self._disposables then
        for _, w in ipairs(self._disposables) do
            if w and w.free then pcall(w.free, w) end
        end
    end
    self._disposables = {}
end

function CalendarDialog:onCloseWidget()
    self:_freeDisposables()
end

function CalendarDialog:_icon(name, size, variant)
    local ic = UIKit.icon(name, size, variant)
    table.insert(self._disposables, ic)
    return ic
end

function CalendarDialog:_canPrevMonth()
    -- Always allow stepping back at least 12 months or to earliest recorded stats month
    local floor_y = math.min(self.min_year, self.today_year - 1)
    local floor_m = (floor_y == self.min_year) and self.min_month or self.today_month
    return (self.cur_year > floor_y) or (self.cur_year == floor_y and self.cur_month > floor_m)
end

function CalendarDialog:_canNextMonth()
    return (self.cur_year < self.today_year) or (self.cur_year == self.today_year and self.cur_month < self.today_month)
end

function CalendarDialog:_loadMonth(preferred_day)
    self.month_log, self.active_days, self.month_sec = queryMonthReadingLog(self.cur_year, self.cur_month)
    local ndays = daysInMonth(self.cur_year, self.cur_month)
    if preferred_day and preferred_day >= 1 and preferred_day <= ndays then
        self.selected_day = preferred_day
    elseif self.cur_year == self.today_year and self.cur_month == self.today_month then
        self.selected_day = self.today_day
    else
        -- Pick most recent active day in that month, else day 1
        local latest = nil
        for d = ndays, 1, -1 do
            if self.month_log[d] then latest = d; break end
        end
        self.selected_day = latest or 1
    end
    self.show_all_books = false
    self.detail_page = 1
end

function CalendarDialog:stepMonth(delta)
    if delta < 0 and not self:_canPrevMonth() then return false end
    if delta > 0 and not self:_canNextMonth() then return false end
    self.cur_month = self.cur_month + delta
    if self.cur_month < 1 then
        self.cur_month = 12
        self.cur_year = self.cur_year - 1
    elseif self.cur_month > 12 then
        self.cur_month = 1
        self.cur_year = self.cur_year + 1
    end
    self:_loadMonth(nil)
    self:rebuild()
    UIManager:setDirty("all", "ui")
    return true
end

function CalendarDialog:onPrevMon()
    if self.show_all_books then return false end
    return self:stepMonth(-1)
end

function CalendarDialog:onNextMon()
    if self.show_all_books then return false end
    return self:stepMonth(1)
end

function CalendarDialog:onSwipeMonth(_, ges)
    if self.show_all_books or not ges then return false end
    if ges.direction == "east" then
        return self:stepMonth(-1)
    elseif ges.direction == "west" then
        return self:stepMonth(1)
    end
    return false
end

function CalendarDialog:onBack()
    if self.show_all_books then
        self.show_all_books = false
        self:rebuild()
        UIManager:setDirty("all", "ui")
        return true
    end
    self:closeModal()
    return true
end

function CalendarDialog:onTapOutside(_, ges)
    if self.modal_frame and self.modal_frame.dimen and ges and ges.pos then
        if ges.pos:notIntersectWith(self.modal_frame.dimen) then
            self:closeModal()
            return true
        end
    end
    return true
end

function CalendarDialog:closeModal()
    UIManager:close(self)
    if self.on_close then
        self.on_close()
    end
end

-- ---------------------------------------------------------------------------
-- Header for Main Month View: ‹  December 2026  ›       ×
-- ---------------------------------------------------------------------------
function CalendarDialog:_buildMonthHeader(inner_w)
    local pad_h = Screen:scaleBySize(16)
    local pad_v = Screen:scaleBySize(12)
    local content_w = inner_w - 2 * pad_h
    local icon_sz = Screen:scaleBySize(17)

    local can_prev = self:_canPrevMonth()
    local can_next = self:_canNextMonth()

    local prev_btn = UIKit.TapZone:new{
        widget = FrameContainer:new{
            bordersize = 0,
            padding_left = 0,
            padding_right = Screen:scaleBySize(8),
            padding_top = Screen:scaleBySize(4),
            padding_bottom = Screen:scaleBySize(4),
            self:_icon("caret-left", icon_sz, can_prev and "ink" or "muted"),
        },
        hit_pad_x = Screen:scaleBySize(8),
        hit_pad_y = Screen:scaleBySize(10),
        on_tap = function() self:stepMonth(-1) end,
    }

    local title_w = TextWidget:new{
        text = string.format("%s %d", MONTH_NAMES[self.cur_month], self.cur_year),
        face = UIKit.face("semibold", 15),
        fgcolor = UIKit.COLOR.INK,
    }

    local next_btn = UIKit.TapZone:new{
        widget = FrameContainer:new{
            bordersize = 0,
            padding_left = Screen:scaleBySize(8),
            padding_right = Screen:scaleBySize(4),
            padding_top = Screen:scaleBySize(4),
            padding_bottom = Screen:scaleBySize(4),
            self:_icon("caret-right", icon_sz, can_next and "ink" or "muted"),
        },
        hit_pad_x = Screen:scaleBySize(8),
        hit_pad_y = Screen:scaleBySize(10),
        on_tap = function() self:stepMonth(1) end,
    }

    local title_box_w = math.min(
        Screen:scaleBySize(148),
        math.max(title_w:getSize().w + Screen:scaleBySize(12), Screen:scaleBySize(112))
    )
    local nav_grp = HorizontalGroup:new{
        align = "center",
        prev_btn,
        CenterContainer:new{
            dimen = Geom:new{ w = title_box_w, h = title_w:getSize().h },
            title_w,
        },
        next_btn,
    }

    local close_btn = UIKit.TapZone:new{
        widget = FrameContainer:new{
            bordersize = 0,
            padding_left = Screen:scaleBySize(8),
            padding_right = 0,
            padding_top = Screen:scaleBySize(4),
            padding_bottom = Screen:scaleBySize(4),
            self:_icon("x", Screen:scaleBySize(18), "ink"),
        },
        hit_pad_x = Screen:scaleBySize(8),
        hit_pad_y = Screen:scaleBySize(10),
        on_tap = function() self:closeModal() end,
    }

    local row_h = math.max(nav_grp:getSize().h, close_btn:getSize().h)
    local close_w = close_btn:getSize().w + Screen:scaleBySize(8)

    return VerticalGroup:new{
        align = "left",
        FrameContainer:new{
            bordersize = 0,
            padding_left = pad_h,
            padding_right = pad_h,
            padding_top = pad_v,
            padding_bottom = pad_v,
            HorizontalGroup:new{
                align = "center",
                LeftContainer:new{
                    dimen = Geom:new{ w = content_w - close_w, h = row_h },
                    nav_grp,
                },
                RightContainer:new{
                    dimen = Geom:new{ w = close_w, h = row_h },
                    close_btn,
                },
            },
        },
        LineWidget:new{
            dimen = Geom:new{ w = inner_w, h = Screen:scaleBySize(1) },
            background = UIKit.COLOR.SOFT_LINE,
        },
    }
end

-- ---------------------------------------------------------------------------
-- Zero-Waste Full-Width Day Detail Footer
--   0 books : "Dec 19                     No reading logged"
--   1 book  : "Dec 6 · Animal Farm             52m · 36 pg"
--   2+ books: "Dec 20                          1h 4m · 41 pg"
--             "The Myth of Sisyphus            18m · 12 pg"
--             "Animal Farm                     11m · 8 pg"
--             "+8 more                                  ›"
-- ---------------------------------------------------------------------------
function CalendarDialog:_buildDayFooter(inner_w)
    local pad_h = Screen:scaleBySize(16)
    local pad_v = Screen:scaleBySize(12)
    local content_w = inner_w - 2 * pad_h
    local d = self.selected_day
    local entry = self.month_log[d]
    local date_str = string.format("%s %d", MONTH_SHORT[self.cur_month], d)
    local is_today = (self.cur_year == self.today_year and self.cur_month == self.today_month and d == self.today_day)

    local footer_body
    if not entry or not entry.books or #entry.books == 0 then
        local left_w = TextWidget:new{
            text = is_today and (date_str .. " · " .. _("Today")) or date_str,
            face = UIKit.face("semibold", 13),
            fgcolor = UIKit.COLOR.INK,
        }
        local right_w = TextWidget:new{
            text = _("No reading logged"),
            face = UIKit.face("light", 12),
            fgcolor = UIKit.COLOR.QUIET,
        }
        local rh = math.max(left_w:getSize().h, right_w:getSize().h)
        local rw = right_w:getSize().w + Screen:scaleBySize(4)
        footer_body = HorizontalGroup:new{
            align = "center",
            LeftContainer:new{ dimen = Geom:new{ w = content_w - rw, h = rh }, left_w },
            RightContainer:new{ dimen = Geom:new{ w = rw, h = rh }, right_w },
        }
    elseif #entry.books == 1 then
        -- Single straight line: "Dec 6 · Animal Farm       52m · 36 pg"
        local b = entry.books[1]
        local dur_w = TextWidget:new{
            text = formatCompactMin(b.sec),
            face = UIKit.face("semibold", 13),
            fgcolor = UIKit.COLOR.INK,
        }
        local pg_w = TextWidget:new{
            text = string.format(" · %d %s", b.pages, _("pg")),
            face = UIKit.face("light", 12),
            fgcolor = UIKit.COLOR.QUIET,
        }
        local right_grp = HorizontalGroup:new{ align = "bottom", dur_w, pg_w }
        local rw = right_grp:getSize().w + Screen:scaleBySize(10)
        local lw = math.max(Screen:scaleBySize(80), content_w - rw)

        local date_lbl = TextWidget:new{
            text = date_str .. " · ",
            face = UIKit.face("semibold", 13),
            fgcolor = UIKit.COLOR.INK,
        }
        local title_max = math.max(Screen:scaleBySize(40), lw - date_lbl:getSize().w)
        local title_lbl = TextWidget:new{
            text = b.title,
            face = UIKit.face("regular", 13),
            fgcolor = UIKit.COLOR.BODY,
            max_width = title_max,
        }
        local left_grp = HorizontalGroup:new{ align = "bottom", date_lbl, title_lbl }
        local rh = math.max(left_grp:getSize().h, right_grp:getSize().h)

        footer_body = HorizontalGroup:new{
            align = "center",
            LeftContainer:new{ dimen = Geom:new{ w = lw, h = rh }, left_grp },
            RightContainer:new{ dimen = Geom:new{ w = rw, h = rh }, right_grp },
        }
    else
        -- 2+ books: Full-width date/total row + full-width per-book rows + "+N more ›" if > 2
        local items = { align = "left" }

        local hdr_date = TextWidget:new{
            text = is_today and (date_str .. " · " .. _("Today")) or date_str,
            face = UIKit.face("semibold", 13),
            fgcolor = UIKit.COLOR.INK,
        }
        local hdr_dur = TextWidget:new{
            text = formatCompactMin(entry.total_sec),
            face = UIKit.face("semibold", 13),
            fgcolor = UIKit.COLOR.INK,
        }
        local hdr_pg = TextWidget:new{
            text = string.format(" · %d %s", entry.total_pages, _("pg")),
            face = UIKit.face("light", 12),
            fgcolor = UIKit.COLOR.QUIET,
        }
        local hdr_right = HorizontalGroup:new{ align = "bottom", hdr_dur, hdr_pg }
        local hrw = hdr_right:getSize().w + Screen:scaleBySize(8)
        local hrh = math.max(hdr_date:getSize().h, hdr_right:getSize().h)

        table.insert(items, HorizontalGroup:new{
            align = "center",
            LeftContainer:new{ dimen = Geom:new{ w = content_w - hrw, h = hrh }, hdr_date },
            RightContainer:new{ dimen = Geom:new{ w = hrw, h = hrh }, hdr_right },
        })
        table.insert(items, VerticalSpan:new{ width = Screen:scaleBySize(8) })

        local show_n = math.min(2, #entry.books)
        for i = 1, show_n do
            local b = entry.books[i]
            if i > 1 then
                table.insert(items, VerticalSpan:new{ width = Screen:scaleBySize(5) })
            end
            local stat_w = TextWidget:new{
                text = string.format("%s · %d %s", formatCompactMin(b.sec), b.pages, _("pg")),
                face = UIKit.face("light", 12),
                fgcolor = UIKit.COLOR.QUIET,
            }
            local sw = stat_w:getSize().w + Screen:scaleBySize(10)
            local tw = math.max(Screen:scaleBySize(80), content_w - sw)
            local bt_w = TextWidget:new{
                text = b.title,
                face = UIKit.face("regular", 12.5),
                fgcolor = UIKit.COLOR.BODY,
                max_width = tw,
            }
            local brh = math.max(bt_w:getSize().h, stat_w:getSize().h)
            table.insert(items, HorizontalGroup:new{
                align = "center",
                LeftContainer:new{ dimen = Geom:new{ w = tw, h = brh }, bt_w },
                RightContainer:new{ dimen = Geom:new{ w = sw, h = brh }, stat_w },
            })
        end

        local extra = #entry.books - show_n
        if extra > 0 then
            table.insert(items, VerticalSpan:new{ width = Screen:scaleBySize(8) })
            table.insert(items, LineWidget:new{
                dimen = Geom:new{ w = content_w, h = Screen:scaleBySize(1) },
                background = UIKit.COLOR.SOFT_LINE,
            })
            local more_lbl = TextWidget:new{
                text = string.format(_("+%d more"), extra),
                face = UIKit.face("medium", 12.5),
                fgcolor = UIKit.COLOR.INK,
            }
            local caret = self:_icon("caret-right", Screen:scaleBySize(14), "ink")
            local mh = math.max(more_lbl:getSize().h, caret:getSize().h)
            local cw = caret:getSize().w + Screen:scaleBySize(4)
            table.insert(items, UIKit.TapZone:new{
                widget = FrameContainer:new{
                    bordersize = 0,
                    padding_left = 0,
                    padding_right = 0,
                    padding_top = Screen:scaleBySize(8),
                    padding_bottom = Screen:scaleBySize(2),
                    HorizontalGroup:new{
                        align = "center",
                        LeftContainer:new{ dimen = Geom:new{ w = content_w - cw, h = mh }, more_lbl },
                        RightContainer:new{ dimen = Geom:new{ w = cw, h = mh }, caret },
                    },
                },
                hit_pad_y = Screen:scaleBySize(6),
                on_tap = function()
                    self.show_all_books = true
                    self.detail_page = 1
                    self:rebuild()
                    UIManager:setDirty("all", "ui")
                end,
            })
        end

        footer_body = VerticalGroup:new(items)
    end

    return VerticalGroup:new{
        align = "left",
        LineWidget:new{
            dimen = Geom:new{ w = inner_w, h = Screen:scaleBySize(1) },
            background = UIKit.COLOR.SOFT_LINE,
        },
        FrameContainer:new{
            bordersize = 0,
            padding_left = pad_h,
            padding_right = pad_h,
            padding_top = pad_v,
            padding_bottom = pad_v,
            footer_body,
        },
    }
end

-- ---------------------------------------------------------------------------
-- Main Month Grid View
-- ---------------------------------------------------------------------------
function CalendarDialog:_buildMonthView(inner_w)
    local pad_h = Screen:scaleBySize(16)
    local content_w = inner_w - 2 * pad_h
    local col_gap = Screen:scaleBySize(4)
    local cell_w = math.floor((content_w - 6 * col_gap) / 7)
    local cell_h = Screen:scaleBySize(UIKit.logicalHeight() < 460 and 30 or 38)

    local weekdays = (self.week_start == "sunday")
        and { "S", "M", "T", "W", "T", "F", "S" }
        or  { "M", "T", "W", "T", "F", "S", "S" }

    -- Weekday header row
    local wk_items = { align = "center" }
    local wk_h = Screen:scaleBySize(18)
    for c = 1, 7 do
        if c > 1 then table.insert(wk_items, HorizontalSpan:new{ width = col_gap }) end
        table.insert(wk_items, CenterContainer:new{
            dimen = Geom:new{ w = cell_w, h = wk_h },
            TextWidget:new{
                text = weekdays[c],
                face = UIKit.face("medium", 11),
                fgcolor = UIKit.COLOR.QUIET,
            },
        })
    end

    -- Day grid rows
    local offset = firstDayOffset(self.cur_year, self.cur_month, self.week_start)
    local ndays = daysInMonth(self.cur_year, self.cur_month)
    local total_cells = offset + ndays
    local num_rows = math.ceil(total_cells / 7)

    local grid_items = {
        align = "left",
        HorizontalGroup:new(wk_items),
        VerticalSpan:new{ width = Screen:scaleBySize(6) },
    }

    for r = 0, num_rows - 1 do
        if r > 0 then
            table.insert(grid_items, VerticalSpan:new{ width = Screen:scaleBySize(4) })
        end
        local row_items = { align = "center" }
        for c = 0, 6 do
            if c > 0 then table.insert(row_items, HorizontalSpan:new{ width = col_gap }) end
            local slot = r * 7 + c
            local day = slot - offset + 1
            if day >= 1 and day <= ndays then
                local entry = self.month_log[day]
                local is_today = (self.cur_year == self.today_year and self.cur_month == self.today_month and day == self.today_day)
                local cell = CalendarDayCell:new{
                    day = day,
                    total_sec = entry and entry.total_sec or 0,
                    is_today = is_today,
                    is_selected = (self.selected_day == day),
                    cell_w = cell_w,
                    cell_h = cell_h,
                }
                table.insert(row_items, UIKit.TapZone:new{
                    widget = cell,
                    on_tap = function()
                        self.selected_day = day
                        self:rebuild()
                        UIManager:setDirty("all", "ui")
                    end,
                })
            else
                table.insert(row_items, HorizontalSpan:new{ width = cell_w })
            end
        end
        table.insert(grid_items, HorizontalGroup:new(row_items))
    end

    -- Quiet monthly summary (NO Less/More legend!)
    local day_word = (self.active_days == 1) and _("active day") or _("active days")
    local summary_text = string.format("%d %s · %s %s",
        self.active_days or 0, day_word, formatCompactMin(self.month_sec or 0), _("total"))
    table.insert(grid_items, VerticalSpan:new{ width = Screen:scaleBySize(10) })
    table.insert(grid_items, TextWidget:new{
        text = summary_text,
        face = UIKit.face("light", 11.5),
        fgcolor = UIKit.COLOR.QUIET,
    })

    return VerticalGroup:new{
        align = "left",
        self:_buildMonthHeader(inner_w),
        FrameContainer:new{
            bordersize = 0,
            padding_left = pad_h,
            padding_right = pad_h,
            padding_top = Screen:scaleBySize(12),
            padding_bottom = Screen:scaleBySize(10),
            VerticalGroup:new(grid_items),
        },
        self:_buildDayFooter(inner_w),
    }
end

-- ---------------------------------------------------------------------------
-- Drill-down Full Book Breakdown for Multi-Book Days (handles 10+ books cleanly)
-- ---------------------------------------------------------------------------
function CalendarDialog:_buildAllBooksView(inner_w)
    local pad_h = Screen:scaleBySize(16)
    local pad_v = Screen:scaleBySize(12)
    local content_w = inner_w - 2 * pad_h
    local icon_sz = Screen:scaleBySize(18)

    local d = self.selected_day
    local entry = self.month_log[d] or { total_sec = 0, total_pages = 0, books = {} }
    local date_str = string.format("%s %d", MONTH_SHORT[self.cur_month], d)

    local back_btn = UIKit.TapZone:new{
        widget = FrameContainer:new{
            bordersize = 0,
            padding_left = 0,
            padding_right = Screen:scaleBySize(8),
            padding_top = Screen:scaleBySize(4),
            padding_bottom = Screen:scaleBySize(4),
            self:_icon("arrow-left", icon_sz, "ink"),
        },
        hit_pad_x = Screen:scaleBySize(8),
        hit_pad_y = Screen:scaleBySize(8),
        on_tap = function()
            self.show_all_books = false
            self:rebuild()
            UIManager:setDirty("all", "ui")
        end,
    }
    local title_w = TextWidget:new{
        text = date_str,
        face = UIKit.face("semibold", 15),
        fgcolor = UIKit.COLOR.INK,
    }
    local left_grp = HorizontalGroup:new{ align = "center", back_btn, title_w }

    local total_lbl = TextWidget:new{
        text = string.format("%s · %d %s", formatCompactMin(entry.total_sec), entry.total_pages, _("pg")),
        face = UIKit.face("regular", 12.5),
        fgcolor = UIKit.COLOR.MUTED,
    }
    local close_btn = UIKit.TapZone:new{
        widget = FrameContainer:new{
            bordersize = 0,
            padding_left = Screen:scaleBySize(10),
            padding_right = 0,
            padding_top = Screen:scaleBySize(4),
            padding_bottom = Screen:scaleBySize(4),
            self:_icon("x", icon_sz, "ink"),
        },
        hit_pad_x = Screen:scaleBySize(8),
        hit_pad_y = Screen:scaleBySize(8),
        on_tap = function() self:closeModal() end,
    }
    local right_grp = HorizontalGroup:new{ align = "center", total_lbl, close_btn }
    local rh = math.max(left_grp:getSize().h, right_grp:getSize().h)
    local rw = right_grp:getSize().w + Screen:scaleBySize(6)

    local header = VerticalGroup:new{
        align = "left",
        FrameContainer:new{
            bordersize = 0,
            padding_left = pad_h,
            padding_right = pad_h,
            padding_top = pad_v,
            padding_bottom = pad_v,
            HorizontalGroup:new{
                align = "center",
                LeftContainer:new{ dimen = Geom:new{ w = content_w - rw, h = rh }, left_grp },
                RightContainer:new{ dimen = Geom:new{ w = rw, h = rh }, right_grp },
            },
        },
        LineWidget:new{
            dimen = Geom:new{ w = inner_w, h = Screen:scaleBySize(1) },
            background = UIKit.COLOR.SOFT_LINE,
        },
    }

    local books = entry.books or {}
    local per_page = booksPerDetailPage()
    local total_pages = math.max(1, math.ceil(#books / per_page))
    if self.detail_page > total_pages then self.detail_page = total_pages end
    if self.detail_page < 1 then self.detail_page = 1 end

    local start_i = (self.detail_page - 1) * per_page + 1
    local end_i = math.min(#books, start_i + per_page - 1)

    local list_items = { align = "left" }
    for i = start_i, end_i do
        local b = books[i]
        if i > start_i then
            table.insert(list_items, LineWidget:new{
                dimen = Geom:new{ w = content_w, h = Screen:scaleBySize(1) },
                background = UIKit.COLOR.SOFT_LINE,
            })
        end
        local dur_w = TextWidget:new{
            text = formatCompactMin(b.sec),
            face = UIKit.face("semibold", 12.5),
            fgcolor = UIKit.COLOR.INK,
        }
        local pg_w = TextWidget:new{
            text = string.format(" · %d %s", b.pages, _("pg")),
            face = UIKit.face("light", 12),
            fgcolor = UIKit.COLOR.QUIET,
        }
        local stat_grp = HorizontalGroup:new{ align = "bottom", dur_w, pg_w }
        local sw = stat_grp:getSize().w + Screen:scaleBySize(10)
        local tw = math.max(Screen:scaleBySize(80), content_w - sw)
        local bt_w = TextWidget:new{
            text = b.title,
            face = UIKit.face("medium", 13),
            fgcolor = UIKit.COLOR.INK,
            max_width = tw,
        }
        local brh = math.max(bt_w:getSize().h, stat_grp:getSize().h)
        table.insert(list_items, FrameContainer:new{
            bordersize = 0,
            padding_left = 0,
            padding_right = 0,
            padding_top = Screen:scaleBySize(10),
            padding_bottom = Screen:scaleBySize(10),
            HorizontalGroup:new{
                align = "center",
                LeftContainer:new{ dimen = Geom:new{ w = tw, h = brh }, bt_w },
                RightContainer:new{ dimen = Geom:new{ w = sw, h = brh }, stat_grp },
            },
        })
    end

    local view_items = {
        align = "left",
        header,
        FrameContainer:new{
            bordersize = 0,
            padding_left = pad_h,
            padding_right = pad_h,
            padding_top = Screen:scaleBySize(4),
            padding_bottom = Screen:scaleBySize(4),
            VerticalGroup:new(list_items),
        },
    }

    if total_pages > 1 then
        local prev_b = UIKit.TapZone:new{
            widget = TextWidget:new{
                text = _("‹ Prev"),
                face = UIKit.face("medium", 12),
                fgcolor = self.detail_page > 1 and UIKit.COLOR.INK or UIKit.COLOR.LINE,
            },
            hit_pad_x = Screen:scaleBySize(8),
            hit_pad_y = Screen:scaleBySize(8),
            on_tap = function()
                if self.detail_page > 1 then
                    self.detail_page = self.detail_page - 1
                    self:rebuild()
                    UIManager:setDirty("all", "ui")
                end
            end,
        }
        local pg_lbl = TextWidget:new{
            text = string.format("%d / %d", self.detail_page, total_pages),
            face = UIKit.face("light", 11.5),
            fgcolor = UIKit.COLOR.QUIET,
        }
        local next_b = UIKit.TapZone:new{
            widget = TextWidget:new{
                text = _("Next ›"),
                face = UIKit.face("medium", 12),
                fgcolor = self.detail_page < total_pages and UIKit.COLOR.INK or UIKit.COLOR.LINE,
            },
            hit_pad_x = Screen:scaleBySize(8),
            hit_pad_y = Screen:scaleBySize(8),
            on_tap = function()
                if self.detail_page < total_pages then
                    self.detail_page = self.detail_page + 1
                    self:rebuild()
                    UIManager:setDirty("all", "ui")
                end
            end,
        }
        local ph = math.max(prev_b:getSize().h, next_b:getSize().h)
        local side_w = math.floor(content_w * 0.32)
        table.insert(view_items, LineWidget:new{
            dimen = Geom:new{ w = inner_w, h = Screen:scaleBySize(1) },
            background = UIKit.COLOR.SOFT_LINE,
        })
        table.insert(view_items, FrameContainer:new{
            bordersize = 0,
            padding_left = pad_h,
            padding_right = pad_h,
            padding_top = Screen:scaleBySize(10),
            padding_bottom = Screen:scaleBySize(10),
            HorizontalGroup:new{
                align = "center",
                LeftContainer:new{ dimen = Geom:new{ w = side_w, h = ph }, prev_b },
                CenterContainer:new{ dimen = Geom:new{ w = content_w - 2 * side_w, h = ph }, pg_lbl },
                RightContainer:new{ dimen = Geom:new{ w = side_w, h = ph }, next_b },
            },
        })
    end

    return VerticalGroup:new(view_items)
end

function CalendarDialog:rebuild()
    self:_freeDisposables()
    local border_px = math.max(2, Screen:scaleBySize(2))
    local inner_w = self.modal_w - 2 * border_px

    local content = self.show_all_books
        and self:_buildAllBooksView(inner_w)
        or  self:_buildMonthView(inner_w)

    self.modal_frame = UIKit.ModalFrame:new{
        content = content,
        width = self.modal_w,
        border_px = border_px,
    }

    self[1] = CenterContainer:new{
        dimen = Geom:new{ w = self.screen_w, h = self.screen_h },
        self.modal_frame,
    }
end

return CalendarDialog
