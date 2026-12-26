-- The CoT type and airframe name a jet reports (armatak_cot_out), pure Lua.
-- usage: lua_host.exe tests\test_airframes.lua <repo-dir>
local root = arg[1] or '.'
package.path = root .. '\\lua\\?.lua;' .. package.path
local CO = require('armatak_cot_out')

local passed, failed = 0, 0
local function check(name, cond, detail)
    if cond then passed = passed + 1
    else failed = failed + 1; print('FAIL ' .. name .. (detail ~= nil and (': ' .. tostring(detail)) or '')) end
end
local function is(unitType, typ, name)
    local t, n = CO.airframe(unitType)
    check(tostring(unitType), t == typ and n == name, tostring(t) .. ' ' .. tostring(n))
end

is('A-10C_2', 'a-f-A-M-F-A', 'A-10C II')
is('F-16C_50', 'a-f-A-M-F-F', 'F-16C')
is('FA-18C_hornet', 'a-f-A-M-F-F', 'F/A-18C')
is('AH-64D_BLK_II', 'a-f-A-M-H-A', 'AH-64D')
is('UH-1H', 'a-f-A-M-H-U', 'UH-1H')
is('CH-47Fbl1', 'a-f-A-M-H-C', 'CH-47F')
-- a mod or a new module: its DCS name, and no claim about what it is
is('Some-Mod_1', 'a-f-A-M', 'Some-Mod_1')
is(nil, 'a-f-A-M', 'aircraft')
is('', 'a-f-A-M', 'aircraft')

-- cot_output.type: set by hand it wins. The value every installed config
-- holds from the old example means "not set".
local function pick(cfgType, unitType) return (CO.airframe(unitType, cfgType)) end
check('configured type wins', pick('a-f-A-M-F-Q', 'F-16C_50') == 'a-f-A-M-F-Q', pick('a-f-A-M-F-Q', 'F-16C_50'))
check('old example value is automatic', pick('a-f-A-M-F-A', 'F-16C_50') == 'a-f-A-M-F-F', pick('a-f-A-M-F-A', 'F-16C_50'))

local pos = { unit = 'Viper 1-1', callsign = 'VIPER 11', lat = 42, lon = 43, alt_m = 1000 }
local typ, name = CO.airframe('F-16C_50')
local ppli = CO.ppli(pos, 0, { type = typ, aircraft = name })
check('ppli type', ppli:find('type="a-f-A-M-F-F"', 1, true), ppli)
check('ppli takv', ppli:find('<takv platform="DCS World" device="F-16C"', 1, true), ppli)
check('ppli remarks', ppli:find('<remarks>DCS F-16C Viper 1-1</remarks>', 1, true), ppli)
check('spi names its parent type', CO.spi(pos, { lat = 42, lon = 43 }, 0, { type = typ }):find('type="a-f-A-M-F-F" relation="p-p"', 1, true))
local chat = CO.geochat({ from_uid = 'DCS-Viper_1-1', to_uid = 'ANDROID-1', text = 'WILCO', from_type = typ }, 0)
check('chat names its sender type', chat:find('type="a-f-A-M-F-F" relation="p-p"', 1, true), chat)

print(string.format('test_airframes: %d passed, %d failed', passed, failed))
if failed > 0 then error('test_airframes failed') end
