--[[--
UI Kit & E-Ink Design System tokens for Simple Home v2.
- 8px spatial rhythm, 0/4/6px radius grammar
- Bundled Inter static weights (Light 300 .. Bold 700) with safe Noto fallback
- Unified 100% Phosphor Regular SVG icon loader
- Custom crisp E-Ink widgets (TapZone, PillProgressBar, CoverProgress, ShadcnSwitch, ShadcnCheckbox, ModalFrame)
--]]--

local Blitbuffer = require("ffi/blitbuffer")
local DataStorage = require("datastorage")
local Device = require("device")
local Font = require("ui/font")
local FontList = require("fontlist")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local IconWidget = require("ui/widget/iconwidget")
local InputContainer = require("ui/widget/container/inputcontainer")
local Widget = require("ui/widget/widget")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local lfs = require("libs/libkoreader-lfs")

local Screen = Device.screen

local UIKit = {}

-- Resolve plugin directory reliably
local function resolvePluginDir()
    local info = debug.getinfo(1, "S")
    if info and info.source then
        local dir = info.source:match("^@(.+)/[^/]+$")
        if dir and lfs.attributes(dir, "mode") == "directory" then
            return dir
        end
    end
    return DataStorage:getDataDir() .. "/plugins/simplehome.koplugin"
end

UIKit.PLUGIN_DIR = resolvePluginDir()
UIKit.FONTS_DIR = UIKit.PLUGIN_DIR .. "/fonts"
UIKit.ICONS_DIR = UIKit.PLUGIN_DIR .. "/icons"

-- ---------------------------------------------------------------------------
-- Cross-Device Responsive Helpers (E-Ink 3:4, Android Phones, Tablets, Landscape)
-- ---------------------------------------------------------------------------
function UIKit.dpiScale()
    return math.max(1, Screen:scaleBySize(100)) / 100
end

function UIKit.logicalWidth()
    return Screen:getWidth() / UIKit.dpiScale()
end

function UIKit.logicalHeight()
    return Screen:getHeight() / UIKit.dpiScale()
end

-- True on portrait Android phones (~360-450 dp wide); false on 6"+ e-readers (572+ dp) & tablets
function UIKit.isNarrow()
    return UIKit.logicalWidth() < 480
end

function UIKit.isLandscape()
    return Screen:getWidth() > Screen:getHeight()
end

-- Smooth typography scale: 1.00 on e-readers/tablets, 0.80..0.95 on narrow portrait phones
function UIKit.fontScale()
    local lw = UIKit.logicalWidth()
    if lw >= 480 then return 1.0 end
    return math.max(0.80, math.min(0.95, lw / 460))
end

-- Crisp physical 1px hairline (exact 1px @ 212 DPI Poke 4 Lite, 2px @ 440 DPI Android phone)
function UIKit.px1()
    return math.max(1, math.floor(Screen:scaleBySize(0.75) + 0.5))
end

-- Responsive centered modal width (78-80% on e-readers, 90-92% on phones, capped on tablets/landscape)
function UIKit.modalWidth(reader_ratio, phone_ratio)
    local sw = Screen:getWidth()
    local lw = UIKit.logicalWidth()
    if lw < 480 then
        return math.floor(sw * (phone_ratio or 0.90))
    elseif lw > 650 then
        return math.min(math.floor(sw * (reader_ratio or 0.78)), Screen:scaleBySize(480))
    end
    return math.floor(sw * (reader_ratio or 0.78))
end

-- Canonical user storage root across Android phones, Boox, Kobo, Kindle, PocketBook, Linux
function UIKit.getStorageRoot()
    local candidates = {
        "/storage/emulated/0", -- Android phones & Boox e-readers
        "/mnt/onboard",        -- Kobo
        "/mnt/us/documents",   -- Kindle
        "/mnt/us",             -- Kindle fallback
        "/mnt/ext1",           -- PocketBook
    }
    for _, p in ipairs(candidates) do
        if lfs.attributes(p, "mode") == "directory" then
            return p
        end
    end
    if Device.home_dir and lfs.attributes(Device.home_dir, "mode") == "directory" then
        return Device.home_dir
    end
    local home = os.getenv("HOME")
    if home and lfs.attributes(home, "mode") == "directory" then
        return home
    end
    return DataStorage:getFullDataDir()
end

-- ---------------------------------------------------------------------------
-- Book-Only File Filter & Smart Default Folder Auto-Detection
-- Excludes standalone PNG/JPG/WEBP/SVG images so screenshots never pollute Home
-- ---------------------------------------------------------------------------
local BOOK_EXTENSIONS = {
    epub = true, pdf = true, mobi = true, azw = true, azw3 = true,
    kf8 = true, prc = true, fb2 = true, djvu = true, djv = true,
    cbz = true, cbr = true, cbt = true, cb7 = true,
    txt = true, md = true, rtf = true, doc = true, docx = true,
    odt = true, chm = true, pdb = true, xps = true, oxps = true,
    html = true, htm = true, xhtml = true, lit = true, tcr = true,
}

UIKit.SYSTEM_NOISE_DIRS = {
    Android = true, Alarms = true, Audiobooks = true, ColorOS = true,
    DCIM = true, Fonts = true, MIUI = true, Movies = true, Music = true,
    Notifications = true, OnePlus = true, Pictures = true, Pixel = true,
    Podcasts = true, Recordings = true, Ringtones = true, Samsung = true,
    Snapchat = true, Subtitles = true, TWRP = true, WhatsApp = true,
    ["System Volume Information"] = true, applications = true,
    backups = true, extensions = true, koreader = true, note = true,
    system = true,
}

local _doc_registry = nil
function UIKit.isBookFile(path)
    if not path or type(path) ~= "string" then return false end
    if path:find("/koreader/help/quickstart", 1, true) then return false end
    local ext = path:match("%.([^%./]+)$")
    if not ext then return false end
    if not BOOK_EXTENSIONS[ext:lower()] then return false end
    if not _doc_registry then
        _doc_registry = require("document/documentregistry")
    end
    return _doc_registry:hasProvider(path) == true
end

local function dirHasDirectBook(dir)
    local ok, iter, dir_obj = pcall(lfs.dir, dir)
    if not ok then return false end
    for entry in iter, dir_obj do
        if entry ~= "." and entry ~= ".." and entry:sub(1, 1) ~= "." then
            local full = dir .. "/" .. entry
            if lfs.attributes(full, "mode") == "file" and UIKit.isBookFile(full) then
                return true
            end
        end
    end
    return false
end

local function dirHasAnyBook(dir, depth)
    if depth > 3 then return false end
    local ok, iter, dir_obj = pcall(lfs.dir, dir)
    if not ok then return false end
    for entry in iter, dir_obj do
        if entry ~= "." and entry ~= ".." and entry:sub(1, 1) ~= "." and not entry:match("%.sdr$") then
            local full = dir .. "/" .. entry
            local mode = lfs.attributes(full, "mode")
            if mode == "file" then
                if UIKit.isBookFile(full) then
                    return true
                end
            elseif mode == "directory" and not UIKit.SYSTEM_NOISE_DIRS[entry] then
                if dirHasAnyBook(full, depth + 1) then
                    return true
                end
            end
        end
    end
    return false
end

-- Automatically discovers non-system folders (and Kindle/Kobo root if it holds loose books)
function UIKit.autoDetectBookFolders()
    local root = UIKit.getStorageRoot()
    local found = {}
    local seen = {}

    local function checkAndAdd(dir, allow_root)
        if not dir or dir == "" then return end
        if not allow_root and (dir == "/storage/emulated/0" or dir == "/sdcard" or dir == root) then
            return
        end
        if seen[dir] then return end
        if lfs.attributes(dir, "mode") ~= "directory" then return end
        local has_book = allow_root and dirHasDirectBook(dir) or dirHasAnyBook(dir, 0)
        if has_book then
            seen[dir] = true
            table.insert(found, dir)
        end
    end

    -- If root itself holds loose books directly (standard on Kobo /mnt/onboard & Kindle /mnt/us/documents)
    if dirHasDirectBook(root) then
        seen[root] = true
        table.insert(found, root)
    end

    -- Scan all top-level user directories (skipping Android/Kobo/Kindle system noise)
    local ok, iter, dir_obj = pcall(lfs.dir, root)
    if ok then
        for entry in iter, dir_obj do
            if entry ~= "." and entry ~= ".." and entry:sub(1, 1) ~= "."
                    and not UIKit.SYSTEM_NOISE_DIRS[entry] then
                checkAndAdd(root .. "/" .. entry, false)
            end
        end
    end

    -- Also check KOReader's configured home_dir in case it lives elsewhere
    local ko_home = G_reader_settings and G_reader_settings:readSetting("home_dir")
    if ko_home then
        checkAndAdd(ko_home, ko_home == root)
    end

    table.sort(found)
    return found
end

-- Calibrated 16-level E-Ink monochrome ink tokens (unified white page background)
UIKit.COLOR = {
    BG        = Blitbuffer.COLOR_WHITE,
    INK       = Blitbuffer.COLOR_BLACK,
    BODY      = Blitbuffer.COLOR_GRAY_2,
    MUTED     = Blitbuffer.COLOR_GRAY_4,
    QUIET     = Blitbuffer.COLOR_GRAY_5, -- Slimmer quieter authors & subtle labels
    LINE      = Blitbuffer.COLOR_GRAY_9, -- Crisp visible hairlines on natural E-Ink
    SOFT_LINE = Blitbuffer.Color8(0xCC), -- Subtle inner dividers (0xCC gray)
    TRACK     = Blitbuffer.COLOR_GRAY_B, -- Borderless progress track
    SHADOW    = Blitbuffer.COLOR_GRAY_D, -- Crisp flat E-Ink offset shadow
    MODAL_SH  = Blitbuffer.COLOR_GRAY_7, -- Flat solid modal offset shadow
    SCRIM_BG  = Blitbuffer.COLOR_GRAY_E, -- Light placeholder fill
}

-- 3-Tier Radius Grammar (scaled to device DPI)
function UIKit.radiusControl()
    return Screen:scaleBySize(4)
end

function UIKit.radiusSurface()
    return Screen:scaleBySize(6)
end

-- ---------------------------------------------------------------------------
-- Typography: Bundled static Inter (Light/Regular/Medium/SemiBold/Bold)
-- with graceful fallback to built-in Noto Sans ("cfont" / "tfont")
-- ---------------------------------------------------------------------------
local FONT_FILES = {
    light    = "Inter-Light.ttf",
    regular  = "Inter-Regular.ttf",
    medium   = "Inter-Medium.ttf",
    semibold = "Inter-SemiBold.ttf",
    bold     = "Inter-Bold.ttf",
}

local FONT_FALLBACK = {
    light    = "cfont",
    regular  = "cfont",
    medium   = "cfont",
    semibold = "tfont",
    bold     = "tfont",
}

local _font_path_cache = {}
local _fontlist_indexed = nil
local _fonts_bootstrapped = false

-- Auto-install bundled Inter TTFs into KOReader's fonts/simplehome/ once (zero manual setup on phones)
local function ensureBundledFonts()
    if _fonts_bootstrapped then return end
    _fonts_bootstrapped = true
    if lfs.attributes(UIKit.FONTS_DIR, "mode") ~= "directory" then
        return
    end
    local data_dir = DataStorage:getDataDir()
    if not data_dir or data_dir == "" then return end
    local dest_root = data_dir .. "/fonts"
    local dest_dir = dest_root .. "/simplehome"

    local copied_any = false
    for _, fname in pairs(FONT_FILES) do
        local src = UIKit.FONTS_DIR .. "/" .. fname
        local dst = dest_dir .. "/" .. fname
        if lfs.attributes(src, "mode") == "file" and lfs.attributes(dst, "mode") ~= "file" then
            if lfs.attributes(dest_root, "mode") ~= "directory" then
                pcall(lfs.mkdir, dest_root)
            end
            if lfs.attributes(dest_dir, "mode") ~= "directory" then
                pcall(lfs.mkdir, dest_dir)
            end
            local ok_copy = pcall(function()
                local fin = io.open(src, "rb")
                if not fin then return end
                local bytes = fin:read("*a")
                fin:close()
                if bytes and #bytes > 0 then
                    local fout = io.open(dst, "wb")
                    if fout then
                        fout:write(bytes)
                        fout:close()
                        copied_any = true
                    end
                end
            end)
            if ok_copy and type(FontList.fontlist) == "table" and lfs.attributes(dst, "mode") == "file" then
                table.insert(FontList.fontlist, dst)
            end
        end
    end
    if copied_any then
        _fontlist_indexed = nil
    end
end

local function getFontListMap()
    ensureBundledFonts()
    if _fontlist_indexed then return _fontlist_indexed end
    _fontlist_indexed = {}
    local ok, list = pcall(FontList.getFontList, FontList)
    if ok and type(list) == "table" then
        for _, p in ipairs(list) do
            local fname = p:match("([^/]+)$")
            if fname then
                _fontlist_indexed[fname] = true
            end
        end
    end
    return _fontlist_indexed
end

local function resolveFontName(weight)
    local w = weight or "regular"
    if _font_path_cache[w] ~= nil then
        return _font_path_cache[w]
    end
    local filename = FONT_FILES[w]
    if filename then
        -- KOReader's Font:getFace searches FontList (including /sdcard/koreader/fonts/) by filename
        if getFontListMap()[filename] then
            _font_path_cache[w] = filename
            return filename
        end
    end
    local fb = FONT_FALLBACK[w] or "cfont"
    _font_path_cache[w] = fb
    return fb
end

function UIKit.face(weight, size)
    local adj_size = math.max(9, math.floor((size or 14) * UIKit.fontScale() * 2 + 0.5) / 2)
    local name = resolveFontName(weight)
    local face = Font:getFace(name, adj_size)
    if not face then
        face = Font:getFace(FONT_FALLBACK[weight or "regular"] or "cfont", adj_size)
    end
    return face
end

-- ---------------------------------------------------------------------------
-- Icons: 100% Unified Phosphor Regular SVGs (explicitly baked fills)
-- variant: "ink" (default, #111111), "muted" (#555555), "white" (#FFFFFF)
-- ---------------------------------------------------------------------------
function UIKit.icon(name, size_px, variant)
    local sz = size_px or Screen:scaleBySize(18)
    local suffix = ""
    if variant == "muted" then
        suffix = "-muted"
    elseif variant == "white" then
        suffix = "-white"
    end
    local path = UIKit.ICONS_DIR .. "/" .. name .. suffix .. ".svg"
    if lfs.attributes(path, "mode") ~= "file" then
        path = UIKit.ICONS_DIR .. "/" .. name .. ".svg"
    end
    if lfs.attributes(path, "mode") == "file" then
        return IconWidget:new{
            file = path,
            width = sz,
            height = sz,
            alpha = true,
            is_icon = true,
        }
    end
    -- Safe fallback to built-in KOReader icon
    return IconWidget:new{
        icon = "check",
        width = sz,
        height = sz,
        alpha = true,
    }
end

-- ---------------------------------------------------------------------------
-- Widget: TapZone (exact screen-space hitbox + optional ergonomic touch expand)
-- ---------------------------------------------------------------------------
local TapZone = InputContainer:extend{
    widget = nil,
    on_tap = nil,
    on_hold = nil,
    hit_pad_x = 0,
    hit_pad_y = 0,
}

function TapZone:init()
    self[1] = self.widget
    local sz = self.widget:getSize()
    self.dimen = Geom:new{ x = 0, y = 0, w = sz.w, h = sz.h }
    self._hit = Geom:new{ x = 0, y = 0, w = sz.w, h = sz.h }
    self.ges_events = {}
    if self.on_tap then
        self.ges_events.TapZoneTap = {
            GestureRange:new{
                ges = "tap",
                range = function() return self._hit end,
            },
        }
    end
    if self.on_hold then
        self.ges_events.TapZoneHold = {
            GestureRange:new{
                ges = "hold",
                range = function() return self._hit end,
            },
        }
    end
end

function TapZone:getSize()
    return self.widget:getSize()
end

function TapZone:paintTo(bb, x, y)
    local sz = self.widget:getSize()
    self.dimen.x = x
    self.dimen.y = y
    self.dimen.w = sz.w
    self.dimen.h = sz.h
    self._hit.x = x - self.hit_pad_x
    self._hit.y = y - self.hit_pad_y
    self._hit.w = sz.w + 2 * self.hit_pad_x
    self._hit.h = sz.h + 2 * self.hit_pad_y
    self.widget:paintTo(bb, x, y)
end

function TapZone:setClippedHitbox(x, y, w, h)
    self.dimen.x = x
    self.dimen.y = y
    self.dimen.w = w
    self.dimen.h = h
    self._hit.x = x
    self._hit.y = y
    self._hit.w = w
    self._hit.h = h
end

function TapZone:onTapZoneTap()
    if self.on_tap then
        self.on_tap()
        return true
    end
end

function TapZone:onTapZoneHold()
    if self.on_hold then
        self.on_hold()
        return true
    end
end

UIKit.TapZone = TapZone

-- ---------------------------------------------------------------------------
-- Widget: PillProgressBar (Hero pill-shaped borderless gray track + black fill)
-- ---------------------------------------------------------------------------
local PillProgressBar = Widget:extend{
    width = 200,
    height = nil,
    percentage = 0,
}

function PillProgressBar:init()
    self.height = self.height or math.max(6, Screen:scaleBySize(5))
    self.dimen = Geom:new{ w = self.width, h = self.height }
end

function PillProgressBar:getSize()
    return self.dimen
end

function PillProgressBar:paintTo(bb, x, y)
    local w, h = self.width, self.height
    local r = math.floor(h / 2)
    local pct = math.max(0, math.min(1, self.percentage or 0))

    -- Borderless rounded pill track
    bb:paintRoundedRect(x, y, w, h, UIKit.COLOR.TRACK, r)

    -- Solid jet-black rounded pill fill
    if pct > 0 then
        local fill_w = math.floor(w * pct + 0.5)
        if fill_w < h then
            fill_w = math.min(w, h)
        end
        bb:paintRoundedRect(x, y, fill_w, h, UIKit.COLOR.INK, r)
    end
end

UIKit.PillProgressBar = PillProgressBar

-- ---------------------------------------------------------------------------
-- Shared Cover Progress Painter (Full Edge / Small Pill / Diamond / Off)
-- Automatically hidden when pct <= 0 (unread default behavior)
-- ---------------------------------------------------------------------------
local function paintDiamond(bb, cx, cy, half_r, color)
    for dy = -half_r, half_r do
        local span = half_r - math.abs(dy)
        bb:paintRect(cx - span, cy + dy, span * 2 + 1, 1, color)
    end
end

function UIKit.paintCoverProgress(bb, x, y, cw, ch, pct, style, thickness)
    if not style or style == "off" then return end
    if not pct or pct <= 0 then return end

    pct = math.max(0, math.min(1, pct))
    local th = tonumber(thickness) or 2
    if th < 1 then th = 1 elseif th > 3 then th = 3 end

    if style == "pill" then
        -- Very small compact rounded pill progress bar tucked in the bottom-right corner
        local pad = math.max(5, Screen:scaleBySize(5))
        local pill_w = math.max(Screen:scaleBySize(24), math.floor(cw * 0.27))
        local pill_h = math.max(3, Screen:scaleBySize(th == 1 and 2.5 or (th == 3 and 4.5 or 3.5)))
        local halo = math.max(2, Screen:scaleBySize(2))
        local outer_w = pill_w + 2 * halo
        local outer_h = pill_h + 2 * halo
        local px = x + cw - outer_w - pad
        local py = y + ch - outer_h - pad
        local outer_r = math.floor(outer_h / 2)
        local inner_r = math.floor(pill_h / 2)

        -- Crisp white halo + subtle outline so it pops cleanly on both dark & light covers
        bb:paintRoundedRect(px, py, outer_w, outer_h, UIKit.COLOR.BG, outer_r)
        bb:paintBorder(px, py, outer_w, outer_h, 1, UIKit.COLOR.LINE, outer_r, true)

        -- Borderless gray pill track
        local ix, iy = px + halo, py + halo
        bb:paintRoundedRect(ix, iy, pill_w, pill_h, UIKit.COLOR.TRACK, inner_r)

        -- Solid black pill fill
        local fill_w = math.floor(pill_w * pct + 0.5)
        if fill_w < pill_h then fill_w = math.min(pill_w, pill_h) end
        bb:paintRoundedRect(ix, iy, fill_w, pill_h, UIKit.COLOR.INK, inner_r)
        return
    end

    -- Full Edge or Diamond: straddles bottom cover edge cleanly
    local bar_h = math.max(2, Screen:scaleBySize(th == 1 and 1.5 or (th == 3 and 3.5 or 2.2)))
    local sep_h = math.max(2, Screen:scaleBySize(1.5))
    local bar_y = y + ch - bar_h + Screen:scaleBySize(1)

    -- Clean white separator strip so the bar pops against dark covers
    bb:paintRect(x, bar_y - sep_h, cw, sep_h + bar_h + Screen:scaleBySize(1), UIKit.COLOR.BG)
    -- Borderless full-edge gray track
    bb:paintRect(x, bar_y, cw, bar_h, UIKit.COLOR.TRACK)
    -- Solid black advancing bar
    local fill_w = math.floor(cw * pct + 0.5)
    if fill_w < math.max(3, bar_h) then
        fill_w = math.min(cw, math.max(3, bar_h))
    end
    bb:paintRect(x, bar_y, fill_w, bar_h, UIKit.COLOR.INK)

    if style == "diamond" then
        -- Delicate micro-diamond pointer proportional to the thin edge line (DPI-aware for 440 DPI phones)
        local dm = UIKit.px1()
        local half_r = ((th == 1) and 2 or ((th == 3) and 4 or 3)) * dm
        local halo_r = half_r + dm
        local cx = x + math.max(halo_r + 1, math.min(cw - halo_r - 1, fill_w))
        local cy = bar_y + math.floor(bar_h / 2)
        -- Crisp white diamond halo + solid jet-black micro-diamond
        paintDiamond(bb, cx, cy, halo_r, UIKit.COLOR.BG)
        paintDiamond(bb, cx, cy, half_r, UIKit.COLOR.INK)
    end
end

-- ---------------------------------------------------------------------------
-- Widget: ShadcnSwitch (Crisp monochrome pill switch)
-- ---------------------------------------------------------------------------
local ShadcnSwitch = Widget:extend{
    checked = false,
}

function ShadcnSwitch:init()
    self.w = Screen:scaleBySize(38)
    self.h = Screen:scaleBySize(22)
    self.dimen = Geom:new{ w = self.w, h = self.h }
end

function ShadcnSwitch:getSize()
    return self.dimen
end

function ShadcnSwitch:paintTo(bb, x, y)
    local w, h = self.w, self.h
    local r = math.floor(h / 2)
    local pad = math.max(3, Screen:scaleBySize(3))
    local knob = h - 2 * pad
    local knob_r = math.floor(knob / 2)

    if self.checked then
        bb:paintRoundedRect(x, y, w, h, UIKit.COLOR.INK, r)
        bb:paintRoundedRect(x + w - pad - knob, y + pad, knob, knob, UIKit.COLOR.BG, knob_r)
    else
        bb:paintRoundedRect(x, y, w, h, UIKit.COLOR.BG, r)
        bb:paintBorder(x, y, w, h, math.max(1, Screen:scaleBySize(1.2)), UIKit.COLOR.INK, r, true)
        bb:paintRoundedRect(x + pad, y + pad, knob, knob, UIKit.COLOR.INK, knob_r)
    end
end

UIKit.ShadcnSwitch = ShadcnSwitch

-- ---------------------------------------------------------------------------
-- Widget: ShadcnCheckbox (Crisp 4px rounded monochrome checkbox)
-- ---------------------------------------------------------------------------
local ShadcnCheckbox = Widget:extend{
    checked = false,
    size = nil,
}

function ShadcnCheckbox:init()
    self.size = self.size or Screen:scaleBySize(18)
    self.dimen = Geom:new{ w = self.size, h = self.size }
    if self.checked then
        self._check_icon = UIKit.icon("check", math.floor(self.size * 0.72), "white")
    end
end

function ShadcnCheckbox:getSize()
    return self.dimen
end

function ShadcnCheckbox:paintTo(bb, x, y)
    local s = self.size
    local r = Screen:scaleBySize(3)
    if self.checked then
        bb:paintRoundedRect(x, y, s, s, UIKit.COLOR.INK, r)
        if self._check_icon then
            local isz = self._check_icon:getSize()
            local ix = x + math.floor((s - isz.w) / 2)
            local iy = y + math.floor((s - isz.h) / 2)
            self._check_icon:paintTo(bb, ix, iy)
        end
    else
        bb:paintRoundedRect(x, y, s, s, UIKit.COLOR.BG, r)
        bb:paintBorder(x, y, s, s, math.max(1, Screen:scaleBySize(1.2)), UIKit.COLOR.INK, r, true)
    end
end

function ShadcnCheckbox:free()
    if self._check_icon and self._check_icon.free then
        self._check_icon:free()
    end
end

UIKit.ShadcnCheckbox = ShadcnCheckbox

-- ---------------------------------------------------------------------------
-- Widget: ModalFrame (Crisp 2px E-Ink bordered dialog + sharp 4px flat shadow)
-- ---------------------------------------------------------------------------
local ModalFrame = WidgetContainer:extend{
    content = nil,
    width = 400,
    border_px = nil,
    shadow_px = nil,
    radius = nil,
}

function ModalFrame:init()
    self[1] = self.content
    self.border_px = self.border_px or math.max(2, Screen:scaleBySize(2))
    self.shadow_px = self.shadow_px or Screen:scaleBySize(4)
    self.radius = self.radius or UIKit.radiusSurface()
    local csz = self.content:getSize()
    self.box_w = self.width
    self.box_h = csz.h + 2 * self.border_px
    self.dimen = Geom:new{
        x = 0,
        y = 0,
        w = self.box_w + self.shadow_px,
        h = self.box_h + self.shadow_px,
    }
end

function ModalFrame:getSize()
    return self.dimen
end

function ModalFrame:paintTo(bb, x, y)
    local bw, bh = self.box_w, self.box_h
    local sp = self.shadow_px
    local bp = self.border_px
    local r = self.radius

    self.dimen.x = x
    self.dimen.y = y
    self.dimen.w = bw + sp
    self.dimen.h = bh + sp

    -- Flat solid offset shadow (zero muddy E-Ink blur dithering)
    bb:paintRoundedRect(x + sp, y + sp, bw, bh, UIKit.COLOR.MODAL_SH, r)
    -- Unified white page background
    bb:paintRoundedRect(x, y, bw, bh, UIKit.COLOR.BG, r)
    -- Crisp 2px solid black border
    bb:paintBorder(x, y, bw, bh, bp, UIKit.COLOR.INK, r, true)

    if self.content then
        self.content:paintTo(bb, x + bp, y + bp)
    end
end

UIKit.ModalFrame = ModalFrame

return UIKit
