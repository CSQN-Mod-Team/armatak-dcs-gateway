-- DCS Video Downlink: send your jet to a TAK Server, so that everyone connected
-- to it can tap the jet in ATAK and watch your pod.
--
-- Copy this file to Saved Games\DCS\Config\ArmaTAK-TAK-server.lua and fill in
-- your server. Then put these in Saved Games\DCS\Config\ArmaTAK-TAK\ :
--   truststore.p12   the server's CA file (from your server admin)
--   client.p12       your own certificate, made for you by your server admin
--   password.txt     the certificate's password, if it is not "atakatak"
-- Anyone with client.p12 and its password can connect as you: do not share them.
tak_server = {
    host = '',                 -- e.g. 'tak.example.com'; empty: off
    port = 8089,               -- the server's TLS streaming port
    -- ca_password = 'atakatak',   -- of truststore.p12
    -- server_name = 'takserver',  -- the name in the server's certificate, when it is not the host
    -- check_name = false,         -- or check only that your CA signed it
    -- send_viewer_login = false,  -- keep the login for watching out of the video link
}
