-- User manual in DCS: armatak_manual (Markdown export -> text pages) on small
-- samples and on the shipped docs\user-manual.md, and the composer's MANUAL
-- tab against mock dxgui widgets. Pure Lua: lua_host.exe or any Lua 5.1.
-- usage: lua_host.exe tests\test_manual.lua <repo-dir>
local root = arg[1] or '.'
package.path = root .. '/lua/?.lua;' .. root .. '\\lua\\?.lua;' .. package.path
local M = require('armatak_manual')

local passed, failed = 0, 0
local function check(name, cond, detail)
    if cond then passed = passed + 1
    else failed = failed + 1; print('FAIL ' .. name .. (detail ~= nil and (': ' .. tostring(detail)) or '')) end
end
local function has(s, sub) return type(s) == 'string' and s:find(sub, 1, true) ~= nil end

-- ---------------------------------------------------------------- parser
check('bold and escapes', M.inline('Press **SEND** on sadl\\_hub') == 'Press SEND on sadl_hub')
check('path in code kept', M.inline('Open `Games\\_x\\**y**`') == 'Open Games\\_x\\**y**', M.inline('Open `Games\\_x\\**y**`'))
check('link', M.inline('see [docs](https://a.b/c)') == 'see docs (https://a.b/c)')

local pages, chapters = M.parse(table.concat({
    '# Title', '', 'Dec 22, 2026', '', '## One', '', 'Intro.', '',
    '*Diagram: A to B. (Caption.)*', '', 'word\\', 'other word', '', 'After.', '',
    '&#91;image: A jet\\]', '', '```', 'x = { `a` | **b** }', '```', '',
    '## Two', '', '### Sub', '', '| K | V |', '| --- | --- |', '| a | b |', '',
    '| K | V | W |', '| --- | --- | --- |', '| a | b | c\\|d |', '' }, '\r\n'))
check('pages', #pages == 2 and pages[1].title == 'One' and pages[2].title == 'Two: Sub', #pages)
check('chapters', #chapters == 2 and chapters[1].page == 1 and chapters[2].page == 2 and chapters[2].title == 'Two')
check('diagram words dropped', has(pages[1].text, '(Diagram, see the PDF: A to B.)') and not has(pages[1].text, 'word') and has(pages[1].text, 'After.'), pages[1].text)
check('picture', has(pages[1].text, '(Picture, see the PDF: A jet)'), pages[1].text)
check('code block as is', has(pages[1].text, '    x = { `a` | **b** }'))
check('two columns', has(pages[2].text, '- a: b'))
check('three columns', has(pages[2].text, '- a\n      V: b\n      W: c|d'), pages[2].text)
check('empty', #M.parse('') == 0)

-- the shipped manual
local fh = assert(io.open(root .. '/docs/user-manual.md', 'rb'))
local md = fh:read('*a'); fh:close()
pages, chapters = M.parse(md)
check('manual has chapters', #chapters >= 5 and #chapters <= 15 and #pages > #chapters, #chapters)
for _, p in ipairs(pages) do
    check('no Markdown left on ' .. p.title, not (has(p.text, '**') or has(p.text, '&#') or has(p.text, '```') or p.text:find('\n|')), p.text)
end
local pdf = io.open(root .. '/docs/user-manual.pdf', 'rb')
check('PDF shipped', pdf and pdf:read(5) == '%PDF-')
if pdf then pdf:close() end
fh = assert(io.open(root .. '/install.ps1', 'rb'))
local ps = fh:read('*a'); fh:close()
check('installer copies the manual', has(ps, "'armatak_manual.lua'") and has(ps, 'docs\\user-manual.md') and has(ps, 'docs\\user-manual.pdf'))

-- ---------------------------------------------------------------- MANUAL tab
local function widget(kind)
    return { new = function(a, b, c, d, e)
        local w = { kind = kind, text = kind == 'Window' and e or a, visible = true, kids = {} }
        return setmetatable(w, { __index = function(_, k)
            if k == 'setText' then return function(s, t) assert(type(t) == 'string'); s.text = t end end
            if k == 'getText' then return function(s) return s.text or '' end end
            if k == 'setVisible' then return function(s, v) s.visible = v end end
            if k == 'setBounds' then return function(s, x, y, wd, h) s.box = { x, y, wd, h } end end
            if k == 'insertWidget' then return function(s, kid) s.kids[#s.kids + 1] = kid end end
            if k == 'addChangeCallback' then return function(s, fn) s.click = fn end end
            if type(k) == 'string' and k:match('^%l+%u') then return function() end end
        end })
    end }
end
for _, k in ipairs({ 'Window', 'Panel', 'Static', 'EditBox', 'Button' }) do package.preload[k] = function() return widget(k) end end
package.preload.Skin = function() return setmetatable({}, { __index = function() return function() return {} end end }) end
local U = require('armatak_dl_ui')

local reads, broken = 0, true
local ui = U.create({
    on_manual = function() reads = reads + 1; if broken then return nil, 'no such file' end; return M.parse(md) end,
    on_manual_pdf = function() return 'Opened' end,
}, {})
ui.show()
check('starts on datalink, manual not read', ui.panel.visible and not ui.manPanel.visible and reads == 0)
ui.tabManual.click()
check('read failure shown', has(ui.manBox.text, 'no such file'), ui.manBox.text)
broken = false
ui.tabManual.click()
check('manual shown', ui.manPanel.visible and not ui.panel.visible and not ui.tgpPanel.visible and ui.manBox.text == pages[1].text)
check('title', ui.manTitle.text == '1/' .. #pages .. '  ' .. pages[1].title, ui.manTitle.text)
ui.manNext.click()
check('next', ui.manBox.text == pages[2].text)
ui.manPrev.click(); ui.manPrev.click()
check('stops at the first page', ui.manPage == 1)
ui.manChapters[#chapters].button.click()
check('chapter', ui.manPage == chapters[#chapters].page and ui.manChapters[#chapters].button.text == '> ' .. chapters[#chapters].title)
ui.manual_go(#pages); ui.manNext.click()
check('stops at the last page', ui.manPage == #pages)
ui.tabTgp.click()
check('other tab hides it', ui.tgpPanel.visible and not ui.manPanel.visible)
ui.hide(); ui.tabManual.click()
check('hidden window stays hidden', not ui.manPanel.visible)
ui.show()
check('comes back on the same page', ui.manPanel.visible and ui.manPage == #pages and reads == 2, reads)
ui.manPdf.click()
check('PDF note', ui.manNote.text == 'Opened')
-- nothing overlaps and everything is inside the panel
local ph, live = ui.manPanel.box[4], {}
for _, k in ipairs(ui.manPanel.kids) do if k.visible then live[#live + 1] = k end end
for i, a in ipairs(live) do
    local A = a.box
    check('inside the panel', A[1] >= 0 and A[2] >= 0 and A[1] + A[3] <= 560 and A[2] + A[4] <= ph, a.text)
    for j = i + 1, #live do
        local B = live[j].box
        check('no overlap', A[1] + A[3] <= B[1] or B[1] + B[3] <= A[1] or A[2] + A[4] <= B[2] or B[2] + B[4] <= A[2],
            tostring(a.text):sub(1, 30) .. ' / ' .. tostring(live[j].text):sub(1, 30))
    end
end

print(string.format('%d passed, %d failed', passed, failed))
if failed > 0 then error('tests failed') end
