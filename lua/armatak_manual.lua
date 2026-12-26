-- armatak_manual.lua
-- Turns the user manual (docs\user-manual.md, a Markdown export of the manual
-- document) into plain-text pages for the composer's MANUAL tab. DCS's text
-- box shows no formatting, so tables become lists and the text dump of each
-- diagram is left out (the PDF has the pictures). Pure Lua, no DCS calls.
local M = {}

-- Inline Markdown -> plain text. Code spans are kept as they are: a Windows
-- path is full of backslashes that must not be read as Markdown escapes.
function M.inline(s)
    local out, pos = {}, 1
    local function plain(t)
        t = t:gsub('&#(%d+);', function(n) n = tonumber(n); return n < 128 and string.char(n) or '' end)
        t = t:gsub('&lt;', '<'):gsub('&gt;', '>'):gsub('&amp;', '&')
        t = t:gsub('%*%*(.-)%*%*', '%1')
        t = t:gsub('!?%[([^%]]-)%]%((.-)%)', '%1 (%2)')
        t = t:gsub('\\(%p)', '%1')
        return t
    end
    while true do
        local a, b, code = s:find('`([^`]+)`', pos)
        if not a then break end
        out[#out + 1] = plain(s:sub(pos, a - 1))
        out[#out + 1] = code
        pos = b + 1
    end
    out[#out + 1] = plain(s:sub(pos))
    return table.concat(out)
end

local function cells(line)
    local out = {}
    line = line:gsub('\\|', '\1'):gsub('^%s*|', ''):gsub('|%s*$', '')
    for c in (line .. '|'):gmatch('(.-)|') do
        out[#out + 1] = M.inline((c:gsub('^%s+', ''):gsub('%s+$', ''):gsub('\1', '|')))
    end
    return out
end

-- Table rows -> a list. Two columns: "- a: b"; more: one line per column.
local function tableText(rows, out)
    local head = rows[1]
    for i = 2, #rows do
        local r = rows[i]
        if #head <= 2 then
            out[#out + 1] = '- ' .. (r[1] or '') .. ': ' .. (r[2] or '')
        else
            out[#out + 1] = '- ' .. (r[1] or '')
            for c = 2, #head do
                if r[c] and r[c] ~= '' then out[#out + 1] = '      ' .. head[c] .. ': ' .. r[c] end
            end
        end
    end
end

-- -> pages { { chapter =, title =, text = }, ... }, chapters { { title =, page = }, ... }
function M.parse(md)
    local pages, chapters = {}, {}
    local page, out, chapter
    local function close()
        if not page then return end
        local text = table.concat(out, '\n'):gsub('\n\n\n+', '\n\n'):gsub('^\n+', ''):gsub('%s+$', '')
        if text ~= '' then page.text = text; pages[#pages + 1] = page end
        page = nil
    end
    local function open(title)
        close()
        page, out = { chapter = chapter, title = title }, {}
    end

    local lines = {}
    md = md:gsub('^\239\187\191', ''):gsub('\r\n', '\n')
    for l in (md .. '\n'):gmatch('(.-)\n') do lines[#lines + 1] = l end
    local i, dump = 1, false
    while i <= #lines do
        local l = lines[i]
        local h2, h3 = l:match('^##%s+(.+)$'), l:match('^###%s+(.+)$')
        if h2 then
            chapter = M.inline(h2)
            open(chapter)
            chapters[#chapters + 1] = { title = chapter }
            dump = false
        elseif h3 then
            open(chapter and (chapter .. ': ' .. M.inline(h3)) or M.inline(h3))
            dump = false
        elseif not page then           -- title and date line, before the first chapter
        elseif l:match('^```') then
            i = i + 1
            while lines[i] and not lines[i]:match('^```') do
                out[#out + 1] = '    ' .. lines[i]
                i = i + 1
            end
        elseif l:match('^|') then
            local rows = {}
            while lines[i] and lines[i]:match('^|') do
                if not lines[i]:match('^|[%s:|-]+$') then rows[#rows + 1] = cells(lines[i]) end
                i = i + 1
            end
            i = i - 1
            tableText(rows, out)
        elseif l:match('^%*Diagram: ') then
            out[#out + 1] = '(Diagram, see the PDF: ' .. M.inline(l:match('^%*Diagram: (.-)%s*%(') or l:match('^%*Diagram: (.-)%*?$')) .. ')'
            dump = true                -- the next paragraph is the words inside the drawing
        elseif dump and l ~= '' then
            while lines[i] and lines[i] ~= '' do i = i + 1 end
            dump = false
        elseif l:match('^&#91;image: ') then
            out[#out + 1] = '(Picture, see the PDF: ' .. M.inline(l:match('^&#91;image: (.-)\\?%]?$')) .. ')'
        else
            out[#out + 1] = M.inline((l:gsub('\\$', '')))
        end
        i = i + 1
    end
    close()
    -- A chapter without text of its own starts at its first sub-page.
    local keep = {}
    for _, c in ipairs(chapters) do
        for n, p in ipairs(pages) do
            if p.chapter == c.title then keep[#keep + 1] = { title = c.title, page = n }; break end
        end
    end
    return pages, keep
end

return M
