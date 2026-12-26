-- sadl_probe_hook.lua  (Saved Games\DCS\Scripts\Hooks)
-- Recon hook for the A-10C II SADL injector. Inert unless the file
-- Saved Games\DCS\sadl_probe.enable exists.
-- In a mission it loads sadl_probe.dll, hooks the datalink communicators,
-- dumps the cockpit device list, and then executes commands appended to
-- Saved Games\DCS\sadl_cmd.txt (polled once a second, file deleted after):
--   dump                 log the cockpit device list
--   find                 locate avSADL by vftable
--   use <idx> [adjust]   treat device[idx] (- adjust bytes) as avSADL
--   state                log SADL state
--   inject <raw>         pass a raw J-message to avSADL::parseIncomingMsg
--   nine <sender> <tag>  inject a test J28.2 9-line addressed to own TN
local lfs = require('lfs')
local log = require('log')
local wd = lfs.writedir()
if not io.open(wd .. 'sadl_probe.enable', 'r') then return end

local LOGP = wd .. 'Logs\\sadl_probe.log'
local function L(msg) log.write('SADL_PROBE', log.INFO, msg) end

local probe
local ok, err = pcall(function()
    package.cpath = package.cpath .. ';' .. wd .. 'Mods\\tech\\SADLProbe\\bin\\?.dll'
    probe = require('sadl_probe')
    probe.open_log(LOGP)
    probe.log('module loaded')
end)
L('require sadl_probe: ' .. tostring(ok) .. ' ' .. tostring(err))
if not ok then return end

local function ser(t)
    if type(t) ~= 'table' then return tostring(t) end
    local keys = {}
    for k in pairs(t) do keys[#keys + 1] = k end
    table.sort(keys)
    local parts = {}
    for _, k in ipairs(keys) do parts[#parts + 1] = k .. '=' .. tostring(t[k]) end
    return '{' .. table.concat(parts, ', ') .. '}'
end

local function nineLine(sender, receiver, tag)
    return 'J28.2,' .. sender .. ',' .. receiver ..
        ',1: IP:ARMATAK//2: HDG:090//3: DIST:5.000000//4: ELEV:120//5: DESC:' .. tag ..
        '//6: N42 10.000 E042 30.000//7: MARK:NONE//8: FRND:S 500//9: EGRS:270//'
end

local function run(line)
    local cmd, rest = line:match('^(%S+)%s*(.*)$')
    if not cmd then return end
    probe.log('cmd: ' .. line)
    local okc, e = pcall(function()
        if cmd == 'dump' then probe.dump_devices()
        elseif cmd == 'find' then probe.find_sadl()
        elseif cmd == 'use' then
            local i, a = rest:match('^(%d+)%s*(%-?%d*)')
            probe.use_device(tonumber(i), tonumber(a) or 0)
        elseif cmd == 'state' then probe.log('state=' .. ser(probe.sadl_state()) .. ' counts=' .. ser(probe.counts()))
        elseif cmd == 'inject' then
            probe.log('inject -> ' .. tostring(probe.inject(rest)) .. ' state=' .. ser(probe.sadl_state()))
        elseif cmd == 'nine' then
            local sender, tag = rest:match('^(%S+)%s*(.*)$')
            local st = probe.sadl_state() or {}
            local own = st.ownTN or ''
            if sender == 'own' then sender = own end
            if sender == 'none' then sender = '' end
            local raw = nineLine(sender, own, tag ~= '' and tag or 'TEST')
            probe.log('nine -> ' .. tostring(probe.inject(raw)) .. ' state=' .. ser(probe.sadl_state()))
        else probe.log('unknown command') end
    end)
    if not okc then probe.log('cmd error: ' .. tostring(e)) end
end

local simStart, didDump, nextPoll = nil, false, 0
local cb = {}

function cb.onSimulationStart()
    simStart = DCS.getRealTime()
    didDump, nextPoll = false, 0
    probe.log('onSimulationStart')
    probe.modules()
    local a, b = probe.install()
    probe.log('install: ' .. tostring(a) .. ' ' .. tostring(b))
end

function cb.onSimulationStop()
    probe.log('onSimulationStop counts=' .. ser(probe.counts()))
    simStart = nil
end

function cb.onSimulationFrame()
    if not simStart then return end
    local t = DCS.getRealTime() - simStart
    if not didDump and t > 5 then
        didDump = true
        run('dump')
        run('find')
    end
    if t >= nextPoll then
        nextPoll = t + 1
        local p = wd .. 'sadl_cmd.txt'
        local fh = io.open(p, 'r')
        if fh then
            local lines = {}
            for line in fh:lines() do if line ~= '' then lines[#lines + 1] = line end end
            fh:close()
            os.remove(p)
            for _, line in ipairs(lines) do run(line) end
        end
    end
end

DCS.setUserCallbacks(cb)
L('sadl_probe hook armed')
