--[[--
Centered shadcn-style Long-Press Book Context Modal (Format B — Ultra-Minimal)
- Matches Simple Home's 2px border, 6px radius, flat shadow, Inter weights, Phosphor SVGs
- Book identity header: true aspect-ratio book cover image (never stretched/compressed)
  + full title + quiet Light author + format / file size / progress + close (x)
- 3 uniform 1px-divided action rows (zero gray spacer bands):
    1. Set Genre Tags (live genre preview -> inline InputDialog)
    2. Edit Description (Custom / Opening excerpt / Metadata / None -> InputDialog)
    3. Delete File... (inline 2-step confirmation -> deletes book + .sdr + history + caches)
--]]--

local Blitbuffer = require("ffi/blitbuffer")
local CenterContainer = require("ui/widget/container/centercontainer")
local Device = require("device")
local DocSettings = require("docsettings")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local ImageWidget = require("ui/widget/imagewidget")
local InputContainer = require("ui/widget/container/inputcontainer")
local LeftContainer = require("ui/widget/container/leftcontainer")
local LineWidget = require("ui/widget/linewidget")
local ReadHistory = require("readhistory")
local RenderImage = require("ui/renderimage")
local RightContainer = require("ui/widget/container/rightcontainer")
local TextBoxWidget = require("ui/widget/textboxwidget")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local Widget = require("ui/widget/widget")
local lfs = require("libs/libkoreader-lfs")
local util = require("util")
local _ = require("gettext")

local UIKit = require("simplehome_uikit")
local Screen = Device.screen

local function formatFileSize(bytes)
    bytes = tonumber(bytes) or 0
    if bytes <= 0 then return "" end
    if bytes < 1024 * 1024 then
        return string.format("%d KB", math.max(1, math.floor(bytes / 1024 + 0.5)))
    end
    return string.format("%.1f MB", bytes / (1024 * 1024))
end

local function formatFileExt(filepath)
    if not filepath then return "" end
    local ext = filepath:match("%.([^%./]+)$")
    return ext and ext:upper() or ""
end

-- ---------------------------------------------------------------------------
-- Sharp Book Cover Thumbnail (strictly preserves original aspect ratio, zero compression)
-- ---------------------------------------------------------------------------
local MiniBookThumb = Widget:extend{
    img = nil,     -- pre-scaled ImageWidget owned by BookMenuDialog
    img_w = 0,
    img_h = 0,
    title = "",
    fallback_w = 46,
    fallback_h = 66,
}

function MiniBookThumb:init()
    self.bp = UIKit.px1()
    if self.img and self.img_w > 0 and self.img_h > 0 then
        -- Tight 1px frame hugging the exact aspect-ratio-preserved cover image (no distortion or letterboxing)
        self.w = self.img_w + 2 * self.bp
        self.h = self.img_h + 2 * self.bp
    else
        self.w = self.fallback_w
        self.h = self.fallback_h
        local inner_w = self.w - 2 * self.bp - Screen:scaleBySize(6)
        self._fb = TextBoxWidget:new{
            text = self.title ~= "" and self.title or _("Book"),
            face = UIKit.face("semibold", 9.5),
            fgcolor = UIKit.COLOR.INK,
            alignment = "center",
            width = math.max(12, inner_w),
            height = self.h - Screen:scaleBySize(10),
            height_adjust = true,
            height_overflow_show_ellipsis = true,
        }
    end
    self.dimen = Geom:new{ w = self.w, h = self.h }
end

function MiniBookThumb:getSize()
    return self.dimen
end

function MiniBookThumb:paintTo(bb, x, y)
    local w, h, bp = self.w, self.h, self.bp
    local iw, ih = w - 2 * bp, h - 2 * bp
    bb:paintRect(x, y, w, h, Blitbuffer.COLOR_GRAY_3)
    bb:paintRect(x + bp, y + bp, iw, ih, UIKit.COLOR.SCRIM_BG)

    if self.img then
        self.img:paintTo(bb, x + bp, y + bp)
    elseif self._fb then
        local fsz = self._fb:getSize()
        local fx = x + bp + math.floor((iw - fsz.w) / 2)
        local fy = y + bp + math.floor((ih - fsz.h) / 2)
        self._fb:paintTo(bb, fx, fy)
    end
end

-- ---------------------------------------------------------------------------
-- Main BookMenuDialog Widget (Format B: Header + 3 uniform 1px action rows)
-- ---------------------------------------------------------------------------
local BookMenuDialog = InputContainer:extend{
    meta = nil,                -- full book metadata table (with cover_bb owned by this dialog)
    on_edit_genres = nil,      -- function(meta)
    on_edit_description = nil, -- function(meta)
    on_library_changed = nil,  -- function() -> full HomeScreen rescan & refresh
    on_close = nil,
}

function BookMenuDialog:init()
    self.screen_w = Screen:getWidth()
    self.screen_h = Screen:getHeight()
    self.dimen = Geom:new{ x = 0, y = 0, w = self.screen_w, h = self.screen_h }

    self.modal_w = UIKit.modalWidth(0.78, 0.90)
    self.confirm_delete = false
    self._disposables = {}

    -- Fit cover strictly preserving original aspect ratio inside max bounds (never stretched or squashed)
    self._max_thumb_w = Screen:scaleBySize(48)
    self._max_thumb_h = Screen:scaleBySize(68)
    self._thumb_img = nil
    self._thumb_img_w = 0
    self._thumb_img_h = 0

    if self.meta and self.meta.cover_bb then
        local bb = self.meta.cover_bb
        self.meta.cover_bb = nil
        local bw, bh = bb:getWidth(), bb:getHeight()
        if bw > 0 and bh > 0 then
            local bp = UIKit.px1()
            local max_iw = self._max_thumb_w - 2 * bp
            local max_ih = self._max_thumb_h - 2 * bp
            -- Uniform scale factor keeps exact original width:height ratio
            local scale = math.min(max_iw / bw, max_ih / bh)
            local tw = math.max(1, math.floor(bw * scale + 0.5))
            local th = math.max(1, math.floor(bh * scale + 0.5))
            local scaled = RenderImage:scaleBlitBuffer(bb, tw, th, true)
            self._thumb_img = ImageWidget:new{
                image = scaled,
                image_disposable = true,
                width = tw,
                height = th,
            }
            self._thumb_img_w = tw
            self._thumb_img_h = th
        else
            bb:free()
        end
    end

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

function BookMenuDialog:onScreenResize(dimen)
    self.screen_w = Screen:getWidth()
    self.screen_h = Screen:getHeight()
    self.dimen = Geom:new{ x = 0, y = 0, w = self.screen_w, h = self.screen_h }
    self.modal_w = UIKit.modalWidth(0.78, 0.90)
    self:rebuild()
    UIManager:setDirty("all", "ui")
end

function BookMenuDialog:_freeDisposables()
    if self._disposables then
        for _, w in ipairs(self._disposables) do
            if w and w.free then pcall(w.free, w) end
        end
    end
    self._disposables = {}
end

function BookMenuDialog:onCloseWidget()
    self:_freeDisposables()
    if self._thumb_img and self._thumb_img.free then
        pcall(self._thumb_img.free, self._thumb_img)
        self._thumb_img = nil
    end
    if self.meta and self.meta.cover_bb then
        pcall(self.meta.cover_bb.free, self.meta.cover_bb)
        self.meta.cover_bb = nil
    end
end

function BookMenuDialog:_icon(name, size, variant)
    local ic = UIKit.icon(name, size, variant)
    table.insert(self._disposables, ic)
    return ic
end

function BookMenuDialog:onBack()
    if self.confirm_delete then
        self.confirm_delete = false
        self:rebuild()
        UIManager:setDirty("all", "ui")
        return true
    end
    self:closeModal()
    return true
end

function BookMenuDialog:onTapOutside(_, ges)
    if self.modal_frame and self.modal_frame.dimen and ges and ges.pos then
        if ges.pos:notIntersectWith(self.modal_frame.dimen) then
            self:closeModal()
            return true
        end
    end
    return true
end

function BookMenuDialog:closeModal()
    UIManager:close(self)
    if self.on_close then
        self.on_close()
    end
end

-- ---------------------------------------------------------------------------
-- Live Book Deletion (file + .sdr sidecar + ReadHistory + plugin caches)
-- ---------------------------------------------------------------------------
function BookMenuDialog:_performDeleteBook()
    local m = self.meta
    if not m or not m.file then return end
    local filepath = m.file

    pcall(os.remove, filepath)
    pcall(function()
        local sdr_dir = DocSettings:getSidecarDir(filepath)
        if sdr_dir and lfs.attributes(sdr_dir, "mode") == "directory" then
            util.purgeDir(sdr_dir)
        end
    end)

    pcall(function()
        if ReadHistory and ReadHistory.removeItemByPath then
            ReadHistory:removeItemByPath(filepath)
        end
    end)

    pcall(function()
        if G_reader_settings:readSetting("lastfile") == filepath then
            G_reader_settings:delSetting("lastfile")
        end
        for _, key in ipairs({ "simplehome_excerpts", "simplehome_genres", "simplehome_descriptions" }) do
            local tbl = G_reader_settings:readSetting(key)
            if type(tbl) == "table" and tbl[filepath] ~= nil then
                tbl[filepath] = nil
                G_reader_settings:saveSetting(key, tbl)
            end
        end
        G_reader_settings:flush()
    end)

    self:closeModal()
    if self.on_library_changed then
        self.on_library_changed()
    end
end

-- ---------------------------------------------------------------------------
-- UI Builders (Unified shadcn Language)
-- ---------------------------------------------------------------------------
function BookMenuDialog:_buildHeader(inner_w)
    local m = self.meta or {}
    local pad_h = Screen:scaleBySize(16)
    local pad_v = Screen:scaleBySize(14)
    local content_w = inner_w - 2 * pad_h
    local gap = Screen:scaleBySize(12)

    local thumb = MiniBookThumb:new{
        img = self._thumb_img,
        img_w = self._thumb_img_w,
        img_h = self._thumb_img_h,
        title = m.title or "",
        fallback_w = self._max_thumb_w,
        fallback_h = self._max_thumb_h,
    }
    local thumb_sz = thumb:getSize()

    local close_btn = UIKit.TapZone:new{
        widget = FrameContainer:new{
            bordersize = 0,
            padding_left = Screen:scaleBySize(8),
            padding_right = 0,
            padding_top = Screen:scaleBySize(2),
            padding_bottom = Screen:scaleBySize(6),
            self:_icon("x", Screen:scaleBySize(18), "ink"),
        },
        hit_pad_x = Screen:scaleBySize(8),
        hit_pad_y = Screen:scaleBySize(8),
        on_tap = function() self:closeModal() end,
    }

    local close_w = close_btn:getSize().w + Screen:scaleBySize(4)
    local text_w = math.max(Screen:scaleBySize(100), content_w - thumb_sz.w - gap - close_w)

    local title_face = UIKit.face("semibold", 14)
    local title_w = TextBoxWidget:new{
        text = (m.title and m.title ~= "") and m.title or _("Untitled"),
        face = title_face,
        fgcolor = UIKit.COLOR.INK,
        width = text_w,
        height = math.floor(title_face.size * 2.55),
        height_adjust = true,
        height_overflow_show_ellipsis = true,
    }

    -- Metadata summary line: "EPUB · 1.1 MB · 4% (12 / 312)"
    local parts = {}
    local ext = formatFileExt(m.file)
    if ext ~= "" then table.insert(parts, ext) end
    local sz_str = formatFileSize(m.file and lfs.attributes(m.file, "size") or 0)
    if sz_str ~= "" then table.insert(parts, sz_str) end

    local pct = m.percent or 0
    local is_fin = (m.status == "complete") or (pct >= 0.995)
    if is_fin then
        table.insert(parts, _("Finished"))
    elseif pct > 0 then
        local pct_int = math.floor(pct * 100 + 0.5)
        if m.pages and m.pages > 0 then
            local cur = m.current_page or math.max(1, math.floor(pct * m.pages + 0.5))
            table.insert(parts, string.format("%d%% (%d / %d)", pct_int, cur, m.pages))
        else
            table.insert(parts, string.format("%d%%", pct_int))
        end
    else
        if m.pages and m.pages > 0 then
            table.insert(parts, string.format("%s (%d %s)", _("Unread"), m.pages, _("pg")))
        else
            table.insert(parts, _("Unread"))
        end
    end

    local meta_items = { align = "left", title_w }
    if m.authors and m.authors ~= "" then
        table.insert(meta_items, VerticalSpan:new{ width = Screen:scaleBySize(3) })
        table.insert(meta_items, TextWidget:new{
            text = m.authors,
            face = UIKit.face("light", 12),
            fgcolor = UIKit.COLOR.QUIET,
            max_width = text_w,
        })
    end
    table.insert(meta_items, VerticalSpan:new{ width = Screen:scaleBySize(5) })
    table.insert(meta_items, TextWidget:new{
        text = table.concat(parts, "  ·  "),
        face = UIKit.face("regular", 11),
        fgcolor = UIKit.COLOR.MUTED,
        max_width = text_w,
    })

    local info_grp = VerticalGroup:new(meta_items)
    local row_h = math.max(thumb_sz.h, info_grp:getSize().h)

    return VerticalGroup:new{
        align = "left",
        FrameContainer:new{
            bordersize = 0,
            padding_left = pad_h,
            padding_right = pad_h,
            padding_top = pad_v,
            padding_bottom = pad_v,
            HorizontalGroup:new{
                align = "top",
                CenterContainer:new{
                    dimen = Geom:new{ w = thumb_sz.w, h = row_h },
                    thumb,
                },
                HorizontalSpan:new{ width = gap },
                LeftContainer:new{
                    dimen = Geom:new{ w = text_w, h = row_h },
                    info_grp,
                },
                RightContainer:new{
                    dimen = Geom:new{ w = close_w, h = close_btn:getSize().h },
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

function BookMenuDialog:_buildActionRow(inner_w, icon_name, label, right_text, show_caret, on_tap, add_top_line)
    local pad_h = Screen:scaleBySize(16)
    local pad_v = Screen:scaleBySize(14)
    local content_w = inner_w - 2 * pad_h
    local icon_sz = Screen:scaleBySize(18)

    local ic = self:_icon(icon_name, icon_sz, "ink")
    local lbl_w = TextWidget:new{
        text = label,
        face = UIKit.face("medium", 14),
        fgcolor = UIKit.COLOR.INK,
    }
    local left_grp = HorizontalGroup:new{
        align = "center",
        ic,
        HorizontalSpan:new{ width = Screen:scaleBySize(11) },
        lbl_w,
    }

    local right_w = 0
    local right_grp = nil
    if (right_text and right_text ~= "") or show_caret then
        local r_items = { align = "center" }
        local max_val_w = math.max(Screen:scaleBySize(56), content_w - left_grp:getSize().w - Screen:scaleBySize(28))
        if right_text and right_text ~= "" then
            table.insert(r_items, TextWidget:new{
                text = right_text,
                face = UIKit.face("regular", 12.5),
                fgcolor = UIKit.COLOR.MUTED,
                max_width = max_val_w,
            })
        end
        if show_caret then
            if #r_items > 0 then
                table.insert(r_items, HorizontalSpan:new{ width = Screen:scaleBySize(6) })
            end
            table.insert(r_items, self:_icon("caret-right", Screen:scaleBySize(14), "muted"))
        end
        right_grp = HorizontalGroup:new(r_items)
        right_w = right_grp:getSize().w + Screen:scaleBySize(4)
    end

    local row_h = math.max(left_grp:getSize().h, right_grp and right_grp:getSize().h or 0)
    local left_w = math.max(Screen:scaleBySize(80), content_w - right_w)

    local row_children = {
        align = "center",
        LeftContainer:new{
            dimen = Geom:new{ w = left_w, h = row_h },
            left_grp,
        },
    }
    if right_grp then
        table.insert(row_children, RightContainer:new{
            dimen = Geom:new{ w = right_w, h = row_h },
            right_grp,
        })
    end

    local row = UIKit.TapZone:new{
        widget = FrameContainer:new{
            bordersize = 0,
            padding_left = pad_h,
            padding_right = pad_h,
            padding_top = pad_v,
            padding_bottom = pad_v,
            HorizontalGroup:new(row_children),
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

function BookMenuDialog:_buildDeleteConfirmRow(inner_w)
    local pad_h = Screen:scaleBySize(16)
    local pad_v = Screen:scaleBySize(11)
    local content_w = inner_w - 2 * pad_h
    local r_ctrl = UIKit.radiusControl()

    local cancel_btn = UIKit.TapZone:new{
        widget = FrameContainer:new{
            bordersize = math.max(1, Screen:scaleBySize(1)),
            color = UIKit.COLOR.LINE,
            background = UIKit.COLOR.BG,
            radius = r_ctrl,
            padding_left = Screen:scaleBySize(12),
            padding_right = Screen:scaleBySize(12),
            padding_top = Screen:scaleBySize(6),
            padding_bottom = Screen:scaleBySize(6),
            TextWidget:new{
                text = _("Cancel"),
                face = UIKit.face("medium", 12.5),
                fgcolor = UIKit.COLOR.INK,
            },
        },
        hit_pad_x = Screen:scaleBySize(4),
        hit_pad_y = Screen:scaleBySize(6),
        on_tap = function()
            self.confirm_delete = false
            self:rebuild()
            UIManager:setDirty("all", "ui")
        end,
    }

    local ok_btn = UIKit.TapZone:new{
        widget = FrameContainer:new{
            bordersize = 0,
            background = UIKit.COLOR.INK,
            radius = r_ctrl,
            padding_left = Screen:scaleBySize(12),
            padding_right = Screen:scaleBySize(12),
            padding_top = Screen:scaleBySize(7),
            padding_bottom = Screen:scaleBySize(7),
            TextWidget:new{
                text = _("Delete"),
                face = UIKit.face("medium", 12.5),
                fgcolor = UIKit.COLOR.BG,
            },
        },
        hit_pad_x = Screen:scaleBySize(4),
        hit_pad_y = Screen:scaleBySize(6),
        on_tap = function() self:_performDeleteBook() end,
    }

    local btns = HorizontalGroup:new{
        align = "center",
        cancel_btn,
        HorizontalSpan:new{ width = Screen:scaleBySize(8) },
        ok_btn,
    }
    local bw = btns:getSize().w + Screen:scaleBySize(4)
    local lw = math.max(Screen:scaleBySize(60), content_w - bw)

    local prompt_w = TextWidget:new{
        text = _("Delete this book?"),
        face = UIKit.face("medium", 13),
        fgcolor = UIKit.COLOR.INK,
        max_width = lw,
    }
    local rh = math.max(prompt_w:getSize().h, btns:getSize().h)

    return VerticalGroup:new{
        align = "left",
        LineWidget:new{
            dimen = Geom:new{ w = inner_w, h = Screen:scaleBySize(1) },
            background = UIKit.COLOR.SOFT_LINE,
        },
        FrameContainer:new{
            bordersize = 0,
            background = Blitbuffer.COLOR_GRAY_E,
            padding_left = pad_h,
            padding_right = pad_h,
            padding_top = pad_v,
            padding_bottom = pad_v,
            HorizontalGroup:new{
                align = "center",
                LeftContainer:new{ dimen = Geom:new{ w = lw, h = rh }, prompt_w },
                RightContainer:new{ dimen = Geom:new{ w = bw, h = rh }, btns },
            },
        },
    }
end

function BookMenuDialog:rebuild()
    self:_freeDisposables()
    local m = self.meta or {}
    local border_px = math.max(2, Screen:scaleBySize(2))
    local inner_w = self.modal_w - 2 * border_px

    local genre_preview = (m.genres and #m.genres > 0)
        and table.concat(m.genres, " · ")
        or _("None")

    local desc_preview = _("None")
    if m.desc_source == "custom" then
        desc_preview = _("Custom")
    elseif m.desc_source == "excerpt" then
        desc_preview = _("Opening excerpt")
    elseif m.desc_source == "metadata" or (m.description and m.description ~= "") then
        desc_preview = _("Metadata")
    end

    local items = {
        align = "left",
        self:_buildHeader(inner_w),
    }

    -- 1. Set Genre Tags (uniform 1px list, zero gray spacer bands)
    table.insert(items, self:_buildActionRow(
        inner_w,
        "tag",
        _("Set Genre Tags"),
        genre_preview,
        true,
        function()
            self:closeModal()
            if self.on_edit_genres then
                self.on_edit_genres(m)
            end
        end,
        false
    ))

    -- 2. Edit Description
    table.insert(items, self:_buildActionRow(
        inner_w,
        "text-align-left",
        _("Edit Description"),
        desc_preview,
        true,
        function()
            self:closeModal()
            if self.on_edit_description then
                self.on_edit_description(m)
            end
        end,
        true
    ))

    -- 3. Delete File... (inline 2-step confirmation, uniform 1px hairline above)
    if self.confirm_delete then
        table.insert(items, self:_buildDeleteConfirmRow(inner_w))
    else
        table.insert(items, self:_buildActionRow(
            inner_w,
            "trash",
            _("Delete File…"),
            nil,
            false,
            function()
                self.confirm_delete = true
                self:rebuild()
                UIManager:setDirty("all", "ui")
            end,
            true
        ))
    end

    self.modal_frame = UIKit.ModalFrame:new{
        content = VerticalGroup:new(items),
        width = self.modal_w,
        border_px = border_px,
    }

    self[1] = CenterContainer:new{
        dimen = Geom:new{ w = self.screen_w, h = self.screen_h },
        self.modal_frame,
    }
end

return BookMenuDialog
