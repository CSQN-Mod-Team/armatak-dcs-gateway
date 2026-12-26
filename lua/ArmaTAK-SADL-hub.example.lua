-- DCS Data Gateway hub: settings for the DCS SERVER's hub hook.
-- Copy to Saved Games\DCS\Config\ArmaTAK-SADL-hub.lua on the DCS server.
-- Without admin_token the hook stays idle (so clients can have it installed).
admin_token = 'change-me-to-a-long-random-string'   -- hub.admin_token in sadl-hub.toml
-- The hub on this machine:
host = '127.0.0.1'      -- where the hub's [server_hook] listens
port = 17302
-- The hub on another machine: set these two and server_hook.remote = true in
-- sadl-hub.toml. The link is encrypted, and only goes out from here.
-- url = 'wss://hub.example.org:17300/sadl'   -- hub.public_url
-- pin = 'paste-the-pin-here'                 -- python sadl_hub.py --pin -c sadl-hub.toml
roster_s = 10           -- full roster at least this often
-- server_name = 'C Sqn 075 training server'
