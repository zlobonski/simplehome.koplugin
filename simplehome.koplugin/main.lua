--[[--
Simple Home v2.0 plugin for KOReader (cross-device E-Ink & Android home screen).
- Responsive layout for 6"+ E-Ink readers (Boox, Kobo, Kindle, PocketBook) & Android phones
- Bundled static Inter weights (Light 300 .. Bold 700) + 100% Phosphor Regular SVGs
- Top bar: uniform non-bold Time, Wi-Fi icon (auto-hidden when off), Battery %
- Hero card: largest sharp rectangular cover, S3 smart title & subtitle, quieter author,
  metadata summary or 4-layer guarded opening-paragraph excerpt, F1 compact fallback,
  Editorial Dot genres, pill progress bar
- Divider: 'Library' title (left) + Stats & Settings Phosphor icons (right)
  with flush 2px active rail underline and ergonomic touch targets
- Expandable half-cover Subtle Framed Stats Strip (Today, Month, Reading, Streak;
  Finished hidden at 0) tapping into a centered Reading Calendar heatmap modal
- Full-page scroll shelf with lazy per-page cover decoding (supports unlimited libraries)
- Centered shadcn Settings modal & Format B Long-Press Book Context modal
--]]--

local Blitbuffer = require("ffi/blitbuffer")
local ButtonDialog = require("ui/widget/buttondialog")
local CenterContainer = require("ui/widget/container/centercontainer")
local ConfirmBox = require("ui/widget/confirmbox")
local DataStorage = require("datastorage")
local Device = require("device")
local DocSettings = require("docsettings")
local DocumentRegistry = require("document/documentregistry")
local Event = require("ui/event")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local ImageWidget = require("ui/widget/imagewidget")
local InputContainer = require("ui/widget/container/inputcontainer")
local InputDialog = require("ui/widget/inputdialog")
local LeftContainer = require("ui/widget/container/leftcontainer")
local LineWidget = require("ui/widget/linewidget")
local NetworkMgr = require("ui/network/manager")
local ReadHistory = require("readhistory")
local RenderImage = require("ui/renderimage")
local RightContainer = require("ui/widget/container/rightcontainer")
local SQ3 = require("lua-ljsqlite3/init")
local TextBoxWidget = require("ui/widget/textboxwidget")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local Widget = require("ui/widget/widget")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local datetime = require("datetime")
local lfs = require("libs/libkoreader-lfs")
local util = require("util")
local _ = require("gettext")

local UIKit = require("simplehome_uikit")
local SettingsDialog = require("simplehome_settings")
local CalendarDialog = require("simplehome_calendar")
local BookMenuDialog = require("simplehome_bookmenu")
local Excerpt = require("simplehome_excerpt")

local Screen = Device.screen

local _active_home = nil
local _bypass_once = false

-- ---------------------------------------------------------------------------
-- Config persistence (stored under G_reader_settings["simplehome_config"])
-- ---------------------------------------------------------------------------
local DEFAULT_CONFIG = {
    bar_style           = "full",   -- "full" | "pill" | "diamond" | "off"
    bar_thickness       = 2,        -- 1 (Thin) | 2 (Medium) | 3 (Thick)
    sort_by             = "recent", -- "recent" | "title" | "author"
    show_author         = true,
    show_genres         = true,
    top_time            = true,
    top_wifi            = true,
    top_battery         = true,
    stats_expanded      = false,
    root_folders        = nil,      -- nil -> default existing Books/Push/Download/Documents
}

local function loadConfig()
    local saved = G_reader_settings:readSetting("simplehome_config")
    local cfg = {}
    for k, v in pairs(DEFAULT_CONFIG) do
        if type(saved) == "table" and saved[k] ~= nil then
            cfg[k] = saved[k]
        else
            cfg[k] = v
        end
    end
    return cfg
end

local function saveConfig(cfg)
    G_reader_settings:saveSetting("simplehome_config", cfg)
    G_reader_settings:flush()
end

-- ---------------------------------------------------------------------------
-- Helper: BookInfoManager loader (from built-in CoverBrowser plugin)
-- ---------------------------------------------------------------------------
local _bim_cache = nil
local function getBookInfoManager()
    if _bim_cache ~= nil then
        return _bim_cache or nil
    end
    local ok, BIM = pcall(require, "bookinfomanager")
    if ok and BIM then
        _bim_cache = BIM
        return BIM
    end
    _bim_cache = false
    return nil
end

-- ---------------------------------------------------------------------------
-- Helper: Clean HTML tags & entities from book descriptions
-- ---------------------------------------------------------------------------
local function cleanDescription(raw)
    if not raw or type(raw) ~= "string" or raw == "" then
        return ""
    end
    local s = raw
    s = s:gsub("<br%s*/?>", " ")
    s = s:gsub("</?[pP][^>]*>", " ")
    s = s:gsub("</?[dD][iI][vV][^>]*>", " ")
    s = s:gsub("</?[lL][iI][^>]*>", " ")
    s = s:gsub("<[^>]+>", "")
    s = s:gsub("[\r\n]+", " ")
    local entities = {
        ["&amp;"] = "&", ["&lt;"] = "<", ["&gt;"] = ">",
        ["&quot;"] = '"', ["&apos;"] = "'", ["&#39;"] = "'", ["&#x27;"] = "'",
        ["&nbsp;"] = " ", ["&mdash;"] = "—", ["&ndash;"] = "–", ["&hellip;"] = "…",
        ["&lsquo;"] = "‘", ["&rsquo;"] = "’", ["&ldquo;"] = "“", ["&rdquo;"] = "”",
        ["&#8217;"] = "’", ["&#8216;"] = "‘", ["&#8220;"] = "“", ["&#8221;"] = "”",
        ["&#8212;"] = "—", ["&#8211;"] = "–",
    }
    for k, v in pairs(entities) do
        s = s:gsub(k, v)
    end
    s = s:gsub("&#%d+;", " ")
    s = s:gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", "")
    -- Strip noisy Calibre/publisher lead-in labels like "SUMMARY: ..." or "Synopsis: ..."
    local low = s:lower()
    for _, prefix in ipairs({ "summary:", "synopsis:", "description:", "blurb:", "book description:" }) do
        if low:sub(1, #prefix) == prefix then
            s = s:sub(#prefix + 1):gsub("^%s+", "")
            break
        end
    end
    return s
end

-- ---------------------------------------------------------------------------
-- Helper: Parse genre/subject keywords into a clean deduplicated list
-- Strips Calibre/Goodreads status & housekeeping noise (e.g. "Read", "General")
-- ---------------------------------------------------------------------------
local JUNK_GENRES = {
    read = true, unread = true, ["to-read"] = true, ["to read"] = true, toread = true,
    reading = true, ["currently reading"] = true, ["currently-reading"] = true,
    finished = true, completed = true, dnf = true, ["did not finish"] = true,
    abandoned = true, wishlist = true, ["want to read"] = true, ["want-to-read"] = true,
    owned = true, ["my books"] = true, ["my library"] = true, library = true,
    general = true, book = true, books = true, ebook = true, ["e-book"] = true,
    ebooks = true, ["e-books"] = true, calibre = true, misc = true,
    miscellaneous = true, other = true, others = true, none = true,
    unknown = true, uncategorized = true, untagged = true, all = true,
    new = true, imported = true, import = true, downloaded = true,
    favorite = true, favorites = true, favourites = true,
    english = true, en = true, ["z-library"] = true, zlib = true, libgen = true,
    pdf = true, epub = true, mobi = true, kindle = true, kobo = true, boox = true,
}

local function normalizeGenreCase(g)
    -- Only title-case when completely lowercase so acronyms like "Sci-Fi" or "AI" stay intact
    if g == g:lower() then
        return (g:gsub("(%a)([%w']*)", function(a, b) return a:upper() .. b end))
    end
    return g
end

local function parseGenres(raw)
    if not raw or type(raw) ~= "string" or raw == "" then
        return {}
    end
    local out, seen = {}, {}
    for token in raw:gmatch("[^\r\n,;]+") do
        -- Split composite publisher paths like "Fiction / General" cleanly
        for part in token:gmatch("[^/|]+") do
            local g = part:gsub("^%s+", ""):gsub("%s+$", "")
            local key = g:lower()
            if #g >= 3 and #g <= 24 and not g:match("^%d+$") and not JUNK_GENRES[key] then
                if not seen[key] then
                    seen[key] = true
                    table.insert(out, normalizeGenreCase(g))
                end
            end
        end
    end
    return out
end

local function filenameToTitle(filepath)
    local _, filename = util.splitFilePathName(filepath)
    local name = filename:gsub("%.[^%.]+$", "")
    return name:gsub("_", " ")
end

-- ---------------------------------------------------------------------------
-- S3 Smart Title Handling: Edition cleanup, Main/Subtitle split, word trim
-- ---------------------------------------------------------------------------
local TRAILING_STOP_WORDS = {
    a = true, an = true, the = true, of = true, ["in"] = true, on = true,
    at = true, to = true, ["for"] = true, with = true, by = true, from = true,
    into = true, onto = true, ["and"] = true, ["or"] = true, but = true,
    as = true, is = true, are = true, was = true, that = true, this = true,
}

local function stripEditionSuffix(s)
    if not s then return "" end
    s = s:gsub("%s*%([^%)]*[Ee]dition[^%)]*%)%s*$", "")
    s = s:gsub("%s*%([^%)]*[Ee]d%.?[^%)]*%)%s*$", "")
    s = s:gsub("%s*%([^%)]*[Rr]evised[^%)]*%)%s*$", "")
    s = s:gsub("%s*%([^%)]*[Uu]pdated[^%)]*%)%s*$", "")
    s = s:gsub("%s*%([^%)]*[Uu]nabridged[^%)]*%)%s*$", "")
    s = s:gsub("%s*%([^%)]*[Aa]nniversary[^%)]*%)%s*$", "")
    s = s:gsub("%s*%([^%)]*[Cc]lassics[^%)]*%)%s*$", "")
    s = s:gsub("%s*%([^%)]*[Ss]eries[^%)]*%)%s*$", "")
    s = s:gsub("%s*%[[^%]]*%]%s*$", "")
    return s:gsub("^%s+", ""):gsub("%s+$", "")
end

local function splitBookTitle(raw)
    if not raw or type(raw) ~= "string" then return "", "" end
    local s = stripEditionSuffix(raw:gsub("[\r\n]+", " "):gsub("%s+", " "))
    local main, sub = s:match("^(.-)%s*:%s+(.+)$")
    if not main or #main < 3 then
        main, sub = s:match("^(.-)%s+—%s+(.+)$")
    end
    if not main or #main < 3 then
        main, sub = s:match("^(.-)%s+–%s+(.+)$")
    end
    if not main or #main < 3 then
        main, sub = s:match("^(.-)%s+%-%s+(.+)$")
    end
    if main and #main >= 3 and sub and #sub >= 2 then
        return main:gsub("%s+$", ""), sub:gsub("^%s+", ""):gsub("%s+$", "")
    end
    return s, ""
end

local function smartWordTrim(str, max_chars)
    if not str or #str <= max_chars then return str or "" end
    local cut = str:sub(1, max_chars)
    local sp = cut:match("^(.*)%s+%S*$")
    if sp and #sp >= math.floor(max_chars * 0.5) then
        cut = sp
    end
    cut = cut:gsub("[,;:%-—–/]+$", ""):gsub("%s+$", "")
    for _ = 1, 2 do
        local prefix, last_w = cut:match("^(.-)%s+(%S+)$")
        if prefix and last_w and TRAILING_STOP_WORDS[last_w:lower():gsub("[%p]+$", "")] and #prefix >= 4 then
            cut = prefix:gsub("[,;:%-—–/]+$", ""):gsub("%s+$", "")
        else
            break
        end
    end
    return cut .. "…"
end

-- ---------------------------------------------------------------------------
-- Helper: Load metadata, genres, progress, and crisp cover BlitBuffer
-- ---------------------------------------------------------------------------
local function loadBookMeta(filepath, need_cover, need_details, min_cover_w)
    local meta = {
        file = filepath,
        title = filenameToTitle(filepath),
        authors = "",
        description = "",
        genres = {},
        percent = 0,
        status = nil,
        pages = nil,
        current_page = nil,
        cover_bb = nil,
    }

    local raw_keywords = nil

    if DocSettings:hasSidecarFile(filepath) then
        local ok, ds = pcall(DocSettings.open, DocSettings, filepath)
        if ok and ds then
            local pct = ds:readSetting("percent_finished")
            if type(pct) == "number" then
                meta.percent = math.max(0, math.min(1, pct))
            end
            local summary = ds:readSetting("summary")
            if type(summary) == "table" and summary.status then
                meta.status = summary.status
                if summary.status == "complete" then
                    meta.percent = 1
                end
            end
            local stats = ds:readSetting("stats")
            if type(stats) == "table" then
                if stats.pages and stats.pages > 0 then meta.pages = stats.pages end
                if stats.title and stats.title ~= "" then meta.title = stats.title end
                if stats.authors and stats.authors ~= "" then meta.authors = stats.authors end
            end
            local doc_props = ds:readSetting("doc_props")
            if type(doc_props) == "table" then
                if doc_props.title and doc_props.title ~= "" then meta.title = doc_props.title end
                if doc_props.authors and doc_props.authors ~= "" then meta.authors = doc_props.authors end
                if need_details then
                    if doc_props.description and doc_props.description ~= "" then
                        meta.description = cleanDescription(doc_props.description)
                    end
                    if doc_props.keywords and doc_props.keywords ~= "" then
                        raw_keywords = doc_props.keywords
                    end
                end
            end
            local last_page = ds:readSetting("last_page")
            if type(last_page) == "number" and last_page > 0 then
                meta.current_page = last_page
            elseif meta.percent > 0 and meta.pages and meta.pages > 0 then
                meta.current_page = math.max(1, math.floor(meta.percent * meta.pages + 0.5))
            end
        end
    end

    local BIM = getBookInfoManager()
    if BIM then
        local ok, bi = pcall(BIM.getBookInfo, BIM, filepath, need_cover)
        local need_reextract = (not ok or not bi)
        if not need_reextract and need_cover and bi.has_cover and bi.cover_bb then
            local want_w = min_cover_w or 160
            local cw = bi.cover_bb:getWidth()
            local ch = bi.cover_bb:getHeight()
            if cw > 0 and cw < want_w * 0.75 and ch < want_w * 1.1 then
                local orig_w = bi.cover_sizetag and tonumber(bi.cover_sizetag:match("^(%d+)x"))
                if not orig_w or orig_w > cw then
                    bi.cover_bb:free()
                    bi.cover_bb = nil
                    need_reextract = true
                end
            end
        elseif not need_reextract and need_cover and not bi.cover_fetched then
            need_reextract = true
        end
        if need_reextract then
            local hi_w = math.max(340, math.ceil((min_cover_w or 200) * 1.15))
            local hi_h = math.max(500, math.ceil(hi_w * 1.48))
            local hi_specs = { max_cover_w = hi_w, max_cover_h = hi_h }
            pcall(BIM.extractBookInfo, BIM, filepath, hi_specs)
            ok, bi = pcall(BIM.getBookInfo, BIM, filepath, need_cover)
        end
        if ok and bi then
            if bi.title and bi.title ~= "" then meta.title = bi.title end
            if bi.authors and bi.authors ~= "" then meta.authors = bi.authors end
            if need_details then
                if meta.description == "" and bi.description and bi.description ~= "" then
                    meta.description = cleanDescription(bi.description)
                end
                if (not raw_keywords or raw_keywords == "") and bi.keywords and bi.keywords ~= "" then
                    raw_keywords = bi.keywords
                end
            end
            if (not meta.pages or meta.pages == 0) and bi.pages and bi.pages > 0 then
                meta.pages = bi.pages
            end
            if need_cover and bi.cover_bb then
                meta.cover_bb = bi.cover_bb
            end
        end
    end

    if meta.authors and meta.authors ~= "" then
        meta.authors = meta.authors:gsub("\n+", ", "):gsub("%s+", " ")
    end
    if need_details then
        local custom_desc_map = G_reader_settings:readSetting("simplehome_descriptions")
        local custom_desc = type(custom_desc_map) == "table" and custom_desc_map[filepath] or nil
        if custom_desc and custom_desc ~= "" then
            meta.description = cleanDescription(custom_desc)
            meta.desc_source = "custom"
        elseif meta.description ~= "" then
            meta.desc_source = "metadata"
        else
            local ex = Excerpt.getExcerpt(filepath)
            if ex and ex ~= "" then
                meta.description = ex
                meta.desc_is_excerpt = true
                meta.desc_source = "excerpt"
            else
                meta.desc_source = "none"
            end
        end

        local custom_map = G_reader_settings:readSetting("simplehome_genres")
        local custom_raw = type(custom_map) == "table" and custom_map[filepath] or nil
        if custom_raw and custom_raw ~= "" then
            meta.genres = parseGenres(custom_raw)
        elseif raw_keywords then
            meta.genres = parseGenres(raw_keywords)
        end
    end

    return meta
end

-- ---------------------------------------------------------------------------
-- Active root folders & Library scanner
-- ---------------------------------------------------------------------------
local function getActiveRootFolders(cfg)
    local roots = {}
    local function addRoot(dir)
        if not dir or dir == "" then return end
        if lfs.attributes(dir, "mode") ~= "directory" then return end
        for _, r in ipairs(roots) do
            if r == dir then return end
        end
        table.insert(roots, dir)
    end

    if type(cfg.root_folders) == "table" and #cfg.root_folders > 0 then
        for _, dir in ipairs(cfg.root_folders) do
            addRoot(dir)
        end
        return roots
    end

    -- Default behavior: auto-detect every non-system folder (and Kindle/Kobo root if it holds loose books)
    local detected = UIKit.autoDetectBookFolders()
    for _, dir in ipairs(detected) do
        addRoot(dir)
    end
    return roots
end

local function collectLibraryBooks(cfg)
    local seen = {}
    local history_rank = {}

    if ReadHistory and ReadHistory.reload then
        pcall(ReadHistory.reload, ReadHistory)
    end
    local hist = (ReadHistory and ReadHistory.hist) or {}
    for idx, item in ipairs(hist) do
        if item and item.file and not item.dim then
            local f = item.file
            if UIKit.isBookFile(f) and lfs.attributes(f, "mode") == "file" then
                history_rank[f] = idx
            end
        end
    end

    local all_entries = {}
    local function addFile(path)
        if not path or seen[path] then return end
        local attr = lfs.attributes(path)
        if not attr or attr.mode ~= "file" then return end
        if not UIKit.isBookFile(path) then return end
        seen[path] = true
        table.insert(all_entries, {
            file = path,
            mtime = attr.modification or 0,
            hist_rank = history_rank[path],
        })
    end

    -- Scan configured root folders (skipping system/OEM noise subdirectories)
    local storage_root = UIKit.getStorageRoot()
    local roots = getActiveRootFolders(cfg)
    local function scanDir(dir, depth, direct_only)
        if depth > 4 then return end
        local ok, iter, dir_obj = pcall(lfs.dir, dir)
        if not ok then return end
        for entry in iter, dir_obj do
            if entry ~= "." and entry ~= ".." and entry:sub(1, 1) ~= "." and not entry:match("%.sdr$") then
                local full = dir .. "/" .. entry
                local mode = lfs.attributes(full, "mode")
                if mode == "file" then
                    addFile(full)
                elseif mode == "directory" and not direct_only and not UIKit.SYSTEM_NOISE_DIRS[entry] then
                    scanDir(full, depth + 1, false)
                end
            end
        end
    end
    for _, root in ipairs(roots) do
        -- If user/auto-detect selected the raw storage root (e.g. Kobo /mnt/onboard with loose files),
        -- scan direct files in root without blindly recursing into unrelated folders
        local is_raw_root = (root == storage_root or root == "/storage/emulated/0" or root == "/sdcard")
        scanDir(root, 0, is_raw_root)
    end

    -- Only pull history files if user hasn't explicitly restricted root_folders
    if not (type(cfg.root_folders) == "table" and #cfg.root_folders > 0) then
        for _, item in ipairs(hist) do
            if item and item.file and not item.dim then
                addFile(item.file)
            end
        end
    end

    -- Default recency order to pick Hero book
    table.sort(all_entries, function(a, b)
        if a.hist_rank and b.hist_rank then return a.hist_rank < b.hist_rank
        elseif a.hist_rank then return true
        elseif b.hist_rank then return false
        elseif a.mtime ~= b.mtime then return a.mtime > b.mtime
        else return a.file < b.file end
    end)

    local hero_file = nil
    local lastfile = G_reader_settings:readSetting("lastfile")
    if lastfile and seen[lastfile] then
        hero_file = lastfile
    elseif #all_entries > 0 then
        hero_file = all_entries[1].file
    end

    -- Load lightweight metadata for stats counts + Title/Author sorting
    local reading_count = 0
    local finished_count = 0
    local others = {}

    for _, entry in ipairs(all_entries) do
        local m = loadBookMeta(entry.file, false, false)
        local is_finished = (m.status == "complete") or (m.percent and m.percent >= 0.995)
        if is_finished then
            finished_count = finished_count + 1
        elseif m.percent and m.percent > 0 then
            reading_count = reading_count + 1
        end
        if entry.file ~= hero_file then
            entry.title_key = (m.title or ""):lower()
            entry.author_key = (m.authors ~= "" and m.authors or m.title or ""):lower()
            table.insert(others, entry)
        end
    end

    if cfg.sort_by == "title" then
        table.sort(others, function(a, b)
            if a.title_key ~= b.title_key then return a.title_key < b.title_key end
            return a.file < b.file
        end)
    elseif cfg.sort_by == "author" then
        table.sort(others, function(a, b)
            if a.author_key ~= b.author_key then return a.author_key < b.author_key end
            return a.title_key < b.title_key
        end)
    end

    local other_files = {}
    for i = 1, #others do
        other_files[i] = others[i].file
    end

    return hero_file, other_files, reading_count, finished_count
end

-- ---------------------------------------------------------------------------
-- Live Reading Stats from KOReader statistics.sqlite3 (Today, Month, Streak)
-- ---------------------------------------------------------------------------
local function formatDurationCompact(sec)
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

local function dateStringToNoonTs(ymd)
    local y, mo, d = ymd:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)$")
    if not y then return nil end
    return os.time({ year = tonumber(y), month = tonumber(mo), day = tonumber(d), hour = 12, min = 0, sec = 0 })
end

local function querySQLiteStats()
    local today_sec, month_sec, streak_days = 0, 0, 0
    local db_path = DataStorage:getSettingsDir() .. "/statistics.sqlite3"
    if lfs.attributes(db_path, "mode") ~= "file" then
        return today_sec, month_sec, streak_days
    end

    local ok_open, conn = pcall(SQ3.open, db_path)
    if not ok_open or not conn then
        return today_sec, month_sec, streak_days
    end

    pcall(function()
        local t_val = conn:rowexec([[
            SELECT COALESCE(SUM(duration), 0)
            FROM page_stat_data
            WHERE strftime('%Y-%m-%d', start_time, 'unixepoch', 'localtime')
                = strftime('%Y-%m-%d', 'now', 'localtime');
        ]])
        today_sec = tonumber(t_val) or 0

        local m_val = conn:rowexec([[
            SELECT COALESCE(SUM(duration), 0)
            FROM page_stat_data
            WHERE strftime('%Y-%m', start_time, 'unixepoch', 'localtime')
                = strftime('%Y-%m', 'now', 'localtime');
        ]])
        month_sec = tonumber(m_val) or 0

        local res = conn:exec([[
            SELECT DISTINCT strftime('%Y-%m-%d', start_time, 'unixepoch', 'localtime') AS d
            FROM page_stat_data
            WHERE duration > 0
            ORDER BY d DESC
            LIMIT 400;
        ]])
        if res and res[1] and #res[1] > 0 then
            local dates = res[1]
            local now_t = os.date("*t")
            local today_noon = os.time({ year = now_t.year, month = now_t.month, day = now_t.day, hour = 12, min = 0, sec = 0 })
            local today_str = os.date("%Y-%m-%d", today_noon)
            local yest_str = os.date("%Y-%m-%d", today_noon - 86400)

            local first = dates[1]
            if first == today_str or first == yest_str then
                local expected_ts = dateStringToNoonTs(first)
                for i = 1, #dates do
                    local expected_str = os.date("%Y-%m-%d", expected_ts)
                    if dates[i] == expected_str then
                        streak_days = streak_days + 1
                        expected_ts = expected_ts - 86400
                    else
                        break
                    end
                end
            end
        end
    end)

    pcall(conn.close, conn)
    return today_sec, month_sec, streak_days
end

-- ---------------------------------------------------------------------------
-- Widget: BookCoverCard (sharp 0px rectangle + stepped studio shadow + progress)
-- ---------------------------------------------------------------------------
local BookCoverCard = Widget:extend{
    cover_bb = nil,
    title = "",
    authors = "",
    cover_w = 140,
    cover_h = 200,
    is_hero = false,
    progress = nil,     -- nil (hero) or 0..1 float
    bar_style = "full", -- "full" | "pill" | "diamond" | "off"
    bar_thickness = 2,
}

function BookCoverCard:init()
    -- DPI-aware physical scaling (exact 1.0 on 212 DPI Poke 4 Lite; crisp on 440 DPI Android phones)
    local px1 = UIKit.px1()
    self.shadow_x = (self.is_hero and 6 or 4) * px1
    self.shadow_y = (self.is_hero and 7 or 5) * px1
    self._px1 = px1
    -- True crisp hairline outline
    self.border_px = px1
    self.border_color = self.is_hero and UIKit.COLOR.INK or Blitbuffer.COLOR_GRAY_3
    self.inner_w = self.cover_w - 2 * self.border_px
    self.inner_h = self.cover_h - 2 * self.border_px
    self.dimen = Geom:new{
        w = self.cover_w + self.shadow_x,
        h = self.cover_h + self.shadow_y,
    }

    if self.cover_bb then
        local bw = self.cover_bb:getWidth()
        local bh = self.cover_bb:getHeight()
        if bw > 0 and bh > 0 then
            local scale_w = self.inner_w / bw
            local scale_h = self.inner_h / bh
            local ratio_diff = math.max(scale_w / scale_h, scale_h / scale_w)
            local target_w, target_h
            if ratio_diff <= 1.24 then
                target_w = self.inner_w
                target_h = self.inner_h
            else
                local s = math.min(scale_w, scale_h)
                target_w = math.max(1, math.floor(bw * s + 0.5))
                target_h = math.max(1, math.floor(bh * s + 0.5))
            end
            local scaled = RenderImage:scaleBlitBuffer(self.cover_bb, target_w, target_h, true)
            self.cover_bb = nil
            self._img = ImageWidget:new{
                image = scaled,
                image_disposable = true,
                width = target_w,
                height = target_h,
            }
            self._img_w = target_w
            self._img_h = target_h
        else
            self.cover_bb:free()
            self.cover_bb = nil
        end
    end

    if not self._img then
        local pad = Screen:scaleBySize(10)
        local t_w = self.inner_w - 2 * pad
        local fb_items = {
            align = "center",
            TextBoxWidget:new{
                text = self.title ~= "" and self.title or _("Untitled"),
                face = UIKit.face("semibold", 13),
                fgcolor = UIKit.COLOR.INK,
                alignment = "center",
                width = t_w,
                height = math.floor(self.inner_h * 0.55),
                height_adjust = true,
                height_overflow_show_ellipsis = true,
            },
        }
        if self.authors ~= "" then
            table.insert(fb_items, VerticalSpan:new{ width = Screen:scaleBySize(6) })
            table.insert(fb_items, TextBoxWidget:new{
                text = self.authors,
                face = UIKit.face("light", 10),
                fgcolor = UIKit.COLOR.QUIET,
                alignment = "center",
                width = t_w,
                height = math.floor(self.inner_h * 0.25),
                height_adjust = true,
                height_overflow_show_ellipsis = true,
            })
        end
        self._fallback = VerticalGroup:new(fb_items)
    end
end

function BookCoverCard:getSize()
    return self.dimen
end

function BookCoverCard:paintTo(bb, x, y)
    local cw, ch = self.cover_w, self.cover_h
    local bp = self.border_px
    local s = self._px1 or 1

    -- Stepped 3-layer drop shadow (outer soft falloff -> mid -> crisp contact)
    if self.is_hero then
        bb:paintRect(x + 6 * s, y + 7 * s, cw, ch, Blitbuffer.COLOR_GRAY_E)
        bb:paintRect(x + 4 * s, y + 5 * s, cw, ch, Blitbuffer.COLOR_GRAY_D)
        bb:paintRect(x + 2 * s, y + 3 * s, cw, ch, Blitbuffer.COLOR_GRAY_B)
    else
        bb:paintRect(x + 4 * s, y + 5 * s, cw, ch, Blitbuffer.COLOR_GRAY_E)
        bb:paintRect(x + 3 * s, y + 3 * s, cw, ch, Blitbuffer.COLOR_GRAY_D)
        bb:paintRect(x + 1 * s, y + 2 * s, cw, ch, Blitbuffer.COLOR_GRAY_B)
    end

    -- Thin crisp 1px sharp rectangular border + clean interior
    bb:paintRect(x, y, cw, ch, self.border_color)
    bb:paintRect(x + bp, y + bp, self.inner_w, self.inner_h, UIKit.COLOR.SCRIM_BG)

    if self._img then
        local ix = x + bp + math.floor((self.inner_w - self._img_w) / 2)
        local iy = y + bp + math.floor((self.inner_h - self._img_h) / 2)
        self._img:paintTo(bb, ix, iy)
    elseif self._fallback then
        local fsz = self._fallback:getSize()
        local fx = x + bp + math.floor((self.inner_w - fsz.w) / 2)
        local fy = y + bp + math.floor((self.inner_h - fsz.h) / 2)
        self._fallback:paintTo(bb, fx, fy)
    end

    if self.progress ~= nil then
        UIKit.paintCoverProgress(bb, x, y, cw, ch, self.progress, self.bar_style, self.bar_thickness)
    end
end

function BookCoverCard:free()
    if self._img and self._img.free then
        self._img:free()
    end
    if self.cover_bb then
        self.cover_bb:free()
        self.cover_bb = nil
    end
end

-- ---------------------------------------------------------------------------
-- Widget: DividerRail ('Library' left + flush hairline + Stats/Settings right)
-- ---------------------------------------------------------------------------
local DividerRail = WidgetContainer:extend{
    width = 600,
    stats_active = false,
    settings_active = false,
    page_hint = nil,       -- e.g. "2 / 3" when scrolled past Hero (tapping jumps to top)
    on_title_tap = nil,
    on_stats_tap = nil,
    on_settings_tap = nil,
    on_settings_hold = nil,
}

function DividerRail:init()
    self._icons = {}
    local icon_sz = Screen:scaleBySize(19)
    local btn_pad_x = Screen:scaleBySize(10)
    local btn_pad_y = Screen:scaleBySize(7)

    local title_txt = TextWidget:new{
        text = _("Library"),
        face = UIKit.face("semibold", 15),
        fgcolor = UIKit.COLOR.INK, -- Darker normal title ink
    }
    if self.page_hint and self.page_hint ~= "" then
        local hint_txt = TextWidget:new{
            text = "  ·  " .. self.page_hint,
            face = UIKit.face("light", 12),
            fgcolor = UIKit.COLOR.QUIET,
        }
        self._title = HorizontalGroup:new{ align = "bottom", title_txt, hint_txt }
    else
        self._title = title_txt
    end

    if self.on_title_tap then
        self._title_btn = UIKit.TapZone:new{
            widget = self._title,
            hit_pad_x = Screen:scaleBySize(8),
            hit_pad_y = Screen:scaleBySize(10),
            on_tap = self.on_title_tap,
        }
    end

    local stats_ic = UIKit.icon("chart-bar", icon_sz, self.stats_active and "ink" or "muted")
    local gear_ic = UIKit.icon("gear-six", icon_sz, self.settings_active and "ink" or "muted")
    table.insert(self._icons, stats_ic)
    table.insert(self._icons, gear_ic)

    local stats_box = FrameContainer:new{
        bordersize = 0,
        padding_left = btn_pad_x,
        padding_right = btn_pad_x,
        padding_top = btn_pad_y,
        padding_bottom = btn_pad_y,
        stats_ic,
    }
    local gear_box = FrameContainer:new{
        bordersize = 0,
        padding_left = btn_pad_x,
        padding_right = btn_pad_x,
        padding_top = btn_pad_y,
        padding_bottom = btn_pad_y,
        gear_ic,
    }

    -- Ergonomic >=48px touch targets (separated cleanly to prevent mis-taps)
    self._stats_btn = UIKit.TapZone:new{
        widget = stats_box,
        hit_pad_x = Screen:scaleBySize(4),
        hit_pad_y = Screen:scaleBySize(10),
        on_tap = self.on_stats_tap,
    }
    self._gear_btn = UIKit.TapZone:new{
        widget = gear_box,
        hit_pad_x = Screen:scaleBySize(4),
        hit_pad_y = Screen:scaleBySize(10),
        on_tap = self.on_settings_tap,
        on_hold = self.on_settings_hold,
    }

    self[1] = self._stats_btn
    self[2] = self._gear_btn
    if self._title_btn then
        self[3] = self._title_btn
    end

    self._gap = Screen:scaleBySize(8)
    local h = math.max(self._title:getSize().h + Screen:scaleBySize(10), self._stats_btn:getSize().h)
    self.dimen = Geom:new{ w = self.width, h = h }
end

function DividerRail:getSize()
    return self.dimen
end

function DividerRail:paintTo(bb, x, y)
    local w, h = self.dimen.w, self.dimen.h
    local rail_h = math.max(1, Screen:scaleBySize(1))
    local active_h = math.max(2, Screen:scaleBySize(2))
    local rail_y = y + h - rail_h

    -- Full-width subtle hairline rail
    bb:paintRect(x, rail_y, w, rail_h, UIKit.COLOR.LINE)

    -- Darker 'Library' title sitting cleanly on the far left
    local tsz = self._title:getSize()
    local ty = y + h - tsz.h - Screen:scaleBySize(7)
    if self._title_btn then
        self._title_btn:paintTo(bb, x, ty)
    else
        self._title:paintTo(bb, x, ty)
    end

    -- Right-aligned Settings (last) and Stats (left of Settings)
    local gsz = self._gear_btn:getSize()
    local ssz = self._stats_btn:getSize()
    local gx = x + w - gsz.w
    local gy = y + h - gsz.h
    local sx = gx - self._gap - ssz.w
    local sy = y + h - ssz.h

    self._stats_btn:paintTo(bb, sx, sy)
    self._gear_btn:paintTo(bb, gx, gy)

    -- Flush 2px solid black underline directly ON the divider rail when active
    if self.stats_active then
        bb:paintRect(sx, y + h - active_h, ssz.w, active_h, UIKit.COLOR.INK)
    end
    if self.settings_active then
        bb:paintRect(gx, y + h - active_h, gsz.w, active_h, UIKit.COLOR.INK)
    end
end

function DividerRail:free()
    for _, ic in ipairs(self._icons) do
        if ic and ic.free then pcall(ic.free, ic) end
    end
    self._icons = {}
end

-- ---------------------------------------------------------------------------
-- Widget: ClippedShelf (full-page scroll shelf with clean row clipping)
-- ---------------------------------------------------------------------------
local ClippedShelf = WidgetContainer:extend{
    width = 600,
    height = 400,
    rows = nil,       -- array of rows; each row = { items = { { card, x } }, h = row_h }
    row_gap = 16,
    row_offset = 0,   -- 0-indexed top visible row
}

function ClippedShelf:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = self.width, h = self.height }
    self._tmp_bb = nil
    -- Register all interactive book cards directly as WidgetContainer children for event dispatch
    local idx = 1
    for _, row in ipairs(self.rows or {}) do
        for _, item in ipairs(row.items) do
            self[idx] = item.card
            idx = idx + 1
        end
    end
end

function ClippedShelf:getSize()
    return self.dimen
end

function ClippedShelf:paintTo(bb, x, y)
    self.dimen.x = x
    self.dimen.y = y
    local w, h = self.width, self.height
    if w <= 0 or h <= 0 then return end

    local bb_type = bb:getType()
    if self._tmp_bb and (self._tmp_bb:getWidth() ~= w or self._tmp_bb:getHeight() ~= h or self._tmp_bb:getType() ~= bb_type) then
        self._tmp_bb:free()
        self._tmp_bb = nil
    end
    if not self._tmp_bb then
        self._tmp_bb = Blitbuffer.new(w, h, bb_type)
    end
    self._tmp_bb:fill(UIKit.COLOR.BG)

    -- Compute starting y offset from row_offset
    local scroll_y = 0
    for r = 1, self.row_offset do
        local row = self.rows[r]
        if row then
            scroll_y = scroll_y + row.h + self.row_gap
        end
    end

    local cur_y = -scroll_y
    for _, row in ipairs(self.rows or {}) do
        local row_top = cur_y
        local row_bot = cur_y + row.h
        local visible = (row_bot > 0 and row_top < h)

        for _, item in ipairs(row.items) do
            local card = item.card
            local csz = card:getSize()
            if visible then
                -- Paint into clipped offscreen buffer
                card:paintTo(self._tmp_bb, item.x, row_top)
                -- Set exact screen-space clipped hitbox so peeking bottom cards are accurately tappable
                local vis_top = math.max(0, row_top)
                local vis_bot = math.min(h, row_top + csz.h)
                if vis_bot > vis_top then
                    card:setClippedHitbox(x + item.x, y + vis_top, csz.w, vis_bot - vis_top)
                else
                    card:setClippedHitbox(-1000, -1000, 0, 0)
                end
            else
                card:setClippedHitbox(-1000, -1000, 0, 0)
            end
        end

        cur_y = cur_y + row.h + self.row_gap
    end

    bb:blitFrom(self._tmp_bb, x, y, 0, 0, w, h)
end

function ClippedShelf:free()
    if self._tmp_bb then
        self._tmp_bb:free()
        self._tmp_bb = nil
    end
end

-- ---------------------------------------------------------------------------
-- Helper: Editorial Dot Genres line ('Philosophy · Classics')
-- ---------------------------------------------------------------------------
local function buildEditorialGenres(genres, max_w, on_tap)
    if not genres or #genres == 0 then
        return nil
    end
    local shown = {}
    for i = 1, math.min(3, #genres) do
        table.insert(shown, genres[i])
    end
    local text = table.concat(shown, "  ·  ")
    local txt_w = TextWidget:new{
        text = text,
        face = UIKit.face("medium", 12),
        fgcolor = UIKit.COLOR.MUTED,
        max_width = max_w,
    }
    return UIKit.TapZone:new{
        widget = FrameContainer:new{
            bordersize = 0,
            padding_left = 0,
            padding_right = Screen:scaleBySize(8),
            padding_top = Screen:scaleBySize(3),
            padding_bottom = Screen:scaleBySize(3),
            txt_w,
        },
        hit_pad_y = Screen:scaleBySize(6),
        on_tap = on_tap,
    }
end

-- ---------------------------------------------------------------------------
-- Main Fullscreen HomeScreen Widget
-- ---------------------------------------------------------------------------
local HomeScreen = InputContainer:extend{
    plugin = nil,
    covers_fullscreen = true,
}

function HomeScreen:init()
    self.screen_w = Screen:getWidth()
    self.screen_h = Screen:getHeight()
    self.dimen = Geom:new{ x = 0, y = 0, w = self.screen_w, h = self.screen_h }

    self.config = loadConfig()
    self.scroll_idx = 1
    self.scroll_total = 1
    self.settings_open = false
    self._disposables = {}

    if Device:hasKeys() or Device:isAndroid() then
        self.key_events = {
            Back     = { { Device.input.group.Back } },
            NextRow  = { { "RPgFwd" }, { "LPgFwd" }, { "Down" } },
            PrevRow  = { { "RPgBack" }, { "LPgBack" }, { "Up" } },
        }
    end

    self.ges_events = {
        SwipeShelf = {
            GestureRange:new{
                ges = "swipe",
                range = function() return self.dimen end,
            },
        },
    }

    self:reloadLibraryData()
    self:buildUI()
end

function HomeScreen:onScreenResize(dimen)
    self.screen_w = Screen:getWidth()
    self.screen_h = Screen:getHeight()
    self.dimen = Geom:new{ x = 0, y = 0, w = self.screen_w, h = self.screen_h }
    self.scroll_idx = 1
    self:refreshUI(false)
end

function HomeScreen:_freeDisposables()
    if self._disposables then
        for _, w in ipairs(self._disposables) do
            if w and w.free then
                pcall(w.free, w)
            end
        end
    end
    self._disposables = {}
end

function HomeScreen:onCloseWidget()
    self:_freeDisposables()
    if _active_home == self then
        _active_home = nil
    end
end

function HomeScreen:onShowingReader()
    UIManager:close(self)
end

function HomeScreen:onNetworkConnected()
    self:refreshUI(false)
end

function HomeScreen:onNetworkDisconnected()
    self:refreshUI(false)
end

function HomeScreen:stepShelf(delta)
    if (self.scroll_total or 1) <= 1 then return false end
    local next_idx = math.max(1, math.min(self.scroll_total, (self.scroll_idx or 1) + delta))
    if next_idx ~= self.scroll_idx then
        self.scroll_idx = next_idx
        self:refreshUI(false)
        return true
    end
    return false
end

function HomeScreen:onNextRow()
    return self:stepShelf(1)
end

function HomeScreen:onPrevRow()
    return self:stepShelf(-1)
end

function HomeScreen:onSwipeShelf(_, ges)
    if not ges then return false end
    if ges.direction == "north" or ges.direction == "west" then
        return self:stepShelf(1)
    elseif ges.direction == "south" or ges.direction == "east" then
        return self:stepShelf(-1)
    end
    return false
end

function HomeScreen:onBack()
    -- If scrolled down into full-screen Library, Back returns cleanly to Top (Hero) first
    if (self.scroll_idx or 1) > 1 then
        self.scroll_idx = 1
        self:refreshUI(false)
        return true
    end
    local back_to_exit = G_reader_settings:readSetting("back_to_exit", "prompt")
    if back_to_exit == "always" then
        UIManager:close(self)
        UIManager:broadcastEvent(Event:new("Exit"))
        return true
    elseif back_to_exit == "disable" then
        return true
    else
        UIManager:show(ConfirmBox:new{
            text = _("Exit KOReader?"),
            ok_text = _("Exit"),
            ok_callback = function()
                UIManager:close(self)
                UIManager:broadcastEvent(Event:new("Exit"))
            end,
        })
        return true
    end
end

function HomeScreen:openBook(filepath)
    if not filepath then return end
    local ReaderUI = require("apps/reader/readerui")
    ReaderUI:showReader(filepath)
end

function HomeScreen:openCalendar()
    local cal = CalendarDialog:new{
        week_start = "monday",
    }
    UIManager:show(cal)
end

function HomeScreen:openSettings()
    if self.settings_open then return end
    self.settings_open = true
    self:refreshUI(false)

    local dlg = SettingsDialog:new{
        config = self.config,
        get_active_folders = function()
            return getActiveRootFolders(self.config)
        end,
        on_open_file_browser = function()
            self.settings_open = false
            _bypass_once = true
            UIManager:close(self)
        end,
        on_change = function(needs_rescan)
            saveConfig(self.config)
            self:refreshUI(needs_rescan)
        end,
        on_close = function()
            self.settings_open = false
            self:refreshUI(false)
        end,
    }
    UIManager:show(dlg)
end

function HomeScreen:showEscapeMenu()
    local dlg
    dlg = ButtonDialog:new{
        title = _("Simple Home"),
        buttons = {
            {
                {
                    text = _("Open File Browser"),
                    callback = function()
                        UIManager:close(dlg)
                        _bypass_once = true
                        UIManager:close(self)
                    end,
                },
                {
                    text = _("Refresh Library"),
                    callback = function()
                        UIManager:close(dlg)
                        self:refreshUI(true)
                    end,
                },
            },
        },
    }
    UIManager:show(dlg)
end

function HomeScreen:editBookGenres(meta)
    local custom_map = G_reader_settings:readSetting("simplehome_genres") or {}
    local current_val = custom_map[meta.file]
    if not current_val or current_val == "" then
        current_val = table.concat(meta.genres or {}, ", ")
    end
    local input_dlg
    input_dlg = InputDialog:new{
        title = _("Set Genre Tags"),
        input = current_val,
        input_hint = _("e.g. Philosophy, Classics"),
        buttons = {
            {
                {
                    text = _("Cancel"),
                    callback = function() UIManager:close(input_dlg) end,
                },
                {
                    text = _("Save"),
                    is_enter_default = true,
                    callback = function()
                        local val = (input_dlg:getInputText() or ""):gsub("^%s+", ""):gsub("%s+$", "")
                        local map = G_reader_settings:readSetting("simplehome_genres") or {}
                        map[meta.file] = (val ~= "") and val or nil
                        G_reader_settings:saveSetting("simplehome_genres", map)
                        G_reader_settings:flush()
                        UIManager:close(input_dlg)
                        self:refreshUI(false)
                    end,
                },
            },
        },
    }
    UIManager:show(input_dlg)
    input_dlg:onShowKeyboard()
end

function HomeScreen:editBookDescription(meta)
    local desc_map = G_reader_settings:readSetting("simplehome_descriptions") or {}
    local current_val = desc_map[meta.file] or meta.description or ""
    local input_dlg
    input_dlg = InputDialog:new{
        title = _("Edit Description"),
        input = current_val,
        input_hint = _("Leave empty to use book metadata / excerpt"),
        allow_newline = true,
        buttons = {
            {
                {
                    text = _("Cancel"),
                    callback = function() UIManager:close(input_dlg) end,
                },
                {
                    text = _("Save"),
                    is_enter_default = true,
                    callback = function()
                        local val = (input_dlg:getInputText() or ""):gsub("^%s+", ""):gsub("%s+$", "")
                        local map = G_reader_settings:readSetting("simplehome_descriptions") or {}
                        map[meta.file] = (val ~= "") and val or nil
                        G_reader_settings:saveSetting("simplehome_descriptions", map)
                        G_reader_settings:flush()
                        UIManager:close(input_dlg)
                        self:refreshUI(false)
                    end,
                },
            },
        },
    }
    UIManager:show(input_dlg)
    input_dlg:onShowKeyboard()
end

function HomeScreen:showBookMenu(meta)
    if not meta or not meta.file then return end
    -- Load full metadata + fresh cover thumbnail owned exclusively by BookMenuDialog
    local full_meta = loadBookMeta(meta.file, true, true, Screen:scaleBySize(60))
    local dlg = BookMenuDialog:new{
        meta = full_meta,
        on_edit_genres = function(m)
            self:editBookGenres(m)
        end,
        on_edit_description = function(m)
            self:editBookDescription(m)
        end,
        on_library_changed = function()
            self:refreshUI(true)
        end,
    }
    UIManager:show(dlg)
end

function HomeScreen:reloadLibraryData()
    self._hero_file, self._other_files, self._reading_cnt, self._finished_cnt = collectLibraryBooks(self.config)
    self._today_sec, self._month_sec, self._streak_days = querySQLiteStats()
    self.scroll_idx = 1
end

function HomeScreen:refreshUI(rescan)
    if rescan then
        self:reloadLibraryData()
    end
    self:_freeDisposables()
    self:buildUI()
    UIManager:setDirty(self, "ui")
end

-- ---------------------------------------------------------------------------
-- Top Header: uniform non-bold weight (Time | Wi-Fi icon only + Battery %)
-- ---------------------------------------------------------------------------
function HomeScreen:_buildHeader(content_w)
    local cfg = self.config
    if not cfg.top_time and not cfg.top_wifi and not cfg.top_battery then
        return nil
    end

    local status_face = UIKit.face("regular", 14)

    -- Left: Time (non-bold, same weight as battery)
    local left_widget
    if cfg.top_time then
        local clock_str = datetime.secondsToHour(os.time(), G_reader_settings:isTrue("twelve_hour_clock"))
        left_widget = UIKit.TapZone:new{
            widget = FrameContainer:new{
                bordersize = 0,
                padding_left = 0,
                padding_right = Screen:scaleBySize(12),
                padding_top = Screen:scaleBySize(2),
                padding_bottom = Screen:scaleBySize(2),
                TextWidget:new{
                    text = clock_str,
                    face = status_face,
                    fgcolor = UIKit.COLOR.BODY,
                },
            },
            hit_pad_y = Screen:scaleBySize(8),
            on_hold = function() self:showEscapeMenu() end,
        }
    else
        left_widget = HorizontalSpan:new{ width = 1 }
    end

    -- Right: Phosphor Wi-Fi icon ONLY when connected (hidden when Wi-Fi is off) + Battery %
    local right_items = { align = "center" }
    if cfg.top_wifi then
        local wifi_on = false
        local ok_net, res = pcall(function() return NetworkMgr:isWifiOn() end)
        if ok_net and res then wifi_on = true end

        if wifi_on then
            local wifi_ic = UIKit.icon("wifi-high", Screen:scaleBySize(18), "ink")
            table.insert(self._disposables, wifi_ic)

            local wifi_btn = UIKit.TapZone:new{
                widget = FrameContainer:new{
                    bordersize = 0,
                    padding_left = Screen:scaleBySize(4),
                    padding_right = Screen:scaleBySize(4),
                    padding_top = Screen:scaleBySize(2),
                    padding_bottom = Screen:scaleBySize(2),
                    wifi_ic,
                },
                hit_pad_x = Screen:scaleBySize(6),
                hit_pad_y = Screen:scaleBySize(8),
                on_tap = function()
                    if NetworkMgr and NetworkMgr.openSettings then
                        pcall(NetworkMgr.openSettings, NetworkMgr)
                    end
                end,
                on_hold = function() self:showEscapeMenu() end,
            }
            table.insert(right_items, wifi_btn)
        end
    end

    if cfg.top_battery then
        local batt_str = ""
        local ok_pow, powerd = pcall(function() return Device:getPowerDevice() end)
        if ok_pow and powerd and powerd.getCapacity then
            local ok_cap, cap = pcall(powerd.getCapacity, powerd)
            if ok_cap and type(cap) == "number" then
                batt_str = string.format("%d%%", cap)
            end
        end
        if batt_str ~= "" then
            if #right_items > 0 then
                table.insert(right_items, HorizontalSpan:new{ width = Screen:scaleBySize(10) })
            end
            table.insert(right_items, TextWidget:new{
                text = batt_str,
                face = status_face,
                fgcolor = UIKit.COLOR.BODY,
            })
        end
    end

    if not cfg.top_time and #right_items == 0 then
        return nil
    end

    local right_grp = (#right_items > 0) and HorizontalGroup:new(right_items) or HorizontalSpan:new{ width = 1 }
    local header_h = math.max(left_widget:getSize().h, right_grp:getSize().h)
    local left_w = math.floor(content_w * 0.45)
    local right_w = content_w - left_w

    return HorizontalGroup:new{
        align = "center",
        LeftContainer:new{
            dimen = Geom:new{ w = left_w, h = header_h },
            left_widget,
        },
        RightContainer:new{
            dimen = Geom:new{ w = right_w, h = header_h },
            right_grp,
        },
    }
end

-- ---------------------------------------------------------------------------
-- Hero Section: Always largest sharp rectangular cover + S3 Smart Title
-- + F3 Guarded Excerpt + F1 Adaptive Compact fallback + Pill progress bar
-- ---------------------------------------------------------------------------
function HomeScreen:_buildHero(hero_file, content_w)
    local is_narrow = UIKit.isNarrow()
    local max_hero_h = math.floor(self.screen_h * (UIKit.isLandscape() and 0.34 or 0.36))
    local ratio = is_narrow and 0.33 or 0.295
    local normal_cover_w = math.min(math.floor(content_w * ratio), math.floor(max_hero_h / 1.45))

    if not hero_file then
        return CenterContainer:new{
            dimen = Geom:new{ w = content_w, h = Screen:scaleBySize(200) },
            TextWidget:new{
                text = _("No books found — select folders in Settings"),
                face = UIKit.face("regular", 15),
                fgcolor = UIKit.COLOR.MUTED,
            },
        }, normal_cover_w, normal_cover_w
    end

    local meta = loadBookMeta(hero_file, true, true, normal_cover_w)
    local has_desc = (meta.description ~= nil and meta.description ~= "")
    local has_genres = (self.config.show_genres and meta.genres and #meta.genres > 0)
    -- F1 Adaptive Compact Hero when neither description/excerpt nor genres exist
    local is_compact = (not has_desc) and (not has_genres)

    local compact_ratio = is_narrow and 0.285 or 0.255
    local cover_w = is_compact
        and math.min(math.floor(content_w * compact_ratio), math.floor(max_hero_h / 1.45))
        or normal_cover_w
    local cover_h = math.floor(cover_w * 1.45)
    local gap = Screen:scaleBySize(is_narrow and 14 or 18)

    local cover_card = BookCoverCard:new{
        cover_bb = meta.cover_bb,
        title = meta.title,
        authors = meta.authors,
        cover_w = cover_w,
        cover_h = cover_h,
        is_hero = true,
        progress = nil,
    }
    table.insert(self._disposables, cover_card)

    local cover_sz = cover_card:getSize()
    local right_w = content_w - cover_sz.w - gap

    -- S3 Smart Title & Subtitle split with optical sizing
    local main_title, sub_title = splitBookTitle(meta.title)
    if main_title == "" then main_title = meta.title end
    local t_pt = 22
    if #main_title > 40 then
        t_pt = 17.5
    elseif #main_title > 26 then
        t_pt = 19.5
    end
    local title_face = UIKit.face("bold", t_pt)
    local title_w = TextBoxWidget:new{
        text = main_title,
        face = title_face,
        fgcolor = UIKit.COLOR.INK,
        width = right_w,
        height = math.floor(title_face.size * 2.65),
        height_adjust = true,
        height_overflow_show_ellipsis = true,
    }

    local sub_w = nil
    if sub_title ~= "" then
        local sub_face = UIKit.face("regular", 13)
        sub_w = TextBoxWidget:new{
            text = sub_title,
            face = sub_face,
            fgcolor = UIKit.COLOR.MUTED,
            width = right_w,
            height = math.floor(sub_face.size * 1.45),
            height_adjust = true,
            height_overflow_show_ellipsis = true,
        }
    end

    -- Slimmer, quieter Light-weight author
    local author_face = UIKit.face("light", 13.5)
    local author_w
    if meta.authors ~= "" then
        author_w = TextBoxWidget:new{
            text = meta.authors,
            face = author_face,
            fgcolor = UIKit.COLOR.QUIET,
            width = right_w,
            height = math.floor(author_face.size * 1.5),
            height_adjust = true,
            height_overflow_show_ellipsis = true,
        }
    else
        author_w = VerticalSpan:new{ width = 0 }
    end

    -- Editorial Dot Genres (directly tappable to edit!)
    local genre_row = nil
    if self.config.show_genres then
        genre_row = buildEditorialGenres(meta.genres, right_w, function()
            self:editBookGenres(meta)
        end)
    end
    local genre_h = genre_row and (genre_row:getSize().h + Screen:scaleBySize(6)) or 0

    -- Pill-shaped Hero progress bar
    local pct = meta.percent or 0
    local pct_int = math.floor(pct * 100 + 0.5)
    local pct_txt = TextWidget:new{
        text = string.format("%d%%", pct_int),
        face = UIKit.face("medium", 13),
        fgcolor = UIKit.COLOR.INK,
    }
    local pages_txt = nil
    if meta.pages and meta.pages > 0 then
        local cur = meta.current_page or math.max(1, math.floor(pct * meta.pages + 0.5))
        pages_txt = TextWidget:new{
            text = string.format("%d / %d", cur, meta.pages),
            face = UIKit.face("light", 12),
            fgcolor = UIKit.COLOR.QUIET,
        }
    end

    local bar_gap = Screen:scaleBySize(is_narrow and 8 or 10)
    local bar_w = right_w - pct_txt:getSize().w - bar_gap
    if pages_txt then
        bar_w = bar_w - pages_txt:getSize().w - bar_gap
    end
    bar_w = math.max(Screen:scaleBySize(is_narrow and 52 or 80), bar_w)

    local progress_bar = UIKit.PillProgressBar:new{
        width = bar_w,
        height = math.max(6, Screen:scaleBySize(5)),
        percentage = pct,
    }

    local prog_items = {
        align = "center",
        pct_txt,
        HorizontalSpan:new{ width = bar_gap },
        progress_bar,
    }
    if pages_txt then
        table.insert(prog_items, HorizontalSpan:new{ width = bar_gap })
        table.insert(prog_items, pages_txt)
    end
    local progress_row = HorizontalGroup:new(prog_items)

    local cover_tap = UIKit.TapZone:new{
        widget = cover_card,
        on_tap = function() self:openBook(meta.file) end,
        on_hold = function() self:showBookMenu(meta) end,
    }

    -- Build title + optional subtitle + author header group
    local header_items = { align = "left", title_w }
    if sub_w then
        table.insert(header_items, VerticalSpan:new{ width = Screen:scaleBySize(2) })
        table.insert(header_items, sub_w)
    end
    table.insert(header_items, VerticalSpan:new{ width = Screen:scaleBySize(4) })
    table.insert(header_items, author_w)
    local title_stack = VerticalGroup:new(header_items)

    if is_compact then
        -- F1 Adaptive Compact: vertically center title/author/progress beside cover (zero empty gap)
        local prog_gap = Screen:scaleBySize(18)
        local stack_h = title_stack:getSize().h + prog_gap + progress_row:getSize().h
        local pad_top = math.max(0, math.floor((cover_h - stack_h) * 0.45))

        local compact_body = UIKit.TapZone:new{
            widget = VerticalGroup:new{
                align = "left",
                VerticalSpan:new{ width = pad_top },
                title_stack,
                VerticalSpan:new{ width = prog_gap },
                progress_row,
            },
            on_tap = function() self:openBook(meta.file) end,
            on_hold = function() self:showBookMenu(meta) end,
        }
        return HorizontalGroup:new{
            align = "top",
            cover_tap,
            HorizontalSpan:new{ width = gap },
            compact_body,
        }, cover_w, normal_cover_w
    end

    -- Standard Hero: summary or guarded opening excerpt naturally fills ALL remaining vertical space
    local used_h = title_stack:getSize().h
        + Screen:scaleBySize(10)
        + genre_h
        + progress_row:getSize().h
        + Screen:scaleBySize(10)
    local avail_desc_h = math.max(0, cover_h - used_h)

    local desc_w
    local desc_face = UIKit.face("regular", 13.5)
    local min_line_h = math.floor(desc_face.size * 1.2)
    if has_desc and avail_desc_h >= min_line_h then
        desc_w = TextBoxWidget:new{
            text = meta.description,
            face = desc_face,
            fgcolor = UIKit.COLOR.BODY,
            width = right_w,
            height = avail_desc_h,
            height_adjust = true,
            height_overflow_show_ellipsis = true,
        }
    else
        desc_w = VerticalSpan:new{ width = 0 }
    end

    local top_block_h = title_stack:getSize().h + Screen:scaleBySize(10) + desc_w:getSize().h
    local bottom_block_h = genre_h + progress_row:getSize().h
    local flex_gap = math.max(Screen:scaleBySize(8), cover_h - top_block_h - bottom_block_h)

    local top_tap = UIKit.TapZone:new{
        widget = VerticalGroup:new{
            align = "left",
            title_stack,
            VerticalSpan:new{ width = Screen:scaleBySize(10) },
            desc_w,
            VerticalSpan:new{ width = flex_gap },
        },
        on_tap = function() self:openBook(meta.file) end,
        on_hold = function() self:showBookMenu(meta) end,
    }

    local prog_tap = UIKit.TapZone:new{
        widget = progress_row,
        on_tap = function() self:openBook(meta.file) end,
        on_hold = function() self:showBookMenu(meta) end,
    }

    local right_items = { align = "left", top_tap }
    if genre_row then
        table.insert(right_items, genre_row)
        table.insert(right_items, VerticalSpan:new{ width = Screen:scaleBySize(6) })
    end
    table.insert(right_items, prog_tap)

    return HorizontalGroup:new{
        align = "top",
        cover_tap,
        HorizontalSpan:new{ width = gap },
        VerticalGroup:new(right_items),
    }, cover_w, normal_cover_w
end

-- ---------------------------------------------------------------------------
-- Half-Cover Subtle Framed Stats Strip (unified page background, 6px border)
-- Today | Month | Reading | [Finished if >= 1] | Streak
-- ---------------------------------------------------------------------------
function HomeScreen:_buildStatsStrip(content_w)
    if not self.config.stats_expanded then
        return nil
    end

    local metrics = {
        { val = formatDurationCompact(self._today_sec), label = _("Today") },
        { val = formatDurationCompact(self._month_sec), label = _("Month") },
        { val = tostring(self._reading_cnt or 0),       label = _("Reading") },
    }
    if (self._finished_cnt or 0) >= 1 then
        table.insert(metrics, { val = tostring(self._finished_cnt), label = _("Finished") })
    end
    table.insert(metrics, { val = string.format("%dd", self._streak_days or 0), label = _("Streak") })

    local border_px = math.max(1, Screen:scaleBySize(1))
    local pad_h = Screen:scaleBySize(8)
    local pad_v = Screen:scaleBySize(12)
    local inner_w = content_w - 2 * (border_px + pad_h)

    local caret_ic = UIKit.icon("caret-right", Screen:scaleBySize(14), "muted")
    table.insert(self._disposables, caret_ic)
    local caret_reserve = caret_ic:getSize().w + Screen:scaleBySize(8)

    local n = #metrics
    local vline_w = math.max(1, Screen:scaleBySize(1))
    local metrics_w = inner_w - caret_reserve
    local col_w = math.floor((metrics_w - (n - 1) * vline_w) / n)

    local cols_group = { align = "center" }
    local col_h = 0
    local col_widgets = {}

    for i, m in ipairs(metrics) do
        local val_w = TextWidget:new{
            text = m.val,
            face = UIKit.face("semibold", 15),
            fgcolor = UIKit.COLOR.INK,
        }
        local lbl_w = TextWidget:new{
            text = m.label,
            face = UIKit.face("light", 11),
            fgcolor = UIKit.COLOR.QUIET,
        }
        local vg = VerticalGroup:new{
            align = "center",
            val_w,
            VerticalSpan:new{ width = Screen:scaleBySize(4) },
            lbl_w,
        }
        col_h = math.max(col_h, vg:getSize().h)
        col_widgets[i] = vg
    end

    for i = 1, n do
        if i > 1 then
            table.insert(cols_group, LineWidget:new{
                dimen = Geom:new{ w = vline_w, h = math.max(Screen:scaleBySize(24), col_h - Screen:scaleBySize(4)) },
                background = UIKit.COLOR.SOFT_LINE,
            })
        end
        table.insert(cols_group, CenterContainer:new{
            dimen = Geom:new{ w = col_w, h = col_h },
            col_widgets[i],
        })
    end

    table.insert(cols_group, RightContainer:new{
        dimen = Geom:new{ w = caret_reserve, h = col_h },
        caret_ic,
    })

    local strip_frame = FrameContainer:new{
        bordersize = border_px,
        color = UIKit.COLOR.LINE,
        background = UIKit.COLOR.BG,
        radius = UIKit.radiusSurface(),
        padding_left = pad_h,
        padding_right = pad_h,
        padding_top = pad_v,
        padding_bottom = pad_v,
        HorizontalGroup:new(cols_group),
    }

    return UIKit.TapZone:new{
        widget = strip_frame,
        on_tap = function()
            self:openCalendar()
        end,
    }
end

-- ---------------------------------------------------------------------------
-- Single Shelf Book Card: sharp smaller cover + bar + larger title + slim author
-- ---------------------------------------------------------------------------
function HomeScreen:_buildShelfCard(filepath, cell_w, cover_w, cover_h)
    local meta = loadBookMeta(filepath, true, false, cover_w)
    local pct = meta.percent or 0
    if meta.status == "complete" then pct = 1 end

    local cover_card = BookCoverCard:new{
        cover_bb = meta.cover_bb,
        title = meta.title,
        authors = meta.authors,
        cover_w = cover_w,
        cover_h = cover_h,
        is_hero = false,
        progress = pct,
        bar_style = self.config.bar_style,
        bar_thickness = self.config.bar_thickness,
    }
    table.insert(self._disposables, cover_card)

    local text_w = cell_w - Screen:scaleBySize(4)

    -- S3 Smart Title: strip subtitle/edition noise + optical sizing + clean word-boundary trim
    local main_title = splitBookTitle(meta.title)
    if main_title == "" then main_title = meta.title end
    local display_title = smartWordTrim(main_title, 38)
    local title_pt = 14.5
    if #display_title > 30 then
        title_pt = 12.5
    elseif #display_title > 18 then
        title_pt = 13.5
    end
    local title_face = UIKit.face("semibold", title_pt)
    local title_w = TextBoxWidget:new{
        text = display_title,
        face = title_face,
        fgcolor = UIKit.COLOR.INK,
        alignment = "center",
        width = text_w,
        height = math.floor(title_face.size * 2.65),
        height_adjust = true,
        height_overflow_show_ellipsis = true,
    }

    local items = {
        align = "center",
        CenterContainer:new{
            dimen = Geom:new{ w = cell_w, h = cover_card:getSize().h },
            cover_card,
        },
        VerticalSpan:new{ width = Screen:scaleBySize(8) },
        CenterContainer:new{
            dimen = Geom:new{ w = cell_w, h = title_w:getSize().h },
            title_w,
        },
    }

    if self.config.show_author then
        -- Slimmer, quieter, smaller Light-weight author (slightly larger for comfort)
        local author_face = UIKit.face("light", 12)
        local author_w = TextBoxWidget:new{
            text = meta.authors ~= "" and meta.authors or " ",
            face = author_face,
            fgcolor = UIKit.COLOR.QUIET,
            alignment = "center",
            width = text_w,
            height = math.floor(author_face.size * 1.45),
            height_adjust = true,
            height_overflow_show_ellipsis = true,
        }
        table.insert(items, VerticalSpan:new{ width = Screen:scaleBySize(3) })
        table.insert(items, CenterContainer:new{
            dimen = Geom:new{ w = cell_w, h = author_w:getSize().h },
            author_w,
        })
    end

    return UIKit.TapZone:new{
        widget = VerticalGroup:new(items),
        on_tap = function() self:openBook(meta.file) end,
        on_hold = function() self:showBookMenu(meta) end,
    }
end

-- ---------------------------------------------------------------------------
-- Assemble Full HomeScreen Layout (8px E-Ink Spatial System)
-- ---------------------------------------------------------------------------
function HomeScreen:buildUI()
    self.screen_w = Screen:getWidth()
    self.screen_h = Screen:getHeight()
    self.dimen = Geom:new{ x = 0, y = 0, w = self.screen_w, h = self.screen_h }

    local is_narrow = UIKit.isNarrow()
    local is_land = UIKit.isLandscape()

    -- Hardware-safe bezel margin on e-readers (24dp), clean edge-to-edge margin on phones (16dp)
    local margin_h = Screen:scaleBySize(is_narrow and 16 or 24)
    local margin_top = Screen:scaleBySize(is_narrow and 12 or 16)
    local bottom_safe = (Device:isAndroid() and is_narrow) and Screen:scaleBySize(12) or 0
    local content_w = self.screen_w - 2 * margin_h

    local u1 = Screen:scaleBySize(8)
    local u2 = Screen:scaleBySize(is_narrow and 12 or 16)

    -- 1. Top Header (nil if all visible elements are hidden/off)
    local header = self:_buildHeader(content_w)

    -- 2. Hero cover reference dimensions (kept consistent across all pages; Hero BlitBuffer
    --    is only decoded when on Page 1 to minimize RAM on large libraries)
    local max_hero_h = math.floor(self.screen_h * (is_land and 0.34 or 0.36))
    local hero_ratio = is_narrow and 0.33 or 0.295
    local ref_hero_w = math.min(math.floor(content_w * hero_ratio), math.floor(max_hero_h / 1.45))
    local ref_hero_h = math.floor(ref_hero_w * 1.45) + 7 * UIKit.px1()

    -- 3. Optional Half-Cover Subtle Framed Stats Strip
    local stats_strip = self:_buildStatsStrip(content_w)
    local stats_h = stats_strip and (stats_strip:getSize().h + u2) or 0

    local header_h = header and (header:getSize().h + u2) or 0
    local probe_div = DividerRail:new{ width = content_w }
    local div_h = probe_div:getSize().h
    probe_div:free()

    local p1_top_used = margin_top + header_h + ref_hero_h + u1 + div_h + u2 + stats_h
    local full_top_used = margin_top + header_h + div_h + u2 + stats_h
    local p1_avail_h = math.max(Screen:scaleBySize(140), self.screen_h - p1_top_used - bottom_safe)
    local full_avail_h = math.max(Screen:scaleBySize(240), self.screen_h - full_top_used - bottom_safe)

    -- Responsive columns: 3 in portrait (phones & e-readers), 4-6 in landscape/tablets
    local cols = is_land and math.max(4, math.min(6, math.floor(UIKit.logicalWidth() / 145))) or 3
    local col_gap = Screen:scaleBySize(is_narrow and 10 or 16)
    local row_gap = u2
    local cell_w = math.floor((content_w - (cols - 1) * col_gap) / cols)

    -- Target cover size: consistent across all pages while ALWAYS visibly smaller than Hero cover
    local shelf_pad = Screen:scaleBySize(is_narrow and 10 or 16)
    local hero_scale = is_narrow and 0.78 or 0.72
    local hero_margin = Screen:scaleBySize(is_narrow and 10 or 18)
    local max_shelf_w = math.min(
        cell_w - shelf_pad,
        math.floor(ref_hero_w * hero_scale),
        ref_hero_w - hero_margin
    )
    local cover_w = math.max(Screen:scaleBySize(72), max_shelf_w)
    local cover_h = math.floor(cover_w * 1.43)

    -- Compute uniform estimated row height for instant pagination across unlimited libraries
    local est_title_h = math.floor(UIKit.face("semibold", 14.5).size * 1.75)
    local est_author_h = self.config.show_author
        and (Screen:scaleBySize(3) + math.floor(UIKit.face("light", 12).size * 1.45))
        or 0
    local est_row_h = cover_h + 5 * UIKit.px1() + Screen:scaleBySize(8) + est_title_h + est_author_h

    local other_files = self._other_files or {}
    local total_rows = math.ceil(#other_files / cols)
    local est_total_h = (total_rows > 0) and (total_rows * est_row_h + (total_rows - 1) * row_gap) or 0

    -- Build Full-Page Scroll stops without decoding off-screen covers:
    --   Stop 1: Top of Home (Hero + Library Divider + initial shelf rows)
    --   Stop 2+: Hero scrolls off-screen -> Full-Screen Library rows
    local scroll_stops = { { show_hero = true, first_row = 0 } }
    local p1_full_rows = math.max(1, math.floor((p1_avail_h + row_gap) / (est_row_h + row_gap)))
    local full_vis_rows = math.max(1, math.floor((full_avail_h + row_gap) / (est_row_h + row_gap)))

    if total_rows > 0 and est_total_h > p1_avail_h then
        local max_full_start = math.max(0, total_rows - full_vis_rows)
        local cur_row = math.min(max_full_start, p1_full_rows)
        table.insert(scroll_stops, { show_hero = false, first_row = cur_row })
        while cur_row < max_full_start do
            cur_row = math.min(max_full_start, cur_row + full_vis_rows)
            table.insert(scroll_stops, { show_hero = false, first_row = cur_row })
        end
    end

    self.scroll_total = #scroll_stops
    self.scroll_idx = math.max(1, math.min(self.scroll_total, self.scroll_idx or 1))
    local active_stop = scroll_stops[self.scroll_idx]
    local show_hero = active_stop.show_hero

    -- Build Hero ONLY on Page 1 (zero wasted Hero cover RAM on Page 2+)
    local hero = nil
    if show_hero then
        local actual_hero_w
        hero, actual_hero_w = self:_buildHero(self._hero_file, content_w)
        if actual_hero_w and actual_hero_w - hero_margin < cover_w then
            cover_w = math.max(Screen:scaleBySize(72), actual_hero_w - hero_margin)
            cover_h = math.floor(cover_w * 1.43)
        end
    end

    -- 4. Divider Rail ('Library' left — shows quiet page hint & tap-to-top when scrolled past Hero)
    local page_hint = (self.scroll_total > 1 and not show_hero)
        and string.format("%d / %d", self.scroll_idx, self.scroll_total)
        or nil
    local divider = DividerRail:new{
        width = content_w,
        stats_active = self.config.stats_expanded == true,
        settings_active = self.settings_open == true,
        page_hint = page_hint,
        on_title_tap = (not show_hero) and function()
            self.scroll_idx = 1
            self:refreshUI(false)
        end or nil,
        on_stats_tap = function()
            self.config.stats_expanded = not self.config.stats_expanded
            saveConfig(self.config)
            self:refreshUI(false)
        end,
        on_settings_tap = function()
            self:openSettings()
        end,
        on_settings_hold = function()
            self:showEscapeMenu()
        end,
    }
    table.insert(self._disposables, divider)

    -- Assemble page top stack
    local body_items = {
        align = "left",
        VerticalSpan:new{ width = margin_top },
    }
    if header then
        table.insert(body_items, header)
        table.insert(body_items, VerticalSpan:new{ width = u2 })
    end
    if show_hero and hero then
        table.insert(body_items, hero)
        table.insert(body_items, VerticalSpan:new{ width = u1 })
    end
    table.insert(body_items, divider)
    table.insert(body_items, VerticalSpan:new{ width = u2 })
    if stats_strip then
        table.insert(body_items, stats_strip)
        table.insert(body_items, VerticalSpan:new{ width = u2 })
    end

    local top_group = VerticalGroup:new(body_items)
    local shelf_avail_h = math.max(Screen:scaleBySize(140), self.screen_h - top_group:getSize().h - bottom_safe)

    -- Lazy Per-Page Cover Loading: ONLY decode covers for rows visible/peeking on THIS page!
    local visible_rows_data = {}
    if total_rows > 0 then
        local start_r = active_stop.first_row
        local max_render_rows = math.ceil((shelf_avail_h + row_gap) / math.max(1, est_row_h)) + 1
        local end_r = math.min(total_rows - 1, start_r + max_render_rows)
        local acc_h = 0
        for r = start_r, end_r do
            local row_items = {}
            local max_h = 0
            for c = 0, cols - 1 do
                local idx = r * cols + c + 1
                local f = other_files[idx]
                if f then
                    local card = self:_buildShelfCard(f, cell_w, cover_w, cover_h)
                    local ch = card:getSize().h
                    if ch > max_h then max_h = ch end
                    table.insert(row_items, {
                        card = card,
                        x = c * (cell_w + col_gap),
                    })
                end
            end
            if #row_items > 0 then
                table.insert(visible_rows_data, { items = row_items, h = max_h })
                acc_h = acc_h + max_h + (#visible_rows_data > 1 and row_gap or 0)
                if acc_h >= shelf_avail_h + Screen:scaleBySize(40) then
                    break
                end
            end
        end
    end

    local shelf_widget
    if #visible_rows_data == 0 then
        shelf_widget = CenterContainer:new{
            dimen = Geom:new{ w = content_w, h = math.floor(shelf_avail_h * 0.55) },
            TextWidget:new{
                text = _("Add more books or select folders in Settings"),
                face = UIKit.face("regular", 14),
                fgcolor = UIKit.COLOR.MUTED,
            },
        }
    else
        shelf_widget = ClippedShelf:new{
            width = content_w,
            height = shelf_avail_h,
            rows = visible_rows_data,
            row_gap = row_gap,
            row_offset = 0,
        }
        table.insert(self._disposables, shelf_widget)
    end

    table.insert(top_group, shelf_widget)
    top_group:resetLayout()

    self[1] = FrameContainer:new{
        width = self.screen_w,
        height = self.screen_h,
        bordersize = 0,
        padding_left = margin_h,
        padding_right = margin_h,
        padding_top = 0,
        padding_bottom = 0,
        background = UIKit.COLOR.BG,
        top_group,
    }
end

-- ---------------------------------------------------------------------------
-- Plugin Entry Point: SimpleHome
-- ---------------------------------------------------------------------------
local SimpleHome = WidgetContainer:extend{
    name = "simplehome",
    is_doc_only = false,
}

function SimpleHome:init()
    self:_registerStartWithMenu()
    self:_hookReaderReturnToHome()
    if self.ui and self.ui.menu then
        self.ui.menu:registerToMainMenu(self)
    end

    if G_reader_settings:readSetting("start_with") == "simplehome" then
        -- Pressing Back inside a book returns to Simple Home instead of exiting to device home
        local bir = G_reader_settings:readSetting("back_in_reader")
        if bir == "default" or bir == nil then
            G_reader_settings:saveSetting("back_in_reader", "filebrowser")
            G_reader_settings:flush()
        end
        if not (self.ui and self.ui.document) then
            if _bypass_once then
                _bypass_once = false
            else
                UIManager:nextTick(function()
                    self:showHome()
                end)
            end
        end
    end
end

local function homeRefreshMode()
    if Device.hasEinkScreen then
        return Device:hasEinkScreen() and "full" or "ui"
    elseif Device.hasColorScreen then
        return Device:hasColorScreen() and "ui" or "full"
    end
    return "full"
end

function SimpleHome:_hookReaderReturnToHome()
    local ok, ReaderUI = pcall(require, "apps/reader/readerui")
    if not ok or not ReaderUI or ReaderUI._simplehome_return_patched then
        return
    end
    ReaderUI._simplehome_return_patched = true

    local orig_show_fm = ReaderUI.showFileManager
    ReaderUI.showFileManager = function(this, file, selected_files)
        orig_show_fm(this, file, selected_files)
        if G_reader_settings:readSetting("start_with") == "simplehome" then
            if _bypass_once then
                _bypass_once = false
            else
                UIManager:nextTick(function()
                    if _active_home then
                        _active_home:refreshUI(true)
                    else
                        local home = HomeScreen:new{ plugin = self }
                        _active_home = home
                        UIManager:show(home, homeRefreshMode())
                    end
                end)
            end
        end
    end
end

function SimpleHome:showHome()
    if _active_home then
        _active_home:refreshUI(true)
        return
    end
    local home = HomeScreen:new{
        plugin = self,
    }
    _active_home = home
    UIManager:show(home, homeRefreshMode())
end

function SimpleHome:addToMainMenu(menu_items)
    menu_items.simple_home = {
        text = _("Simple Home"),
        sorting_hint = "more_tools",
        callback = function()
            self:showHome()
        end,
    }
end

function SimpleHome:_registerStartWithMenu()
    local ok, FMMenu = pcall(require, "apps/filemanager/filemanagermenu")
    if not ok or not FMMenu or type(FMMenu.getStartWithMenuTable) ~= "function" then
        return
    end
    if FMMenu._simplehome_patched then return end
    FMMenu._simplehome_patched = true

    local orig_get = FMMenu.getStartWithMenuTable
    FMMenu.getStartWithMenuTable = function(this, ...)
        local tbl = orig_get(this, ...)
        if type(tbl) == "table" then
            local exists = false
            for _, item in ipairs(tbl) do
                if item and item._simplehome_entry then
                    exists = true
                    break
                end
            end
            if not exists then
                table.insert(tbl, {
                    _simplehome_entry = true,
                    text = _("Simple Home"),
                    checked_func = function()
                        return G_reader_settings:readSetting("start_with") == "simplehome"
                    end,
                    callback = function()
                        G_reader_settings:saveSetting("start_with", "simplehome")
                    end,
                })
            end
        end
        return tbl
    end
end

return SimpleHome
