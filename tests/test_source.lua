-- Checks on the mod's Lua source that running the code does not make.
-- A second top-level `local` of the same name hides the first one from all the
-- code below it. Code that still means the first gets the second, and nothing
-- fails until that path runs: it broke the AH-64D's points once, when a new
-- function took the name of the Point_ID table. Pure Lua.
-- usage: lua_host.exe tests\test_source.lua <repo-dir>
local root = arg[1] or '.'

local passed, failed = 0, 0
local function check(name, cond, detail)
    if cond then passed = passed + 1
    else failed = failed + 1; print('FAIL ' .. name .. (detail ~= nil and (': ' .. tostring(detail)) or '')) end
end

-- every file in lua\ (checked against the folder below, where it can be listed)
local FILES = {
    'ArmaTAK-SADL-hub.example', 'ArmaTAK-SADL.example', 'armatak_cot_out', 'armatak_dl_compose', 'armatak_dl_composer_hook',
    'armatak_dl_link', 'armatak_dl_ui', 'armatak_eplrs', 'armatak_eplrs_proxy', 'armatak_geoid', 'armatak_geoid_data',
    'armatak_hub_link', 'armatak_hub_server', 'armatak_hub_server_hook', 'armatak_idm', 'armatak_jtac_marks', 'armatak_klv', 'armatak_l16',
    'armatak_link_in', 'armatak_manual', 'armatak_placement', 'armatak_pod_fov', 'armatak_sadl_format', 'armatak_sadl_hook', 'armatak_spi',
    'armatak_tgp_lease', 'armatak_tgp_video', 'armatak_video_hook', 'armatak_wmm', 'armatak_wmm_data',
    'ArmaTAK-TAK-server.example', 'armatak_tak_server',
}

-- The names a file declares with `local` at its top level, in order, as
-- { name, line }. In this code base a top-level statement starts in column 0
-- and nothing inside a function does. Lines inside a long string are left out.
local function declared(lines)
    local out, n, long = {}, 0, nil
    for line in lines do
        n = n + 1
        if long then
            if line:find(long, 1, true) then long = nil end
        else
            local list = line:match('^local%s+function%s+([%a_][%w_]*)')
            if not list and not line:find('^local%s+function%f[%W]') then list = line:match('^local%s+([%a_][%w_%s,]*)') end
            for name in (list or ''):gmatch('[%a_][%w_]*') do out[#out + 1] = { name = name, line = n } end
            local level = line:match('%[(=*)%[')
            if level and not line:find(']' .. level .. ']', 1, true) then long = ']' .. level .. ']' end
        end
    end
    return out
end
-- -> 'name (lines a and b)' for each name declared twice
local function twice(names)
    local first, out = {}, {}
    for _, d in ipairs(names) do
        if d.name ~= '_' and first[d.name] then out[#out + 1] = d.name .. ' (lines ' .. first[d.name] .. ' and ' .. d.line .. ')' end
        first[d.name] = first[d.name] or d.line
    end
    return out
end
local function each(t) local i = 0; return function() i = i + 1; return t[i] end end

-- the scan itself, on the mistake it is here for and on what it must leave alone
local found = twice(declared(each({
    'local idmIds = nil     -- a table',
    'local ok, err = pcall(require, "x")',
    'local function f(a)',
    '    local ok = a',
    '    return ok',
    'end',
    'local text = [[',
    'local ok = 1',
    ']]',
    'local function idmIds(unit) return unit end',
})))
check('scan: finds the name declared twice', #found == 1 and found[1] == 'idmIds (lines 1 and 10)', table.concat(found, '; '))
found = twice(declared(each({ 'local a, b = 1, 2', 'local c', 'local function d() end', 'local b' })))
check('scan: a name in a list counts', #found == 1 and found[1] == 'b (lines 1 and 4)', table.concat(found, '; '))
found = twice(declared(each({ 'local _ = f()', 'local _ = g()', 'local functions = 1', 'local function functions2() end' })))
check('scan: nothing to report', #found == 0, table.concat(found, '; '))

for _, f in ipairs(FILES) do
    local fh = io.open(root .. '\\lua\\' .. f .. '.lua', 'r')
    check(f .. ': readable', fh ~= nil)
    if fh then
        local dup = twice(declared(fh:lines()))
        fh:close()
        check(f .. ': no top-level local declared twice', #dup == 0, table.concat(dup, ', '))
    end
end

-- Is FILES every file in the folder? (Where the folder can be listed.)
local windows = package.config:sub(1, 1) == '\\'
local okP, p = pcall(io.popen, windows and ('dir /b "' .. root .. '\\lua\\*.lua" 2>nul') or ('ls "' .. root .. '/lua" 2>/dev/null'))
local listed, known = 0, {}
for _, f in ipairs(FILES) do known[f .. '.lua'] = true end
if okP and p then
    for name in p:lines() do
        name = name:gsub('%s+$', '')
        if name:find('%.lua$') then
            listed = listed + 1
            check(name .. ': in the list this test reads', known[name] == true, 'add it to FILES in tests\\test_source.lua')
        end
    end
    p:close()
end
if listed == 0 then print('test_source: the lua folder could not be listed; only the ' .. #FILES .. ' files named in the test were read') end

print(string.format('test_source: %d passed, %d failed', passed, failed))
if failed > 0 then error('test_source failed') end
