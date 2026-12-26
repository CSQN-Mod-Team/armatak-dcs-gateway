-- ArmaTAK TGP: the main view plus the right MFCD exported to its own
-- rectangle, for the gateway's TGP video stream to ATAK (docs/tgp-video.md).
-- Install: Saved Games\DCS\Config\MonitorSetup\ArmaTAK-TGP.lua, then pick
-- "ArmaTAK TGP" in Options > System > Monitors. The gateway reads the
-- rectangle from here itself (tgp_video.region = 'auto').
--
-- Keep the targeting pod on the RIGHT MFCD (A-10C II), right DDI (F/A-18C) or
-- right MFD (F-16C). AH-64D: the CPG's TEDAC is exported to the same place.

-- One monitor: the MFCD sits in the bottom-right corner of the view.
-- A second monitor to the RIGHT of the main one: set DCS's resolution to both
-- together (e.g. 3840x1080) and MAIN_W to the main monitor's width (1920);
-- the MFCD then goes on the second monitor and the main view stays clear.
-- Hidden from the pilot: start DCS with the "DCS - TGP stream" desktop
-- shortcut (Start-DCS-TGP.ps1). It adds a virtual screen right of the main
-- monitor and, for that run only, sets DCS's resolution across both, this
-- setup and VIRTUAL_W (the virtual screen's width); MAIN_W follows by itself.
-- It puts them all back when DCS exits.
local VIRTUAL_W = nil   -- set by Start-DCS-TGP.ps1 while DCS runs
local MAIN_W = nil      -- nil: the whole DCS window is the main view (less VIRTUAL_W)
local SIZE = 600        -- the MFCD's size in pixels (square)
local X, Y = nil, nil   -- nil: bottom-right of the main view / top-left of the second monitor

_ = function(p) return p end
name = _('ArmaTAK TGP')
Description = 'Main view plus the right MFCD / TEDAC for the DCS Data Gateway TGP video stream'

-- Only when DCS really got the wide window: if it is no wider than the main
-- monitor would be, ignore VIRTUAL_W (one-monitor layout, MFCD in a corner).
if not MAIN_W and VIRTUAL_W and screen.width - VIRTUAL_W >= screen.height then MAIN_W = screen.width - VIRTUAL_W end
local mainW = MAIN_W or screen.width
Viewports = {
    Center = { x = 0, y = 0, width = mainW, height = screen.height, viewDx = 0, viewDy = 0,
               aspect = mainW / screen.height },
}
local x, y
if MAIN_W and MAIN_W < screen.width then
    x, y = X or MAIN_W, Y or 0
else
    x, y = X or (mainW - SIZE), Y or (screen.height - SIZE)
end
RIGHT_MFCD = { x = x, y = y, width = SIZE, height = SIZE }
TEDAC = { x = x, y = y, width = SIZE, height = SIZE }

UIMainView = Viewports.Center
GU_MAIN_VIEWPORT = Viewports.Center
