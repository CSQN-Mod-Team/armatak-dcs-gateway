-- DCS Video Downlink: send your jet to a TAK Server, so that people in your
-- group on it can tap the jet in ATAK and watch your pod.
--
-- Copy this file to Saved Games\DCS\Config\ArmaTAK-TAK-server.lua and fill in
-- your server. Then put these in Saved Games\DCS\Config\ArmaTAK-TAK\ :
--   truststore.p12   the server's CA file (from your server admin)
--   client.p12       your own certificate, made for you by your server admin
--   password.txt     the certificate's password, if it is not "atakatak"
-- Anyone with client.p12 and its password can connect as you: do not share them.
tak_server = {
    host = '',                 -- e.g. 'tak.example.com' (name or address only); empty: off
    port = 8089,               -- the server's TLS streaming port
    -- ca = 'ca.pem',              -- another CA file in ArmaTAK-TAK\ (PEM, DER or .p12)
    -- cert = 'client.p12',        -- your certificate's file name in ArmaTAK-TAK\
    -- ca_password = 'atakatak',   -- of a .p12 CA file
    -- server_name = 'takserver',  -- the name in the server's certificate, when it is not the host
    -- check_name = false,         -- or check only that your CA signed it
    -- send_viewer_login = false,  -- keep the login for watching out of what this server gets
}
