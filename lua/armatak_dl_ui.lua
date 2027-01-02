-- armatak_dl_ui.lua
-- The composer window (dxgui), built in code from DCS's own widgets and skins.
-- It only collects input and shows status; armatak_dl_composer_hook.lua does
-- the work through the handlers passed to create().
--
-- handlers: on_send(form), on_map_centre(), on_refresh(), on_hide(),
-- on_tgp_toggle() (TGP tab: start / stop the pod video), on_tgp_klv() (TGP
-- tab: KLV marker on / off), on_tgp_display() (TGP tab: the next display to
-- stream), on_tab(name),
-- on_tgp_address(text, viewer_login) -> ok, note and on_tgp_address_clear()
-- -> ok, note (TGP tab: the pilot's own stream address),
-- on_manual() -> pages, chapters | nil, why (armatak_manual), on_manual_pdf(),
-- on_report_bug(), on_updates() -> text for the HELP tab
--
-- welcome(hotkey) is the small "ready" message of a pilot's first flight.
local M = {}

local W, H = 560, 790
local TAB_H = 30        -- the DATALINK / TGP VIDEO / MANUAL / HELP tab row above the panels
local LABEL_W = 92

M.TGP_TYPES = 'A-10C II, A-10C, F/A-18C, F-16C, AH-64D, OH-58D, F-15E, AV-8B'
local TYPE_NAMES = { ['A-10C_2'] = 'A-10C II', ['A-10C'] = 'A-10C', ['FA-18C_hornet'] = 'F/A-18C',
                     ['F-16C_50'] = 'F-16C', ['AH-64D_BLK_II'] = 'AH-64D', OH58D = 'OH-58D',
                     ['Ka-50'] = 'Ka-50', ['Ka-50_3'] = 'Ka-50 III', ['F-15ESE'] = 'F-15E', AV8BNA = 'AV-8B' }

-- A note the window shows as plain text. A Static shows one line and cuts off
-- what does not fit, so a long note goes over two lines. Seen in DCS: 45
-- characters of an answer filled a label 268 pixels wide, so a line across the
-- window (544) holds about 90 of them; 78 leaves room.
-- -> the first line, and the rest for the second line
local NOTE_CHARS = 78
function M.note_lines(text)
    local first, rest
    for word in tostring(text or ''):gmatch('%S+') do
        if rest then rest = rest .. ' ' .. word
        elseif not first then first = word
        elseif #first + 1 + #word <= NOTE_CHARS then first = first .. ' ' .. word
        else rest = word end
    end
    return first or '', rest or ''
end

-- What the TGP tab shows for a gateway status (armatak_tgp_video S:status,
-- or { enabled = false, why = ... }). -> button text, state text, body text
function M.tgp_lines(st)
    if type(st) ~= 'table' or st.enabled == false then
        local why = type(st) == 'table' and st.why or 'DCS Data Gateway is not running in this DCS'
        return 'START STREAM', 'UNAVAILABLE', 'TGP video is not available: ' .. tostring(why or 'unknown') .. '.'
    end
    local L = {}
    local function add(s) L[#L + 1] = s end
    local state
    -- a try after a stream that stopped at once is not "streaming" until it has lasted (st.retrying)
    local up = st.streaming and not st.retrying
    if up then
        local t = math.floor(st.seconds or 0)
        state = string.format('STREAMING %d:%02d', math.floor(t / 60), t % 60)
    elseif st.on and st.dead then state = 'FAILED'
    elseif st.on and st.retrying then state = 'TRYING AGAIN'
    elseif st.on and st.supported and type(st.lease) == 'table' and st.lease.state ~= 'ready' then
        state = (st.lease.state == 'failed' or st.lease.state == 'off') and 'NO VIDEO LEASE' or 'GETTING LEASE'
    elseif st.on and not st.supported then state = 'ON - WAITING'
    elseif st.on then state = 'STARTING'
    else state = 'OFF' end

    if st.settings_error then
        add('Settings file Config\\ArmaTAK-SADL.lua has a mistake (' .. tostring(st.settings_error)
            .. '), so none of it is used. Fix it and restart DCS.')
    end
    if not st.aircraft then
        add('Aircraft: none yet. Take a slot in an ' .. M.TGP_TYPES .. '.')
    elseif st.supported then
        add('Aircraft: ' .. (TYPE_NAMES[st.aircraft] or st.aircraft))
    elseif st.needs_ingame then
        add('Aircraft: ' .. (TYPE_NAMES[st.aircraft] or st.aircraft) .. ' streams only with the capture inside DCS'
            .. ' (tgp_video = { capture = \'ingame\' }).')
    else
        add('Aircraft: ' .. tostring(st.aircraft) .. ' has no TGP stream (only ' .. M.TGP_TYPES .. ').')
    end
    if up then
        add('ATAK: tap your jet and pick its video, or open the Video tool: "' .. tostring(st.url_shown or st.url or '?') .. '"')
        add('Encoder: ' .. tostring(st.encoder))
    elseif st.url then
        add('ATAK will watch: ' .. (st.url_shown or st.url))
    end
    if type(st.address) == 'table' then
        if st.address.from == 'window' then
            add('Stream address: your own, saved in this window'
                .. (st.address.publish_login and ', with a login' or '')
                .. (st.address.viewer_login and ', with a viewer login' or '') .. '. CLEAR removes it.')
        else
            add('Stream address: your own, from Config\\ArmaTAK-SADL.lua. One saved here is used instead.')
        end
    end
    if type(st.klv) == 'table' and st.klv.on then
        if st.klv.why then add('KLV marker: on, but not sent: ' .. tostring(st.klv.why) .. '.')
        else add('KLV marker: on. The pod\'s look point goes with the video, for a marker in ATAK'
            .. ' (a video lease may not show it).') end
    end
    if st.on and (st.dead or st.retrying) and st.why then add('Problem: ' .. tostring(st.why)) end
    if type(st.lease) == 'table' then
        local l = st.lease
        if l.state == 'ready' then
            add('CloudTAK lease: ' .. (l.name and ('"' .. tostring(l.name) .. '", ') or '')
                .. (l.hours_left and string.format('%.1f h left', l.hours_left) or 'no expiry')
                .. ' on ' .. tostring(l.host) .. (l.via == 'hub' and ' (from the server hub).' or '.'))
        elseif l.state == 'busy' then
            add('CloudTAK lease: ' .. tostring(l.why or 'asking') .. (l.via == 'hub' and '' or (' (' .. tostring(l.host) .. ')')) .. '...')
        elseif l.state == 'failed' then
            add('CloudTAK lease problem: ' .. tostring(l.why) .. '. Trying again shortly.')
        elseif l.state == 'off' then
            add('CloudTAK lease problem: ' .. tostring(l.why) .. '.')
        else
            add('CloudTAK lease: ' .. (l.why and (tostring(l.why) .. '; ') or '') .. 'asked for from ' .. tostring(l.host) .. ' when you press START STREAM.')
        end
    end
    if st.ingame and st.ingame_wait then
        add('MFCD: waiting for the display picture inside DCS (' .. tostring(st.ingame_wait) .. '). Put the pod page on the display named below.')
    elseif st.ingame then
        add('MFCD: copied inside DCS (experimental). No hidden screen or monitor setup needed.')
    elseif st.ingame_why then
        add('Capture inside DCS is not working (' .. tostring(st.ingame_why) .. ')' .. (st.region and ', so the screen is captured.' or '.'))
    end
    local d = type(st.display) == 'table' and st.display or nil
    if d and d.not_shown then
        add('Your monitor setup does not show the ' .. d.not_shown .. ', so the ' .. d.streamed .. ' is streamed instead'
            .. (not d.in_dcs and '.'
                or st.ingame_why and '. STOP STREAM, then START STREAM, tries capture inside DCS again.'
                or ('. To stream the ' .. d.not_shown .. ', capture inside DCS (capture = \'ingame\').')))
    elseif d and d.shared then
        add('Your monitor setup shows the ' .. d.shared .. ' in the same place, so ATAK sees whichever of the two DCS'
            .. ' draws there.')
    end
    if st.region then
        local where = st.output and (st.output.name or ('screen ' .. tostring(st.output.idx))) or '?'
        if st.hidden == true then
            add(string.format('MFCD: %s %dx%d on %s, a hidden screen (good).', tostring(st.region.name or 'region'),
                st.region.w, st.region.h, tostring(where)))
        elseif st.hidden == false then
            add(string.format('MFCD: %s %dx%d is on your main screen, so you will see it. To hide it,'
                .. ' start DCS with the "DCS - TGP stream" desktop shortcut.', tostring(st.region.name or 'region'),
                st.region.w, st.region.h))
        end
    elseif st.region_why then
        add('MFCD: not set up (' .. tostring(st.region_why) .. '). Quit DCS and start it with the'
            .. ' "DCS - TGP stream" desktop shortcut (it sets the screens up and puts them back afterwards).')
    end
    if st.ffmpeg then
        local f = 'ffmpeg: ' .. tostring(st.ffmpeg) .. (st.ffmpeg_where and (' (' .. st.ffmpeg_where .. ')') or '')
        if st.ffmpeg_where == 'PATH' then f = f .. '. Not in the usual places: if the stream does not start, install ffmpeg (winget install Gyan.FFmpeg)' end
        add(f)
    end
    add('')
    if st.aircraft == 'Ka-50' or st.aircraft == 'Ka-50_3' then
        add('Ka-50: ATAK sees the Shkval picture. Not tested yet in this aircraft.')
    elseif st.aircraft == 'F-15ESE' or st.aircraft == 'AV8BNA' then
        add('ATAK sees the targeting pod\'s own picture, without the display\'s symbols.')
    elseif d then
        local where, what = 'on the ' .. (d.streamed or d.label), 'display'
        if d.fixed then where, what = 'inside the fixed capture area in your settings', 'area'
        elseif d.own then where = 'on the display from your settings' end
        add('Keep the ' .. (st.aircraft == 'OH58D' and 'MMS' or 'TGP') .. ' page ' .. where .. ': that ' .. what
            .. ' is what ATAK sees.'
            .. (d.locked and ' DISPLAY cannot change it.'
                or (d.count or 1) <= 1 and ''
                or d.fixed and ' The DISPLAY button tries another display inside DCS.'
                or ' The DISPLAY button picks another; the choice is kept for this aircraft and seat.'))
    else
        add('Keep the TGP page on the right MFCD / DDI / MFD (AH-64D: the CPG TEDAC; OH-58D: the MMS on the right MFD): that display is what ATAK sees.')
    end
    return st.on and 'STOP STREAM' or 'START STREAM', state, table.concat(L, '\n')
end

-- What the HELP tab shows for status.json (Gateway-Lib.ps1, Update-Status), or
-- nil before there is one. -> body text, tab text
function M.help_lines(st)
    local L, note = {}, false
    if type(st) ~= 'table' then
        L[1] = 'Update check: no news yet.'
    else
        L[1] = 'Installed: gateway ' .. tostring(st.current or '?')
        if st.crash == true then
            L[#L + 1] = 'DCS crashed last time, and the gateway was involved. REPORT A BUG adds the crash details for you.'
            note = true
        end
        if st.omm == true then
            L[#L + 1] = 'Open Mod Manager installed this gateway. Get new versions there, with DCS closed.'
        elseif type(st.latest) == 'string' and st.latest ~= '' then
            note = true
            if st.signed == true then
                L[#L + 1] = 'New version: ' .. st.latest .. '. UPDATES installs it after you close DCS.'
            else
                L[#L + 1] = 'Version ' .. st.latest .. ' is listed but not signed. Do not install it.'
            end
        elseif st.auto == false then L[#L + 1] = 'The daily update check is off.'
        elseif (tonumber(st.checked) or 0) > 0 then L[#L + 1] = 'No newer version found.' end
    end
    L[#L + 1] = ''
    L[#L + 1] = 'Both buttons open a window outside DCS. A bug report is saved on your PC and is sent only if you'
        .. ' submit it yourself.'
    -- the Start menu entry is made by install.ps1, which OMM does not run
    if type(st) ~= 'table' or st.omm ~= true then
        L[#L] = L[#L] .. ' The same window is in the Windows Start menu: DCS Data Gateway help.'
    end
    return table.concat(L, '\n'), note and 'HELP (!)' or 'HELP'
end

-- The first flight's message: whether to show it now. s: { enabled, shown
-- (before, in this or an earlier DCS session), gateway (its hook loaded),
-- in_aircraft, window_open (the pilot has found the window) }.
function M.welcome_due(s)
    return s.enabled ~= false and not s.shown and s.gateway and s.in_aircraft and not s.window_open and true or false
end

function M.welcome_lines(hotkey)
    return 'DCS Data Gateway is ready', 'Press ' .. tostring(hotkey) .. ' to open it'
end

local function req(name) return require(name) end

-- A small note at the top centre. It takes no mouse (no cursor) and no
-- keyboard (no hotkeys, no edit boxes). -> { window, lines, shown, hide() }
function M.welcome(hotkey, title, ready)
    local Window, Panel, Static, Skin = req('Window'), req('Panel'), req('Static'), req('Skin')
    local WW, WH = 360, 52
    local ok, screen = pcall(function() return (req('dxgui').GetWindowSize()) end)
    if not ok or type(screen) ~= 'number' or screen < WW then screen = 1920 end
    local win = Window.new(math.floor((screen - WW) / 2), 40, WW, WH + TAB_H, title or 'DCS DATA GATEWAY')
    win:setSkin(Skin.windowSkin())
    win:setDraggable(false)
    win:setResizable(false)
    win:setHasCursor(false)
    local panel = Panel.new()
    panel:setSkin(Skin.panelSkin())
    panel:setBounds(0, 0, WW, WH)
    win:insertWidget(panel)
    local note = { window = win, lines = { M.welcome_lines(hotkey) }, shown = true }
    if ready then note.lines[1] = ready end
    for i, text in ipairs(note.lines) do
        local s = Static.new(text)
        s:setSkin(Skin.staticSkin())
        s:setBounds(12, 4 + (i - 1) * 22, WW - 24, 22)
        panel:insertWidget(s)
    end
    -- collapsed the way the composer window is, then hidden
    function note.hide()
        if not note.shown then return end
        note.shown = false
        panel:setVisible(false)
        win:setSkin(Skin.windowSkinChatMin())
        win:setSize(0, 0)
        win:setVisible(false)
    end
    function win:onClose() note.hide() end
    win:setVisible(true)
    return note
end

-- Widget classes and skins are looked up at create() time, so tests can
-- substitute mocks through package.preload.
function M.create(handlers, opts)
    opts = opts or {}
    local Window, Panel, Static, EditBox, Button = req('Window'), req('Panel'), req('Static'), req('EditBox'), req('Button')
    local Skin = req('Skin')
    local skins = {
        window = Skin.windowSkin(), hidden = Skin.windowSkinChatMin(), panel = Skin.panelSkin(),
        static = Skin.staticSkin(), edit = Skin.editBoxSkin_ME(), button = Skin.buttonSkinAwacs(),
    }

    local ui = { kind = 'nine_line', mark = 2, format = 'J3.5', recipients = {}, rcpt = 1, hidden = true, tab = 'datalink' }
    local x0, y0 = opts.x or 120, opts.y or 120
    -- video_only: DCS Video Downlink, the edition with the TGP VIDEO tab alone
    local video = opts.video_only == true
    local win = Window.new(x0, y0, W, H + TAB_H, video and 'DCS VIDEO DOWNLINK' or 'DCS DATA GATEWAY')
    win:setSkin(skins.window)
    win:setDraggable(true)
    win:setResizable(false)
    -- The title-bar close button collapses the window instead of destroying it.
    function win:onClose() handlers.on_hide() end
    ui.window = win

    -- tab row
    local tabs = Panel.new()
    tabs:setSkin(skins.panel)
    tabs:setBounds(0, 0, W, TAB_H)
    win:insertWidget(tabs)
    ui.tabs = tabs

    local panel = Panel.new()
    panel:setSkin(skins.panel)
    panel:setBounds(0, TAB_H, W, H - 30)
    win:insertWidget(panel)
    ui.panel = panel

    local tgpPanel = Panel.new()
    tgpPanel:setSkin(skins.panel)
    tgpPanel:setBounds(0, TAB_H, W, H - 30)
    win:insertWidget(tgpPanel)
    ui.tgpPanel = tgpPanel

    local manPanel = Panel.new()
    manPanel:setSkin(skins.panel)
    manPanel:setBounds(0, TAB_H, W, H - 30)
    win:insertWidget(manPanel)
    ui.manPanel = manPanel

    local helpPanel = Panel.new()
    helpPanel:setSkin(skins.panel)
    helpPanel:setBounds(0, TAB_H, W, H - 30)
    win:insertWidget(helpPanel)
    ui.helpPanel = helpPanel

    local edits = {}
    local function static(text, x, y, w, h, parent)
        local s = Static.new(text)
        s:setSkin(skins.static)
        s:setBounds(x, y, w, h or 22)
        ;(parent or panel):insertWidget(s)
        return s
    end
    local function edit(name, x, y, w, h, multiline)
        local e = EditBox.new('')
        e:setSkin(skins.edit)
        e:setBounds(x, y, w, h or 22)
        if multiline then e:setMultiline(true) end
        panel:insertWidget(e)
        e:addFocusCallback(function()
            if handlers.on_focus then handlers.on_focus(e:getFocused()) end
        end)
        edits[name] = e
        return e
    end
    local function button(text, x, y, w, h, fn, parent)
        local b = Button.new(text)
        b:setSkin(skins.button)
        b:setBounds(x, y, w, h or 24)
        ;(parent or panel):insertWidget(b)
        b:addChangeCallback(function()
            local ok, err = pcall(fn)
            if not ok then ui.status('UI error: ' .. tostring(err)) end
        end)
        return b
    end
    local function field(label, name, x, y, w)
        static(label, x, y, LABEL_W)
        return edit(name, x + LABEL_W, y, w)
    end

    ui.tabDatalink = button('DATALINK', 8, 3, 130, 24, function() ui.set_tab('datalink') end, tabs)
    ui.tabTgp = button('TGP VIDEO', 142, 3, 130, 24, function() ui.set_tab('tgp') end, tabs)
    ui.tabManual = button('MANUAL', 276, 3, 130, 24, function() ui.set_tab('manual') end, tabs)
    ui.tabHelp = button('HELP', 410, 3, 130, 24, function() ui.set_tab('help') end, tabs)
    ui.helpLabel = 'HELP'
    if video then
        for _, b in ipairs({ ui.tabDatalink, ui.tabManual, ui.tabHelp }) do b:setVisible(false) end
    end

    -- TGP VIDEO tab: the pilot starts / stops the pod video to ATAK
    static('TARGETING POD VIDEO TO ATAK (ROVER-STYLE)', 8, 8, W - 16, 22, tgpPanel)
    -- (saveTyped is defined with the address boxes below)
    local saveTyped
    ui.tgpBtn = button('START STREAM', 8, 38, 260, 44, function()
        -- an address still in the box is saved first; one that cannot be used
        -- stops the start, so the video does not quietly go somewhere else
        if ui.tgpShown and ui.tgpShown.button == 'START STREAM' and not saveTyped() then return end
        if handlers.on_tgp_toggle then handlers.on_tgp_toggle() end
    end, tgpPanel)
    ui.tgpState = static('', 284, 36, W - 292, 20, tgpPanel)
    ui.tgpKlv = button('KLV MARKER: OFF', 284, 58, W - 292, 24, function()
        if handlers.on_tgp_klv then handlers.on_tgp_klv() end
    end, tgpPanel)
    -- the pilot's own stream address (a CloudTAK lease made for them)
    static('YOUR OWN STREAM ADDRESS (optional): paste the rtsp:// address of your video lease', 8, 92, W - 16, 20, tgpPanel)
    local function tgpEdit(x, y, w)
        local e = EditBox.new('')
        e:setSkin(skins.edit)
        e:setBounds(x, y, w, 22)
        tgpPanel:insertWidget(e)
        e:addFocusCallback(function()
            if handlers.on_focus then handlers.on_focus(e:getFocused()) end
        end)
        return e
    end
    ui.tgpAddr = tgpEdit(8, 114, W - 16)
    static('Viewer login', 8, 142, LABEL_W, 22, tgpPanel)
    ui.tgpViewer = tgpEdit(8 + LABEL_W, 142, 190)
    static('user:password, only if the lease has one', 8 + LABEL_W + 196, 142, W - LABEL_W - 212, 22, tgpPanel)
    -- What SAVE ADDRESS and CLEAR answer: two lines of its own under the buttons
    -- (beside them, the end of a longer answer was cut off). ui.tgpAddrNote takes
    -- the whole answer, as the one-line label did, and breaks it over the two.
    ui.tgpAddrNote = { note = '', lines = { static('', 8, 198, W - 16, 20, tgpPanel), static('', 8, 218, W - 16, 20, tgpPanel) } }
    function ui.tgpAddrNote:setText(note)
        self.note = tostring(note or '')
        local first, rest = M.note_lines(self.note)
        self.lines[1]:setText(first)
        self.lines[2]:setText(rest)
    end
    function ui.tgpAddrNote:getText() return self.note end
    local function saveAddress()
        if not handlers.on_tgp_address then return true end
        local ok, note = handlers.on_tgp_address(ui.tgpAddr:getText() or '', ui.tgpViewer:getText() or '')
        ui.tgpAddrNote:setText(note or '')
        -- a saved address may hold a password: do not leave it on screen
        if ok then ui.tgpAddr:setText(''); ui.tgpViewer:setText('') end
        return ok
    end
    -- Saves what is in the address box; an empty box keeps the saved address.
    saveTyped = function()
        if not (ui.tgpAddr:getText() or ''):find('%S') then
            -- a viewer login is saved with an address, never on its own
            if (ui.tgpViewer:getText() or ''):find('%S') then
                ui.tgpAddrNote:setText('Viewer login not saved: paste the address too, then press SAVE ADDRESS.')
            end
            return true
        end
        return saveAddress()
    end
    -- Enter in the address or viewer login box saves too.
    for _, e in ipairs({ ui.tgpAddr, ui.tgpViewer }) do
        e:addKeyDownCallback(function(_, key)
            if key ~= 'return' and key ~= 'num enter' then return end
            local ok, err = pcall(saveTyped)
            if not ok then ui.status('UI error: ' .. tostring(err)) end
        end)
    end
    ui.tgpSave = button('SAVE ADDRESS', 8, 170, 130, 26, saveAddress, tgpPanel)
    ui.tgpClear = button('CLEAR', 8 + 138, 170, 130, 26, function()
        if not handlers.on_tgp_address_clear then return end
        local _, note = handlers.on_tgp_address_clear()
        ui.tgpAddr:setText(''); ui.tgpViewer:setText('')
        ui.tgpAddrNote:setText(note or '')
    end, tgpPanel)
    -- which display of the jet is streamed (a nonstandard cockpit setup)
    ui.tgpDisplay = button('DISPLAY', 8, 242, W - 16, 26, function()
        if handlers.on_tgp_display then handlers.on_tgp_display() end
    end, tgpPanel)
    local tgpBox = EditBox.new('')
    tgpBox:setSkin(skins.edit)
    tgpBox:setBounds(8, 276, W - 16, 360)
    tgpBox:setMultiline(true)
    tgpBox:setReadOnly(true)
    tgpPanel:insertWidget(tgpBox)
    ui.tgpBox = tgpBox

    -- MANUAL tab: the user manual as text, one page per section. The chapter
    -- buttons and pages come from the manual, read the first time it is shown.
    ui.manPages, ui.manPage, ui.manChapters = {}, 1, {}
    ui.manNote = static('', 8, H - 30 - 36, 250, 22, manPanel)
    ui.manPdf = button('OPEN PDF WITH PICTURES', W - 268, H - 30 - 38, 260, 28, function()
        if handlers.on_manual_pdf then ui.manNote:setText(handlers.on_manual_pdf() or '') end
    end, manPanel)
    local function manText(text)
        if not ui.manBox then
            local y0 = ui.manTop or 8
            local box = EditBox.new('')
            box:setSkin(skins.edit)
            box:setBounds(8, y0, W - 16, H - 30 - 46 - y0)
            box:setMultiline(true)
            box:setReadOnly(true)
            manPanel:insertWidget(box)
            ui.manBox = box
        end
        ui.manBox:setText(text)
        -- a new page starts at its top, not where the last one was scrolled to
        pcall(function() ui.manBox:setSelectionNew(0, 0, 0, 0) end)
    end
    function ui.manual_go(n)
        local count = #ui.manPages
        if count == 0 then return end
        ui.manPage = math.max(1, math.min(count, n))
        local p = ui.manPages[ui.manPage]
        ui.manTitle:setText(string.format('%d/%d  %s', ui.manPage, count, p.title))
        for _, c in ipairs(ui.manChapters) do
            c.button:setText((c.title == p.chapter and '> ' or '') .. c.title)
        end
        manText(p.text)
    end
    local function loadManual()
        if #ui.manPages > 0 then return end
        local pages, chapters
        if handlers.on_manual then pages, chapters = handlers.on_manual() end
        if not pages or #pages == 0 then
            manText('The manual could not be read: ' .. tostring(chapters or 'no pages in it') .. '.')
            return
        end
        if ui.manBox then ui.manBox:setVisible(false); ui.manBox = nil end   -- an earlier failure's message
        ui.manPages = pages
        local bw = math.floor((W - 16) / 3)
        for i, c in ipairs(chapters) do
            local col, row = (i - 1) % 3, math.floor((i - 1) / 3)
            local b = button(c.title, 8 + col * bw, 8 + row * 28, bw - 4, 24, function() ui.manual_go(c.page) end, manPanel)
            ui.manChapters[i] = { title = c.title, page = c.page, button = b }
        end
        local y1 = 8 + math.ceil(#chapters / 3) * 28 + 4
        ui.manPrev = button('<', 8, y1, 40, 24, function() ui.manual_go(ui.manPage - 1) end, manPanel)
        ui.manTitle = static('', 56, y1 + 1, W - 112, 22, manPanel)
        ui.manNext = button('>', W - 48, y1, 40, 24, function() ui.manual_go(ui.manPage + 1) end, manPanel)
        ui.manTop = y1 + 32
        ui.manual_go(1)
    end

    -- HELP tab: bug reports and updates (Gateway-Tools.ps1, outside DCS)
    static('BUG REPORTS AND UPDATES', 8, 8, W - 16, 22, helpPanel)
    local function helpButton(text, x, handler)
        return button(text, x, 38, 260, 44, function()
            if handlers[handler] then ui.helpNote:setText(handlers[handler]() or '') end
        end, helpPanel)
    end
    ui.helpBug = helpButton('REPORT A BUG', 8, 'on_report_bug')
    ui.helpUpdates = helpButton('UPDATES', W - 268, 'on_updates')
    ui.helpNote = static('', 8, 90, W - 16, 22, helpPanel)
    local helpBox = EditBox.new('')
    helpBox:setSkin(skins.edit)
    helpBox:setBounds(8, 118, W - 16, 200)
    helpBox:setMultiline(true)
    helpBox:setReadOnly(true)
    helpPanel:insertWidget(helpBox)
    ui.helpBox = helpBox
    function ui.set_help(st)
        local body, label = M.help_lines(st)
        helpBox:setText(body)
        ui.helpLabel = label
        ui.tabHelp:setText((ui.tab == 'help' and '> ' or '') .. label)
    end

    local y = 8
    -- recipient row
    static('TO', 8, y, 40)
    ui.rcptPrev = button('<', 48, y, 28, 22, function() ui.cycle_recipient(-1) end)
    ui.rcptLabel = static('(no datalink jets)', 80, y, 330)
    ui.rcptNext = button('>', 412, y, 28, 22, function() ui.cycle_recipient(1) end)
    button('REFRESH', 446, y, 100, 22, function() handlers.on_refresh() end)
    y = y + 30
    field('FROM', 'from', 8, y, 160)
    edits.from:setText(opts.callsign or 'JTAC')
    y = y + 30

    -- message type row
    ui.kindButtons = {}
    local kx = 8
    local KIND_SHORT = { nine_line = '9-LINE', mission = 'TGT/MSN', text = 'TEXT', point = 'POINT', drop = 'DROP',
                         idm_point = 'APACHE PT' }
    for _, k in ipairs({ 'nine_line', 'mission', 'text', 'point', 'drop', 'idm_point' }) do
        ui.kindButtons[k] = button(KIND_SHORT[k], kx, y, 86, 24, function() ui.set_kind(k) end)
        kx = kx + 90
    end
    y = y + 32

    -- position
    field('TARGET', 'coords', 8, y, 300)
    edits.coords:setTooltipText('N42 10.000 E042 30.000, 42.1667 42.5 or MGRS 37T GG 12345 67890')
    ui.mapBtn = button('MAP CENTRE', 404, y, 142, 22, function() handlers.on_map_centre() end)
    y = y + 26
    field('ELEV (m)', 'elev', 8, y, 80)
    ui.posLabel = static('', 190, y, 356)
    y = y + 26
    -- pick a target from F10 map marks and the jets' SPIs
    static('PICK', 8, y, LABEL_W)
    ui.pickPrev = button('<', 8 + LABEL_W, y, 28, 22, function() ui.cycle_pick(-1) end)
    ui.pickLabel = static('(no marks / SPIs yet)', 132, y, 300)
    ui.pickNext = button('>', 434, y, 28, 22, function() ui.cycle_pick(1) end)
    ui.useBtn = button('USE', 466, y, 80, 22, function() handlers.on_use_pick(ui.pick()) end)
    y = y + 32

    -- 9-line
    ui.nl = {}
    ui.nl.ip = field('1 IP', 'ip', 8, y, 160); ui.nl.heading = field('2 HDG', 'heading', 280, y, 60)
    y = y + 26
    ui.distUnit = 'nm'   -- the unit of the box: see ui.set_distance_unit
    ui.distLabel = static('3 DIST nm', 8, y, LABEL_W)
    ui.nl.distance = edit('distance', 8 + LABEL_W, y, 60)
    static('4 ELEV from TARGET', 280, y, 260)
    y = y + 26
    ui.nl.description = field('5 DESC', 'description', 8, y, 446)
    y = y + 26
    static('7 MARK', 8, y, LABEL_W)
    ui.markBtn = button('', 8 + LABEL_W, y, 100, 22, function() ui.cycle_mark() end)
    ui.nl.laser = field('CODE', 'laser', 280, y, 60)
    y = y + 26
    ui.nl.friendly = field('8 FRND', 'friendly', 8, y, 446)
    y = y + 26
    ui.nl.egress = field('9 EGRS', 'egress', 8, y, 446)
    edits.egress:setTooltipText('Name and heading, e.g. "HOME 270"')
    y = y + 34

    -- text / label
    static('TEXT', 8, y, LABEL_W)
    edit('text', 8 + LABEL_W, y, 446, 60, true)
    edits.text:setTooltipText('TEXT: lines split by "/" or new lines. TGT/MSN: one line on MSG. POINT: label.')
    y = y + 66
    field('POINT ID', 'point_id', 8, y, 100)
    ui.formatBtn = button('', 230, y, 100, 22, function() ui.cycle_format() end)
    -- APACHE PT: the point type (ident), cycled through the list the IDM accepts
    ui.identPrev = button('<', 336, y, 28, 22, function() ui.cycle_ident(-1) end)
    ui.identLabel = static('', 368, y, 140)
    ui.identNext = button('>', 512, y, 28, 22, function() ui.cycle_ident(1) end)
    y = y + 26
    field('J12.0 LAB', 'j12', 8, y, 446)
    edits.j12:setTooltipText('TGT/MSN only: column overrides for the J12.0, e.g. "8=123 14=3 17=ALPHA_ONE" (columns 3-24)')
    y = y + 34

    ui.sendBtn = button('SEND', 8, y, 200, 30, function() handlers.on_send(ui.form()) end)
    button('HIDE', 446, y, 100, 30, function() handlers.on_hide() end)
    y = y + 38
    local board = edit('board', 8, y, W - 16, 150, true)
    board:setReadOnly(true)
    board:setTooltipText('Tasks and their answers, and the SPIs the jets are sending')
    y = y + 156
    local log = edit('log', 8, y, W - 16, H - 30 - y - 8, true)
    log:setReadOnly(true)
    ui.edits = edits
    ui.lines = {}

    function ui.status(text)
        table.insert(ui.lines, 1, os.date('%H:%M:%S ') .. tostring(text))
        while #ui.lines > 8 do table.remove(ui.lines) end
        log:setText(table.concat(ui.lines, '\n'))
    end

    function ui.set_board(text) board:setText(text or '') end

    -- TGP tab: show a gateway status (see M.tgp_lines).
    function ui.set_tgp(st)
        local btn, state, body = M.tgp_lines(st)
        ui.tgpBtn:setText(btn)
        local live = not (type(st) ~= 'table' or st.enabled == false)
        ui.tgpBtn:setEnabled(live)
        ui.tgpSave:setEnabled(live)
        ui.tgpKlv:setEnabled(live)
        local d = live and type(st.display) == 'table' and st.display or nil
        local can = d ~= nil and (d.count or 1) > 1 and not d.locked
        ui.tgpDisplay:setEnabled(can)
        ui.tgpDisplay:setText('DISPLAY: '
            .. (d and (d.fixed and 'fixed area (settings)' or d.settings and 'your settings' or d.label) or '-')
            .. (live and st.seat and ('   (your seat: ' .. st.seat .. ')') or '')
            .. (can and '   - press to change' or ''))
        ui.tgpKlv:setText('KLV MARKER: ' .. (live and type(st.klv) == 'table' and st.klv.on and 'ON' or 'OFF'))
        ui.tgpClear:setEnabled(live and type(st.address) == 'table' and st.address.from == 'window')
        ui.tgpState:setText(state)
        ui.tgpBox:setText(body)
        ui.tgpShown = { button = btn, state = state, body = body }
    end

    function ui.set_tab(name)
        ui.tab = (name == 'tgp' or name == 'manual' or name == 'help') and name or 'datalink'
        if video then ui.tab = 'tgp' end
        ui.tabDatalink:setText((ui.tab == 'datalink' and '> ' or '') .. 'DATALINK')
        ui.tabTgp:setText((ui.tab == 'tgp' and '> ' or '') .. 'TGP VIDEO')
        ui.tabManual:setText((ui.tab == 'manual' and '> ' or '') .. 'MANUAL')
        ui.tabHelp:setText((ui.tab == 'help' and '> ' or '') .. ui.helpLabel)
        if ui.tab == 'manual' then loadManual() end
        if not ui.hidden then
            panel:setVisible(ui.tab == 'datalink')
            tgpPanel:setVisible(ui.tab == 'tgp')
            manPanel:setVisible(ui.tab == 'manual')
            helpPanel:setVisible(ui.tab == 'help')
        end
        if handlers.on_tab then handlers.on_tab(ui.tab) end
    end

    -- pick list: { { label, lat, lon, alt_m, key }, ... }
    ui.picks, ui.pickIdx = {}, 1
    function ui.set_picks(list)
        local keep = ui.picks[ui.pickIdx] and ui.picks[ui.pickIdx].key
        ui.picks = list or {}
        ui.pickIdx = 1
        for i, p in ipairs(ui.picks) do if p.key == keep then ui.pickIdx = i end end
        ui.cycle_pick(0)
    end
    function ui.cycle_pick(d)
        local n = #ui.picks
        if n == 0 then ui.pickLabel:setText('(no marks / SPIs yet)'); return end
        ui.pickIdx = (ui.pickIdx - 1 + d) % n + 1
        ui.pickLabel:setText(string.format('%d/%d  %s', ui.pickIdx, n, ui.picks[ui.pickIdx].label))
    end
    function ui.pick() return ui.picks[ui.pickIdx] end

    local MARKS = { 'NONE', 'WP', 'LASER', 'IR', 'SMOKE', 'ILLUM', 'BEACON', 'OTHER' }
    function ui.cycle_mark()
        ui.mark = ui.mark % #MARKS + 1
        ui.markBtn:setText(MARKS[ui.mark])
    end
    ui.idents = opts.idm_idents or { 'TG' }
    ui.identIdx = 1
    function ui.cycle_ident(d)
        local n = #ui.idents
        ui.identIdx = (ui.identIdx - 1 + d) % n + 1
        ui.identLabel:setText('TYPE ' .. ui.idents[ui.identIdx])
    end
    function ui.cycle_format()
        ui.format = ui.format == 'J3.5' and 'J12.6' or 'J3.5'
        ui.formatBtn:setText(ui.format)
    end
    -- Line 3 is typed in km for an Apache and in nm for the jets. When the unit
    -- changes, a distance already typed is converted, so it stays the same
    -- distance. The figure it came from is kept: going back shows it unrounded.
    local KM_PER_NM = 1.852
    function ui.set_distance_unit(unit)
        if unit == ui.distUnit then return end
        local shown = edits.distance:getText() or ''
        local was, value = ui.distWas, tonumber(shown)
        local text
        if was and was.shown == shown and was.unit == unit then
            text = was.text
        elseif value then
            value = unit == 'km' and value * KM_PER_NM or value / KM_PER_NM
            text = string.format('%.2f', value):gsub('%.?0+$', '')
        end
        ui.distWas = text and { text = shown, unit = ui.distUnit, shown = text } or nil
        if text then edits.distance:setText(text) end
        ui.distUnit = unit
        ui.distLabel:setText('3 DIST ' .. unit)
    end
    function ui.set_recipients(list)
        local keep = ui.recipients[ui.rcpt] and ui.recipients[ui.rcpt].unit_name
        ui.recipients = list or {}
        ui.rcpt = 1
        for i, r in ipairs(ui.recipients) do if r.unit_name == keep then ui.rcpt = i end end
        ui.cycle_recipient(0)
    end
    function ui.cycle_recipient(d)
        local n = #ui.recipients
        if n == 0 then ui.rcptLabel:setText('(no datalink jets on your side)'); return end
        ui.rcpt = (ui.rcpt - 1 + d) % n + 1
        ui.rcptLabel:setText(string.format('%d/%d  %s', ui.rcpt, n, ui.recipients[ui.rcpt].label))
        ui.set_distance_unit(ui.recipients[ui.rcpt].link == 'IDM' and 'km' or 'nm')
    end
    function ui.recipient() return ui.recipients[ui.rcpt] end
    function ui.set_kind(k)
        ui.kind = k
        local LABEL = { nine_line = '9-LINE', mission = 'TGT/MSN', text = 'TEXT', point = 'POINT', drop = 'DROP',
                        idm_point = 'APACHE PT' }
        for kk, b in pairs(ui.kindButtons) do b:setText((kk == k and '> ' or '') .. LABEL[kk]) end
        local pos = k == 'nine_line' or k == 'mission' or k == 'point' or k == 'idm_point'
        edits.coords:setEnabled(pos); edits.elev:setEnabled(pos); ui.mapBtn:setEnabled(pos)
        for _, e in pairs(ui.nl) do e:setEnabled(k == 'nine_line') end
        ui.markBtn:setEnabled(k == 'nine_line')
        edits.text:setEnabled(k ~= 'nine_line' and k ~= 'drop')
        edits.point_id:setEnabled(k == 'point' or k == 'drop')
        ui.formatBtn:setEnabled(k == 'point')
        edits.j12:setEnabled(k == 'mission')
        ui.identPrev:setEnabled(k == 'idm_point'); ui.identNext:setEnabled(k == 'idm_point')
        ui.identLabel:setText(k == 'idm_point' and ('TYPE ' .. (ui.idents[ui.identIdx] or '?')) or '')
    end
    function ui.set_position(text, elev_m, note)
        if text then edits.coords:setText(text) end
        if elev_m then edits.elev:setText(string.format('%.0f', elev_m)) end
        if note then ui.posLabel:setText(note) end
    end
    function ui.form()
        local r = ui.recipient()
        local distance = tonumber(edits.distance:getText())
        if distance and ui.distUnit == 'km' then distance = distance / KM_PER_NM end
        return {
            kind = ui.kind, unit = r and r.unit_name or '', recipient = r,
            from = edits.from:getText(), coords = edits.coords:getText(), elev_m = edits.elev:getText(),
            ip = edits.ip:getText(), heading = edits.heading:getText(), distance_nm = distance,
            description = edits.description:getText(), mark = MARKS[ui.mark], laser = edits.laser:getText(),
            friendly = edits.friendly:getText(), egress = edits.egress:getText(),
            text = edits.text:getText(), label = edits.text:getText(),
            point_id = edits.point_id:getText(), format = ui.format, j12 = edits.j12:getText(),
            ident = ui.idents[ui.identIdx],
        }
    end

    -- Shown/hidden the way DCS-Scratchpad does it: a hidden window stays
    -- alive (so its hotkey keeps working) but collapses to a title stub.
    function ui.show()
        win:setSkin(skins.window)
        win:setSize(W, H + TAB_H)
        tabs:setVisible(true)
        panel:setVisible(ui.tab == 'datalink')
        tgpPanel:setVisible(ui.tab == 'tgp')
        manPanel:setVisible(ui.tab == 'manual')
        helpPanel:setVisible(ui.tab == 'help')
        win:setHasCursor(true)
        ui.hidden = false
    end
    function ui.hide()
        for _, e in pairs(edits) do e:setFocused(false) end
        -- the stream address boxes too: keys would go on into a hidden one
        for _, e in ipairs({ ui.tgpAddr, ui.tgpViewer }) do e:setFocused(false) end
        win:setSkin(skins.hidden)
        win:setSize(0, 0)
        tabs:setVisible(false)
        panel:setVisible(false)
        tgpPanel:setVisible(false)
        manPanel:setVisible(false)
        helpPanel:setVisible(false)
        win:setHasCursor(false)
        ui.hidden = true
    end
    function ui.toggle() if ui.hidden then ui.show() else ui.hide() end end

    ui.cycle_mark(); ui.cycle_format(); ui.cycle_format()
    ui.set_kind('nine_line')
    ui.set_tab('datalink')
    ui.set_tgp(nil)
    ui.set_help(nil)
    win:setVisible(true)
    ui.hide()
    return ui
end

return M
