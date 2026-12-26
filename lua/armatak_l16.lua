-- Link 16 CAS target marker for the F/A-18C and F-16C (experimental).
-- The jets ignore DCS's J3.0/J3.3/J3.5 messages, but draw a J3.2 air track,
-- so a CAS target becomes a stationary J3.2 track at the target position on
-- the SA / HSD page (tested on the F/A-18C, DCS 2.9.30). The DLL hands the
-- text to the jet's own Link 16 communicator (armatak_sadl.l16_inject).
--
-- J3.2 text as DCS's packer writes it (TADIL_J::msgPacker::packAirTrack):
--   TADIL J,23,<track number>,<altitude ft>,0,<lat>,<lon>,0,<speed kt>,0,0,0,0
local M = {}

M.J3_2 = 23

-- The J3.2 text for a stationary marker.
function M.track_text(tn, lat, lon, alt_ft)
    return string.format('TADIL J,%d,%d,%.0f,0,%.10f,%.10f,0,0,0,0,0,0',
        M.J3_2, tn, alt_ft or 0, lat, lon)
end

-- A set of markers, re-sent every refresh_s (the jet ages tracks out) for
-- life_s. Track numbers run from tn_base and are reused after `max`.
--   local mk = M.markers{ refresh_s = 10, life_s = 900, tn_base = 7000, max = 20 }
--   mk:add(id, lat, lon, alt_ft, now) -> tn ; mk:drop(id) ; mk:due(now) -> { {id, tn, text}, ... }
function M.markers(o)
    o = o or {}
    local self = { refresh_s = o.refresh_s or 10, life_s = o.life_s or 900,
                   tn_base = o.tn_base or 7000, max = o.max or 20, list = {}, next = 0 }
    function self:add(id, lat, lon, alt_ft, now)
        if id == nil then id = '(no id)' end    -- a table cannot be indexed by nil
        local m = self.list[id]
        if not m then
            m = { tn = self.tn_base + self.next }
            self.next = (self.next + 1) % self.max
            -- a reused track number replaces the old marker
            for k, v in pairs(self.list) do if v.tn == m.tn then self.list[k] = nil end end
            self.list[id] = m
        end
        m.lat, m.lon, m.alt, m.born, m.sent = lat, lon, alt_ft or 0, now, -1e9
        return m.tn, m
    end
    function self:drop(id) self.list[id] = nil end
    function self:count() local n = 0 for _ in pairs(self.list) do n = n + 1 end return n end
    function self:due(now)
        local out = {}
        for id, m in pairs(self.list) do
            if now - m.born > self.life_s then self.list[id] = nil
            elseif self.refresh_s > 0 and now - m.sent >= self.refresh_s or m.sent < -1e8 then
                m.sent = now
                out[#out + 1] = { id = id, tn = m.tn, text = M.track_text(m.tn, m.lat, m.lon, m.alt) }
            end
        end
        table.sort(out, function(a, b) return a.tn < b.tn end)
        return out
    end
    return self
end

-- Is this the Hornet or Viper communicator? (l16_state().module)
function M.supported(module)
    return module == 'FA18C.dll' or module == 'F16C.dll'
end

return M
