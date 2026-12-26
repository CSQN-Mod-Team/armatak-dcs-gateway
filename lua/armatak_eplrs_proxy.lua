-- ArmaTAK SADL gateway: EPLRS proxy vehicles (fallback for the K05.01 injection).
--
-- On the server, puts one EPLRS-capable ground vehicle at each JTAC's
-- position, so DCS's own datalink sends that JTAC's ground PPLI to every jet
-- (all clients, no gateway needed on them). The vehicle is the lead (only)
-- unit of its group, which is what the mission editor's EPLRS action looks at,
-- and the group carries the EPLRS action with its own group id (1-99).
-- When the JTAC moves more than `move_m` the group is spawned again under the
-- same name, which replaces it (coalition.addGroup).
--
-- The code runs in the mission scripting environment through
-- net.dostring_in (needs Config\autoexec.cfg: net.allow_dostring_in =
-- { "mission" }, see README). This module only builds that code.
local LI = require('armatak_link_in')
local M = {}

M.DEFAULTS = {
    unit_type = 'Hummer',     -- an EPLRS-capable vehicle (M1025 HMMWV)
    country = 'USA',          -- country.id key
    move_m = 50,              -- respawn when the JTAC is this far from its proxy
    min_respawn_s = 10,       -- but not more often than this
    group_id_base = 90,       -- EPLRS group ids group_id_base + n (1-99)
    invisible = true,         -- AI does not see it
    immortal = true,
    prefix = 'ARMATAK EPLRS ',
}

function M.config(user)
    local o = {}
    for k, v in pairs(M.DEFAULTS) do o[k] = v end
    for k, v in pairs(user or {}) do o[k] = v end
    return o
end

local function q(s) return string.format('%q', tostring(s)) end

-- Mission-environment Lua that (re)spawns the proxy group `name` at lat/lon.
function M.spawn_code(name, lat, lon, course_deg, gid, o)
    o = o or M.DEFAULTS
    local hdg = math.rad(course_deg or 0)
    return table.concat({
        'local p = coord.LLtoLO(', string.format('%.7f, %.7f', lat, lon), ', 0)',
        ' local eplrs = { id = "EPLRS", params = { value = true, groupId = ', tostring(gid), ' } }',
        ' local gd = { name = ', q(name), ', task = "Ground Nothing", visible = false, hidden = false,',
        '  units = { { name = ', q(name .. ' 1'), ', type = ', q(o.unit_type), ', x = p.x, y = p.z,',
        '   heading = ', string.format('%.4f', hdg), ', skill = "Excellent", playerCanDrive = false } },',
        '  route = { points = { { x = p.x, y = p.z, type = "Turning Point", action = "Off Road", speed = 0,',
        '   task = { id = "ComboTask", params = { tasks = {',
        '    { number = 1, auto = false, enabled = true, id = "WrappedAction", params = { action = eplrs } } } } } } } } }',
        ' coalition.addGroup(country.id[', q(o.country), '], Group.Category.GROUND, gd)',
        ' local g = Group.getByName(', q(name), ')',
        ' if g then local c = g:getController()',
        '  pcall(c.setCommand, c, eplrs)',
        o.invisible and '  pcall(c.setCommand, c, { id = "SetInvisible", params = { value = true } })' or '',
        o.immortal and '  pcall(c.setCommand, c, { id = "SetImmortal", params = { value = true } })' or '',
        '  pcall(c.setOption, c, AI.Option.Ground.id.ROE, AI.Option.Ground.val.ROE.WEAPON_HOLD)',
        ' end',
    }, '')
end

function M.remove_code(name)
    return 'local g = Group.getByName(' .. q(name) .. ') if g then g:destroy() end'
end

-- Decides spawns/removals. `run(code)` executes mission code (true | nil, err).
local Proxy = {}
Proxy.__index = Proxy

function M.new(opts, run, log)
    return setmetatable({ o = M.config(opts), run = run, log = log or function() end, by = {}, used = {} }, Proxy)
end

function Proxy:groupId(uid)
    for i = 0, 98 do
        local gid = (self.o.group_id_base + i - 1) % 99 + 1
        if not self.used[gid] then self.used[gid] = uid; return gid end
    end
    return 0
end

-- Clients from the EPLRS tracker (armatak_eplrs Tracker:list()).
function Proxy:update(clients, now)
    for _, c in ipairs(clients) do
        local p = self.by[c.uid]
        if not p then
            p = { name = self.o.prefix .. tostring(c.callsign or c.tn) .. ' ' .. c.tn, gid = self:groupId(c.uid), t = -1e9 }
            self.by[c.uid] = p
        end
        local moved = not p.lat or LI.dist_m(p.lat, p.lon, c.lat, c.lon) > self.o.move_m
        if moved and now - p.t >= self.o.min_respawn_s then
            local ok, err = self.run(M.spawn_code(p.name, c.lat, c.lon, c.course, p.gid, self.o))
            p.t = now
            if ok then
                p.lat, p.lon = c.lat, c.lon
                self.log(string.format('EPLRS proxy %s (group id %d) at %.5f %.5f', p.name, p.gid, c.lat, c.lon))
            else
                self.log('EPLRS proxy ' .. p.name .. ' spawn failed: ' .. tostring(err))
            end
        end
    end
end

function Proxy:remove(c)
    local p = self.by[c.uid]
    if not p then return end
    self.run(M.remove_code(p.name))
    self.used[p.gid] = nil
    self.by[c.uid] = nil
    self.log('EPLRS proxy ' .. p.name .. ' removed')
end

return M
