--[[--
Universal Opening-Paragraph Excerpt Extractor for Simple Home v2.
Supports:
  - EPUB: Fast direct ffi/archiver zip parse (zero CREngine overhead, <0.5MB RAM)
          using EPUB2 <guide type="text"> & EPUB3 bodymatter landmarks first,
          then front-matter-filtered spine walking.
  - Text PDF (<= 40MB): MuPDF text boxes via DocumentRegistry without page rendering,
          using PDF TOC to skip Cover/TOC/Copyright/Preface/Foreword pages.
  - FB2 / HTML / XHTML / TXT / MD: Lightweight bounded direct read (<= 128KB).
  - MOBI / AZW3 / Scanned PDF / CBZ: Safely skipped (zero heavy layout RAM spike),
          letting Hero fall back cleanly to F1 Adaptive Compact mode.
Never touches ReaderUI, ReaderStatistics, or ReadHistory.
Results (including "none") are cached per filepath + mtime in G_reader_settings.
--]]--

local Archiver = require("ffi/archiver")
local DocumentRegistry = require("document/documentregistry")
local lfs = require("libs/libkoreader-lfs")

local Excerpt = {}

local MAX_PDF_BYTES = 40 * 1024 * 1024
local MAX_TEXT_READ = 131072
local MAX_XHTML_BYTES = 1024 * 1024

-- Front-matter patterns for filenames, idrefs, TOC labels, and section headings
local FRONT_MATTER_PATTERNS = {
    "cover", "title", "halftitle", "half_title", "half%-title",
    "copy", "copyright", "colophon", "legal", "imprint", "cip",
    "dedic", "epigraph", "toc", "contents", "nav", "navigation",
    "praise", "endorse", "blurb", "acclaim", "reviews",
    "also", "other_books", "otherbooks", "by_the_same",
    "about", "bio", "author", "publisher", "promo", "adcard", "advert",
    "acknow", "preface", "foreword", "intro", "prologue", "note",
    "front", "^fm", "_fm", "%-fm", "pub", "isbn", "backmatter",
    "appendix", "glossary", "biblio", "index", "endnote", "footnote",
    "illustration", "maps", "list_of", "characters", "cast",
}

-- Publishing / copyright / front-matter text signals inside candidate paragraphs
local JUNK_PROSE_PATTERNS = {
    "copyright", "©", "all rights reserved", "isbn", "issn", "lccn",
    "published by", "published in", "first published", "first edition",
    "harpercollins", "penguin", "random house", "simon & schuster",
    "macmillan", "hachette", "vintage books", "knopf", "oxford university press",
    "cambridge university press", "printed in", "library of congress",
    "cataloging%-in%-publication", "cataloging in publication",
    "www%.", "https?://", "%.com", "%.org", "e%-book", "ebook",
    "acknowledg", "dedicated to", "for my wife", "for my husband",
    "for my parents", "for my family", "to my wife", "to my husband",
    "table of contents", "praise for", "without prior", "written permission",
    "reproduced", "retrieval system", "transmitted in any form",
    "also by ", "other books by", "about the author", "about the publisher",
    "cover design", "cover art", "cover illustration", "typeset ",
    "preface", "foreword", "translator's note", "editor's note",
    "new york times", "bestseller", "bestselling", "library edition",
}

local function matchesAny(str, patterns)
    if not str or str == "" then return false end
    local low = str:lower()
    for _, pat in ipairs(patterns) do
        if low:find(pat) then
            return true
        end
    end
    return false
end

local function decodeEntities(s)
    local map = {
        ["&amp;"] = "&", ["&lt;"] = "<", ["&gt;"] = ">",
        ["&quot;"] = '"', ["&apos;"] = "'", ["&#39;"] = "'", ["&#x27;"] = "'",
        ["&nbsp;"] = " ", ["&#160;"] = " ", ["&mdash;"] = "—", ["&ndash;"] = "–",
        ["&hellip;"] = "…", ["&lsquo;"] = "‘", ["&rsquo;"] = "’",
        ["&ldquo;"] = "“", ["&rdquo;"] = "”",
        ["&#8217;"] = "’", ["&#8216;"] = "‘", ["&#8220;"] = "“", ["&#8221;"] = "”",
        ["&#8212;"] = "—", ["&#8211;"] = "–", ["&#8230;"] = "…",
    }
    for k, v in pairs(map) do
        s = s:gsub(k, v)
    end
    s = s:gsub("&#x[0-9a-fA-F]+;", " ")
    s = s:gsub("&#%d+;", " ")
    return s
end

local function cleanHtmlText(raw)
    if not raw or raw == "" then return "" end
    local s = raw:gsub("<[^>]+>", " ")
    s = decodeEntities(s)
    s = s:gsub("[\r\n\t]+", " "):gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", "")
    return s
end

local function isCleanProse(text)
    if not text or #text < 85 then return false end
    if text:find("%.%.%.%.") or text:find("•%s*•") then return false end
    if matchesAny(text, JUNK_PROSE_PATTERNS) then return false end

    -- Count alphabetic, uppercase, and word structure (UTF-8 friendly)
    local alpha, upper, total, non_ascii = 0, 0, 0, 0
    for i = 1, #text do
        local b = text:byte(i)
        if b >= 128 then
            non_ascii = non_ascii + 1
        elseif b ~= 32 then
            total = total + 1
            if (b >= 65 and b <= 90) then
                alpha = alpha + 1
                upper = upper + 1
            elseif (b >= 97 and b <= 122) then
                alpha = alpha + 1
            end
        end
    end
    local eff_alpha = alpha + math.floor(non_ascii / 2)
    local eff_total = total + math.floor(non_ascii / 2)
    if eff_total == 0 then return false end
    -- Reject mostly numeric/symbolic lines (tables, dates, indexes)
    if (eff_alpha / eff_total) < 0.62 then return false end
    -- Reject ALL-CAPS or mostly-uppercase title/header/publisher blocks
    if alpha >= 20 and (upper / alpha) > 0.42 then return false end

    -- Require at least 14 space-separated words for Latin/spaced scripts,
    -- or >= 45 multibyte CJK/non-space characters for Chinese/Japanese/Korean prose
    local words = 0
    for _ in text:gmatch("%S+") do words = words + 1 end
    local cjk_est_chars = math.floor(non_ascii / 3)
    if words < 14 and cjk_est_chars < 45 then return false end

    return true
end

local function normalizeZipPath(base_dir, href)
    if not href or href == "" then return nil end
    -- Strip fragment (#ch1) and URL-decode basic %20
    local clean = href:gsub("#.*$", ""):gsub("%%20", " ")
    local combined = (base_dir and base_dir ~= "") and (base_dir .. "/" .. clean) or clean
    local parts = {}
    for seg in combined:gmatch("[^/]+") do
        if seg == ".." then
            if #parts > 0 then table.remove(parts) end
        elseif seg ~= "." and seg ~= "" then
            table.insert(parts, seg)
        end
    end
    return table.concat(parts, "/")
end

local function extractProseFromXhtml(html)
    if not html or html == "" then return nil end

    -- Inspect heading/title tags first: skip entire file if it's clearly Preface/Foreword/Copyright/Contents
    for tag in html:gmatch("<[hH][12][^>]*>(.-)</[hH][12]>") do
        local h = cleanHtmlText(tag)
        if h ~= "" and #h <= 60 and matchesAny(h, FRONT_MATTER_PATTERNS) then
            return nil
        end
    end

    -- Strip non-body / head / nav / script / style / blockquote (epigraphs)
    local body = html:match("<[bB][oO][dD][yY][^>]*>(.*)</[bB][oO][dD][yY]>") or html
    body = body:gsub("<[sS][tT][yY][lL][eE][^>]*>.-</[sS][tT][yY][lL][eE]>", " ")
    body = body:gsub("<[sS][cC][rR][iI][pP][tT][^>]*>.-</[sS][cC][rR][iI][pP][tT]>", " ")
    body = body:gsub("<[nN][aA][vV][^>]*>.-</[nN][aA][vV]>", " ")
    body = body:gsub("<[bB][lL][oO][cC][kK][qQ][uU][oO][tT][eE][^>]*>.-</[bB][lL][oO][cC][kK][qQ][uU][oO][tT][eE]>", " ")

    local collected = {}
    local total_len = 0
    for attrs, p_inner in body:gmatch("<[pP]([^>]*)>(.-)</[pP]>") do
        if attrs == "" or attrs:sub(1, 1):match("[%s/]") then
            local txt = cleanHtmlText(p_inner)
            if isCleanProse(txt) then
                table.insert(collected, txt)
                total_len = total_len + #txt
                if total_len >= 260 or #collected >= 2 then
                    break
                end
            end
        end
    end

    if #collected > 0 then
        local joined = table.concat(collected, " ")
        if #joined > 520 then
            joined = joined:sub(1, 520):gsub("%s+%S*$", "")
        end
        return joined
    end
    return nil
end

-- ---------------------------------------------------------------------------
-- 1. EPUB Extractor (Direct ffi/archiver — zero CREngine, <0.5 MB transient)
-- ---------------------------------------------------------------------------
local function extractEpubExcerpt(filepath)
    local arc = Archiver.Reader:new()
    if not arc:open(filepath) then
        return nil
    end

    local result = nil
    pcall(function()
        -- Single fast header pass to populate arc.entries
        local opf_path = nil
        for entry in arc:iterate() do
            if not opf_path and entry.path and entry.path:lower():match("%.opf$") then
                opf_path = entry.path
            end
        end

        -- Prefer META-INF/container.xml for exact OPF path
        local container = arc:extractToMemory("META-INF/container.xml")
        if container then
            local fp = container:match('full%-path%s*=%s*"([^"]+)"')
                or container:match("full%-path%s*=%s*'([^']+)'")
            if fp and arc.entries[fp] then
                opf_path = fp
            end
        end
        if not opf_path then return end

        local opf = arc:extractToMemory(opf_path)
        if not opf then return end
        local opf_dir = opf_path:match("^(.+)/[^/]+$") or ""

        -- Parse <manifest> items (id -> href, and detect EPUB3 nav doc)
        local manifest = {}
        local nav_href = nil
        for item_tag in opf:gmatch("<item%s+([^>]+)>") do
            local id = item_tag:match('id%s*=%s*"([^"]+)"') or item_tag:match("id%s*=%s*'([^']+)'")
            local href = item_tag:match('href%s*=%s*"([^"]+)"') or item_tag:match("href%s*=%s*'([^']+)'")
            local props = item_tag:match('properties%s*=%s*"([^"]+)"') or ""
            if id and href then
                manifest[id] = href
                if props:find("nav", 1, true) then
                    nav_href = href
                end
            end
        end

        -- Parse <spine> order
        local spine = {}
        for ref_tag in opf:gmatch("<itemref%s+([^>]+)>") do
            local idref = ref_tag:match('idref%s*=%s*"([^"]+)"') or ref_tag:match("idref%s*=%s*'([^']+)'")
            if idref and manifest[idref] then
                table.insert(spine, {
                    idref = idref,
                    href = manifest[idref],
                    path = normalizeZipPath(opf_dir, manifest[idref]),
                })
            end
        end

        -- Layer 1: Official EPUB2 <guide type="text"|"start"> or EPUB3 bodymatter landmark
        local bodymatter_path = nil
        local guide = opf:match("<guide[^>]*>(.-)</guide>")
        if guide then
            for ref in guide:gmatch("<reference%s+([^>]+)>") do
                local rtype = (ref:match('type%s*=%s*"([^"]+)"') or ref:match("type%s*=%s*'([^']+)'") or ""):lower()
                local href = ref:match('href%s*=%s*"([^"]+)"') or ref:match("href%s*=%s*'([^']+)'")
                if href and (rtype == "text" or rtype == "start" or rtype == "bodymatter") then
                    bodymatter_path = normalizeZipPath(opf_dir, href)
                    break
                end
            end
        end

        if not bodymatter_path and nav_href then
            local nav_path = normalizeZipPath(opf_dir, nav_href)
            local nav_dir = nav_path and (nav_path:match("^(.+)/[^/]+$") or "") or opf_dir
            local nav_xml = nav_path and arc:extractToMemory(nav_path)
            if nav_xml then
                local lm = nav_xml:match('epub:type%s*=%s*"[^"]*landmarks[^"]*"[^>]*>(.-)</nav>')
                if lm then
                    local bm_href = lm:match('epub:type%s*=%s*"[^"]*bodymatter[^"]*"[^>]*href%s*=%s*"([^"]+)"')
                        or lm:match('href%s*=%s*"([^"]+)"[^>]*epub:type%s*=%s*"[^"]*bodymatter[^"]*"')
                    if bm_href then
                        bodymatter_path = normalizeZipPath(nav_dir, bm_href)
                    end
                end
            end
        end

        -- Build ordered candidate XHTML list
        local candidates = {}
        local seen_cand = {}
        local function addCand(path)
            if not path or seen_cand[path] then return end
            local ent = arc.entries[path]
            if not ent or ent.mode ~= "file" or (ent.size or 0) > MAX_XHTML_BYTES then return end
            seen_cand[path] = true
            table.insert(candidates, path)
        end

        -- Start at bodymatter spine index if found (plus its next 3 spine files in case of Part I divider page)
        if bodymatter_path then
            addCand(bodymatter_path)
            for idx, sp in ipairs(spine) do
                if sp.path == bodymatter_path then
                    for j = idx + 1, math.min(#spine, idx + 4) do
                        addCand(spine[j].path)
                    end
                    break
                end
            end
        end

        -- Layer 2: Spine files skipping front-matter filenames & idrefs
        for _, sp in ipairs(spine) do
            local base_name = sp.path and sp.path:match("([^/]+)$") or ""
            if not matchesAny(sp.idref, FRONT_MATTER_PATTERNS)
                    and not matchesAny(base_name, FRONT_MATTER_PATTERNS) then
                addCand(sp.path)
            end
        end

        -- Scan up to 8 candidate files and return the first clean narrative prose excerpt
        local checked = 0
        for _, path in ipairs(candidates) do
            checked = checked + 1
            if checked > 8 then break end
            local html = arc:extractToMemory(path)
            local prose = extractProseFromXhtml(html)
            if prose then
                result = prose
                break
            end
        end
    end)

    pcall(arc.close, arc)
    return result
end

-- ---------------------------------------------------------------------------
-- 2. Text PDF Extractor (MuPDF text boxes, no page rendering, <= 40MB cap)
-- ---------------------------------------------------------------------------
local function extractPdfExcerpt(filepath)
    local size = lfs.attributes(filepath, "size") or 0
    if size <= 0 or size > MAX_PDF_BYTES then
        return nil
    end

    local ok, doc = pcall(DocumentRegistry.openDocument, DocumentRegistry, filepath)
    if not ok or not doc then
        return nil
    end

    local result = nil
    pcall(function()
        local total_pages = doc:getPageCount() or 0
        if total_pages <= 0 or type(doc.getPageTextBoxes) ~= "function" then
            return
        end

        -- Layer 1: Use PDF TOC to jump past Cover / TOC / Preface / Copyright
        local start_page = 1
        if type(doc.getToc) == "function" then
            local ok_toc, toc = pcall(doc.getToc, doc)
            if ok_toc and type(toc) == "table" and #toc > 0 then
                for _, item in ipairs(toc) do
                    if item and item.title and item.page and item.page >= 1 and item.page <= total_pages then
                        if not matchesAny(item.title, FRONT_MATTER_PATTERNS) then
                            start_page = item.page
                            break
                        end
                    end
                end
            end
        end

        local end_page = math.min(total_pages, start_page + 10)
        for pno = start_page, end_page do
            local ok_tb, boxes = pcall(doc.getPageTextBoxes, doc, pno)
            if ok_tb and type(boxes) == "table" and #boxes > 0 then
                -- Reconstruct paragraph lines from MuPDF text boxes
                local paras = {}
                local cur = {}
                local last_y = nil
                for _, line in ipairs(boxes) do
                    if type(line) == "table" and #line > 0 then
                        local words = {}
                        local y0 = nil
                        for _, w in ipairs(line) do
                            if w.word and w.word ~= "" then
                                table.insert(words, w.word)
                                if not y0 and w.y0 then y0 = w.y0 end
                            end
                        end
                        local ltxt = table.concat(words, " ")
                        if ltxt ~= "" then
                            -- Split paragraph on generous vertical gap
                            if last_y and y0 and (y0 - last_y) > 26 and #cur > 0 then
                                table.insert(paras, table.concat(cur, " "))
                                cur = {}
                            end
                            table.insert(cur, ltxt)
                            last_y = y0
                        end
                    end
                end
                if #cur > 0 then
                    table.insert(paras, table.concat(cur, " "))
                end

                local collected = {}
                local total_len = 0
                for _, para in ipairs(paras) do
                    local clean = para:gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", "")
                    if isCleanProse(clean) then
                        table.insert(collected, clean)
                        total_len = total_len + #clean
                        if total_len >= 260 or #collected >= 2 then
                            break
                        end
                    end
                end

                if #collected > 0 then
                    local joined = table.concat(collected, " ")
                    if #joined > 520 then
                        joined = joined:sub(1, 520):gsub("%s+%S*$", "")
                    end
                    result = joined
                    break
                end
            end
        end
    end)

    pcall(doc.close, doc)
    return result
end

-- ---------------------------------------------------------------------------
-- 3. Lightweight Direct Reader for FB2 / HTML / TXT / MD (<= 128KB read)
-- ---------------------------------------------------------------------------
local function extractPlainOrMarkupExcerpt(filepath, is_markup)
    local f = io.open(filepath, "rb")
    if not f then return nil end
    local chunk = f:read(MAX_TEXT_READ)
    f:close()
    if not chunk or chunk == "" then return nil end

    if is_markup then
        -- FB2 uses <body>...</body> and <p>...</p>; HTML/XHTML likewise
        local body = chunk:match("<[bB][oO][dD][yY][^>]*>(.*)") or chunk
        return extractProseFromXhtml(body)
    end

    -- Plain text / Markdown: split by blank lines and run quality gate
    local collected = {}
    local total_len = 0
    for block in (chunk .. "\n\n"):gmatch("(.-)\r?\n%s*\r?\n") do
        local clean = block:gsub("^#+%s*", ""):gsub("[\r\n]+", " "):gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", "")
        if isCleanProse(clean) then
            table.insert(collected, clean)
            total_len = total_len + #clean
            if total_len >= 260 or #collected >= 2 then
                break
            end
        end
    end
    if #collected > 0 then
        local joined = table.concat(collected, " ")
        if #joined > 520 then
            joined = joined:sub(1, 520):gsub("%s+%S*$", "")
        end
        return joined
    end
    return nil
end

-- ---------------------------------------------------------------------------
-- Public Entrypoint: getExcerpt(filepath) — cached permanently per file+mtime
-- ---------------------------------------------------------------------------
function Excerpt.getExcerpt(filepath)
    if not filepath or filepath == "" then return "" end
    local attr = lfs.attributes(filepath)
    if not attr or attr.mode ~= "file" then return "" end
    local mtime = attr.modification or 0

    local cache = G_reader_settings:readSetting("simplehome_excerpts")
    if type(cache) ~= "table" then cache = {} end

    local hit = cache[filepath]
    if type(hit) == "table" and hit.mtime == mtime then
        return (type(hit.text) == "string") and hit.text or ""
    end

    local ext = (filepath:match("%.([^%.]+)$") or ""):lower()
    local extracted = nil

    if ext == "epub" then
        extracted = extractEpubExcerpt(filepath)
    elseif ext == "pdf" then
        extracted = extractPdfExcerpt(filepath)
    elseif ext == "fb2" or ext == "html" or ext == "htm" or ext == "xhtml" then
        extracted = extractPlainOrMarkupExcerpt(filepath, true)
    elseif ext == "txt" or ext == "md" then
        extracted = extractPlainOrMarkupExcerpt(filepath, false)
    end
    -- MOBI / AZW3 / CBZ / CBR intentionally skip heavy engine layout -> returns "" -> clean F1 Compact Hero

    cache[filepath] = {
        mtime = mtime,
        text = (extracted and extracted ~= "") and extracted or false,
    }
    G_reader_settings:saveSetting("simplehome_excerpts", cache)
    G_reader_settings:flush()

    return (extracted and extracted ~= "") and extracted or ""
end

return Excerpt
