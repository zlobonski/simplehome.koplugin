--[[--
Centered shadcn-style Settings Dialog (~78% screen width) for Simple Home v2.
Views (in-place drill-down inside one calm modal):
  - "settings" : 6 uniform rows (Cover Progress, Top Bar, Sort Books, Root Folders, Show Author, Genre Tags)
  - "progress" : Visual 2x2 Cover Progress cards (Full Edge / Small Pill / Diamond / Off) + Thin/Medium/Thick
  - "topbar"   : 3 uniform switches (Time, Wi-Fi Icon, Battery Percentage)
  - "sort"     : 3 clean checkmark rows (Recently Read, Title, Author)
  - "folders"  : Searchable, auto-saving Root Folders checklist under /storage/emulated/0
--]]--

local Blitbuffer = require("ffi/blitbuffer")
local CenterContainer = require("ui/widget/container/centercontainer")
local Device = require("device")
local DocumentRegistry = require("document/documentregistry")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local InputContainer = require("ui/widget/container/inputcontainer")
local InputDialog = require("ui/widget/inputdialog")
local LeftContainer = require("ui/widget/container/leftcontainer")
local LineWidget = require("ui/widget/linewidget")
local RightContainer = require("ui/widget/container/rightcontainer")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local Widget = require("ui/widget/widget")
local lfs = require("libs/libkoreader-lfs")
local _ = require("gettext")

local UIKit = require("simplehome_uikit")
local Screen = Device.screen

local STYLE_LABELS = {
    full    = _("Full Edge"),
    pill    = _("Small Pill"),
    diamond = _("Diamond"),
    off     = _("Off"),
}

local THICK_LABELS = {
    [1] = _("Thin"),
    [2] = _("Medium"),
    [3] = _("Thick"),
}

local SORT_LABELS = {
    recent = _("Recent"),
    title  = _("Title"),
    author = _("Author"),
}

local STORAGE_ROOT = UIKit.getStorageRoot()

local function foldersPerPage()
    return (UIKit.logicalHeight() < 480) and 4 or 6
end

-- ---------------------------------------------------------------------------
-- Helper: Count supported books inside a folder (capped depth for speed)
-- ---------------------------------------------------------------------------
local function countBooksInDir(dir, depth)
    if depth > 3 then return 0 end
    local ok, iter, dir_obj = pcall(lfs.dir, dir)
    if not ok then return 0 end
    local count = 0
    for entry in iter, dir_obj do
        if entry ~= "." and entry ~= ".." and entry:sub(1, 1) ~= "." and not entry:match("%.sdr$") then
            local full = dir .. "/" .. entry
            local mode = lfs.attributes(full, "mode")
            if mode == "directory" and not UIKit.SYSTEM_NOISE_DIRS[entry] then
                count = count + countBooksInDir(full, depth + 1)
            elseif mode == "file" then
                if UIKit.isBookFile(full) then
                    count = count + 1
                end
            end
        end
    end
    return count
end

local function countDirectBooks(dir)
    local ok, iter, dir_obj = pcall(lfs.dir, dir)
    if not ok then return 0 end
    local count = 0
    for entry in iter, dir_obj do
        if entry ~= "." and entry ~= ".." and entry:sub(1, 1) ~= "." then
            local full = dir .. "/" .. entry
            if lfs.attributes(full, "mode") == "file" and UIKit.isBookFile(full) then
                count = count + 1
            end
        end
    end
    return count
end

-- Directories that are system/OEM noise on e-readers & phones (hide unless selected or has books)
local IGNORE_DIRS = UIKit.SYSTEM_NOISE_DIRS

local ALWAYS_HIDE_DIRS = {
    Android = true,
    koreader = true,
    system = true,
    ["System Volume Information"] = true,
}

local function discoverRootFolders(selected_set)
    local folders = {}
    local seen = {}

    local function addFolder(path, name, direct_only)
        if seen[path] then return end
        if lfs.attributes(path, "mode") ~= "directory" then return end
        local is_sel = selected_set[path] == true
        if ALWAYS_HIDE_DIRS[name] and not is_sel then
            return
        end
        seen[path] = true
        local cnt = direct_only and countDirectBooks(path) or countBooksInDir(path, 0)
        if IGNORE_DIRS[name] and not is_sel and cnt == 0 then
            return
        end
        table.insert(folders, {
            path = path,
            name = name,
            books = cnt,
        })
    end

    -- Include storage root itself if it holds loose books directly (e.g. Kobo /mnt/onboard, Kindle /mnt/us/documents)
    if selected_set[STORAGE_ROOT] or countDirectBooks(STORAGE_ROOT) > 0 then
        local rname = STORAGE_ROOT:match("([^/]+)$") or STORAGE_ROOT
        addFolder(STORAGE_ROOT, rname, true)
    end

    -- Include any already-selected folders even if nested
    for path, _ in pairs(selected_set) do
        local name = path:match("([^/]+)$") or path
        addFolder(path, name, path == STORAGE_ROOT)
    end

    -- Scan top-level directories inside user storage root
    local ok, iter, dir_obj = pcall(lfs.dir, STORAGE_ROOT)
    if ok then
        for entry in iter, dir_obj do
            if entry ~= "." and entry ~= ".." and entry:sub(1, 1) ~= "." then
                local full = STORAGE_ROOT .. "/" .. entry
                if lfs.attributes(full, "mode") == "directory" then
                    addFolder(full, entry, false)
                end
            end
        end
    end

    -- Sort: selected first, then folders with books, then alphabetical
    table.sort(folders, function(a, b)
        local sa = selected_set[a.path] == true
        local sb = selected_set[b.path] == true
        if sa ~= sb then return sa end
        if (a.books > 0) ~= (b.books > 0) then return a.books > 0 end
        if a.books ~= b.books then return a.books > b.books end
        return a.name:lower() < b.name:lower()
    end)

    return folders
end

-- ---------------------------------------------------------------------------
-- Widget: MiniCoverPreview (draws live miniature rectangular cover + bar style)
-- ---------------------------------------------------------------------------
local MiniCoverPreview = Widget:extend{
    style = "full",
    thickness = 2,
    w = nil,
    h = nil,
}

function MiniCoverPreview:init()
    self.w = self.w or Screen:scaleBySize(72)
    self.h = self.h or Screen:scaleBySize(54)
    self.dimen = Geom:new{ w = self.w, h = self.h }
end

function MiniCoverPreview:getSize()
    return self.dimen
end

function MiniCoverPreview:paintTo(bb, x, y)
    local w, h = self.w, self.h
    local bp = UIKit.px1()
    -- Sharp rectangular mini-cover body (subtle light-gray book artwork)
    bb:paintRect(x, y, w, h, Blitbuffer.COLOR_GRAY_3)
    bb:paintRect(x + bp, y + bp, w - 2 * bp, h - 2 * bp, Blitbuffer.COLOR_GRAY_D)
    -- Subtle decorative cover lines inside upper area
    local lx = x + Screen:scaleBySize(12)
    local lw = w - Screen:scaleBySize(24)
    bb:paintRect(lx, y + Screen:scaleBySize(13), lw, Screen:scaleBySize(3), UIKit.COLOR.MUTED)
    bb:paintRect(lx + Screen:scaleBySize(8), y + Screen:scaleBySize(20), lw - Screen:scaleBySize(16), Screen:scaleBySize(2), UIKit.COLOR.LINE)

    -- Live render of the exact Cover Progress bar style
    UIKit.paintCoverProgress(bb, x, y, w, h, 0.58, self.style, self.thickness)
end

-- ---------------------------------------------------------------------------
-- Main SettingsDialog Widget
-- ---------------------------------------------------------------------------
local SettingsDialog = InputContainer:extend{
    config = nil,               -- live config table owned by HomeScreen
    get_active_folders = nil,   -- function() -> array of active folder paths
    on_open_file_browser = nil, -- function() -> discoverable escape hatch to KOReader File Browser
    on_change = nil,            -- function(needs_rescan)
    on_close = nil,             -- function()
    view = "settings",          -- "settings" | "progress" | "topbar" | "sort" | "folders"
}

function SettingsDialog:init()
    self.screen_w = Screen:getWidth()
    self.screen_h = Screen:getHeight()
    self.dimen = Geom:new{ x = 0, y = 0, w = self.screen_w, h = self.screen_h }

    self.modal_w = UIKit.modalWidth(0.78, 0.90)
    self.folder_query = ""
    self.folder_page = 1
    self.folders_changed = false
    self._folder_cache = nil
    self._disposables = {}

    if Device:hasKeys() or Device:isAndroid() then
        self.key_events = {
            Back = { { Device.input.group.Back } },
        }
    end

    self.ges_events = {
        TapOutside = {
            GestureRange:new{
                ges = "tap",
                range = function() return self.dimen end,
            },
        },
    }

    self:rebuild()
end

function SettingsDialog:onScreenResize(dimen)
    self.screen_w = Screen:getWidth()
    self.screen_h = Screen:getHeight()
    self.dimen = Geom:new{ x = 0, y = 0, w = self.screen_w, h = self.screen_h }
    self.modal_w = UIKit.modalWidth(0.78, 0.90)
    self:rebuild()
    UIManager:setDirty("all", "ui")
end

function SettingsDialog:_freeDisposables()
    if self._disposables then
        for _, w in ipairs(self._disposables) do
            if w and w.free then
                pcall(w.free, w)
            end
        end
    end
    self._disposables = {}
end

function SettingsDialog:onCloseWidget()
    self:_freeDisposables()
end

function SettingsDialog:onBack()
    if self.view ~= "settings" then
        self:goBackToRoot()
        return true
    end
    self:closeModal()
    return true
end

function SettingsDialog:onTapOutside(_, ges)
    if self.modal_frame and self.modal_frame.dimen and ges and ges.pos then
        if ges.pos:notIntersectWith(self.modal_frame.dimen) then
            self:closeModal()
            return true
        end
    end
    return true
end

function SettingsDialog:goBackToRoot()
    local rescan = self.folders_changed
    self.folders_changed = false
    self.view = "settings"
    if rescan and self.on_change then
        self.on_change(true)
    end
    self:rebuild()
    UIManager:setDirty("all", "ui")
end

function SettingsDialog:closeModal()
    local rescan = self.folders_changed
    self.folders_changed = false
    UIManager:close(self)
    if rescan and self.on_change then
        self.on_change(true)
    end
    if self.on_close then
        self.on_close()
    end
end

function SettingsDialog:_notifyChange(needs_rescan)
    if self.on_change then
        self.on_change(needs_rescan == true)
    end
    self:rebuild()
    UIManager:setDirty("all", "ui")
end

function SettingsDialog:_icon(name, size, variant)
    local ic = UIKit.icon(name, size, variant)
    table.insert(self._disposables, ic)
    return ic
end

function SettingsDialog:_topBarSummary()
    local cfg = self.config
    local active = {}
    if cfg.top_time then table.insert(active, _("Time")) end
    if cfg.top_wifi then table.insert(active, _("Wi-Fi")) end
    if cfg.top_battery then table.insert(active, _("Battery")) end
    if #active == 3 then return _("All visible") end
    if #active == 0 then return _("Hidden") end
    return table.concat(active, " · ")
end

function SettingsDialog:_selectedFolderSet()
    local set = {}
    local list = self.config.root_folders
    if type(list) == "table" and #list > 0 then
        for _, p in ipairs(list) do set[p] = true end
    elseif self.get_active_folders then
        for _, p in ipairs(self.get_active_folders()) do set[p] = true end
    end
    return set
end

function SettingsDialog:_activeFolderCount()
    local n = 0
    for _ in pairs(self:_selectedFolderSet()) do n = n + 1 end
    return n
end

function SettingsDialog:_buildHeader(inner_w, title, show_back)
    local pad_h = Screen:scaleBySize(16)
    local pad_v = Screen:scaleBySize(12)
    local icon_sz = Screen:scaleBySize(18)

    local title_w = TextWidget:new{
        text = title,
        face = UIKit.face("semibold", 15),
        fgcolor = UIKit.COLOR.INK,
    }

    local close_btn = UIKit.TapZone:new{
        widget = FrameContainer:new{
            bordersize = 0,
            padding_left = Screen:scaleBySize(8),
            padding_right = 0,
            padding_top = Screen:scaleBySize(4),
            padding_bottom = Screen:scaleBySize(4),
            self:_icon("x", icon_sz, "ink"),
        },
        hit_pad_x = Screen:scaleBySize(8),
        hit_pad_y = Screen:scaleBySize(8),
        on_tap = function() self:closeModal() end,
    }

    local left_slot
    if show_back then
        left_slot = UIKit.TapZone:new{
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
            on_tap = function() self:goBackToRoot() end,
        }
    else
        left_slot = HorizontalSpan:new{ width = 1 }
    end

    -- Exact symmetrical 3-slot header: title sits in the dead horizontal middle center
    local content_w = inner_w - 2 * pad_h
    local side_w = math.max(close_btn:getSize().w, show_back and left_slot:getSize().w or 0) + Screen:scaleBySize(8)
    local center_w = math.max(Screen:scaleBySize(80), content_w - 2 * side_w)
    local row_h = math.max(title_w:getSize().h, close_btn:getSize().h, show_back and left_slot:getSize().h or 0)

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
                    dimen = Geom:new{ w = side_w, h = row_h },
                    left_slot,
                },
                CenterContainer:new{
                    dimen = Geom:new{ w = center_w, h = row_h },
                    title_w,
                },
                RightContainer:new{
                    dimen = Geom:new{ w = side_w, h = row_h },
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

function SettingsDialog:_buildNavRow(inner_w, label, value, on_tap, add_top_line)
    local pad_h = Screen:scaleBySize(16)
    local pad_v = Screen:scaleBySize(14)
    local content_w = inner_w - 2 * pad_h

    local lbl_w = TextWidget:new{
        text = label,
        face = UIKit.face("medium", 14),
        fgcolor = UIKit.COLOR.INK,
    }
    local val_w = TextWidget:new{
        text = value,
        face = UIKit.face("regular", 13),
        fgcolor = UIKit.COLOR.MUTED,
    }
    local caret = self:_icon("caret-right", Screen:scaleBySize(14), "muted")
    local right_grp = HorizontalGroup:new{
        align = "center",
        val_w,
        HorizontalSpan:new{ width = Screen:scaleBySize(6) },
        caret,
    }

    local row_h = math.max(lbl_w:getSize().h, right_grp:getSize().h)
    local right_w = right_grp:getSize().w + Screen:scaleBySize(4)
    local left_w = math.max(Screen:scaleBySize(80), content_w - right_w)

    local row = UIKit.TapZone:new{
        widget = FrameContainer:new{
            bordersize = 0,
            padding_left = pad_h,
            padding_right = pad_h,
            padding_top = pad_v,
            padding_bottom = pad_v,
            HorizontalGroup:new{
                align = "center",
                LeftContainer:new{
                    dimen = Geom:new{ w = left_w, h = row_h },
                    lbl_w,
                },
                RightContainer:new{
                    dimen = Geom:new{ w = right_w, h = row_h },
                    right_grp,
                },
            },
        },
        on_tap = on_tap,
    }

    if not add_top_line then
        return row
    end
    return VerticalGroup:new{
        align = "left",
        LineWidget:new{
            dimen = Geom:new{ w = inner_w, h = Screen:scaleBySize(1) },
            background = UIKit.COLOR.SOFT_LINE,
        },
        row,
    }
end

function SettingsDialog:_buildSwitchRow(inner_w, label, key, add_top_line)
    local pad_h = Screen:scaleBySize(16)
    local pad_v = Screen:scaleBySize(13)
    local content_w = inner_w - 2 * pad_h

    local lbl_w = TextWidget:new{
        text = label,
        face = UIKit.face("medium", 14),
        fgcolor = UIKit.COLOR.INK,
    }
    local sw = UIKit.ShadcnSwitch:new{
        checked = self.config[key] == true,
    }
    local row_h = math.max(lbl_w:getSize().h, sw:getSize().h)
    local right_w = sw:getSize().w + Screen:scaleBySize(4)
    local left_w = math.max(Screen:scaleBySize(80), content_w - right_w)

    local row = UIKit.TapZone:new{
        widget = FrameContainer:new{
            bordersize = 0,
            padding_left = pad_h,
            padding_right = pad_h,
            padding_top = pad_v,
            padding_bottom = pad_v,
            HorizontalGroup:new{
                align = "center",
                LeftContainer:new{
                    dimen = Geom:new{ w = left_w, h = row_h },
                    lbl_w,
                },
                RightContainer:new{
                    dimen = Geom:new{ w = right_w, h = row_h },
                    sw,
                },
            },
        },
        on_tap = function()
            self.config[key] = not self.config[key]
            self:_notifyChange(false)
        end,
    }

    if not add_top_line then
        return row
    end
    return VerticalGroup:new{
        align = "left",
        LineWidget:new{
            dimen = Geom:new{ w = inner_w, h = Screen:scaleBySize(1) },
            background = UIKit.COLOR.SOFT_LINE,
        },
        row,
    }
end

-- ---------------------------------------------------------------------------
-- View 1: Root Settings (6 uniform calm rows)
-- ---------------------------------------------------------------------------
function SettingsDialog:_buildRootView(inner_w)
    local cfg = self.config
    local prog_val = cfg.bar_style == "off"
        and _("Off")
        or (STYLE_LABELS[cfg.bar_style] or _("Full Edge")) .. " · " .. (THICK_LABELS[cfg.bar_thickness] or _("Medium"))
    local sort_val = SORT_LABELS[cfg.sort_by] or _("Recent")
    local fcount = self:_activeFolderCount()
    local folder_val = string.format("%d %s", fcount, _("active"))

    local function makeBand()
        return VerticalGroup:new{
            align = "left",
            LineWidget:new{
                dimen = Geom:new{ w = inner_w, h = Screen:scaleBySize(1) },
                background = UIKit.COLOR.SOFT_LINE,
            },
            LineWidget:new{
                dimen = Geom:new{ w = inner_w, h = Screen:scaleBySize(6) },
                background = Blitbuffer.COLOR_GRAY_E,
            },
            LineWidget:new{
                dimen = Geom:new{ w = inner_w, h = Screen:scaleBySize(1) },
                background = UIKit.COLOR.SOFT_LINE,
            },
        }
    end

    local root_items = {
        align = "left",
        self:_buildHeader(inner_w, _("Settings"), false),
        self:_buildNavRow(inner_w, _("Progress Bar"), prog_val, function()
            self.view = "progress"
            self:rebuild()
            UIManager:setDirty("all", "ui")
        end, false),
        self:_buildNavRow(inner_w, _("Top Bar"), self:_topBarSummary(), function()
            self.view = "topbar"
            self:rebuild()
            UIManager:setDirty("all", "ui")
        end, true),
        self:_buildNavRow(inner_w, _("Sort Books"), sort_val, function()
            self.view = "sort"
            self:rebuild()
            UIManager:setDirty("all", "ui")
        end, true),
        self:_buildNavRow(inner_w, _("Root Folders"), folder_val, function()
            self.view = "folders"
            self.folder_page = 1
            self._folder_cache = nil
            self:rebuild()
            UIManager:setDirty("all", "ui")
        end, true),
        makeBand(),
        self:_buildSwitchRow(inner_w, _("Show Author"), "show_author", false),
        self:_buildSwitchRow(inner_w, _("Genre Tags"), "show_genres", true),
    }

    if self.on_open_file_browser then
        table.insert(root_items, makeBand())
        table.insert(root_items, self:_buildNavRow(inner_w, _("Open File Browser"), "", function()
            local cb = self.on_open_file_browser
            self:closeModal()
            if cb then cb() end
        end, false))
    end

    return VerticalGroup:new(root_items)
end

-- ---------------------------------------------------------------------------
-- View 2: Cover Progress (Visual 2x2 Cards + Thin / Medium / Thick)
-- ---------------------------------------------------------------------------
function SettingsDialog:_buildProgressView(inner_w)
    local cfg = self.config
    local pad = Screen:scaleBySize(16)
    local gap = Screen:scaleBySize(12)
    local content_w = inner_w - 2 * pad
    local card_w = math.floor((content_w - gap) / 2)
    local r_ctrl = UIKit.radiusControl()

    local function makeStyleCard(key, label)
        local active = (cfg.bar_style == key)
        local preview = MiniCoverPreview:new{
            style = key,
            thickness = cfg.bar_thickness,
            w = Screen:scaleBySize(82),
            h = Screen:scaleBySize(60),
        }
        local lbl = TextWidget:new{
            text = label,
            face = UIKit.face(active and "semibold" or "regular", 13),
            fgcolor = active and UIKit.COLOR.INK or UIKit.COLOR.MUTED,
        }
        local card_inner = VerticalGroup:new{
            align = "center",
            preview,
            VerticalSpan:new{ width = Screen:scaleBySize(10) },
            lbl,
        }
        local bsize = active and math.max(2, Screen:scaleBySize(2)) or math.max(1, Screen:scaleBySize(1))
        local inner_box_w = card_w - 2 * bsize
        local card_h = card_inner:getSize().h + Screen:scaleBySize(24)

        local frame = FrameContainer:new{
            bordersize = bsize,
            color = active and UIKit.COLOR.INK or UIKit.COLOR.LINE,
            background = UIKit.COLOR.BG,
            radius = r_ctrl,
            padding = 0,
            CenterContainer:new{
                dimen = Geom:new{ w = inner_box_w, h = card_h },
                card_inner,
            },
        }
        return UIKit.TapZone:new{
            widget = frame,
            on_tap = function()
                cfg.bar_style = key
                self:_notifyChange(false)
            end,
        }
    end

    local row1 = HorizontalGroup:new{
        align = "top",
        makeStyleCard("full", _("Full Edge")),
        HorizontalSpan:new{ width = gap },
        makeStyleCard("pill", _("Small Pill")),
    }
    local row2 = HorizontalGroup:new{
        align = "top",
        makeStyleCard("diamond", _("Diamond")),
        HorizontalSpan:new{ width = gap },
        makeStyleCard("off", _("Off")),
    }

    local body_items = {
        align = "left",
        row1,
        VerticalSpan:new{ width = gap },
        row2,
    }

    if cfg.bar_style ~= "off" then
        table.insert(body_items, VerticalSpan:new{ width = Screen:scaleBySize(18) })
        table.insert(body_items, TextWidget:new{
            text = _("LINE WEIGHT"),
            face = UIKit.face("medium", 11),
            fgcolor = UIKit.COLOR.MUTED,
        })
        table.insert(body_items, VerticalSpan:new{ width = Screen:scaleBySize(8) })

        local seg_pad = Screen:scaleBySize(3)
        local seg_border = math.max(1, Screen:scaleBySize(1))
        local seg_inner_w = content_w - 2 * (seg_pad + seg_border)
        local seg_btn_w = math.floor(seg_inner_w / 3)
        local seg_btn_h = Screen:scaleBySize(32)

        local seg_items = { align = "center" }
        for _, n in ipairs({ 1, 2, 3 }) do
            local act = (cfg.bar_thickness == n)
            local btn_box = FrameContainer:new{
                bordersize = 0,
                background = act and UIKit.COLOR.INK or UIKit.COLOR.BG,
                radius = Screen:scaleBySize(3),
                padding = 0,
                CenterContainer:new{
                    dimen = Geom:new{ w = seg_btn_w, h = seg_btn_h },
                    TextWidget:new{
                        text = THICK_LABELS[n],
                        face = UIKit.face(act and "medium" or "regular", 13),
                        fgcolor = act and UIKit.COLOR.BG or UIKit.COLOR.MUTED,
                    },
                },
            }
            table.insert(seg_items, UIKit.TapZone:new{
                widget = btn_box,
                on_tap = function()
                    cfg.bar_thickness = n
                    self:_notifyChange(false)
                end,
            })
        end

        local seg_frame = FrameContainer:new{
            bordersize = seg_border,
            color = UIKit.COLOR.LINE,
            background = UIKit.COLOR.BG,
            radius = r_ctrl,
            padding = seg_pad,
            HorizontalGroup:new(seg_items),
        }
        table.insert(body_items, seg_frame)
    end

    return VerticalGroup:new{
        align = "left",
        self:_buildHeader(inner_w, _("Progress Bar"), true),
        FrameContainer:new{
            bordersize = 0,
            padding = pad,
            VerticalGroup:new(body_items),
        },
    }
end

-- ---------------------------------------------------------------------------
-- View 3: Top Bar (3 uniform switches: Time, Wi-Fi Icon, Battery Percentage)
-- ---------------------------------------------------------------------------
function SettingsDialog:_buildTopBarView(inner_w)
    return VerticalGroup:new{
        align = "left",
        self:_buildHeader(inner_w, _("Top Bar"), true),
        self:_buildSwitchRow(inner_w, _("Time"), "top_time", false),
        self:_buildSwitchRow(inner_w, _("Wi-Fi Icon"), "top_wifi", true),
        self:_buildSwitchRow(inner_w, _("Battery Percentage"), "top_battery", true),
    }
end

-- ---------------------------------------------------------------------------
-- View 4: Sort Books (3 clean checkmark rows)
-- ---------------------------------------------------------------------------
function SettingsDialog:_buildSortView(inner_w)
    local pad_h = Screen:scaleBySize(16)
    local pad_v = Screen:scaleBySize(14)
    local content_w = inner_w - 2 * pad_h
    local icon_sz = Screen:scaleBySize(16)

    local opts = {
        { key = "recent", label = _("Recently Read") },
        { key = "title",  label = _("Title (A–Z)") },
        { key = "author", label = _("Author (A–Z)") },
    }

    local items = {
        align = "left",
        self:_buildHeader(inner_w, _("Sort Books"), true),
    }

    for i, opt in ipairs(opts) do
        local active = (self.config.sort_by == opt.key)
        if i > 1 then
            table.insert(items, LineWidget:new{
                dimen = Geom:new{ w = inner_w, h = Screen:scaleBySize(1) },
                background = UIKit.COLOR.SOFT_LINE,
            })
        end
        local lbl_w = TextWidget:new{
            text = opt.label,
            face = UIKit.face(active and "semibold" or "regular", 14),
            fgcolor = UIKit.COLOR.INK,
        }
        local chk = active and self:_icon("check", icon_sz, "ink") or HorizontalSpan:new{ width = icon_sz }
        local row_h = math.max(lbl_w:getSize().h, icon_sz)
        local right_w = icon_sz + Screen:scaleBySize(4)
        local left_w = content_w - right_w

        table.insert(items, UIKit.TapZone:new{
            widget = FrameContainer:new{
                bordersize = 0,
                padding_left = pad_h,
                padding_right = pad_h,
                padding_top = pad_v,
                padding_bottom = pad_v,
                HorizontalGroup:new{
                    align = "center",
                    LeftContainer:new{
                        dimen = Geom:new{ w = left_w, h = row_h },
                        lbl_w,
                    },
                    RightContainer:new{
                        dimen = Geom:new{ w = right_w, h = row_h },
                        chk,
                    },
                },
            },
            on_tap = function()
                self.config.sort_by = opt.key
                self.view = "settings"
                self:_notifyChange(true)
            end,
        })
    end

    return VerticalGroup:new(items)
end

-- ---------------------------------------------------------------------------
-- View 5: Root Folders (Searchable, Auto-Saving Checklist)
-- ---------------------------------------------------------------------------
function SettingsDialog:_openFolderSearch()
    local input_dlg
    input_dlg = InputDialog:new{
        title = _("Search Root Folders"),
        input = self.folder_query,
        input_hint = _("Folder name (e.g. Books, Push)"),
        buttons = {
            {
                {
                    text = _("Clear"),
                    callback = function()
                        self.folder_query = ""
                        self.folder_page = 1
                        UIManager:close(input_dlg)
                        self:rebuild()
                        UIManager:setDirty("all", "ui")
                    end,
                },
                {
                    text = _("Filter"),
                    is_enter_default = true,
                    callback = function()
                        local val = input_dlg:getInputText() or ""
                        self.folder_query = val:gsub("^%s+", ""):gsub("%s+$", "")
                        self.folder_page = 1
                        UIManager:close(input_dlg)
                        self:rebuild()
                        UIManager:setDirty("all", "ui")
                    end,
                },
            },
        },
    }
    UIManager:show(input_dlg)
    input_dlg:onShowKeyboard()
end

function SettingsDialog:_toggleFolderPath(path)
    local set = self:_selectedFolderSet()
    if set[path] then
        set[path] = nil
    else
        set[path] = true
    end
    local updated = {}
    for p, _ in pairs(set) do
        table.insert(updated, p)
    end
    table.sort(updated)
    self.config.root_folders = updated
    self.folders_changed = true
    if self.on_change then
        self.on_change(false) -- persist immediately; full library rescan on Done/close
    end
    self:rebuild()
    UIManager:setDirty("all", "ui")
end

function SettingsDialog:_buildFoldersView(inner_w)
    local pad_h = Screen:scaleBySize(16)
    local content_w = inner_w - 2 * pad_h
    local r_ctrl = UIKit.radiusControl()

    local selected_set = self:_selectedFolderSet()
    if not self._folder_cache then
        self._folder_cache = discoverRootFolders(selected_set)
    end

    local q = self.folder_query:lower()
    local filtered = {}
    for _, fl in ipairs(self._folder_cache) do
        if q == "" or fl.name:lower():find(q, 1, true) or fl.path:lower():find(q, 1, true) then
            table.insert(filtered, fl)
        end
    end

    local per_page = foldersPerPage()
    local total_pages = math.max(1, math.ceil(#filtered / per_page))
    if self.folder_page > total_pages then self.folder_page = total_pages end
    if self.folder_page < 1 then self.folder_page = 1 end

    -- Search Bar
    local search_ic = self:_icon("magnifying-glass", Screen:scaleBySize(15), "muted")
    local has_q = self.folder_query ~= ""
    local search_lbl = TextWidget:new{
        text = has_q and self.folder_query or _("Search folders..."),
        face = UIKit.face("regular", 13),
        fgcolor = has_q and UIKit.COLOR.INK or UIKit.COLOR.QUIET,
        max_width = content_w - Screen:scaleBySize(64),
    }

    local search_inner_w = content_w - Screen:scaleBySize(22)
    local search_h = Screen:scaleBySize(22)
    local clear_w = 0
    local clear_btn = nil
    if has_q then
        clear_btn = UIKit.TapZone:new{
            widget = self:_icon("x", Screen:scaleBySize(14), "muted"),
            hit_pad_x = Screen:scaleBySize(8),
            hit_pad_y = Screen:scaleBySize(8),
            on_tap = function()
                self.folder_query = ""
                self.folder_page = 1
                self:rebuild()
                UIManager:setDirty("all", "ui")
            end,
        }
        clear_w = clear_btn:getSize().w + Screen:scaleBySize(6)
    end

    local search_tap = UIKit.TapZone:new{
        widget = LeftContainer:new{
            dimen = Geom:new{ w = search_inner_w - clear_w, h = search_h },
            HorizontalGroup:new{
                align = "center",
                search_ic,
                HorizontalSpan:new{ width = Screen:scaleBySize(8) },
                search_lbl,
            },
        },
        on_tap = function() self:_openFolderSearch() end,
    }

    local search_row_items = { align = "center", search_tap }
    if clear_btn then
        table.insert(search_row_items, RightContainer:new{
            dimen = Geom:new{ w = clear_w, h = search_h },
            clear_btn,
        })
    end

    local search_box = FrameContainer:new{
        bordersize = math.max(1, Screen:scaleBySize(1)),
        color = has_q and UIKit.COLOR.INK or UIKit.COLOR.LINE,
        background = UIKit.COLOR.BG,
        radius = r_ctrl,
        padding_left = Screen:scaleBySize(10),
        padding_right = Screen:scaleBySize(10),
        padding_top = Screen:scaleBySize(7),
        padding_bottom = Screen:scaleBySize(7),
        HorizontalGroup:new(search_row_items),
    }

    -- Folder Rows
    local list_items = { align = "left" }
    local start_i = (self.folder_page - 1) * per_page + 1
    local end_i = math.min(#filtered, start_i + per_page - 1)

    if #filtered == 0 then
        table.insert(list_items, CenterContainer:new{
            dimen = Geom:new{ w = content_w, h = Screen:scaleBySize(96) },
            TextWidget:new{
                text = _("No matching folders"),
                face = UIKit.face("regular", 13),
                fgcolor = UIKit.COLOR.QUIET,
            },
        })
    else
        for idx = start_i, end_i do
            local fl = filtered[idx]
            local is_chk = selected_set[fl.path] == true
            if idx > start_i then
                table.insert(list_items, LineWidget:new{
                    dimen = Geom:new{ w = content_w, h = Screen:scaleBySize(1) },
                    background = UIKit.COLOR.SOFT_LINE,
                })
            end

            local cb = UIKit.ShadcnCheckbox:new{ checked = is_chk }
            table.insert(self._disposables, cb)
            local fic = self:_icon("folder", Screen:scaleBySize(17), "ink")

            local count_w = TextWidget:new{
                text = tostring(fl.books),
                face = UIKit.face("regular", 13),
                fgcolor = UIKit.COLOR.MUTED,
            }
            local right_w = math.max(Screen:scaleBySize(32), count_w:getSize().w + Screen:scaleBySize(8))
            local text_max_w = math.max(Screen:scaleBySize(80), content_w - right_w - cb:getSize().w - fic:getSize().w - Screen:scaleBySize(22))

            local name_w = TextWidget:new{
                text = fl.name,
                face = UIKit.face("medium", 13),
                fgcolor = UIKit.COLOR.INK,
                max_width = text_max_w,
            }
            local path_w = TextWidget:new{
                text = fl.path,
                face = UIKit.face("light", 11),
                fgcolor = UIKit.COLOR.QUIET,
                max_width = text_max_w,
            }
            local left_grp = HorizontalGroup:new{
                align = "center",
                cb,
                HorizontalSpan:new{ width = Screen:scaleBySize(10) },
                fic,
                HorizontalSpan:new{ width = Screen:scaleBySize(8) },
                VerticalGroup:new{
                    align = "left",
                    name_w,
                    VerticalSpan:new{ width = Screen:scaleBySize(2) },
                    path_w,
                },
            }

            local row_h = left_grp:getSize().h
            local row_tap = UIKit.TapZone:new{
                widget = FrameContainer:new{
                    bordersize = 0,
                    padding_left = 0,
                    padding_right = 0,
                    padding_top = Screen:scaleBySize(10),
                    padding_bottom = Screen:scaleBySize(10),
                    HorizontalGroup:new{
                        align = "center",
                        LeftContainer:new{
                            dimen = Geom:new{ w = content_w - right_w, h = row_h },
                            left_grp,
                        },
                        RightContainer:new{
                            dimen = Geom:new{ w = right_w, h = row_h },
                            count_w,
                        },
                    },
                },
                on_tap = function()
                    self:_toggleFolderPath(fl.path)
                end,
            }
            table.insert(list_items, row_tap)
        end
    end

    -- Subtle pagination row ONLY if > 6 folders
    if total_pages > 1 then
        local prev_btn = UIKit.TapZone:new{
            widget = TextWidget:new{
                text = _("‹ Prev"),
                face = UIKit.face("medium", 12),
                fgcolor = self.folder_page > 1 and UIKit.COLOR.INK or UIKit.COLOR.LINE,
            },
            hit_pad_x = Screen:scaleBySize(8),
            hit_pad_y = Screen:scaleBySize(6),
            on_tap = function()
                if self.folder_page > 1 then
                    self.folder_page = self.folder_page - 1
                    self:rebuild()
                    UIManager:setDirty("all", "ui")
                end
            end,
        }
        local page_lbl = TextWidget:new{
            text = string.format("%d / %d", self.folder_page, total_pages),
            face = UIKit.face("light", 11),
            fgcolor = UIKit.COLOR.QUIET,
        }
        local next_btn = UIKit.TapZone:new{
            widget = TextWidget:new{
                text = _("Next ›"),
                face = UIKit.face("medium", 12),
                fgcolor = self.folder_page < total_pages and UIKit.COLOR.INK or UIKit.COLOR.LINE,
            },
            hit_pad_x = Screen:scaleBySize(8),
            hit_pad_y = Screen:scaleBySize(6),
            on_tap = function()
                if self.folder_page < total_pages then
                    self.folder_page = self.folder_page + 1
                    self:rebuild()
                    UIManager:setDirty("all", "ui")
                end
            end,
        }
        local ph = math.max(prev_btn:getSize().h, next_btn:getSize().h)
        local side_w = math.floor(content_w * 0.32)
        local mid_w = content_w - 2 * side_w
        table.insert(list_items, LineWidget:new{
            dimen = Geom:new{ w = content_w, h = Screen:scaleBySize(1) },
            background = UIKit.COLOR.SOFT_LINE,
        })
        table.insert(list_items, FrameContainer:new{
            bordersize = 0,
            padding_top = Screen:scaleBySize(8),
            padding_bottom = Screen:scaleBySize(4),
            padding_left = 0,
            padding_right = 0,
            HorizontalGroup:new{
                align = "center",
                LeftContainer:new{ dimen = Geom:new{ w = side_w, h = ph }, prev_btn },
                CenterContainer:new{ dimen = Geom:new{ w = mid_w, h = ph }, page_lbl },
                RightContainer:new{ dimen = Geom:new{ w = side_w, h = ph }, next_btn },
            },
        })
    end

    -- Footer: Auto-saved count + Done button
    local sel_n = self:_activeFolderCount()
    local status_lbl = TextWidget:new{
        text = string.format(_("Auto-saved · %d selected"), sel_n),
        face = UIKit.face("regular", 12),
        fgcolor = UIKit.COLOR.MUTED,
    }
    local done_btn = UIKit.TapZone:new{
        widget = FrameContainer:new{
            bordersize = 0,
            background = UIKit.COLOR.INK,
            radius = r_ctrl,
            padding_left = Screen:scaleBySize(14),
            padding_right = Screen:scaleBySize(14),
            padding_top = Screen:scaleBySize(7),
            padding_bottom = Screen:scaleBySize(7),
            TextWidget:new{
                text = _("Done"),
                face = UIKit.face("medium", 13),
                fgcolor = UIKit.COLOR.BG,
            },
        },
        on_tap = function() self:goBackToRoot() end,
    }
    local fh = math.max(status_lbl:getSize().h, done_btn:getSize().h)
    local done_w = done_btn:getSize().w + Screen:scaleBySize(8)

    local footer = VerticalGroup:new{
        align = "left",
        LineWidget:new{
            dimen = Geom:new{ w = inner_w, h = Screen:scaleBySize(1) },
            background = UIKit.COLOR.SOFT_LINE,
        },
        FrameContainer:new{
            bordersize = 0,
            padding_left = pad_h,
            padding_right = pad_h,
            padding_top = Screen:scaleBySize(10),
            padding_bottom = Screen:scaleBySize(10),
            HorizontalGroup:new{
                align = "center",
                LeftContainer:new{
                    dimen = Geom:new{ w = content_w - done_w, h = fh },
                    status_lbl,
                },
                RightContainer:new{
                    dimen = Geom:new{ w = done_w, h = fh },
                    done_btn,
                },
            },
        },
    }

    return VerticalGroup:new{
        align = "left",
        self:_buildHeader(inner_w, _("Root Folders"), true),
        FrameContainer:new{
            bordersize = 0,
            padding_left = pad_h,
            padding_right = pad_h,
            padding_top = Screen:scaleBySize(12),
            padding_bottom = Screen:scaleBySize(6),
            search_box,
        },
        FrameContainer:new{
            bordersize = 0,
            padding_left = pad_h,
            padding_right = pad_h,
            padding_top = Screen:scaleBySize(2),
            padding_bottom = Screen:scaleBySize(6),
            VerticalGroup:new(list_items),
        },
        footer,
    }
end

function SettingsDialog:rebuild()
    self:_freeDisposables()
    local border_px = math.max(2, Screen:scaleBySize(2))
    local inner_w = self.modal_w - 2 * border_px

    local content
    if self.view == "progress" then
        content = self:_buildProgressView(inner_w)
    elseif self.view == "topbar" then
        content = self:_buildTopBarView(inner_w)
    elseif self.view == "sort" then
        content = self:_buildSortView(inner_w)
    elseif self.view == "folders" then
        content = self:_buildFoldersView(inner_w)
    else
        content = self:_buildRootView(inner_w)
    end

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

return SettingsDialog
