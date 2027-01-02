-- TGP video streamer (armatak_tgp_video.lua): ffmpeg command lines, monitor
-- setup reading, CoT <__video>/<sensor>, and the start/restart/encoder
-- fallback logic against a mocked native module. Pure Lua: runs under
-- lua_host.exe or any Lua 5.1.
-- usage: lua_host.exe tests\test_tgp_video.lua <repo-dir>
local root = arg[1] or '.'
package.path = root .. '/lua/?.lua;' .. root .. '\\lua\\?.lua;' .. package.path
local TV = require('armatak_tgp_video')
local CO = require('armatak_cot_out')

local passed, failed = 0, 0
local function check(name, cond, detail)
    if cond then passed = passed + 1
    else failed = failed + 1; print('FAIL ' .. name .. (detail ~= nil and (': ' .. tostring(detail)) or '')) end
end
local function has(s, sub) return type(s) == 'string' and s:find(sub, 1, true) ~= nil end

-- ---------------------------------------------------------------- urls
local p, h, port, path = TV.parse_url('udp://239.255.17.40:17400?pkt_size=1316')
check('parse udp', p == 'udp' and h == '239.255.17.40' and port == 17400 and path == '', tostring(p) .. tostring(h) .. tostring(port))
p, h, port, path = TV.parse_url('rtsp://user:pw@10.0.0.5:8554/hog11/tgp')
check('parse rtsp', p == 'rtsp' and h == '10.0.0.5' and port == 8554 and path == '/hog11/tgp', tostring(h) .. tostring(path))
check('parse junk', TV.parse_url('nope') == nil and TV.parse_url(nil) == nil)
check('multicast', TV.is_multicast('239.1.2.3') and TV.is_multicast('224.0.0.1') and not TV.is_multicast('192.168.1.5'))

-- ---------------------------------------------------------------- monitor setup
local files = {
    ['W\\Config\\options.lua'] = '\239\187\191options = { graphics = { width = 3840, height = 1080, multiMonitorSetup = "ArmaTAK-TGP" } }',
    ['W\\Config\\MonitorSetup\\ArmaTAK-TGP.lua'] = [[
_ = function(p) return p end
name = _('ArmaTAK TGP')
Viewports = { Center = { x = 0, y = 0, width = 1920, height = screen.height, viewDx = 0, viewDy = 0, aspect = 1920 / screen.height } }
RIGHT_MFCD = { x = 1920 + 100, y = 40, width = 801, height = 800 }
TEDAC = { x = 1920 + 1000, y = 40, width = 600, height = 600 }
UIMainView = Viewports.Center]],
}
local function read(path) return files[path] end
local dirs = { writedir = 'W\\', installdir = 'I\\', read = read,
               outputs = function() return { { idx = 0, x = 0, y = 0, w = 1920, h = 1080 }, { idx = 1, x = 1920, y = 0, w = 1920, h = 1080 } } end }
local r, why = TV.monitor_viewport({ 'RIGHT_MFCD' }, 'W\\', 'I\\', read)
check('viewport from setup', r and r.x == 2020 and r.y == 40 and r.w == 801 and r.h == 800 and r.setup == 'ArmaTAK-TGP', why)
r, why = TV.monitor_viewport({ 'NOPE' }, 'W\\', 'I\\', read)
check('viewport missing', r == nil and has(why, 'does not export NOPE'), why)
r = TV.region_for(TV.options({}), 'A-10C_2', dirs)
check('region auto even', r and r.w == 800 and r.h == 800 and r.x == 2020, r and r.w)
r = TV.region_for(TV.options({}), 'AH-64D_BLK_II', dirs)
check('region apache tedac', r and r.x == 2920 and r.name == 'TEDAC', r and r.name)
-- OH-58D: the right MFD, else the left; the 4:3 display comes back out of the square export
r = TV.region_for(TV.options({}), 'OH58D', dirs)
check('region kiowa right mfd', r and r.x == 2020 and r.name == 'RIGHT_MFCD', r and r.name)
do
    local kf = { ['W\\Config\\options.lua'] = files['W\\Config\\options.lua'],
                 ['W\\Config\\MonitorSetup\\ArmaTAK-TGP.lua'] = 'LEFT_MFCD = { x = 2000, y = 0, width = 640, height = 480 }' }
    local kr = TV.region_for(TV.options({}), 'OH58D', { writedir = 'W\\', read = function(p3) return kf[p3] end })
    check('region kiowa left mfd fallback', kr and kr.name == 'LEFT_MFCD' and kr.w == 640, kr and kr.name)
    local fixed = { region = { x = 0, y = 0, w = 600, h = 600 }, monitor = 0 }
    local kc = TV.command(TV.options(fixed), 'OH58D', 'libx264', dirs)
    check('cmd kiowa 4:3', has(kc, 'scale=640:480:flags=bilinear,setsar=1,format=yuv420p'), kc)
    kc = TV.command(TV.options(fixed), 'A-10C_2', 'libx264', dirs)
    check('cmd others keep the export shape', has(kc, 'scale=-2:480:flags=bilinear,format=yuv420p'), kc)
    fixed.aspect = { OH58D = 1.5 }; fixed.height = 400
    kc = TV.command(TV.options(fixed), 'OH58D', 'libx264', dirs)
    check('cmd kiowa aspect setting', has(kc, 'scale=600:400:'), kc)
    fixed.aspect = false
    kc = TV.command(TV.options(fixed), 'OH58D', 'libx264', dirs)
    check('cmd kiowa aspect off', has(kc, 'scale=-2:400:'), kc)
    check('kiowa streams', TV.new({ enabled = true }, {}, function() end, dirs):supports('OH58D'))
end
r = TV.region_for(TV.options({ region = { x = 10, y = 20, w = 300, h = 301 } }), 'A-10C_2', dirs)
check('region fixed', r and r.x == 10 and r.y == 20 and r.h == 300, r and r.h)
r = TV.region_for(TV.options({ region = { x = 10, y = 20, w = 300, h = 300 }, window_x = 5 }), 'A-10C_2', dirs)
check('region window offset', r and r.x == 15)
local saved = files['W\\Config\\options.lua']
files['W\\Config\\options.lua'] = 'options = { graphics = { width = 1920, height = 1080, multiMonitorSetup = "1camera" } }'
r, why = TV.region_for(TV.options({}), 'A-10C_2', dirs)
check('region setup file missing', r == nil and has(why, '1camera'), why)
files['W\\Config\\options.lua'] = saved

-- the shipped monitor setup file
local mf = io.open(root .. '/monitor/ArmaTAK-TGP.lua', 'rb') or io.open(root .. '\\monitor\\ArmaTAK-TGP.lua', 'rb')
local shipped = mf and mf:read('*a'); if mf then mf:close() end
local files2 = { ['W\\Config\\options.lua'] = 'options = { graphics = { width = 2560, height = 1440, multiMonitorSetup = "ArmaTAK-TGP" } }',
                 ['I\\Config\\MonitorSetup\\ArmaTAK-TGP.lua'] = shipped }
r, why = TV.monitor_viewport({ 'RIGHT_MFCD' }, 'W\\', 'I\\', function(p2) return files2[p2] end)
check('shipped setup (install dir)', shipped and r and r.x == 1960 and r.y == 840 and r.w == 600, why or (r and r.x))
r = TV.monitor_viewport({ 'TEDAC' }, 'W\\', 'I\\', function(p2) return files2[p2] end)
check('shipped setup tedac', r and r.x == 1960)
-- Start-DCS-TGP.cmd: a 1920x1080 virtual screen right of a 2560x1440 monitor
local virt = shipped and shipped:gsub('local VIRTUAL_W = nil', 'local VIRTUAL_W = 1920')
local files3 = { ['W\\Config\\options.lua'] = 'options = { graphics = { width = 4480, height = 1440, multiMonitorSetup = "ArmaTAK-TGP" } }',
                 ['I\\Config\\MonitorSetup\\ArmaTAK-TGP.lua'] = virt }
r, why = TV.monitor_viewport({ 'RIGHT_MFCD' }, 'W\\', 'I\\', function(p2) return files3[p2] end)
check('shipped setup virtual screen', virt ~= shipped and r and r.x == 2560 and r.y == 0 and r.w == 600, why or (r and (r.x .. ',' .. r.y)))
local voutputs = { { adapter = 0, idx = 0, x = 0, y = 0, w = 2560, h = 1440 }, { adapter = 0, idx = 1, x = 2560, y = 0, w = 1920, h = 1080 } }
local vcmd = TV.command(TV.options({}), 'A-10C_2', 'libx264', { writedir = 'W\\', installdir = 'I\\', read = function(p2) return files3[p2] end, outputs = voutputs })
check('cmd virtual screen output', vcmd and has(vcmd, 'ddagrab=output_idx=1:') and has(vcmd, 'offset_x=0:offset_y=0:video_size=600x600'), vcmd)

-- ---------------------------------------------------------------- command lines
local o = TV.options({ ffmpeg = 'C:\\Program Files\\ffmpeg\\bin\\ffmpeg.exe' })
local cmd, cwhy = TV.command(o, 'A-10C_2', 'libx264', dirs)
check('cmd ddagrab second monitor', has(cmd, 'ddagrab=output_idx=1:framerate=25:draw_mouse=0:offset_x=100:offset_y=40:video_size=800x800'), cmd or cwhy)
check('cmd quoted exe', has(cmd, '"C:\\Program Files\\ffmpeg\\bin\\ffmpeg.exe"'), cmd)
check('cmd x264', has(cmd, '-c:v libx264 -preset ultrafast -tune zerolatency') and has(cmd, '-b:v 1500k'), cmd)
check('cmd udp multicast', has(cmd, '-f mpegts') and has(cmd, 'udp://239.255.17.40:17400?pkt_size=1316&ttl=1'), cmd)
check('cmd scale', has(cmd, 'hwdownload,format=bgra,scale=-2:480'), cmd)
check('cmd ddagrab in filter graph', has(cmd, '-init_hw_device d3d11va=tgp:0 -filter_hw_device tgp -filter_complex ddagrab='), cmd)
-- NVENC gets its own CUDA device, after the capture D3D11 one
local ncmd = TV.command(o, 'A-10C_2', 'h264_nvenc', dirs)
check('cmd nvenc cuda device', has(ncmd, '-init_hw_device d3d11va=tgp:0 -init_hw_device cuda=nv -filter_hw_device tgp -filter_complex ddagrab='), ncmd)
-- a virtual monitor on its own adapter (Parsec VDA) to the right of the screen
local vdirs = { writedir = 'W\\', read = read, outputs = { { adapter = 0, idx = 0, x = 0, y = 0, w = 1920, h = 1080 },
                                                          { adapter = 1, idx = 0, x = 1920, y = 0, w = 1920, h = 1080 } } }
cmd = TV.command(TV.options({}), 'A-10C_2', 'libx264', vdirs)
check('cmd virtual monitor adapter', has(cmd, 'd3d11va=tgp:1') and has(cmd, 'ddagrab=output_idx=0:') and has(cmd, 'offset_x=100'), cmd)
cmd = TV.command(TV.options({ capture = 'gdigrab', region = { x = 2020, y = 40, w = 800, h = 800 } }), 'A-10C_2', 'h264_nvenc', dirs)
check('cmd gdigrab', has(cmd, '-f gdigrab -framerate 25 -draw_mouse 0 -offset_x 2020 -offset_y 40 -video_size 800x800 -i desktop') and has(cmd, 'h264_nvenc'), cmd)
cmd = TV.command(TV.options({ capture = 'gfxcapture', window_x = 0 }), 'A-10C_2', 'libx264', dirs)
check('cmd gfxcapture window', has(cmd, 'gfxcapture=window_exe=DCS.exe:capture_cursor=0:max_framerate=25')
    and has(cmd, 'hwdownload,format=bgra,crop=800:800:2020:40,scale=-2:480'), cmd)
-- the launcher's setup: the hidden screen above the main monitor, so the DCS
-- window starts at 0,-1080 (ARMATAK_WINDOW) and the MFCD is at its top-left
local files5 = { ['W\\Config\\options.lua'] = 'options = { graphics = { width = 2560, height = 2520, multiMonitorSetup = "ArmaTAK-TGP" } }',
                 ['W\\Config\\MonitorSetup\\ArmaTAK-TGP.lua'] = [[
Viewports = { Center = { x = 0, y = 1080, width = 2560, height = 1440, viewDx = 0, viewDy = 0, aspect = 2560 / 1440 } }
UIMainView = Viewports.Center
LEFT_MFCD = { x = 100, y = 1080 + 940, width = 400, height = 400 }
RIGHT_MFCD = { x = 0, y = 0, width = 600, height = 600 }
TEDAC = { x = 0, y = 0, width = 600, height = 600 }
ARMATAK_WINDOW = { x = 0, y = -1080 }]] }
local adirs = { writedir = 'W\\', read = function(p5) return files5[p5] end,
                outputs = { { adapter = 0, idx = 0, x = 0, y = 0, w = 2560, h = 1440 }, { adapter = 0, idx = 1, x = 0, y = -1080, w = 1920, h = 1080 } } }
r, why = TV.monitor_viewport({ 'RIGHT_MFCD' }, 'W\\', nil, adirs.read)
check('window above: viewport in desktop pixels', r and r.x == 0 and r.y == -1080 and r.w == 600 and r.wx == 0 and r.wy == -1080, why or (r and r.y))
r, why = TV.region_for(TV.options({}), 'A-10C_2', adirs)
check('window above: region auto', r and r.x == 0 and r.y == -1080 and r.w == 600 and r.h == 600, why or (r and r.y))
r = TV.region_for(TV.options({ viewport = 'LEFT_MFCD' }), 'A-10C_2', adirs)
check('window above: another export', r and r.x == 100 and r.y == 940, r and (r.x .. ',' .. r.y))
cmd, cwhy = TV.command(TV.options({}), 'A-10C_2', 'libx264', adirs)
check('window above: ddagrab on the hidden screen', has(cmd, 'ddagrab=output_idx=1:') and has(cmd, 'offset_x=0:offset_y=0:video_size=600x600'), cmd or cwhy)
cmd, cwhy = TV.command(TV.options({ capture = 'gdigrab' }), 'A-10C_2', 'libx264', adirs)
check('window above: gdigrab desktop offset', has(cmd, '-offset_x 0 -offset_y -1080 -video_size 600x600'), cmd or cwhy)
cmd, cwhy = TV.command(TV.options({ capture = 'gfxcapture' }), 'A-10C_2', 'libx264', adirs)
check('window above: gfxcapture crops in the window', has(cmd, 'crop=600:600:0:0,'), cmd or cwhy)
cmd = TV.command(TV.options({ capture = 'gfxcapture', viewport = 'LEFT_MFCD', window_x = 7, window_y = 9 }), 'A-10C_2', 'libx264', adirs)
check('window above: gfxcapture, window offset not added twice', has(cmd, 'crop=400:400:100:2020,'), cmd)
cmd = TV.command(TV.options({ capture = 'gfxcapture', region = { x = 2020, y = 40, w = 800, h = 800 }, window_x = 20 }), 'A-10C_2', 'libx264', adirs)
check('gfxcapture fixed region', has(cmd, 'crop=800:800:2020:40,'), cmd)
cmd = TV.command(TV.options({ monitor = 0, region = { x = 2020, y = 40, w = 800, h = 800 } }), 'A-10C_2', 'libx264', dirs)
check('cmd fixed monitor', has(cmd, 'output_idx=0:') and has(cmd, 'offset_x=2020'), cmd)
cmd, cwhy = TV.command(TV.options({ region = { x = 1800, y = 40, w = 800, h = 800 } }), 'A-10C_2', 'libx264', dirs)
check('cmd straddles monitors', cmd == nil and has(cwhy, 'not inside one monitor'), cwhy)
cmd = TV.command(TV.options({ url = 'udp://192.168.1.50:5600', region = { x = 0, y = 0, w = 600, h = 600 } }), 'A-10C_2', 'libx264', dirs)
check('cmd udp unicast', has(cmd, 'udp://192.168.1.50:5600?pkt_size=1316"') or has(cmd, 'udp://192.168.1.50:5600?pkt_size=1316'), cmd)
check('cmd unicast no ttl', not has(cmd, 'ttl='), cmd)
cmd = TV.command(TV.options({ url = 'srt://0.0.0.0:17400', region = { x = 0, y = 0, w = 600, h = 600 } }), 'A-10C_2', 'libx264', dirs)
check('cmd srt listener', has(cmd, 'srt://0.0.0.0:17400?mode=listener'), cmd)
cmd = TV.command(TV.options({ url = 'rtsp://127.0.0.1:8554/hog11', region = { x = 0, y = 0, w = 600, h = 600 } }), 'A-10C_2', 'libx264', dirs)
check('cmd rtsp push', has(cmd, '-f rtsp -rtsp_transport tcp rtsp://127.0.0.1:8554/hog11'), cmd)
cmd, cwhy = TV.command(TV.options({ url = 'http://x:1/' }), 'A-10C_2', 'libx264', dirs)
check('cmd bad proto', cmd == nil and has(cwhy, 'unsupported'), cwhy)
-- Delay. Left alone, NVENC holds two frames back, QSV four, and ffmpeg's
-- MPEG-TS writer stamps every picture 0.7 s ahead of the stream clock, which a
-- player that follows the clock (VLC, a set-top box) shows as 0.7 s of delay.
local fixed = { x = 0, y = 0, w = 600, h = 600 }
local function command(user, enc)
    user.region = user.region or fixed
    return TV.command(assert(TV.resolve(TV.options(user), { unit = 'Hog11' })), 'A-10C_2', enc or 'libx264', dirs)
end
check('delay: nvenc sends each frame at once', has(command({}, 'h264_nvenc'), '-c:v h264_nvenc -preset p1 -tune ll -zerolatency 1 -delay 0 '), command({}, 'h264_nvenc'))
check('delay: qsv sends each frame at once', has(command({}, 'h264_qsv'), '-c:v h264_qsv -preset veryfast -async_depth 1 '), command({}, 'h264_qsv'))
check('delay: no nvenc or qsv option on the others', not has(command({}, 'libx264'), '-delay') and not has(command({}, 'h264_amf'), '-async_depth'))
check('delay: MPEG-TS over UDP', has(command({}), ' -an -muxdelay 0.1 -f mpegts -mpegts_flags resend_headers -flush_packets 1 '), command({}))
check('delay: MPEG-TS over SRT', has(command({ url = 'srt://0.0.0.0:17400' }), ' -an -muxdelay 0.1 -f mpegts -flush_packets 1 '), command({ url = 'srt://0.0.0.0:17400' }))
check('delay: to a MediaMTX server', has(command({ mediamtx = { host = 'map.example.com', path = 'hog11' } }), ' -an -muxdelay 0.1 -f mpegts -flush_packets 1 '),
    command({ mediamtx = { host = 'map.example.com', path = 'hog11' } }))
check('delay: not an RTSP or RTMP option', not has(command({ url = 'rtsp://127.0.0.1:8554/hog11' }), 'muxdelay')
    and not has(command({ url = 'rtmp://127.0.0.1/live/hog11' }), 'muxdelay'))
check('delay: mux_delay_s is a setting', has(command({ mux_delay_s = 0.25 }), ' -an -muxdelay 0.25 -f mpegts -mpegts_flags'), command({ mux_delay_s = 0.25 }))
check('delay: mux_delay_s = 0', has(command({ mux_delay_s = 0 }), ' -an -muxdelay 0 -f mpegts -mpegts_flags'), command({ mux_delay_s = 0 }))
check('delay: mux_delay_s = false leaves ffmpeg alone', not has(command({ mux_delay_s = false }), 'muxdelay')
    and has(command({ mux_delay_s = false }), ' -an -f mpegts -mpegts_flags resend_headers -flush_packets 1 '), command({ mux_delay_s = false }))
check('delay: a mux_delay_s that is no number is the default', has(command({ mux_delay_s = 'fast' }), ' -muxdelay 0.1 ') and has(command({ mux_delay_s = -3 }), ' -muxdelay 0.1 '),
    command({ mux_delay_s = 'fast' }))
-- extra_args come after everything the gateway sets itself, and ffmpeg keeps
-- the last value it is given for an option: the pilot's own stands
check('delay: a -muxdelay in extra_args stands', has(command({ extra_args = '-muxdelay 0.7' }), ' -an -muxdelay 0.1 -muxdelay 0.7 -f mpegts -mpegts_flags '),
    command({ extra_args = '-muxdelay 0.7' }))
check('delay: a -delay in extra_args stands', has(command({ extra_args = '-delay 2' }, 'h264_nvenc'), ' -zerolatency 1 -delay 0 -bf 0 ')
    and has(command({ extra_args = '-delay 2' }, 'h264_nvenc'), ' -an -muxdelay 0.1 -delay 2 -f mpegts '), command({ extra_args = '-delay 2' }, 'h264_nvenc'))
check('delay: extra_args with the delay left to ffmpeg', has(command({ extra_args = '-vf hue=s=0', mux_delay_s = false }), ' -an -vf hue=s=0 -f mpegts -mpegts_flags '),
    command({ extra_args = '-vf hue=s=0', mux_delay_s = false }))

check('view url plain', TV.view_url(TV.options({})) == 'udp://239.255.17.40:17400')
local vu, vwhy = TV.view_url(TV.options({ url = 'srt://0.0.0.0:17400' }))
check('view url srt needs advertise', vu == nil and has(vwhy, 'advertise_url'), vwhy)
check('view url advertise', TV.view_url(TV.options({ url = 'rtsp://127.0.0.1:8554/x', advertise_url = 'rtsp://192.168.1.10:8554/x' })) == 'rtsp://192.168.1.10:8554/x')

-- ---------------------------------------------------------------- CoT detail
local vd = TV.video_detail('udp://239.255.17.40:17400', 'DCS-Hog_1-1.TGP', 'HOG 1-1 TGP & co')
check('video detail', has(vd, '<__video uid="DCS-Hog_1-1.TGP" url="udp://239.255.17.40:17400">')
    and has(vd, 'protocol="udp" address="239.255.17.40" port="17400" path=""') and has(vd, 'alias="HOG 1-1 TGP &amp; co"'), vd)
vd = TV.video_detail('rtsp://10.0.0.5:8554/hog/tgp', 'x', 'y')
check('video detail rtsp', has(vd, 'protocol="rtsp" address="10.0.0.5" port="8554" path="/hog/tgp" roverPort="-1" rtspReliable="1"'), vd)

local pos = { unit = 'Hog 1-1', callsign = 'Hog 1-1', lat = 42.0, lon = 42.0, alt_m = 6000 }
local az, el, rng = TV.look(pos, { lat = 42.0 + 0.09, lon = 42.0, alt_m = 0 })   -- ~10 km north, 6 km below
check('look north', math.abs(az) < 0.01 or math.abs(az - 360) < 0.01, az)
check('look down', el < -30 and el > -32, el)
check('look range', math.abs(rng - math.sqrt(10007.5 ^ 2 + 6000 ^ 2)) < 30, rng)
az = TV.look(pos, { lat = 42.0, lon = 42.1, alt_m = 6000 })
check('look east', math.abs(az - 90) < 0.1, az)
local sd = TV.sensor_detail(pos, { lat = 42.09, lon = 42.0, alt_m = 0 }, 3)
check('sensor detail', has(sd, '<sensor azimuth="0.0"') and has(sd, 'fov="3.00"') and has(sd, 'model="TGP"'), sd)

-- ---------------------------------------------------------------- streamer
local procs, nextId, logs = {}, 1, {}
local native = {
    proc_start = function(cmd, logp, prio)
        if procs.fail_start then return nil, 'CreateProcess failed (2)' end
        local id = nextId; nextId = nextId + 1
        procs[id] = { cmd = cmd, alive = true, log = logp, prio = prio }
        return id, 4000 + id
    end,
    proc_alive = function(id) local c = procs[id]; if c and c.alive then return true end return false, 1 end,
    proc_stop = function(id) if procs[id] then procs[id].alive = false; procs[id].stopped = true end return true end,
}
local function log(s) logs[#logs + 1] = s end
local s = TV.new({ enabled = true, autostart = true, log_path = 'L.log' }, native, log, dirs)
s:tick(0, 'Ka-50')
check('not for other types', not s:running())
s:tick(1, 'A-10C_2')
check('starts in A-10C II', s:running() and has(procs[1].cmd, 'h264_nvenc') and procs[1].log == 'L.log' and procs[1].prio == 'normal', procs[1] and procs[1].cmd)
check('detail while running', has(s:detail(pos, nil), '<__video uid="DCS-Hog_1-1.TGP"') and not has(s:detail(pos, nil), '<sensor'))
check('sensor with TGP SPI', has(s:detail(pos, { lat = 42.05, lon = 42.0, alt_m = 0, source = 'TGP' }), '<sensor '))
check('no sensor with HUD SPI', not has(s:detail(pos, { lat = 42.05, lon = 42.0, alt_m = 0, source = 'HUD' }), '<sensor '))
-- nvenc dies at once -> next encoder straight away
procs[1].alive = false
s:tick(2, 'A-10C_2')
check('encoder fallback', s:running() and has(procs[2].cmd, 'h264_amf'), procs[2] and procs[2].cmd)
-- amf runs a while then dies -> same encoder, after restart_s
procs[2].alive = false
s:tick(30, 'A-10C_2')
check('restart waits', not s:running())
check('no detail when stopped', s:detail(pos, nil) == '')
do  -- OH-58D: the feed is the mast mounted sight
    local kn = { proc_start = function() return 1, 1 end, proc_alive = function() return true end, proc_stop = function() return true end }
    local ks = TV.new({ enabled = true, autostart = true, log_path = 'L.log' }, kn, log, dirs)
    ks:tick(1, 'OH58D', 'Kw 1')
    local kd = ks:detail(pos, nil)
    check('kiowa starts', ks:running())
    check('kiowa feed is called MMS', has(kd, 'alias="Hog 1-1 MMS"') and has(kd, 'uid="DCS-Hog_1-1.TGP"'), kd)
    ks:stop('test')
end
s:tick(36, 'A-10C_2')
check('restart same encoder', s:running() and has(procs[3].cmd, 'h264_amf'), procs[3] and procs[3].cmd)
-- slot change stops it
s:tick(37, 'Su-25T')
check('stops on other aircraft', not s:running() and procs[3].stopped)
s:tick(38, 'FA-18C_hornet')
check('starts in hornet', s:running())
s:reset('mission stop')
check('reset stops', not s:running() and procs[4].stopped)
do  -- STOP asks ffmpeg to quit (it closes NVENC and the capture itself) and nothing waits for it
    local ps, n, quits, kills, keys, said = {}, 0, {}, 0, {}, {}
    local qn = {
        proc_start = function(cmd, _, _, k) n = n + 1; ps[n] = { cmd = cmd, alive = true }; keys[n] = k; return n, 7000 + n end,
        proc_alive = function(id) if ps[id].alive then return true end return false, ps[id].code or 0 end,
        proc_stop = function(id) kills = kills + 1; ps[id].alive = false; return true end,
        proc_quit = function(id, ms) if ps[id].deaf then return false end quits[#quits + 1] = { id = id, ms = ms }; return true end,
    }
    local qs = TV.new({ enabled = true, autostart = true, log_path = 'L.log' }, qn, function(l) said[#said + 1] = l end, dirs)
    qs:tick(1, 'A-10C_2')
    check('quit: ffmpeg takes keys', keys[1] == true and not has(ps[1].cmd, '-nostdin'), ps[1].cmd)
    qs:tick(20, 'A-10C_2')
    qs:set_on(false)
    check('quit: STOP asks, does not kill', #quits == 1 and quits[1].id == 1 and quits[1].ms == 10000 and kills == 0)
    check('quit: stopped for the pilot at once', not qs:running() and qs:detail(pos, nil) == '')
    qs:set_on(true)
    qs:tick(20.2, 'A-10C_2')
    check('quit: no second ffmpeg beside one that is closing', n == 1 and not qs:running(), n)
    ps[1].alive = false
    qs:tick(20.4, 'A-10C_2')
    check('quit: starts again once it has gone', n == 2 and qs:running(), n)
    check('quit: a clean end is not an ended one', not has(table.concat(said, '|'), 'did not quit'))
    qs:reset('mission stop')
    check('quit: mission end asks too', #quits == 2 and quits[2].id == 2 and kills == 0)
    ps[2].alive, ps[2].code = false, 1000
    qs:tick(40, 'A-10C_2')
    check('quit: one that had to be ended is logged', has(table.concat(said, '|'), 'did not quit when asked'), table.concat(said, '|'))
    ps[3].deaf = true
    qs:stop('test')
    check('quit: killed when it cannot be asked', kills == 1 and not qs.closing)
end
check('no proc_quit (older DLL): stdin stays closed', has(procs[1].cmd, '-nostdin'), procs[1].cmd)
-- Every encoder stops at once. The usual cause is a stream server that is away
-- or refuses the stream, not the encoders, so the stream is not given up: all
-- of them are tried again, after a wait that doubles from restart_s to a minute.
local function kill_all() for _, c in pairs(procs) do if type(c) == 'table' then c.alive = false end end end
local function enc_of(st) return st.id and procs[st.id].cmd:match('%-c:v (%S+)') or nil end
local s2 = TV.new({ enabled = true, autostart = true, log_path = 'L.log' }, native, log, dirs)
local t, order = 100, {}
for _ = 1, 4 do s2:tick(t, 'A-10C_2'); order[#order + 1] = tostring(enc_of(s2)); kill_all(); t = t + 1 end
check('each encoder tried once, in order', table.concat(order, ' ') == 'h264_nvenc h264_amf h264_qsv libx264', table.concat(order, ' '))
s2:tick(t, 'A-10C_2')           -- t = 104: the last one is seen to have stopped
check('not given up when every encoder stops at once', not s2:running() and not s2.dead)
check('says when it tries again, and where to look', has(tostring(s2.last_why), 'again in 5 s') and has(tostring(s2.last_why), 'L.log'), s2.last_why)
local waits, round_end, first = {}, t, {}
for _ = 1, 6 do
    local tt = round_end
    repeat tt = tt + 1; s2:tick(tt, 'A-10C_2') until s2:running() or tt > round_end + 300
    waits[#waits + 1] = tt - round_end
    first[#first + 1] = tostring(enc_of(s2))
    for _ = 1, 4 do kill_all(); tt = tt + 1; s2:tick(tt, 'A-10C_2') end     -- all four stop at once again
    round_end = tt
end
check('the wait doubles up to a minute', table.concat(waits, ' ') == '5 10 20 40 60 60', table.concat(waits, ' '))
check('each try starts with the first encoder',
    table.concat(first, ' ') == 'h264_nvenc h264_nvenc h264_nvenc h264_nvenc h264_nvenc h264_nvenc', table.concat(first, ' '))
check('still not given up', not s2:running() and not s2.dead)
do  -- the TGP tab says so
    local Ut = require('armatak_dl_ui')
    local _, state, body = Ut.tgp_lines(s2:status(round_end + 1, 'A-10C_2', 'Hog11'))
    check('tab while waiting to try again', state == 'TRYING AGAIN' and has(body, 'Problem: ') and has(body, 'again in 60 s'), tostring(state) .. ' / ' .. tostring(body))
end
-- START STREAM (or a new mission) forgets the long wait: at once, and 5 s after the next failure
s2:set_on(false); s2:set_on(true)
s2:tick(round_end + 2, 'A-10C_2')
check('START after failures: tries at once, first encoder', enc_of(s2) == 'h264_nvenc', enc_of(s2))
t = round_end + 2
for _ = 1, 4 do kill_all(); t = t + 1; s2:tick(t, 'A-10C_2') end
s2:tick(t + 4, 'A-10C_2'); check('START after failures: the wait starts short again', not s2:running())
s2:tick(t + 5, 'A-10C_2'); check('START after failures: next try after 5 s', s2:running())
for _ = 1, 4 do kill_all(); t = t + 6; s2:tick(t, 'A-10C_2') end
s2:reset('mission stop')
s2:tick(t + 1, 'A-10C_2')
check('new mission: tries at once', s2:running() and enc_of(s2) == 'h264_nvenc', enc_of(s2))
s2:stop('test')
-- An encoder that has run is kept when the stream then stops at once (the
-- server went away): it is tried again on its own, with the same waits.
local s7 = TV.new({ enabled = true, autostart = true }, native, log, dirs)
s7:tick(1000, 'A-10C_2')
s7:tick(1010, 'A-10C_2')                        -- has run longer than probe_s
kill_all(); s7:tick(1011, 'A-10C_2')            -- stopped after 11 s
s7:tick(1015, 'A-10C_2'); check('a stream that ran: restart waits restart_s', not s7:running())
s7:tick(1016, 'A-10C_2'); check('a stream that ran: same encoder again', enc_of(s7) == 'h264_nvenc', enc_of(s7))
kill_all(); s7:tick(1017, 'A-10C_2')            -- stopped at once: the server is away
check('an encoder that ran is not skipped', not s7:running() and not s7.dead)
s7:tick(1021, 'A-10C_2'); check('first early stop: waits 5 s', not s7:running())
s7:tick(1022, 'A-10C_2'); check('first early stop: same encoder', enc_of(s7) == 'h264_nvenc', enc_of(s7))
kill_all(); s7:tick(1023, 'A-10C_2')
s7:tick(1032, 'A-10C_2'); check('second early stop: waits 10 s', not s7:running())
s7:tick(1033, 'A-10C_2'); check('second early stop: same encoder', enc_of(s7) == 'h264_nvenc', enc_of(s7))
s7:tick(1040, 'A-10C_2')                        -- the server is back: it runs
kill_all(); s7:tick(1041, 'A-10C_2')
s7:tick(1045, 'A-10C_2'); check('after a run that lasted the wait is restart_s again', not s7:running())
s7:tick(1046, 'A-10C_2'); check('after a run that lasted: restarted', enc_of(s7) == 'h264_nvenc', enc_of(s7))
kill_all(); s7:tick(1047, 'A-10C_2')
s7:tick(1051, 'A-10C_2'); check('after a run that lasted: an early stop waits 5 s again', not s7:running())
s7:tick(1052, 'A-10C_2'); check('after a run that lasted: tried again after 5 s', enc_of(s7) == 'h264_nvenc', enc_of(s7))
s7:stop('test')
-- ... but one that keeps stopping at once is no longer trusted (a driver that
-- went away in flight): after three in a row the others get their turn again.
local s8 = TV.new({ enabled = true, autostart = true }, native, log, dirs)
s8:tick(2000, 'A-10C_2'); s8:tick(2010, 'A-10C_2')
kill_all(); s8:tick(2011, 'A-10C_2')            -- ran 11 s; next try at 2016
for _, at in ipairs({ 2016, 2022, 2033 }) do    -- three early stops: waits 5, 10, 20
    s8:tick(at, 'A-10C_2'); kill_all(); s8:tick(at + 1, 'A-10C_2')
end
s8:tick(2053, 'A-10C_2'); check('third early stop: waits 20 s', not s8:running())
s8:tick(2054, 'A-10C_2'); check('fourth try is still the first encoder', enc_of(s8) == 'h264_nvenc', enc_of(s8))
kill_all(); s8:tick(2055, 'A-10C_2')
check('then the next encoder is tried', enc_of(s8) == 'h264_amf', enc_of(s8))
s8:stop('test')
-- fixed encoder: no fallback, restarts, and waits longer each time it stops at once
local s3 = TV.new({ enabled = true, autostart = true, encoder = 'libx264' }, native, log, dirs)
s3:tick(200, 'A-10C_2')
local id3 = s3.id
procs[id3].alive = false
s3:tick(201, 'A-10C_2')
check('fixed encoder not dead', not s3.dead)
s3:tick(207, 'A-10C_2')
check('fixed encoder restarts', s3:running() and has(procs[s3.id].cmd, 'libx264'))
kill_all(); s3:tick(208, 'A-10C_2')
s3:tick(213, 'A-10C_2'); check('fixed encoder: second early stop waits longer', not s3:running() and not s3.dead)
s3:tick(218, 'A-10C_2'); check('fixed encoder: restarts after the longer wait', s3:running() and has(procs[s3.id].cmd, 'libx264'))
s3:stop('test')
-- The fault this guards against: a stream server that goes away in flight.
-- up = false: an ffmpeg that is running stops, and one started then stops after 0.6 s.
do
    local function outage(user, outage_s)
        local now, up, ps, n, starts = 0, true, {}, 0, 0
        local nat = {
            proc_start = function(cmd) n = n + 1; starts = starts + 1; ps[n] = { t = now, ok = up, cmd = cmd }; return n, 5000 + n end,
            proc_alive = function(id)
                local c = ps[id]
                if c.ok then if up then return true end return false, 1 end
                if now - c.t < 0.6 then return true end
                return false, 1
            end,
            proc_stop = function() return true end,
        }
        user.enabled, user.autostart = true, true
        local st = TV.new(user, nat, function() end, dirs)
        local function run(to) while now < to do st:tick(now, 'A-10C_2', 'Hog11'); now = now + 0.2 end end
        run(60)
        local before = starts
        up = false; run(60 + outage_s)
        local during = starts - before
        up = true; run(60 + outage_s + 61)      -- the longest wait is a minute
        return st, during, st.id and ps[st.id].cmd:match('%-c:v (%S+)') or nil
    end
    local so, _, enc = outage({}, 30)
    check('server away 30 s in flight: streaming again', so:running() and not so.dead)
    check('server away 30 s in flight: still the first encoder', enc == 'h264_nvenc', enc)
    local so2, during = outage({ encoder = 'libx264' }, 600)
    -- starts at about 5, 11, 22, 42, 83 and then every 61 s: 13 in ten minutes (it was 107)
    check('server away 10 min: ffmpeg is not started over and over', during >= 12 and during <= 14, during)
    check('server away 10 min: streaming again', so2:running() and not so2.dead)
    -- restart_s that is no wait at all (0, below 0, not a number at all) counts
    -- as 1 s, and text that is no number as the usual 5 s: ffmpeg is never
    -- started tick after tick (it was 100 starts in a minute, or an error).
    -- One encoder, server away for a minute. With 1 s the starts come at about
    -- 1, 3, 6, 10, 19 and 36 s; with 5 s at about 5, 11, 22 and 42 s.
    for _, case in ipairs({ { 0, 6 }, { -3, 6 }, { 0 / 0, 6 }, { 'x', 4 } }) do
        local okc, sc, n = pcall(outage, { encoder = 'libx264', restart_s = case[1] }, 60)
        check('restart_s = ' .. tostring(case[1]) .. ': ffmpeg is not started over and over',
            okc and n >= case[2] - 1 and n <= case[2] + 1, okc and n or sc)
        check('restart_s = ' .. tostring(case[1]) .. ': streaming again', okc and sc:running() and not sc.dead)
    end
    -- 'auto' (four encoders): the first alone at about 1, 3 and 6 s, then all
    -- four at about 10, 22 and 41 s: 15 starts
    local okc, sc, n = pcall(outage, { restart_s = 0 }, 60)
    check('restart_s = 0 with every encoder: not started over and over', okc and n >= 14 and n <= 16, okc and n or sc)
    check('restart_s = 0 with every encoder: streaming again', okc and sc:running() and not sc.dead)
end
-- A stream server that is away and does not answer at all: ffmpeg waits for
-- it before it stops (SRT gives up after 3 s), so every try lasts some
-- seconds: 3.4 s here, and 4.6 s on a PC where ffmpeg is slower to start. The
-- tab must say TRYING AGAIN all through, not STREAMING for the length of each try.
do
    local Ut = require('armatak_dl_ui')
    local function silent(lives_s, user, up_at_start)
        local now, up, ps, n = 0, up_at_start, {}, 0
        local nat = {
            proc_start = function() n = n + 1; ps[n] = { t = now, ok = up }; return n, 6000 + n end,
            proc_alive = function(id)
                local c = ps[id]
                if c.ok then if up then return true end return false, 1 end
                if now - c.t < lives_s then return true end
                return false, 1
            end,
            proc_stop = function() return true end,
        }
        user.enabled, user.autostart = true, true
        local st = TV.new(user, nat, function() end, dirs)
        local function tab() local _, state, body = Ut.tgp_lines(st:status(now, 'A-10C_2', 'Hog11')); return state, body end
        -- tick to `to`; with `seen`, note every state the tab shows on the way,
        -- and with `bare` every moment it gives no reason
        local function run(to, seen, bare)
            while now < to do
                st:tick(now, 'A-10C_2', 'Hog11')
                if seen then
                    local state, body = tab()
                    seen[state:match('^STREAMING') or state] = true
                    if bare and not has(body, 'Problem: ') then bare[#bare + 1] = string.format('%.1f', now) end
                end
                now = now + 0.2
            end
        end
        local function names(seen) local t = {}; for k in pairs(seen) do t[#t + 1] = k end table.sort(t); return table.concat(t, ', ') end
        return run, tab, names, function(v) up = v end
    end
    for _, lives_s in ipairs({ 3.4, 4.6 }) do
        local tag = string.format('silent server, tries of %.1f s: ', lives_s)
        -- in flight: up for a minute, away for two, back
        local run, tab, names, set_up = silent(lives_s, { encoder = 'libx264' }, true)
        run(60); set_up(false); run(75)         -- the first try after it went away has ended by now
        local seen, bare = {}, {}
        run(180, seen, bare)
        check(tag .. 'the tab says TRYING AGAIN and nothing else', names(seen) == 'TRYING AGAIN', names(seen))
        -- the reason is not taken off the tab for the length of each try
        check(tag .. 'with the reason all through, during a try too', #bare == 0, #bare .. ' times without it, first at ' .. tostring(bare[1]) .. ' s')
        local state, body = tab()
        check(tag .. 'the reason says what happened', has(body, 'Problem: the stream stopped as soon as it started') and not has(body, 'tap your jet'), body)
        set_up(true); run(260)
        state, body = tab()
        check(tag .. 'STREAMING once it is back', state:match('^STREAMING %d:%d%d$') ~= nil and has(body, 'tap your jet') and not has(body, 'Problem:'), state .. ' / ' .. body)
        -- away from the start: after the first try the tab says so
        run, tab, names = silent(lives_s, { encoder = 'libx264' }, false)
        run(6); seen, bare = {}, {}; run(120, seen, bare)
        check(tag .. 'away from the start, the tab says TRYING AGAIN', names(seen) == 'TRYING AGAIN', names(seen))
        check(tag .. 'away from the start, with the reason all through', #bare == 0, #bare .. ' times without it, first at ' .. tostring(bare[1]) .. ' s')
        -- every encoder: the four are tried one after the other, then the same
        run, tab, names = silent(lives_s, {}, false)
        run(4 * lives_s + 2); seen, bare = {}, {}; run(120, seen, bare)
        check(tag .. 'every encoder, away from the start: TRYING AGAIN', names(seen) == 'TRYING AGAIN', names(seen))
        check(tag .. 'every encoder, away from the start: with the reason all through', #bare == 0, #bare .. ' times without it, first at ' .. tostring(bare[1]) .. ' s')
        _, body = tab()
        check(tag .. 'every encoder: the reason names them all', has(body, 'Problem: no encoder kept running; trying them all again in'), body)
    end
    -- the status itself: a try after a stop at once is "retrying" until it has lasted probe_s
    check('a stream counts as started after 8 s', TV.DEFAULTS.probe_s == 8, TV.DEFAULTS.probe_s)
    local sr = TV.new({ enabled = true, autostart = true, encoder = 'libx264' }, native, log, dirs)
    sr:tick(3000, 'A-10C_2'); kill_all(); sr:tick(3001, 'A-10C_2')     -- stopped at once; next try at 3006
    local str = sr:status(3003, 'A-10C_2', 'Hog11')
    check('waiting for the next try: retrying, not streaming', str.retrying == true and str.streaming == false)
    local why3 = 'the stream stopped as soon as it started; trying again in 5 s.'
    check('waiting for the next try: the reason', has(str.why, why3), str.why)
    sr:tick(3006, 'A-10C_2')
    str = sr:status(3008, 'A-10C_2', 'Hog11')
    check('2 s into the next try: still retrying', str.streaming == true and str.retrying == true and str.seconds == 2, tostring(str.retrying))
    check('2 s into the next try: still the reason', has(str.why, why3), str.why)
    str = sr:status(3013.9, 'A-10C_2', 'Hog11')
    check('7.9 s into it: still retrying', str.retrying == true and has(str.why, why3), tostring(str.retrying) .. ' ' .. tostring(str.why))
    str = sr:status(3014, 'A-10C_2', 'Hog11')
    local _, state8, body8 = Ut.tgp_lines(str)
    check('8 s into it: streaming', str.streaming == true and str.retrying == nil and state8 == 'STREAMING 0:08', tostring(state8))
    check('8 s into it: the reason is gone', str.why == nil and not has(body8, 'Problem:'), tostring(str.why))
    -- STOP STREAM then START STREAM after a try that failed: a first try again, with no old reason
    kill_all(); sr:tick(3020, 'A-10C_2')                               -- stopped after 14 s: it had run
    sr:tick(3025, 'A-10C_2'); kill_all(); sr:tick(3026, 'A-10C_2')     -- the next one stops at once
    check('stopped at once again: retrying with the reason', sr:status(3027, 'A-10C_2', 'Hog11').retrying == true
        and has(sr:status(3027, 'A-10C_2', 'Hog11').why, why3))
    sr:set_on(false); sr:set_on(true); sr:tick(3028, 'A-10C_2')
    str = sr:status(3029, 'A-10C_2', 'Hog11')
    check('after STOP and START: a first try, no reason', str.streaming == true and str.retrying == nil and str.why == nil,
        tostring(str.streaming) .. ' ' .. tostring(str.retrying) .. ' ' .. tostring(str.why))
    sr:stop('test')
    -- probe_s that is no number is the usual 8 s, not an error
    local sq = TV.new({ enabled = true, autostart = true, encoder = 'libx264', probe_s = 'soon' }, native, log, dirs)
    sq:tick(3100, 'A-10C_2'); kill_all()
    local okq, whyq = pcall(sq.tick, sq, 3105, 'A-10C_2')
    check('probe_s that is no number: no error', okq, whyq)
    okq, whyq = pcall(sq.status, sq, 3106, 'A-10C_2', 'Hog11')
    check('probe_s that is no number: a stop after 5 s is a stop at once', okq and whyq.retrying == true, okq and tostring(whyq.retrying) or whyq)
    -- the status reads probe_s only while ffmpeg runs: the next try begins at 3110
    sq:tick(3110, 'A-10C_2')
    okq, whyq = pcall(sq.status, sq, 3111, 'A-10C_2', 'Hog11')
    check('probe_s that is no number: 1 s into the next try is still trying again',
        okq and whyq.streaming == true and whyq.retrying == true, okq and tostring(whyq.retrying) or whyq)
    okq, whyq = pcall(sq.status, sq, 3118, 'A-10C_2', 'Hog11')
    check('probe_s that is no number: 8 s into it is a stream', okq and whyq.streaming == true and whyq.retrying == nil,
        okq and tostring(whyq.retrying) or whyq)
    sq:stop('test')
end
-- The TGP tab asks for the status once a second while it shows. Where the
-- display is (two settings files and the list of screens, which walks every
-- graphics adapter) is kept for ten seconds instead of looked up each time.
do
    local reads, lists = 0, 0
    local cdirs = { writedir = 'W\\', installdir = 'I\\', read = function(path) reads = reads + 1; return read(path) end,
                    outputs = function() lists = lists + 1; return dirs.outputs() end }
    local sc = TV.new({ enabled = true }, native, log, cdirs)
    local st1 = sc:status(100, 'A-10C_2', 'Hog11')
    local r1 = reads
    check('status: finds the display', st1.region and st1.region.x == 2020 and st1.region.w == 800 and st1.output and st1.output.idx == 1
        and st1.hidden == true and lists == 1 and reads > 0, lists)
    local same = true
    for i = 1, 9 do
        local st = sc:status(100 + i, 'A-10C_2', 'Hog11')
        same = same and st.region and st.region.x == 2020 and st.output and st.output.idx == 1 and st.hidden == true
    end
    check('status: the same answer for ten seconds', same)
    check('status: files and screens not looked at again in ten seconds', reads == r1 and lists == 1, reads .. ' reads, ' .. lists .. ' lists')
    sc:status(110, 'A-10C_2', 'Hog11')
    check('status: looked at again after ten seconds', reads == 2 * r1 and lists == 2, reads .. ' reads, ' .. lists .. ' lists')
    local st2 = sc:status(111, 'AH-64D_BLK_II', 'Apache11')
    check('status: another aircraft is looked up at once', st2.region and st2.region.name == 'TEDAC' and lists == 3, lists)
    sc:status(112, 'AH-64D_BLK_II', 'Apache11')
    sc:set_on(true)                             -- START STREAM: what the tab shows next is fresh
    sc:status(113, 'AH-64D_BLK_II', 'Apache11')
    check('status: looked at again after START', lists == 4, lists)
    sc:status(114); sc:status(115)              -- no clock given: nothing is kept
    local stn = sc:status(nil, 'A-10C_2', 'Hog11')
    sc:status(nil, 'A-10C_2', 'Hog11')
    check('status: without a clock every call looks', stn.region and stn.region.x == 2020 and lists >= 6, lists)
    -- a display that is not set up is kept as well, with its reason
    local bdirs = { writedir = 'X\\', read = function(path) reads = reads + 1; return nil end, outputs = cdirs.outputs }
    local sb = TV.new({ enabled = true }, native, log, bdirs)
    local before = reads
    local stb = sb:status(1, 'A-10C_2', 'Hog11')
    local after = reads
    sb:status(2, 'A-10C_2', 'Hog11')
    check('status: a display that is not set up says why, and is kept too', stb.region == nil and has(stb.region_why, 'options.lua')
        and after > before and reads == after, stb.region_why)
end
-- disabled / bad ffmpeg
local s4 = TV.new({ enabled = false }, native, log, dirs)
s4:tick(0, 'A-10C_2')
check('disabled', not s4:running())
procs.fail_start = true
local s5 = TV.new({ enabled = true, autostart = true }, native, log, dirs)
s5:tick(0, 'A-10C_2')
check('ffmpeg missing logged', not s5:running() and has(logs[#logs], 'ffmpeg did not start'), logs[#logs])
procs.fail_start = nil
-- region problem is logged once, not every frame
local before = #logs
local s6 = TV.new({ enabled = true, autostart = true, region = { x = 1800, y = 0, w = 800, h = 800 } }, native, log, dirs)
s6:tick(0, 'A-10C_2'); s6:tick(1, 'A-10C_2')
local nRegion = 0
for i = before + 1, #logs do if has(logs[i], 'not inside one monitor') then nRegion = nRegion + 1 end end
check('region error once', nRegion == 1 and has(logs[#logs], 'not inside one monitor'), logs[#logs])

-- ---------------------------------------------------------------- PPLI carries it
s = TV.new({ enabled = true, autostart = true }, native, log, dirs)
s:tick(0, 'A-10C_2')
local xml = CO.ppli(pos, 1796707566, { extra = s:detail(pos, { lat = 42.05, lon = 42.0, alt_m = 0, source = 'TGP' }) })
check('ppli has video', has(xml, '<__video uid="DCS-Hog_1-1.TGP"') and has(xml, '<sensor ') and has(xml, '</detail></event>'), xml)
check('ppli without extra unchanged', not has(CO.ppli(pos, 1796707566, {}), '__video'))

-- ---------------------------------------------------------------- #55: what direct mode advertises
do
    local d = TV.resolve(TV.options({}), { unit = 'x' })
    check('direct default advertises udp, not srt', (TV.view_url(d) or ''):sub(1, 6) == 'udp://', TV.view_url(d))
    local m = TV.resolve(TV.options({ mediamtx = { host = 'media.lan', path = 'tgp-{unit}' } }), { unit = 'x' })
    check('direct with a media server advertises rtsp', TV.view_url(m) == 'rtsp://media.lan:8554/tgp-x', TV.view_url(m))
end

-- ---------------------------------------------------------------- MediaMTX (CloudTAK video lease)
local LEASE = '8d8e30cb-202b-4772-b50e-687651b317e3'
local mo = TV.resolve(TV.options({ mediamtx = { host = 'map.example.com', path = LEASE } }), { unit = 'Hog 11' })
check('mediamtx publish url', mo.url == 'srt://map.example.com:8890?streamid=publish:' .. LEASE .. '&latency=200000&mode=caller', mo.url)
check('mediamtx read url', mo.advertise_url == 'rtsp://map.example.com:8554/' .. LEASE, mo.advertise_url)
mo.region = { x = 0, y = 0, w = 600, h = 600 }
cmd = TV.command(mo, 'A-10C_2', 'libx264', dirs)
check('mediamtx cmd calls out', has(cmd, '-f mpegts') and has(cmd, 'streamid=publish:' .. LEASE) and has(cmd, 'mode=caller')
    and not has(cmd, 'listener'), cmd)
check('mediamtx view url', TV.view_url(mo) == 'rtsp://map.example.com:8554/' .. LEASE)
mo = TV.resolve(TV.options({ mediamtx = { host = 'm.example.com', path = 'tgp-{unit}', publish_user = 'pu', publish_pass = 'pp',
    read_user = 'ru', read_pass = 'rp', srt_port = 9000, rtsp_port = 9554, latency_ms = 120 } }), { unit = 'Hog 1-1 (lead)' })
check('mediamtx unit + logins', mo.url == 'srt://m.example.com:9000?streamid=publish:tgp-Hog1-1lead:pu:pp&latency=120000&mode=caller'
    and mo.advertise_url == 'rtsp://ru:rp@m.example.com:9554/tgp-Hog1-1lead', tostring(mo.url) .. ' ' .. tostring(mo.advertise_url))
local nmo, nwhy = TV.resolve(TV.options({ mediamtx = { host = 'm.example.com', path = 'tgp-{unit}' } }), {})
check('mediamtx unit unknown', nmo == nil and has(nwhy, 'unit name is unknown'), nwhy)
nmo, nwhy = TV.resolve(TV.options({ mediamtx = { host = 'm.example.com' } }), { unit = 'x' })
check('mediamtx needs path', nmo == nil and has(nwhy, 'host and path'), nwhy)
nmo, nwhy = TV.resolve(TV.options({ mediamtx = { host = 'm.example.com', path = 'a&b' } }), { unit = 'x' })
check('mediamtx bad path', nmo == nil and has(nwhy, 'bad mediamtx path'), nwhy)
-- {unit} in plain url/advertise_url; a streamid on a plain srt url calls out too
mo = TV.resolve(TV.options({ url = 'srt://h.example.com:8890?streamid=publish:{unit}', advertise_url = 'rtsp://h.example.com:8554/{unit}',
    region = { x = 0, y = 0, w = 600, h = 600 } }), { unit = 'Hog11' })
cmd = TV.command(mo, 'A-10C_2', 'libx264', dirs)
check('plain srt streamid calls', has(cmd, 'srt://h.example.com:8890?streamid=publish:Hog11&mode=caller'), cmd)
check('plain advertise unit', TV.view_url(mo) == 'rtsp://h.example.com:8554/Hog11')
-- streamer: starts with the unit, restarts when the unit changes, advertises the read URL
local sm = TV.new({ enabled = true, autostart = true, mediamtx = { host = 'map.example.com', path = 'tgp-{unit}' },
    region = { x = 0, y = 0, w = 600, h = 600 } }, native, log, dirs)
sm:tick(100, 'A-10C_2', 'Hog11')
local smid = sm.id
check('mediamtx streamer starts', sm:running() and has(procs[smid].cmd, 'streamid=publish:tgp-Hog11'), smid and procs[smid].cmd)
check('mediamtx detail advertises rtsp', has(sm:detail(pos, nil), 'url="rtsp://map.example.com:8554/tgp-Hog11"'), sm:detail(pos, nil))
sm:tick(101, 'A-10C_2', 'Hog12')
check('restarts on new unit', procs[smid].stopped and sm:running() and has(procs[sm.id].cmd, 'publish:tgp-Hog12'))
local sn = TV.new({ enabled = true, autostart = true, mediamtx = { host = 'map.example.com', path = 'tgp-{unit}' },
    region = { x = 0, y = 0, w = 600, h = 600 } }, native, log, dirs)
sn:tick(100, 'A-10C_2', nil)
check('no unit name: off, logged', not sn:running() and has(logs[#logs], 'unit name is unknown'), logs[#logs])

-- ---------------------------------------------------------------- pilot control (TGP tab)
local sp = TV.new({}, native, log, dirs)
sp:tick(0, 'A-10C_2')
check('off until the pilot starts it', not sp:running() and not sp.on)
local st = sp:status(0, 'A-10C_2', 'Hog11')
check('status idle', st.enabled and not st.on and not st.streaming and st.supported and st.url == 'udp://239.255.17.40:17400', st.url)
check('status region on second screen', st.region and st.region.x == 2020 and st.output and st.output.idx == 1 and st.hidden == true,
    st.region and st.region.x)
check('status ffmpeg PATH', st.ffmpeg == 'ffmpeg' and st.ffmpeg_where == 'PATH', st.ffmpeg)
sp:set_on(true)
sp:tick(1, 'A-10C_2')
check('pilot start', sp:running())
st = sp:status(3, 'A-10C_2', 'Hog11')
check('status streaming', st.on and st.streaming and st.encoder == 'h264_nvenc' and st.seconds == 2, st.encoder)
local spid = sp.id
sp:set_on(false)
check('pilot stop', not sp:running() and procs[spid].stopped)
sp:tick(2, 'A-10C_2')
check('stays off', not sp:running())
-- a failed start: START again clears it
sp:set_on(true)
procs.fail_start = true
sp:tick(3, 'A-10C_2')
check('failed start dead', sp.dead and has(sp:status(3, 'A-10C_2').why, 'ffmpeg did not start'))
procs.fail_start = nil
sp:set_on(false); sp:set_on(true)
sp:tick(4, 'A-10C_2')
check('restart after failure', sp:running())
sp:reset('mission stop')
check('choice survives mission stop', sp.on and not sp:running())
sp:tick(5, 'F-16C_50')
check('next mission streams', sp:running())
sp:stop('x')
st = TV.new({ enabled = false }, native, log, dirs):status(0, 'A-10C_2')
check('status disabled', not st.enabled and not st.supported)
st = TV.new({}, native, log, dirs):status(0, 'Su-25T')
check('status other aircraft', not st.supported)
-- main-screen MFCD is flagged (the pilot would see it)
local files4 = { ['W\\Config\\options.lua'] = 'options = { graphics = { width = 1920, height = 1080, multiMonitorSetup = "T" } }',
    ['W\\Config\\MonitorSetup\\T.lua'] = 'RIGHT_MFCD = { x = 1320, y = 480, width = 600, height = 600 }' }
st = TV.new({}, native, log, { writedir = 'W\\', read = function(p4) return files4[p4] end, outputs = dirs.outputs }):status(0, 'A-10C_2')
check('status main screen', st.output and st.hidden == false, st.region_why)
st = TV.new({}, native, log, { writedir = 'W\\', read = function() return nil end, outputs = dirs.outputs }):status(0, 'A-10C_2')
check('status no monitor setup', st.region == nil and has(st.region_why, 'options.lua'), st.region_why)

-- ---------------------------------------------------------------- ffmpeg = 'auto'
local present = {}
local fsx = {
    exists = function(p5) return present[p5] == true end,
    dir = function(p5)
        if p5 == 'C:\\ffmpeg' then return { 'ffmpeg-8.0-full_build', 'ffmpeg-9.1-full_build', 'readme.txt' } end
        if p5 == 'L\\Microsoft\\WinGet\\Packages' then return { 'Gyan.FFmpeg_Microsoft.Winget.Source_8wekyb3d8bbwe', 'Other.App' } end
        if p5 == 'L\\Microsoft\\WinGet\\Packages\\Gyan.FFmpeg_Microsoft.Winget.Source_8wekyb3d8bbwe' then return { 'ffmpeg-9.1-full_build' } end
        return {}
    end,
    getenv = function(n) return ({ LOCALAPPDATA = 'L', USERPROFILE = 'U', ProgramFiles = 'P' })[n] end,
    mod = 'M\\',
}
local ff, where = TV.find_ffmpeg(fsx)
check('ffmpeg none -> PATH', ff == 'ffmpeg' and where == 'PATH')
present['L\\Microsoft\\WinGet\\Packages\\Gyan.FFmpeg_Microsoft.Winget.Source_8wekyb3d8bbwe\\ffmpeg-9.1-full_build\\bin\\ffmpeg.exe'] = true
ff, where = TV.find_ffmpeg(fsx)
check('ffmpeg winget package', where == 'winget' and has(ff, 'Gyan.FFmpeg'), ff)
present['C:\\ffmpeg\\ffmpeg-8.0-full_build\\bin\\ffmpeg.exe'] = true
present['C:\\ffmpeg\\ffmpeg-9.1-full_build\\bin\\ffmpeg.exe'] = true
ff = TV.find_ffmpeg(fsx)
check('ffmpeg C:\\ffmpeg newest', ff == 'C:\\ffmpeg\\ffmpeg-9.1-full_build\\bin\\ffmpeg.exe', ff)
present['M\\bin\\ffmpeg.exe'] = true
check('ffmpeg mod bin first', TV.find_ffmpeg(fsx) == 'M\\bin\\ffmpeg.exe')
local sf = TV.new({ autostart = true }, native, log, { writedir = dirs.writedir, installdir = dirs.installdir, read = read,
    outputs = dirs.outputs, fs = fsx })
sf:tick(0, 'A-10C_2')
check('auto ffmpeg in command', sf:running() and procs[sf.id].cmd:sub(1, #'M\\bin\\ffmpeg.exe') == 'M\\bin\\ffmpeg.exe', sf.id and procs[sf.id].cmd)
sf:stop('x')
local sc = TV.new({ autostart = true, ffmpeg = 'D:\\tools\\ff.exe' }, native, log, dirs)
sc:tick(0, 'A-10C_2')
check('configured ffmpeg', sc:running() and has(procs[sc.id].cmd, 'D:\\tools\\ff.exe'))
sc:stop('x')

-- the publish password stays out of the log
local red = TV.redact('ffmpeg -i x -f mpegts "srt://host:8890?streamid=publish:hog11:rob:s3cret&pkt_size=1316"')
check('SRT password redacted', not has(red, 's3cret') and has(red, 'streamid=publish:hog11:rob:***&pkt_size=1316'), red)
red = TV.redact('ffmpeg -i x -f rtsp rtsp://rob:s3cret@host:8554/hog11')
check('URL password redacted', not has(red, 's3cret') and has(red, 'rtsp://rob:***@host:8554/hog11'), red)
check('nothing to redact', TV.redact('ffmpeg -i x udp://239.1.1.1:5000?pkt_size=1316') == 'ffmpeg -i x udp://239.1.1.1:5000?pkt_size=1316')

red = TV.redact('Error opening output file rtmp://h/p?user=rob&pass=s3cret.')
check('query password redacted', not has(red, 's3cret') and has(red, 'user=rob&pass=***'), red)
red = TV.redact('rtsp://rob:s3@cret@host/p')
check('an @ in a password', red == 'rtsp://rob:***@host/p', red)

-- a log an earlier version wrote, passwords and all
local logp = os.tmpname()
local lf = io.open(logp, 'wb')
lf:write('Error opening output srt://h:8890?streamid=publish:p:rob:s3cret&pkt_size=1316: Input/output error\r\n')
lf:close()
check('old log scrubbed', TV.scrub(logp))
lf = io.open(logp, 'rb')
red = lf:read('*a')
lf:close()
check('old log keeps the rest', red == 'Error opening output srt://h:8890?streamid=publish:p:rob:***&pkt_size=1316: Input/output error\r\n', red)
check('a clean log is left alone', not TV.scrub(logp))
os.remove(logp)
check('no log, nothing to do', not TV.scrub(logp) and not TV.scrub('') and not TV.scrub(nil))

-- ---------------------------------------------------------------- the TGP tab's own stream address
local m, mw = TV.parse_address('  rtsp://map.example.com:8554/3f2b8c1e-aaaa-bbbb-cccc-0123456789ab \n')
check('address: plain rtsp', m and m.host == 'map.example.com' and m.rtsp_port == 8554
    and m.path == '3f2b8c1e-aaaa-bbbb-cccc-0123456789ab' and m.publish_user == nil, mw)
m = TV.parse_address('"RTSP://map.example.com/abc/"')
check('address: quotes, no port, trailing slash', m and m.host == 'map.example.com' and m.rtsp_port == nil and m.path == 'abc')
m, mw = TV.parse_address('rtsp://pub:s3cret@map.example.com:8554/abc', ' view:r3ad ')
check('address: logins', m and m.publish_user == 'pub' and m.publish_pass == 's3cret' and m.read_user == 'view' and m.read_pass == 'r3ad', mw)
m, mw = TV.parse_address('srt://map.example.com:8890?streamid=publish:abc:pub:s3cret&latency=200000')
check('address: srt publish', m and m.srt_port == 8890 and m.path == 'abc' and m.publish_user == 'pub' and m.publish_pass == 's3cret', mw)
m = TV.parse_address('srt://map.example.com:8890?streamid=publish:abc')
check('address: srt without login', m and m.path == 'abc' and m.publish_user == nil)
for name, bad in pairs({
    empty = '', ['no scheme'] = 'map.example.com/abc', http = 'https://map.example.com/abc', ['no path'] = 'rtsp://map.example.com:8554/',
    ['no host'] = 'rtsp:///abc', space = 'rtsp://map.example.com/a b', quote = 'rtsp://map.example.com/a"b',
    option = 'rtsp://map.example.com/abc -f null', amp = 'rtsp://map.example.com/a&b', dots = 'rtsp://map.example.com/../x',
    port = 'rtsp://map.example.com:99999/abc', ['bad host'] = 'rtsp://-evil/abc', ['login without password'] = 'rtsp://pub@map.example.com/abc',
    ['login colon'] = 'rtsp://pub:a:b@map.example.com/abc', ['login encoded quote'] = 'rtsp://pub:a%22b@map.example.com/abc',
    ['srt read'] = 'srt://map.example.com:8890?streamid=read:abc', ['srt half login'] = 'srt://map.example.com:8890?streamid=publish:abc:pub',
    backslash = 'rtsp://map.example.com/a\\b', unit = 'rtsp://map.example.com/{unit}',
}) do
    local got, why = TV.parse_address(bad)
    check('address refused: ' .. name, got == nil and type(why) == 'string' and why ~= '', bad)
end
check('address: bad viewer login', TV.parse_address('rtsp://map.example.com/abc', 'viewonly') == nil
    and TV.parse_address('rtsp://map.example.com/abc', 'v:a b') == nil)

local store = {}
local function adirs(extra)
    local d = { writedir = 'W\\', installdir = 'I\\', read = read, outputs = dirs.outputs,
                address_read = function(p) return store[p] end,
                address_write = function(p, body) store[p] = body; return true end,
                address_remove = function(p) store[p] = nil end }
    for k, v in pairs(extra or {}) do d[k] = v end
    return d
end
local AF = 'W\\Config\\ArmaTAK-TGP-address.txt'
local sa = TV.new({ autostart = true }, native, log, adirs())
sa:tick(0, 'A-10C_2', 'Hog11')
check('address: default LAN stream first', sa:running() and has(procs[sa.id].cmd, 'udp://239.255.17.40:17400'), sa.id and procs[sa.id].cmd)
local lanId = sa.id
local okA, whyA = sa:set_address('rtsp://map.example.com:8554/abc')
check('address: set', okA == true and whyA == nil, whyA)
check('address: running stream stopped for the new address', procs[lanId].stopped == true and not sa:running())
sa:tick(1, 'A-10C_2', 'Hog11')
check('address: stream publishes to it', sa:running() and has(procs[sa.id].cmd, 'srt://map.example.com:8890?streamid=publish:abc&latency=200000&mode=caller'),
    sa.id and procs[sa.id].cmd)
local sta = sa:status(2, 'A-10C_2', 'Hog11')
check('address: status', sta.url == 'rtsp://map.example.com:8554/abc' and sta.address and sta.address.from == 'window'
    and sta.address.publish_login == false and sta.lease == nil, sta.url)
check('address: saved to its own file', has(store[AF], 'host=map.example.com\n') and has(store[AF], 'path=abc\n') and has(store[AF], 'rtsp_port=8554\n'), store[AF])
check('address: a bad paste changes nothing', select(1, sa:set_address('rtsp://map.example.com/a b')) == false and sa:running()
    and sa:status(2, 'A-10C_2', 'Hog11').url == 'rtsp://map.example.com:8554/abc')
-- logins: used on the command line, masked on screen and in the log
before = #logs
sa:set_address('rtsp://pub:s3cret@map.example.com/abc', 'view:r3ad')
sa:tick(3, 'A-10C_2', 'Hog11')
check('address: logins used', sa:running() and has(procs[sa.id].cmd, 'streamid=publish:abc:pub:s3cret&'), sa.id and procs[sa.id].cmd)
sta = sa:status(4, 'A-10C_2', 'Hog11')
check('address: password masked on screen', sta.url_shown == 'rtsp://view:***@map.example.com:8554/abc' and sta.address.shown == sta.url_shown
    and sta.address.publish_login and sta.address.viewer_login, sta.url_shown)
local U = require('armatak_dl_ui')
local _, _, tabBody = U.tgp_lines(sta)
check('address: tab text has no password', not has(tabBody, 's3cret') and not has(tabBody, 'r3ad')
    and has(tabBody, 'Stream address: your own, saved in this window, with a login, with a viewer login. CLEAR removes it.'), tabBody)
local leaked = false
for i = before + 1, #logs do if has(logs[i], 's3cret') or has(logs[i], 'r3ad') then leaked = true end end
check('address: passwords stay out of the log', not leaked)
check('address: CoT carries the viewer login', has(sa:detail({ unit = 'Hog11', callsign = 'HOG11' }, nil), 'url="rtsp://view:r3ad@map.example.com:8554/abc"'))
-- a restart reads it back
local sr = TV.new({ autostart = true }, native, log, adirs())
sr:tick(0, 'A-10C_2', 'Hog11')
check('address: read back after a restart', sr:running() and has(procs[sr.id].cmd, 'streamid=publish:abc:pub:s3cret&')
    and sr:status(1, 'A-10C_2', 'Hog11').url == 'rtsp://view:r3ad@map.example.com:8554/abc', sr.id and procs[sr.id].cmd)
sr:stop('x')
-- CLEAR: back to what the settings give
check('address: clear', sa:clear_address() == true and store[AF] == nil and not sa:running())
sa:tick(5, 'A-10C_2', 'Hog11')
check('address: cleared -> LAN stream again', sa:running() and has(procs[sa.id].cmd, 'udp://239.255.17.40:17400')
    and sa:status(6, 'A-10C_2', 'Hog11').address == nil, sa.id and procs[sa.id].cmd)
check('address: clear with nothing saved', sa:clear_address() == false and sa:running())
sa:stop('x')
-- a tampered file is checked like a paste
store[AF] = 'host=map.example.com\npath=abc" -f null\n'
local st2 = TV.new({ autostart = true }, native, log, adirs())
check('address: bad saved file not used', st2.ui_address == nil and has(logs[#logs], 'saved stream address is not used'), logs[#logs])
store[AF] = nil
-- it comes before the settings file's own address, a hub lease and a token
local sent = {}
local so
so = TV.new({ autostart = true, mediamtx = { host = 'old.example.com', path = 'cfg', latency_ms = 300 } }, native, log, adirs())
so:set_address('rtsp://map.example.com/abc')
so:tick(0, 'A-10C_2', 'Hog11')
check('address: before the settings file, whose other keys stay', has(procs[so.id].cmd, 'srt://map.example.com:8890?streamid=publish:abc&latency=300000'), procs[so.id].cmd)
check('address: settings address named in the tab', (function()
    so:clear_address()
    local s2 = so:status(1, 'A-10C_2', 'Hog11')
    return s2.address and s2.address.from == 'settings' and s2.url == 'rtsp://old.example.com:8554/cfg'
end)())
so:stop('x')
local sh = TV.new({ autostart = true }, native, log, adirs({ hub_send = function(t) sent[#sent + 1] = t; return true end }))
sh:hub_offer(true)
sh:set_address('rtsp://map.example.com/abc')
sh:tick(0, 'A-10C_2', 'Hog11')
check('address: before the hub lease', sh:running() and #sent == 0 and has(procs[sh.id].cmd, 'publish:abc'), #sent)
sh:clear_address()
sh:tick(1, 'A-10C_2', 'Hog11')
check('address: cleared -> asks the hub', not sh:running() and #sent == 1 and sent[1].type == 'video_lease', #sent)
-- a save that cannot reach the disk still works for this run
local sn2 = TV.new({ autostart = true }, native, log, adirs({ address_write = function() return false end }))
local okN, whyN = sn2:set_address('rtsp://map.example.com/abc')
check('address: not saved to disk is said', okN == true and has(whyN, 'could not be saved'), whyN)

-- ---------------------------------------------------------------- in-game capture
do
    local o = TV.options({ capture = 'ingame' })
    o.frame_w, o.frame_h, o.keys = 1024, 1024, true
    local c = TV.command(o, 'A-10C_2', 'libx264', {})
    check('ingame cmd input', has(c, '-f rawvideo -pix_fmt bgr0 -video_size 1024x1024 -framerate 25') and has(c, '-i pipe:0'), c)
    check('ingame cmd never reads keys', has(c, '-nostdin'), c)
    check('ingame cmd no screen capture', not has(c, 'ddagrab') and not has(c, 'gdigrab'), c)
    o.frame_w = nil
    c = TV.command(o, 'A-10C_2', 'libx264', {})
    check('ingame cmd needs a size', c == nil)

    local state, opened, closed, started, logs = 'waiting', 0, 0, {}, {}
    local N = {
        rt_open = function(...) opened = opened + 1; N_args = { ... }; return true end,
        rt_status = function() if state == 'ok' then return 'ok', 'x', 1024, 1024, 1 end return state, 'because', 0, 0, 0 end,
        rt_close = function() closed = closed + 1 end,
        proc_start = function(cmd, _, _, keys, fps) started[#started + 1] = { cmd = cmd, keys = keys, fps = fps }; return #started, 100 end,
        proc_alive = function() return true end, proc_stop = function() end, proc_quit = function() return false end,
    }
    local function new(user)
        user.capture, user.encoder, user.ffmpeg, user.autostart = 'ingame', 'libx264', 'ffmpeg', true
        return TV.new(user, N, function(m) logs[#logs + 1] = m end, dirs)
    end
    local s = new({})
    s:tick(0, 'A-10C_2')
    check('ingame waits for a picture', opened == 1 and #started == 0)
    check('ingame asks for the right half', N_args[1] == 'ccMFCD_Bake_SRC' and N_args[2] == 0.5 and N_args[4] == 1 and N_args[6] == 25)
    check('ingame status', s:status(0, 'A-10C_2').ingame == true and s:status(0, 'A-10C_2').region == nil)
    state = 'ok'
    s:tick(1, 'A-10C_2')
    check('ingame starts fed with pictures', #started == 1 and started[1].keys == 'frames' and started[1].fps == 25
        and has(started[1].cmd, 'pipe:0'), started[1] and started[1].cmd)
    s:stop('test')
    check('ingame closes with the stream', closed == 1)

    -- DCS changed: the screen, at once
    state, started, opened = 'failed', {}, 0
    s = new({})
    s:tick(0, 'A-10C_2')
    check('ingame failure falls back', #started == 1 and has(started[1].cmd, 'ddagrab') and started[1].keys == true,
        started[1] and started[1].cmd)
    local st = s:status(0, 'A-10C_2')
    check('ingame failure is shown', st.ingame == nil and st.ingame_why == 'because')
    s:stop('test')
    s:tick(1, 'A-10C_2')
    check('ingame not retried by itself', opened == 1)
    s:set_on(false); s:set_on(true)
    s:tick(20, 'A-10C_2')
    check('ingame retried on START', opened == 2)

    -- no picture for too long
    state, started = 'waiting', {}
    s = new({})
    s:tick(0, 'A-10C_2'); s:tick(10, 'A-10C_2')
    check('ingame still waiting', #started == 0)
    s:tick(16, 'A-10C_2')
    check('ingame timeout falls back', #started == 1 and has(started[1].cmd, 'ddagrab'))

    -- no picture and no screen set up: the wait goes on, and is shown
    state, started, opened, closed = 'waiting', {}, 0, 0
    local bare = { writedir = 'W\\', installdir = 'I\\', read = function() return nil end }
    local said = {}
    s = TV.new({ capture = 'ingame', encoder = 'libx264', ffmpeg = 'ffmpeg', autostart = true }, N,
        function(m) said[#said + 1] = m end, bare)
    s:tick(0, 'A-10C_2'); s:tick(16, 'A-10C_2'); s:tick(30, 'A-10C_2')
    check('ingame keeps waiting with no screen', #started == 0 and opened == 1 and closed == 0, #started)
    st = s:status(30, 'A-10C_2')
    check('ingame waiting is shown', st.ingame == true and st.ingame_wait == 'because', st.ingame_wait)
    local waits = 0
    for _, m in ipairs(said) do if has(m, 'still waiting') then waits = waits + 1 end end
    check('ingame waiting is logged once', waits == 1, waits)
    state = 'ok'
    s:tick(31, 'A-10C_2')
    check('ingame late picture is fed', #started == 1 and has(started[1].cmd, 'pipe:0')
        and s:status(31, 'A-10C_2').ingame_wait == nil)
    s:stop('test')

    -- the picture stops (it ends ffmpeg's input): the encoder is not blamed
    state, started, opened = 'ok', {}, 0
    local alive, was = true, N.proc_alive
    N.proc_alive = function() return alive end
    s = TV.new({ capture = 'ingame', ffmpeg = 'ffmpeg', autostart = true }, N, function() end, bare)
    s:tick(0, 'A-10C_2')
    state, alive = 'waiting', false
    s:tick(2, 'A-10C_2')
    check('a lost picture keeps the encoder', s.ei == 1 and s.fails == 0 and #started == 1, s.ei)
    state, alive = 'ok', true
    s:tick(8, 'A-10C_2')
    check('and the stream starts again', #started == 2 and has(started[2].cmd, 'h264_nvenc'), started[2] and started[2].cmd)
    s:stop('test')
    -- an encoder that stops at once with a good picture still gives way
    started = {}
    s = TV.new({ capture = 'ingame', ffmpeg = 'ffmpeg', autostart = true }, N, function() end, bare)
    s:tick(0, 'A-10C_2')
    alive = false
    s:tick(2, 'A-10C_2')
    check('a failed encoder still gives way', s.ei == 2, s.ei)
    N.proc_alive = was

    -- each aircraft has its own picture
    state, started, opened = 'ok', {}, 0
    s = new({})
    s:tick(0, 'FA-18C_hornet')
    check('ingame Hornet asks for its right DDI', N_args[1] == 'RMDI_Bake_SRC,RMDI_Bake' and N_args[2] == 0 and N_args[4] == 1,
        tostring(N_args[1]))

    -- the Ka-50: its Shkval, with the capture inside DCS only
    state, started, opened = 'ok', {}, 0
    s = new({})
    check('ka50 streams with the capture inside DCS', s:supports('Ka-50') and s:supports('Ka-50_3'))
    s:tick(0, 'Ka-50')
    check('ka50 asks for the Shkval', N_args[1] == 'mfd0' and N_args[7] == '' and #started == 1, tostring(N_args[1]))
    local _, _, ka = require('armatak_dl_ui').tgp_lines(s:status(0, 'Ka-50'))
    check('ka50 window names the Shkval', has(ka, 'Aircraft: Ka-50') and has(ka, 'ATAK sees the Shkval')
        and not has(ka, 'right MFCD'), ka)
    s:stop('test')
    check('ka50 not offered when the screen is captured',
        not TV.new({ enabled = true }, N, function() end, dirs):supports('Ka-50'))
    -- no picture, and the right MFCD is on a screen: that is the Ka-50's map, so it waits
    state, started, opened = 'waiting', {}, 0
    s = new({})
    s:tick(0, 'Ka-50_3'); s:tick(16, 'Ka-50_3')
    check('ka50 never films the right MFCD instead', #started == 0 and opened == 1, #started)
    s:stop('test')

    -- the F-15E and AV-8B: the targeting pod's own picture, inside DCS only
    local U = require('armatak_dl_ui')
    for _, j in ipairs({ { 'F-15ESE', 'mfd2', 'F-15E' }, { 'AV8BNA', 'mfd1', 'AV-8B' } }) do
        state, started, opened = 'ok', {}, 0
        s = new({})
        s:tick(0, j[1])
        check(j[3] .. ' asks for the pod picture', N_args[1] == j[2] and N_args[7] == '' and #started == 1
            and has(started[1].cmd, 'pipe:0'), tostring(N_args[1]))
        local _, _, t = U.tgp_lines(s:status(0, j[1]))
        check(j[3] .. ' window', has(t, 'Aircraft: ' .. j[3]) and has(t, 'without the display') and not has(t, 'Keep the TGP page'), t)
        s:stop('test')
        local sc = TV.new({ autostart = true }, N, function() end, dirs)
        local _, _, st = U.tgp_lines(sc:status(0, j[1]))
        check(j[3] .. ' is not offered when the screen is captured', not sc:supports(j[1])
            and has(st, 'only with the capture inside DCS') and not has(st, 'has no TGP stream'), st)
        -- a capture that fails has no screen to go to: nothing else is ever filmed
        state, started = 'failed', {}
        s = new({})
        s:tick(0, j[1])
        local now = s:status(0, j[1])
        check(j[3] .. ' never films another display', #started == 0 and s.dead and has(now.why, 'no screen area is known')
            and now.region_why == nil and now.ingame_why ~= nil, now.why)
        s:stop('test')
    end

    -- an aircraft it is not set up for
    state, started, opened = 'ok', {}, 0
    s = new({})
    s:tick(0, 'OH58D')
    check('ingame other aircraft use the screen', opened == 0 and #started == 1 and has(started[1].cmd, 'ddagrab'))

    -- an older DLL
    started = {}
    local old = { proc_start = N.proc_start, proc_alive = N.proc_alive, proc_stop = N.proc_stop }
    s = TV.new({ capture = 'ingame', encoder = 'libx264', ffmpeg = 'ffmpeg', autostart = true }, old, function() end, dirs)
    s:tick(0, 'A-10C_2')
    check('ingame old dll uses the screen', #started == 1 and has(started[1].cmd, 'ddagrab'))

    -- before a slot, or in a jet with no stream, there is no screen to set up
    s = TV.new({ capture = 'ingame' }, N, function() end, bare)
    local none, f14 = s:status(0, nil), s:status(0, 'F-14B')
    check('ingame: no screen report before a slot', none.region == nil and none.region_why == nil, none.region_why)
    check('no screen report for a jet with no stream', not f14.supported and f14.region_why == nil, f14.region_why)
    s = TV.new({}, N, function() end, bare)
    check('screen capture still reports the screen before a slot', s:status(0, nil).region_why ~= nil)
    check('screen capture: nothing about the screen for a jet with no stream', s:status(1, 'F-14B').region_why == nil)

    -- off by default
    opened, started = 0, {}
    s = TV.new({ encoder = 'libx264', ffmpeg = 'ffmpeg', autostart = true }, N, function() end, dirs)
    s:tick(0, 'A-10C_2')
    check('ingame off by default', opened == 0 and has(started[1].cmd, 'ddagrab'))
end

-- ---------------------------------------------------------------- the display picked, and the crew
do
    local function crew(id, slot) local u, s = TV.crew(id, slot); return tostring(u) .. '/' .. s end
    check('crew: one seat', crew('12', '12') == '12/1')
    check('crew: second seat by unit id', crew('12_2', '') == '12/2')
    check('crew: second seat by slot', crew('12', '12_2') == '12/2' and crew(nil, '12_2') == '12/2')
    check('crew: a stale slot of another unit', crew('12', '13_2') == '12/1')
    check('crew: none', crew('', '') == 'nil/1')
    check('seat names', TV.seat_name('AH-64D_BLK_II', 2) == 'CPG' and TV.seat_name('F-14B', 2) == 'RIO'
        and TV.seat_name('UH-1H', 2) == 'SEAT 2')

    local state, opened, procs_, files, alive = 'ok', {}, {}, {}, false
    local N = {
        rt_open = function(...) opened[#opened + 1] = { ... }; return true end,
        rt_status = function() return state, 'x', 1024, 1024, 1 end, rt_close = function() end,
        proc_start = function(cmd) procs_[#procs_ + 1] = cmd; return #procs_, 100 end,
        proc_alive = function() return alive end, proc_stop = function() end, proc_quit = function() return false end,
    }
    local function new(user)
        user = user or {}
        user.capture, user.encoder, user.ffmpeg, user.autostart = user.capture or 'ingame', 'libx264', 'ffmpeg', true
        local d = {}
        for k, v in pairs(dirs) do d[k] = v end
        d.display_file = 'display.txt'
        d.display_read = function() return files.display end
        d.display_write = function(_, s) files.display = s; return true end
        return TV.new(user, N, function() end, d)
    end
    local function last() return opened[#opened] end

    local s = new()
    s:tick(0, 'FA-18C_hornet', 'Bug1')
    check('display: default unchanged', last()[1] == 'RMDI_Bake_SRC,RMDI_Bake')
    local st = s:status(0, 'FA-18C_hornet', 'Bug1')
    check('display: status', st.display.label == 'RIGHT DDI' and st.display.count == 3 and st.seat == nil)
    check('display: next', s:next_display('FA-18C_hornet') == true)
    s:tick(2, 'FA-18C_hornet', 'Bug1')
    check('display: streams the pick', last()[1] == 'AMPCD_Bake_SRC,AMPCD_Bake' and s:running(), last()[1])
    check('display: saved', files.display == 'FA-18C_hornet/1=centre\n', files.display)
    local again = new()
    again:tick(0, 'FA-18C_hornet', 'Bug1')
    check('display: remembered', last()[1] == 'AMPCD_Bake_SRC,AMPCD_Bake')
    again:tick(1, 'F-16C_50', 'Viper1')
    check('display: per aircraft', last()[1] == 'MFD_LCD_F16_RIGHT_SRC,MFD_LCD_F16_RIGHT')
    again:next_display('A-10C_2')
    again:tick(2, 'A-10C_2', 'Hog11')
    check('display: A-10 left half', last()[1] == 'ccMFCD_Bake_SRC' and last()[2] == 0 and last()[4] == 0.5)
    check('display: both aircraft kept', has(files.display, 'A-10C_2/1=left') and has(files.display, 'FA-18C_hornet/1=centre'))
    check('display: none to pick', new():next_display('UH-1H') == false)

    -- the pilot's own ingame_displays entry stands until they pick
    files.display = nil
    s = new({ ingame_displays = { ['F-16C_50'] = { targets = 'MY_TARGET' } } })
    s:tick(0, 'F-16C_50', 'Viper1')
    check('display: settings entry', last()[1] == 'MY_TARGET')

    -- seats
    files.display = nil
    s = new()
    s:tick(0, 'AH-64D_BLK_II', 'Ap1', 2)
    check('crew: CPG gets the TEDAC', has(last()[1], 'TEDAC'))
    local list = s:choices('AH-64D_BLK_II', 2)
    check('crew: own displays first', list[1].seat == 2 and list[#list].seat == 1 and s:choices('AH-64D_BLK_II', 1)[1].seat == 1)
    check('crew: pilot seat default as before', s:chosen('AH-64D_BLK_II', 1).id == 'tedac')
    s:next_display('AH-64D_BLK_II', 2)
    s:tick(2, 'AH-64D_BLK_II', 'Ap1', 2)
    check('crew: pick kept per seat', has(files.display, 'AH-64D_BLK_II/2=cpg_left') and has(last()[1], 'LEFT_CPG'))
    st = s:status(2, 'AH-64D_BLK_II', 'Ap1', 2)
    check('crew: status says the seat', st.seat == 'CPG')
    check('crew: second port', has(procs_[#procs_], ':17401') and has(st.url, ':17401'), st.url)
    local n = #procs_
    s:tick(3, 'AH-64D_BLK_II', 'Ap1', 1)
    check('crew: changing seat restarts', #procs_ == n + 1 and has(procs_[#procs_], ':17400'), procs_[#procs_])
    local x = s:detail({ unit = 'Ap1', callsign = 'Hammer', lat = 1, lon = 2, seat = 2, seat_name = 'CPG' })
    check('crew: own video entry', has(x, 'uid="DCS-Ap1.s2.TGP"') and has(x, 'alias="Hammer CPG TGP"'), x)

    s = new({ capture = 'ddagrab', mediamtx = { host = 'map.example.com', path = '{unit}' } })
    s:tick(0, 'A-10C_2', 'Hog11', 2)
    check('crew: {unit} differs by seat', has(procs_[#procs_], 'publish:Hog11_s2'), procs_[#procs_])
    -- 'Uzi-1-2' is a DCS unit of its own: the second seat of 'Uzi-1' is not it
    check('crew: second seat {unit} is no other unit', s:resolve('Uzi-1', 2).url ~= s:resolve('Uzi-1-2', 1).url,
        s:resolve('Uzi-1', 2).url)

    -- the pilot's own ingame_displays entry stands in either seat until they
    -- pick; false keeps screen capture
    files.display = nil
    local function starts(user, unit, seat)
        local n = #opened
        local x = new(user)
        x:tick(0, unit, 'U1', seat)
        return x, #opened > n and last()[1] or 'screen'
    end
    local x0, got = starts({ ingame_displays = { ['F-16C_50'] = false } }, 'F-16C_50')
    check('settings false: screen capture', got == 'screen' and has(procs_[#procs_], 'ddagrab'), got)
    x0:next_display('F-16C_50'); x0:tick(2, 'F-16C_50', 'U1')
    check('settings false: DISPLAY still picks', has(last()[1], 'MFD_LCD_F16_LEFT'), last()[1])
    files.display = nil
    local _, got2 = starts({ ingame_displays = { ['AH-64D_BLK_II'] = { targets = 'MY_CPG' } } }, 'AH-64D_BLK_II', 2)
    check('settings entry: second seat', got2 == 'MY_CPG', got2)
    local _, got3 = starts({ ingame_displays = { ['AH-64D_BLK_II'] = false } }, 'AH-64D_BLK_II', 2)
    check('settings false: second seat', got3 == 'screen', got3)

    -- screen capture: the picked display's viewport
    files.display = 'A-10C_2/1=left\n'
    s = new({ capture = 'ddagrab' })
    local both = s.dirs.read
    s.dirs.read = function(p) return files5[p] or both(p) end      -- a setup that exports LEFT_MFCD too
    st = s:status(0, 'A-10C_2', 'Hog11')
    check('display: screen capture looks for its viewport', st.region and st.region.name == 'LEFT_MFCD',
        st.region_why or st.region.name)

    -- DISPLAY pressed again and again: the stream changes once, after the last press
    files.display, alive = nil, true
    s = new()
    s:tick(0, 'AH-64D_BLK_II', 'Ap1', 2)
    local count, first = #procs_, s.id
    for i = 1, 4 do                         -- a press a second, through four displays
        s:next_display('AH-64D_BLK_II', 2)
        s:tick(i, 'AH-64D_BLK_II', 'Ap1', 2)
    end
    check('pressed again and again: the stream runs on', #procs_ == count and s.id == first, #procs_ - count)
    st = s:status(4, 'AH-64D_BLK_II', 'Ap1', 2)
    check('pressed again and again: the tab names the pick at once', st.display.label == 'PILOT RIGHT MPD', st.display.label)
    s:tick(4.4, 'AH-64D_BLK_II', 'Ap1', 2)
    check('pressed again and again: not before the presses stop', #procs_ == count, #procs_ - count)
    s:tick(4.6, 'AH-64D_BLK_II', 'Ap1', 2)
    check('pressed again and again: one restart, on the last pick', #procs_ == count + 1 and has(last()[1], 'RIGHT_PLT'),
        tostring(#procs_ - count) .. ' ' .. tostring(last()[1]))
    s:tick(8, 'AH-64D_BLK_II', 'Ap1', 2)
    check('pressed again and again: and no more', #procs_ == count + 1, #procs_ - count)

    -- pressed while the capture still waits for its first picture
    files.display, state = nil, 'wait'
    s = new()
    s:tick(0, 'FA-18C_hornet', 'Bug1')
    local tries, count2 = #opened, #procs_
    s:next_display('FA-18C_hornet')        -- the AMPCD
    state = 'ok'
    s:tick(1, 'FA-18C_hornet', 'Bug1')
    check('pressed while waiting: nothing starts at once', #procs_ == count2 and #opened == tries, #opened - tries)
    s:tick(1.6, 'FA-18C_hornet', 'Bug1')
    check('pressed while waiting: then the pick', #procs_ == count2 + 1 and has(last()[1], 'AMPCD'), last()[1])

    -- STOP STREAM takes the pending change with it: the next START is at once
    files.display = nil
    s = new()
    s:tick(0, 'FA-18C_hornet', 'Bug1')
    s:next_display('FA-18C_hornet')
    s:set_on(false); s:tick(0.1, 'FA-18C_hornet', 'Bug1')
    s:set_on(true); s:tick(0.2, 'FA-18C_hornet', 'Bug1')
    check('pressed, then STOP and START: on the pick at once', s:running() and has(last()[1], 'AMPCD'), last()[1])
    local count3 = #procs_
    s:tick(3, 'FA-18C_hornet', 'Bug1')
    check('pressed, then STOP and START: and no restart after', #procs_ == count3, #procs_ - count3)

    -- another jet in the meantime: restarted at once, on its own pick, and only once
    files.display = nil
    s = new()
    s:tick(0, 'FA-18C_hornet', 'Bug1')
    s:next_display('FA-18C_hornet')
    s:tick(0.1, 'FA-18C_hornet', 'Bug2')
    local count4 = #procs_
    check('pressed, then another unit: at once', s:running() and has(last()[1], 'AMPCD'), last()[1])
    s:tick(3, 'FA-18C_hornet', 'Bug2')
    check('pressed, then another unit: one restart only', #procs_ == count4, #procs_ - count4)
    alive = false

    local CO = require('armatak_cot_out')
    local pos = { unit = 'Ap1', callsign = 'Hammer', lat = 1, lon = 2, seat = 2, seat_name = 'CPG' }
    local xml = CO.ppli(pos, 0, {})
    check('crew: own contact', has(xml, 'uid="DCS-Ap1.s2"') and has(xml, 'callsign="Hammer CPG"'), xml)
    pos.seat = 1
    xml = CO.ppli(pos, 0, {})
    check('crew: first seat unchanged', has(xml, 'uid="DCS-Ap1"') and has(xml, 'callsign="Hammer"'), xml)
end

-- ---------------------------------------------------------------- what is streamed, what the tab says, DISPLAY
do
    local Ut = require('armatak_dl_ui')
    local procs_, opened, logs_, rt_state, pick = {}, {}, {}, 'ok', nil
    local N = {
        proc_start = function(cmd) procs_[#procs_ + 1] = cmd; return #procs_, 100 end,
        proc_alive = function() return true end, proc_stop = function() end, proc_quit = function() return false end,
        rt_open = function(names) opened[#opened + 1] = names; return true end,
        rt_status = function() return rt_state, 'because', 1024, 1024, 1 end, rt_close = function() end,
    }
    -- a monitor setup of its own; without one, the shortcut's (RIGHT_MFCD, TEDAC)
    local function setup(lua) return function(p) if p:find('MonitorSetup', 1, true) then return lua end return read(p) end end
    local BOTH = setup('LEFT_MFCD = { x = 100, y = 0, width = 400, height = 400 }\n'
        .. 'RIGHT_MFCD = { x = 1920 + 100, y = 40, width = 801, height = 800 }')
    local NEITHER = setup('CENTER = {}')
    local function new(user, reader)
        user.encoder, user.ffmpeg, user.autostart = 'libx264', 'ffmpeg', true
        local d = {}
        for k, v in pairs(dirs) do d[k] = v end
        d.read = reader or read
        d.display_file = 'display.txt'
        d.display_read = function() return pick end
        d.display_write = function(_, s) pick = s; return true end
        return TV.new(user, N, function(m) logs_[#logs_ + 1] = m end, d)
    end
    local function tab(s, unit, seat)
        local st = s:status(0, unit, 'U1', seat)
        return select(3, Ut.tgp_lines(st)), st
    end

    -- a pick the monitor setup does not export: the usual display is streamed
    -- instead, and the tab says so
    pick = 'FA-18C_hornet/1=left\n'
    local s = new({ capture = 'ddagrab' })
    s:tick(0, 'FA-18C_hornet', 'U1')
    check('not shown: the usual display is streamed', s:running() and not s.dead
        and has(procs_[#procs_], 'offset_x=100:offset_y=40:video_size=800x800'), s.last_why)
    local body = tab(s, 'FA-18C_hornet')
    check('not shown: the tab says so', has(body, 'Your monitor setup does not show the LEFT DDI, so the RIGHT DDI is streamed instead.'
        .. " To stream the LEFT DDI, capture inside DCS (capture = 'ingame')."), body)
    check('not shown: keep the page on the one streamed', has(body, 'page on the RIGHT DDI:'), body)
    check('not shown: logged', has(table.concat(logs_, '|'), 'does not export LEFT_MFCD'))
    check('not shown: the pick stays', pick == 'FA-18C_hornet/1=left\n', pick)
    -- a setup that exports it: captured, and nothing said
    s = new({ capture = 'ddagrab' }, BOTH)
    s:tick(0, 'FA-18C_hornet', 'U1')
    body = tab(s, 'FA-18C_hornet')
    check('shown: the pick is captured', has(procs_[#procs_], 'video_size=400x400') and not has(body, 'does not show'), body)
    -- capture inside DCS failing: the same on the screen
    rt_state = 'failed'
    s = new({ capture = 'ingame' })
    s:tick(0, 'FA-18C_hornet', 'U1')
    check('not shown, capture inside DCS failed: the usual display', s:running() and has(procs_[#procs_], 'video_size=800x800'), s.last_why)
    body = tab(s, 'FA-18C_hornet')
    check('not shown, capture inside DCS failed: the tab says so',
        has(body, 'does not show the LEFT DDI, so the RIGHT DDI is streamed instead. STOP STREAM, then START STREAM,'
            .. ' tries capture inside DCS again.'), body)
    -- a pick that is only slow to be drawn and is on no screen: the capture
    -- inside DCS waits for it instead of streaming another display
    rt_state = 'waiting'
    local before, opens = #procs_, #opened
    s = new({ capture = 'ingame' })
    s:tick(0, 'FA-18C_hornet', 'U1')
    s:tick(20, 'FA-18C_hornet', 'U1')
    check('pick not drawn yet: waits, no other display from the screen',
        not s:running() and #procs_ == before and not s.rt_why, procs_[#procs_])
    rt_state = 'ok'
    s:tick(25, 'FA-18C_hornet', 'U1')
    check('pick drawn: it is the one streamed', s:running() and (opened[#opened] or ''):find('LMDI', 1, true)
        and #opened == opens + 1, tostring(opened[#opened]) .. ' ' .. (#opened - opens))
    rt_state = 'ok'
    -- a screen-capture-only aircraft: capture inside DCS is no way there
    pick = 'OH58D/1=left\n'
    s = new({ capture = 'ingame' })
    s:tick(0, 'OH58D', 'U1')
    body = tab(s, 'OH58D')
    check('not shown, screen only', s:running() and has(body, 'does not show the LEFT MFD, so the RIGHT MFD is streamed instead.')
        and not has(body, 'inside DCS') and has(body, 'Keep the MMS page on the RIGHT MFD:'), body)
    -- nothing picked and the usual display on no screen: the one streamed is named
    pick = ''
    local ONLY_LEFT = setup('LEFT_MFCD = { x = 100, y = 0, width = 400, height = 400 }')
    local ONLY_RIGHT = setup('RIGHT_MFCD = { x = 100, y = 0, width = 400, height = 400 }')
    for _, c in ipairs({ { 'OH58D', 1, ONLY_LEFT, 'LEFT MFD' },
                         { 'AH-64D_BLK_II', 2, ONLY_RIGHT, 'CPG RIGHT MPD' },
                         { 'AH-64D_BLK_II', 1, ONLY_RIGHT, 'PILOT RIGHT MPD' } }) do
        s = new({ capture = 'ddagrab' }, c[3])
        s:tick(0, c[1], 'U1', c[2])
        local body2, st = tab(s, c[1], c[2])
        check('fallen through: names the ' .. c[4], s:running() and st.display.label == c[4]
            and has(body2, 'page on the ' .. c[4] .. ':'), tostring(st.display and st.display.label) .. '\n' .. body2)
    end
    -- a pick on the same screen area as another display (the shortcut's TEDAC
    -- and right MFCD share one): the tab says DCS draws only one of them there
    local SAME = setup('TEDAC = { x = 100, y = 0, width = 600, height = 600 }\n'
        .. 'RIGHT_MFCD = { x = 100, y = 0, width = 600, height = 600 }')
    local function apache(chosen, reader)
        pick = chosen
        local x = new({ capture = 'ddagrab' }, reader)
        x:tick(0, 'AH-64D_BLK_II', 'U1', 2)
        return tab(x, 'AH-64D_BLK_II', 2)
    end
    local shared = apache('AH-64D_BLK_II/2=cpg_right\n', SAME)
    check('shared area: said', has(shared, 'Your monitor setup shows the CPG TEDAC in the same place, so ATAK sees'
        .. ' whichever of the two DCS draws there.'), shared)
    shared = apache('', SAME)
    check('shared area: nothing picked, nothing said', not has(shared, 'in the same place'), shared)
    shared = apache('AH-64D_BLK_II/2=cpg_right\n')
    check('own areas: nothing said', not has(shared, 'in the same place'), shared)
    -- neither the pick nor the usual one: off, with the reason
    pick = 'A-10C_2/1=left\n'
    s = new({ capture = 'ddagrab' }, NEITHER)
    s:tick(0, 'A-10C_2', 'U1')
    body = tab(s, 'A-10C_2')
    check('neither shown: off', not s:running() and s.dead and has(s.last_why, 'does not export RIGHT_MFCD')
        and not has(body, 'streamed instead'), s.last_why)

    -- nothing picked and the settings say what is streamed: not the usual name
    pick = nil
    s = new({ capture = 'ddagrab', viewport = 'LEFT_MFCD' }, BOTH)
    body = tab(s, 'A-10C_2')
    check('own viewport: from your settings', has(body, 'page on the display from your settings:') and not has(body, 'RIGHT MFCD:'), body)
    s = new({ capture = 'ingame', ingame_displays = { ['FA-18C_hornet'] = { targets = 'MINE' } } })
    body = tab(s, 'FA-18C_hornet')
    check('own ingame display: from your settings', has(body, 'page on the display from your settings:') and not has(body, 'RIGHT DDI:'), body)
    s = new({ capture = 'ingame', viewport = 'LEFT_MFCD' })
    body = tab(s, 'FA-18C_hornet')
    check('a viewport while captured inside DCS changes nothing', has(body, 'page on the RIGHT DDI:'), body)
    s = new({ capture = 'ddagrab', viewport = 'RIGHT_MFCD' })
    body = tab(s, 'A-10C_2')
    check('a viewport that is the usual one: its name', has(body, 'page on the RIGHT MFCD:'), body)

    -- a fixed area and screen capture: DISPLAY cannot change the picture
    local FIXED = { x = 0, y = 0, w = 600, h = 600 }
    for what, user in pairs({ region = { region = FIXED }, aircraft = { aircraft = { ['A-10C_2'] = FIXED } } }) do
        user.capture, user.monitor = 'ddagrab', 0
        pick = nil
        s = new(user)
        s:tick(0, 'A-10C_2', 'U1')
        local n = #procs_
        local done = s:next_display('A-10C_2')
        check(what .. ' fixed: DISPLAY does not restart or save', done == false and s:running() and #procs_ == n and pick == nil, pick)
        body = tab(s, 'A-10C_2')
        check(what .. ' fixed: the tab says so', has(body, 'page inside the fixed capture area in your settings:')
            and has(body, 'DISPLAY cannot change it') and not has(body, 'RIGHT MFCD'), body)
    end
    -- inside DCS the displays can still be picked, but not a screen-only one
    pick = nil
    s = new({ capture = 'ingame', region = FIXED, monitor = 0 })
    s:tick(0, 'A-10C_2', 'U1')
    check('fixed area, capture inside DCS: DISPLAY picks', s:next_display('A-10C_2') == true and pick == 'A-10C_2/1=left\n', pick)
    check('fixed area, screen-only aircraft: DISPLAY cannot', s:next_display('OH58D') == false)

    -- the window: the button is off when it can change nothing
    local function widget(text)
        local w = { text = text, enabled = true }
        return setmetatable(w, { __index = function(_, k)
            if k == 'setText' then return function(x, v) x.text = v end end
            if k == 'getText' then return function(x) return x.text or '' end end
            if k == 'setEnabled' then return function(x, v) x.enabled = v end end
            return function() end
        end })
    end
    for _, k in ipairs({ 'Window', 'Panel', 'Static', 'EditBox', 'Button' }) do
        package.preload[k] = function() return { new = widget } end
    end
    package.preload.Skin = function() return setmetatable({}, { __index = function() return function() return {} end end }) end
    local ui = Ut.create({ on_hide = function() end }, {})
    local function button(user, reader)
        ui.set_tgp(new(user, reader):status(0, 'A-10C_2', 'U1'))
        return ui.tgpDisplay
    end
    pick = nil
    local b = button({ capture = 'ddagrab', region = FIXED, monitor = 0 })
    check('window: DISPLAY off for a fixed area', b.enabled == false and b.text == 'DISPLAY: fixed area (settings)', b.text)
    b = button({ capture = 'ddagrab' })
    check('window: DISPLAY on otherwise', b.enabled == true and b.text == 'DISPLAY: RIGHT MFCD   - press to change', b.text)
    b = button({ capture = 'ddagrab', viewport = 'LEFT_MFCD' }, BOTH)
    check('window: your settings', b.enabled == true and has(b.text, 'DISPLAY: your settings'), b.text)
    -- false keeps the screen: the usual display on it, but a step of its own in the cycle
    b = button({ capture = 'ingame', ingame_displays = { ['A-10C_2'] = false } })
    check('window: the settings step of a false entry', has(b.text, 'DISPLAY: your settings'), b.text)
    check('settings false: the display is still named',
        has(ui.tgpBox.text, 'page on the RIGHT MFCD:'), ui.tgpBox.text)
    -- an entry of the pilot's own for an aircraft with no display to copy
    pick = nil
    s = new({ capture = 'ingame', ingame_displays = { OH58D = { targets = 'MY_MMS' } } })
    local steps = {}
    for i = 1, 3 do s:next_display('OH58D'); steps[i] = (pick or ''):match('OH58D/1=(%a+)') or '-' end
    check('cycle: OH58D entry: right, left, the settings', table.concat(steps, ' ') == 'right left -', table.concat(steps, ' '))

    -- back to the usual display: nothing saved, so the settings stay in charge
    pick = nil
    s = new({ capture = 'ingame' })
    s:next_display('FA-18C_hornet'); s:next_display('FA-18C_hornet')
    check('cycle: another display is saved', pick == 'FA-18C_hornet/1=left\n', pick)
    s:next_display('FA-18C_hornet')
    local c, picked = s:chosen('FA-18C_hornet')
    check('cycle: the usual display removes the saved pick', c.id == 'right' and picked == false and not has(pick, 'FA-18C'), pick)

    -- the pilot's own settings are a step of their own
    pick = nil
    s = new({ capture = 'ingame', ingame_displays = { ['F-16C_50'] = { targets = 'MY_TARGET' } } })
    s:tick(0, 'F-16C_50', 'U1')
    local _, st = tab(s, 'F-16C_50')
    check('cycle: starts on the settings', opened[#opened] == 'MY_TARGET' and st.display.count == 3, opened[#opened])
    local seen = {}
    for i = 1, 3 do
        s:next_display('F-16C_50'); s:tick(i * 2, 'F-16C_50', 'U1')
        seen[i] = opened[#opened]
    end
    check('cycle: left, right, then the settings again', has(seen[1], 'F16_LEFT') and has(seen[2], 'F16_RIGHT') and seen[3] == 'MY_TARGET',
        table.concat(seen, ' '))
    check('cycle: the settings step saves no pick', not has(pick, 'F-16C'), pick)

    pick = nil
    s = new({ capture = 'ddagrab', viewport = 'LEFT_MFCD' }, BOTH)
    local looked = {}
    for i = 1, 4 do
        local x = s:status(i * 20, 'A-10C_2', 'U1')
        looked[i] = tostring(x.region and x.region.name) .. (x.display.own and '*' or '')
        s:next_display('A-10C_2')
    end
    check('cycle: screen capture: the settings, left, right, the settings',
        table.concat(looked, ' ') == 'LEFT_MFCD* LEFT_MFCD RIGHT_MFCD LEFT_MFCD*', table.concat(looked, ' '))
end

-- ---------------------------------------------------------------- the pod's zoom on a picked display
do
    -- pod pages as list_indication gives them
    local function page(...)
        local t = {}
        for _, e in ipairs({ ... }) do t[#t + 1] = '-----------------------------------------\n' .. e[1] .. '\n' .. e[2] .. '\n' end
        return table.concat(t)
    end
    local viper = page({ 'TGP_ZoomLevel', '1Z' }, { 'a', 'WHOT' }, { 'b', 'WIDE' })        -- 2 degrees
    local hornet = page({ 'MPD_FLIR_ZoomValue', 'Z0' }, { 'a', 'FLIR' }, { 'b', 'WIDE' })  -- 4.4 degrees

    local pages, asked, files, now = {}, {}, {}, 0
    local apache = { forgot = 0, fov = function() return 34, 29 end, forget = function(a) a.forgot = a.forgot + 1 end }
    local s = TV.new({}, {}, function() end, {
        apache = apache, display_file = 'display.txt',
        display_read = function() return files.display end,
        display_write = function(_, text) files.display = text; return true end,
        indication = function(id)
            asked[#asked + 1] = id
            if pages[id] == 'error' then error('no such device') end
            return pages[id]
        end })
    -- a second later: -> the angle, and the ids read for it
    local function look(unit, seat)
        now = now + 1
        s:tick(now, unit or 'F-16C_50', 'U1', seat)
        asked = {}
        local h = s:live_fov()
        return h, table.concat(asked, ' ')
    end
    -- n of those, as 'id' or 'id:angle'
    local function looks(n, unit, seat)
        local t = {}
        for i = 1, n do
            local h, ids = look(unit, seat)
            t[i] = ids .. (h and (':' .. h) or '')
        end
        return table.concat(t, ' ')
    end
    local function same(name, got, want) check('zoom: ' .. name, got == want, got) end
    local HORNET = 'FA-18C_hornet'

    pages = { [2] = viper }
    same('usual display: only its own id', looks(3), '5 5 5')
    pages[5] = viper
    same('usual display: its angle', looks(2), '5:2 5:2')

    s:next_display('F-16C_50')     -- the left MFD
    pages = { [2] = viper }
    same('picked display: one id a read, the usual one first, kept once it answers', looks(6), '5 0 1 2:2 2:2 2:2')
    pages = { [7] = viper }
    same('an id that stops answering: look again, the usual one first', looks(9), '2 5 0 1 2 3 4 6 7:2')
    pages = {}
    same('nowhere: every id from 0 to 12 once, then again', looks(15), '7 5 0 1 2 3 4 6 7 8 9 10 11 12 5')
    asked = {}
    for _, dt in ipairs({ 0.1, 0.4 }) do s:tick(now + dt, 'F-16C_50', 'U1'); s:live_fov() end
    check('zoom: still one read an interval while it looks', #asked == 0, table.concat(asked, ' '))
    pages = { [5] = viper }
    same('the pod page on the usual id is found there too', looks(15), '0 1 2 3 4 6 7 8 9 10 11 12 5:2 5:2 5:2')
    pages = { [0] = 'error', [1] = viper }
    same('an id that cannot be read does not end the search', looks(4), '5 5 0 1:2')

    pages = { [1] = viper }
    same('kept while it answers', looks(2), '1:2 1:2')
    same('another aircraft: its usual id', looks(2, HORNET), '3 3')
    same('aircraft changed: the search starts over', looks(3), '5 0 1:2')
    same('another seat: nothing picked there', looks(2, 'F-16C_50', 2), '5 5')
    same('seat changed: the search starts over', looks(3), '5 0 1:2')

    pages = { [1] = hornet }
    s:next_display(HORNET)         -- the AMPCD
    same('Hornet AMPCD', looks(4, HORNET), '3 0 1:4.4 1:4.4')
    s:next_display(HORNET)         -- the left DDI
    same('another display: the search starts over', looks(4, HORNET), '3 0 1:4.4 1:4.4')
    s:next_display(HORNET)         -- the right DDI, picked
    same('back on the usual display: its own id only', looks(3, HORNET), '3 3 3')

    same('Apache: as before, no page is read', looks(2, 'AH-64D_BLK_II'), ':34 :34')
    local forgot = apache.forgot
    s:next_display('AH-64D_BLK_II')
    same('Apache: another display, as before', looks(2, 'AH-64D_BLK_II'), ':34 :34')
    check('zoom: Apache: the view is not forgotten with the display', apache.forgot == forgot, apache.forgot)
    same('OH-58D: nothing to read', looks(2, 'OH58D'), ' ')
end

-- ---------------------------------------------------------------- ffmpeg that does not start
do
    local installed, started, logs, reason = false, {}, {}, 'CreateProcess failed (2)'
    local N = {
        rt_open = function() return true end,
        rt_status = function() return 'ok', 'x', 1024, 1024, 1 end,
        rt_close = function() end,
        proc_start = function(cmd)
            if installed then started[#started + 1] = cmd; return #started, 100 end
            return nil, reason
        end,
        proc_alive = function() return true end, proc_stop = function() end, proc_quit = function() return false end,
    }
    local function new(user, fs)
        user.capture, user.encoder, user.autostart = 'ingame', 'libx264', true
        local d = { writedir = 'W\\', installdir = 'I\\', read = function() return nil end, fs = fs }
        return TV.new(user, N, function(m) logs[#logs + 1] = m end, d)
    end
    local s = new({}, { exists = function(p) return installed and p == 'C:\\ffmpeg\\bin\\ffmpeg.exe' end })
    s:tick(0, 'A-10C_2')
    local st = s:status(0, 'A-10C_2')
    check('no ffmpeg: said as that', s.dead and has(st.why, 'ffmpeg did not start') and has(st.why, 'not installed')
        and has(st.why, 'winget install'), st.why)
    check('no ffmpeg: the capture is not blamed', st.ingame_why == nil and s.rt_why == nil, st.ingame_why)
    installed = true
    s:set_on(false); s:set_on(true)
    s:tick(1, 'A-10C_2')
    check('installed since: STOP and START find it', #started == 1 and has(started[1], 'C:\\ffmpeg\\bin\\ffmpeg.exe')
        and has(started[1], 'pipe:0'), started[1])
    s:stop('test')
    -- a configured ffmpeg that is wrong is named
    installed = false
    s = new({ ffmpeg = 'D:\\x\\ffmpeg.exe' })
    s:tick(0, 'A-10C_2')
    st = s:status(0, 'A-10C_2')
    check('a wrong configured ffmpeg is named', s.dead and has(st.why, 'tgp_video.ffmpeg = D:\\x\\ffmpeg.exe'), st.why)
    -- another failure keeps the system's number
    reason = 'CreateProcess failed (5)'
    s = new({})
    s:tick(0, 'A-10C_2')
    st = s:status(0, 'A-10C_2')
    check('other start errors keep the number', s.dead and has(st.why, 'failed (5)') and not has(st.why, 'not installed'), st.why)
    -- a capture that stopped between the two calls still goes to the screen
    reason = 'no picture from the in-game capture'
    s = new({ ffmpeg = 'ffmpeg' })
    s:tick(0, 'A-10C_2')
    check('a lost picture is still the capture\'s', not s.dead and s.rt_why == reason, s.rt_why)
end

-- ---------------------------------------------------------------- the command line ffmpeg gets
do
    -- the arguments as CommandLineToArgvW hands them over
    local function argv(cmd)
        local out, cur, quoted, some, i = {}, {}, false, false, 1
        local function flush() if some then out[#out + 1] = table.concat(cur) end cur, some = {}, false end
        while i <= #cmd do
            local c = cmd:sub(i, i)
            if c == '\\' then
                local n = #cmd:match('^\\+', i)
                if cmd:sub(i + n, i + n) == '"' then
                    cur[#cur + 1] = string.rep('\\', math.floor(n / 2))
                    if n % 2 == 1 then cur[#cur + 1] = '"' else quoted = not quoted end
                    i = i + n + 1
                else
                    cur[#cur + 1] = string.rep('\\', n); i = i + n
                end
                some = true
            elseif c == '"' then quoted, some, i = not quoted, true, i + 1
            elseif (c == ' ' or c == '\t') and not quoted then flush(); i = i + 1
            else cur[#cur + 1] = c; some = true; i = i + 1 end
        end
        flush()
        return out
    end
    local function args_for(pass)
        local o = TV.resolve(TV.options({ ffmpeg = 'C:\\Program Files\\ffmpeg\\ffmpeg.exe',
            mediamtx = { host = 'm.example.com', path = 'p', publish_user = 'u', publish_pass = pass } }), {})
        o.region = { x = 0, y = 0, w = 600, h = 600 }
        return argv(TV.command(o, 'A-10C_2', 'libx264', dirs)), o.url
    end
    local plain = args_for('abc')
    for _, pass in ipairs({ 'a b', 'a"b', 'a\\"b', 'a\\\\"b c', 'a\\' }) do
        local a, url = args_for(pass)
        check('one argument whatever it holds: ' .. pass, a[1] == 'C:\\Program Files\\ffmpeg\\ffmpeg.exe' and #a == #plain
            and a[#a] == url, a[#a])
    end
end

print(string.format('tgp_video: %d passed, %d failed', passed, failed))
if failed > 0 then os.exit(1) end
