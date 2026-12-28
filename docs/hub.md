# DCS Data Gateway hub: WAN multiplayer transport

The hub lets JTACs task jets on a DCS multiplayer server over the internet.
It runs next to the DCS server or on a machine of its own. Each pilot's client mod dials **out** to the
hub on one TLS WebSocket, so no pilot opens a port, forwards anything or joins
a VPN. Every JTAC input points at the hub, and the hub sends each tasking to
the one jet it is addressed to. Direct mode (LAN, Tailscale, single player)
is unchanged and still works with no hub.

```
 TAK clients ───CoT TCP 8087───┐                          ┌── pilot PC: gateway hook + DLL
 ArmaTAK, composer ──UDP 17200─┤   gateway hub (Python)  ◄───┤   (dials out: wss :17300)
                               │                          └── pilot PC ...
 TAK Server ◄──CoT TLS 8089──┘ (the hub dials out)
 DCS server hook ──TCP 127.0.0.1:17302, or wss :17300 from another machine
                   (roster, pairing, F10 fallback)
```

The DCS server, the hub and the TAK Server can be three different machines.
Only the hub needs open ports: everything else connects to it, and it connects
out to the TAK Server.

## Parts

| File | Runs on | Does |
|---|---|---|
| `hub/sadl_hub.py` | DCS server box or any other machine | Hub: routing, pairing, JTAC inputs, status page. Python 3.11+, standard library only |
| `hub/tak_server.py` | with the hub | The hub's link to a TAK Server |
| `lua/armatak_hub_server_hook.lua` + `armatak_hub_server.lua` | DCS server (GameGUI hook) | Roster to the hub, pairing lines to players, F10 fallback |
| `lua/armatak_hub_link.lua` + DLL `ws_*` (`src/hub_ws.h`) | Every pilot's DCS | The client's link: WinHTTP WebSocket over TLS, pinned certificate |
| `lua/armatak_sadl_hook.lua` | Every pilot's DCS | Injects what the hub delivers; replies, PPLI and SPI go back over the link |

## Set up a server

**On Windows, double-click `hub\Setup-Hub.cmd`** in the unzipped release (in
releases after 0.9.1; until then it is only in the repository). It
asks for the hub's public address and where the DCS server is, then does steps
1, 2 and 5 below (and 4, if you leave "Start the hub now" ticked). It installs
to `DCS-Data-Gateway-Hub` in your user folder, makes a long random token, makes
the certificate, adds a shortcut and can open Windows Firewall. If Python or
openssl is missing it offers to install it with winget. Router port forwarding
is still yours to do. For a DCS server on another PC it writes the command to
run there, in `For-the-DCS-server.txt` (keep that private).

To update, run the setup from the newer release: settings, token and
certificate are kept. Stop the hub first, then start it again. To remove it,
delete the folder, the shortcuts and the three `DCS Data Gateway hub` rules in
Windows Firewall. Not yet tried with a real DCS dedicated server.

By hand:

1. Copy `hub/` to the machine that will run the hub. Copy `sadl-hub.example.toml` to
   `sadl-hub.toml`, set `public_url` (that machine's public name or IP) and a
   long random `admin_token`.
2. `python sadl_hub.py --gen-cert <public name> -c sadl-hub.toml` writes a
   self-signed certificate and prints its pin. Needs `openssl` on PATH (Git for
   Windows has one); or bring your own certificate and key.
3. Forward or open TCP **17300** (pilots) and **8087** (ATAK/WinTAK) to the
   hub, and UDP **17200** if Arma/ArmaTAK JTACs connect from outside.
   After 0.9.1, by default **anyone who can reach those two ports can task the jets**; see
   *Who can task the jets* below to limit that.
4. `python sadl_hub.py -c sadl-hub.toml`. It logs `gateway hub ... up` with the pin.
5. The DCS server, when the hub runs on the same machine (for another machine
   see *DCS server and hub on different machines*): install the mod as usual (`install.ps1`) and create
   `Saved Games\DCS\Config\ArmaTAK-SADL-hub.lua` from
   `lua/ArmaTAK-SADL-hub.example.lua` with the same `admin_token`. The hub
   hook logs to `Saved Games\DCS\Logs\ArmaTAK-SADL-hub.log`.
6. For the F10 fallback, the server's `Saved Games\DCS\Config\autoexec.cfg`
   needs `net.allow_dostring_in = { "mission" }` (the same line the mark relay
   uses).

### The hub's window on Windows

The hub writes its log to the window it runs in. In the classic Windows
console a click in that window starts a text selection, and the window takes
no more output until Enter or Esc is pressed. That used to stop the whole hub
with it, for every jet and JTAC. It no longer does:

- While the hub runs, selecting with the mouse is switched off in its window,
  and switched back on when the hub stops. To copy text from it, use the
  window's menu (the icon in the title bar, Edit, Mark). `--pin` prints the
  pin in a window you can select from as usual.
- If the window stops taking output anyway (a selection made from that menu,
  for example), the hub keeps running. Up to 2000 log lines wait for the
  window. After that, lines are dropped, and the log says how many as soon as
  the window takes output again.
- Ctrl+C stops the hub in that state too. It waits two seconds for the window
  and then leaves; the lines that were still waiting are not written. An
  error that stops the hub in that state cannot be shown either: the hub
  ends with exit code 1, and its reason is lost with those lines.

A hub that is killed instead of stopped cannot switch mouse selection back
on. If you can no longer select text in that window, open a new one.

To run the hub with no window at all, make a Task Scheduler task that starts
`cmd` with the arguments `/c python sadl_hub.py -c sadl-hub.toml >> hub.log 2>&1`
and "Start in" set to the hub's folder (the certificate, key and log paths in
the config are relative to it). The log is then `hub.log` in that folder.
This has not been tried on a server yet.

### DCS server and hub on different machines

The DCS server's hook connects **out** to the hub, over the same TLS port the
pilots use, checks the hub's certificate against the pin before it sends
anything, and proves itself with `admin_token`. No port is opened on the DCS
server, and the DCS server needs no Python.

1. On the hub, in `sadl-hub.toml`: `remote = true` under `[server_hook]`, and an
   `admin_token` of 16 characters or more. Restart the hub.
2. `python sadl_hub.py --pin -c sadl-hub.toml` prints the pin.
3. Copy the release folder to the DCS server and run there:

   ```
   .\install.ps1 -ServerOnly -HubUrl "wss://hub.example.org:17300/sadl" -HubPin "<pin>" -HubToken "<admin_token>"
   ```

   It installs only the server's hook, the DLL and
   `Config\ArmaTAK-SADL-hub.lua` into the one `Saved Games\DCS*server*` folder;
   name another with `-SavedGames`. An existing config is kept. Without
   `-HubUrl`, fill in `url`, `pin` and `admin_token` by hand.
4. For the F10 fallback, set the `autoexec.cfg` line of step 6 above.
5. Restart the DCS server. `Logs\ArmaTAK-SADL-hub.log` says
   `hub: state ... -> linked`; the hub logs the server's connection.

A new hub certificate has a new pin, so the config on the DCS server needs it
too. Whoever holds `admin_token` can act as the DCS server: send it by a
private route. The hub takes one DCS server; a new connection with the right
token replaces the old one. The plain port (17302) accepts only loopback and
private LAN addresses, and the hook refuses to use it to any other address.

### Ports, by machine

| Machine | Lets in | Connects out to |
|---|---|---|
| Hub | TCP 17300 (pilots, a DCS server elsewhere, `/status`); TCP 8087 (EUDs); UDP 17200 (ArmaTAK) | TAK Server, usually TCP 8089; CloudTAK, HTTPS |
| DCS server | only DCS's own ports | hub TCP 17300 |
| TAK Server | its TLS port, usually TCP 8089 | nothing for this |
| Pilot PC | nothing | hub TCP 17300 |
| Arma server / ArmaTAK client | nothing (it asks for answers on its own port) | hub UDP 17200 |

UDP 17200 is not encrypted and has no password, and by default takes any
address. A VPN or an `allow` list protects it (*Who can task the jets*).

### Status page

`https://<host>:17300/status` with the header
`Authorization: Bearer <admin_token>` (for example
`curl -k -H "Authorization: Bearer <token>" https://<host>:17300/status`)
lists jets (linked or not, client and DLL version), connected EUDs, open
taskings and the unassigned queue. UCIDs and IPs are not shown. The token in
the URL (`?token=`) works only with `hub.status_token_in_url = true`, because
URLs end up in browser history and proxy logs.

## Who can task the jets

This section describes `main` after 0.9.1, which is not released yet. **0.9.1
and earlier are different:** with `allow` not set, they accept only loopback
and private network addresses. Updating a hub keeps its `sadl-hub.toml`, so a
host who never set `allow` becomes open to any address on the update.
`main` still calls itself 0.9.1, so the version number does not tell them
apart. The log does: at start, a hub with an input open to any address warns
`allow = any on ...`.

Anyone who can send to UDP 17200 or connect to TCP 8087 can task every jet of
that input's coalition, and on 8087 can read every jet's and EUD's position
(`relay_between_euds`). Neither port asks for a password, and **by default
both take any address**, so on a server open to the internet that means anyone
who finds them. A forged UDP sender address can also make the hub send jet
lists to someone else's machine. A host who wants to limit this sets `allow`
under `[jtac_udp]` and `[cot_tcp]`:

| `allow` | Who may send |
| --- | --- |
| not set (default) | anyone |
| `["203.0.113.7/32", "198.51.100.0/24"]` | only these addresses (add `"127.0.0.1/32"` to keep local tests working) |
| `["any"]` | anyone, the same as not set; the hub logs a warning at start |
| `[]` | no one |

To get what 0.9.1 and earlier did by default, set this under both
`[jtac_udp]` and `[cot_tcp]`:

```toml
allow = ["127.0.0.0/8", "::1/128", "10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "fc00::/7"]
```

The EUD port also takes at most `cot_tcp.max_conns_per_addr` (4) connections
from one address and `cot_tcp.max_conns` (64) in all, and closes one that
sent nothing for `cot_tcp.idle_timeout_s` (300 s), so a tablet that dropped
off the network does not keep its place. The client port has the same kind of
limits (`clients.max_conns_per_addr` 16, `clients.max_conns` 256). A peer
that stops reading what the hub sends it is dropped once 1 MB is queued. UDP replies go
only to senders the list accepted, so with a list a forged source address
outside it gets nothing back.

The EUD port is plain TCP unless `cot_tcp.tls = true`. With
`cot_tcp.client_ca` set as well, a client must also present a certificate
signed by that CA, so the address list is not the only check (see
*TLS on the EUD port* below). A VPN (ZeroTier, Tailscale, WireGuard) with
`allow` set to its range is the other way to protect a public server.

## Map placement

Set where the Arma terrain sits on the DCS theatre here, once, for every pilot
and JTAC. In `sadl-hub.toml`:

```toml
[placement]
file = "SRS_A3_Map.hpp"     # the mission's file, beside sadl-hub.toml
# or: world = "salkhad"  mode = 0  shift = [0.0, 0.0]  (one per line)

[jtac_udp]
frame = "arma"              # default: ArmaTAK
[cot_tcp]
frame = "wgs84"             # "arma" when the EUDs' map is fed by ArmaTAK
```

With a placement, the hub moves Arma positions onto the theatre before they
reach a jet (the jet gets `coord_frame: "wgs84"`, so no pilot needs
`map_coord`), and converts the jets' SPI and PPLI back for inputs whose frame
is `arma`. A message's own `coord_frame` wins over the input's `frame`; a
`dl_message` without one is the theatre's (the in-DCS composer). A position
from another terrain is rejected. Change the placement: restart the hub. TAK
Server users (below) share the EUDs' `cot_tcp.frame`.

**Check the frame before using a shifted map.** For EUDs and the TAK Server,
`cot_tcp.frame` says how the hub reads *and* writes positions. A 9-line's
target is read in that frame whatever map the JTAC picked it on: the hub does
not look for a `coord_frame` in a CoT 9-line. With the default `wgs84`, jets
appear at their true DCS position, and a target picked from the Arma terrain's
own coordinates reaches the jet at the wrong place by the whole shift. JTACs
who work on the Arma map need `frame = "arma"`; do not mix both kinds of JTAC
on one hub.

## TAK Server

The hub can also connect **out** to your TAK Server, so ATAK, WinTAK and
TABTAK users who are on that server task jets without a second connection. Jets
appear there as contacts (`DCS-<unit>`, mission callsign) with their PPLI, SPI
and TGP video. Send the 9-line to the jet's contact; WILCO / CANTCO and
rejections come back as a GeoChat direct message. The TAK Server decides who is
allowed in, so there is no `allow` list for this input.

1. On the TAK Server, make a client certificate for the hub alone (not one a
   person uses), in the groups whose users may task the jets. **Anyone in those
   groups can task every jet of the input's coalition.** With TAK Server's own
   scripts, in `/opt/tak/certs`:

   ```
   ./makeCert.sh client sadl-hub
   java -jar /opt/tak/utils/UserManager.jar certmod -g <group> /opt/tak/certs/files/sadl-hub.pem
   ```

2. Python needs PEM files, which `makeCert.sh` also writes. Copy these from
   `/opt/tak/certs/files` to the hub's folder; nothing has to be converted:

   | File | Setting |
   | --- | --- |
   | `sadl-hub.pem` | `cert` |
   | `sadl-hub.key` | `key`. It has a passphrase (the scripts' default is `atakatak`): put it in `key_password` |
   | `ca.pem` | `ca` |

   If you were only given `.p12` files, convert them. `-legacy` is needed for
   the encryption TAK Server normally uses (without it: `RC2-40-CBC ...
   unsupported`):

   ```
   openssl pkcs12 -legacy -in sadl-hub.p12 -clcerts -nokeys -out sadl-hub.pem
   openssl pkcs12 -legacy -in sadl-hub.p12 -nocerts -nodes -out sadl-hub.key
   openssl pkcs12 -legacy -in truststore-root.p12 -nokeys -out ca.pem
   ```

   Each command asks for the `.p12` file's password. `-nodes` writes the key
   without a passphrase; leave it out to choose one, and set `key_password`.
   On Windows `openssl` is usually not on PATH; Git for Windows has one, for
   example `& "C:\Program Files\Git\usr\bin\openssl.exe" pkcs12 ...` in
   PowerShell. With an intermediate CA, `ca.pem` must hold the root CA as well.

3. In `sadl-hub.toml`, under `[tak_server]`, set `enabled = true`, `host`,
   `port` (the TLS streaming port, usually 8089; not the web ports 8443 or
   8446), `cert`, `key`, `key_password`, `ca` and `coalition`. A file name
   without a folder is looked for in the folder you start the hub from. Write
   Windows paths in single quotes (`'C:\tak\ca.pem'`) or with `/`: a `\` in
   double quotes stops the hub from reading the file at all. The hub only
   connects out, so its machine opens no port for this. If the log says the server's certificate does not match the
   host name, set `server_name` to the name in that certificate, or
   `check_hostname = false` (the CA is still checked).
4. Restart the hub. The log shows `listener: connected to the TAK Server`, and
   one `jet <unit>: connected` line for each jet once it sends its position.
   `/status` shows the same under `tak_server`. Otherwise:

   | The log says | Check |
   | --- | --- |
   | `tak_server is off: tak_server.<name> is not set`, or `No such file` | that setting, or its path |
   | `tak_server is off: [SSL] PEM lib` | a wrong `key_password`, or a `.p12` given as `cert` or `key` |
   | `tak_server is off: ... key values mismatch` | `cert` and `key` belong to different certificates |
   | `tak_server is off: ... no certificate or crl found` | `ca` is not a PEM file |
   | `cannot connect ... Hostname mismatch` | set `server_name` |
   | `cannot connect ... unable to get issuer certificate`, or `self-signed certificate in certificate chain` | `ca` is not the CA that signed the server's certificate, or lacks the root |
   | `cannot connect ... refused` or `timed out` | `host`, `port`, the server's firewall |
   | `connected`, then `connection lost: ... alert unknown ca`, again and again | the TAK Server does not accept the hub's certificate |

Keep the certificate files and your server's address out of any repository.

How it works, and its limits:

- A TAK Server ties one contact to a connection, so the hub opens one
  connection per linked jet, all with the same certificate, plus a "listener"
  that announces no contact.
- The server removes the addressing before it delivers. A 9-line the listener
  also received was sent to everyone and goes to the unassigned queue; one that
  only jets received goes to those jets. If the listener has not heard a jet's
  PPLI from the server in the last 30 s, a 9-line is not tasked and its sender
  is told to send it again.
- The sender is read from the 9-line's `<creator>` or parent `<link>`, which
  decides where the answer goes.
- A jet without the mod sends no PPLI, so it is not on the TAK Server and gets
  no F10 fallback from there.
- If ArmaTAK stand-in aircraft for the same jets are on the same TAK Server,
  two contacts carry one callsign and the server may deliver a 9-line sent to
  it to either. Which contact the JTAC picks then matters; not yet tested.
- Protocol: CoT XML over TLS. Do not turn on the server's option that requires
  each connection's uid to match the certificate.

## Pilots

Nothing to set. When a pilot takes a slot, the server hook sends them a
chat line `~SH1|<hub url>|<pin>|<code>|<unit>`. The gateway on the pilot's PC
hides it. It accepts
it only from the server (player id 1), connects, checks the hub's certificate
against the pin, and says hello with the code. The log shows
`hub: state ... -> linked`. While linked, the client closes its direct CoT
inputs and stops the multicast outputs (`hub.direct_off`), so WinTAK on the
same PC keeps port 6969.

The line is sent again until the pilot's client links: after 30 s
(`pair_resend_s`), then at twice the wait each time, up to every ten minutes.
A pilot who flies without the gateway has nothing to hide the line, so it shows
in their chat each time. A link that drops gets a new line at once.

A code is good while that player stays in that slot. A slot change or leave
cancels it: the hub closes the link, and every open tasking for that jet is
reported back to its JTAC as `cancelled`. The new slot gets a new code.

## JTACs

- **ATAK / WinTAK**: add a server connection to the hub's address, port 8087,
  protocol TCP (no SSL). Jets appear as contacts (`DCS-<unit>`, mission
  callsign). Send the 9-line to the jet's contact. WILCO / CANTCO come back as
  a GeoChat direct message, e.g. `Hog 1-1: WILCO, 9-line <uid> (6 s)`.
- **TABTAK**: connects over TLS only, so set up *TLS on the EUD port* first.
- **ArmaTAK / the composer's UDP path / `tests/fake_bridge.py`**: point the
  gateway address at the hub, port 17200. ArmaTAK asks for its answers on the
  port it sent from (`"reply_to": "source"`), so a JTAC at home needs no port
  forward. While a 9-line is unanswered it also sends
  `{"type":"keepalive"}` every 20 s to keep the router's mapping open. A
  sender that does not ask gets its replies on 17201, as from a single client.
  `recipient.dcs_unit` may be the unit name or the
  callsign (`Hog 1-1`, `HOG11`).
- The in-DCS composer still reaches jets over DCS chat and needs no hub.

### TLS on the EUD port (TABTAK, ATAK, WinTAK)

1. On the hub machine, with `openssl` on PATH, run
   `python sadl_hub.py -c sadl-hub.toml --eud-certs <address the JTACs use> --eud WARRIOR-21`
   (repeat `--eud` for more JTACs, or run it again later: the CA and server
   certificate are kept).
2. Copy the printed `tls`, `cert`, `key` and `client_ca` lines into `[cot_tcp]`
   and restart the hub. The client certificates then keep strangers out; a
   `cot_tcp.allow` list, if you set one, must hold the JTACs' addresses too.
3. Give each JTAC their own folder from `eud-certs\`, by a private route. It
   holds a private key: whoever has it can task the jets.

**TABTAK** (no enrollment: the hub has no port 8446). Copy `tabtak-tak.p12`,
`tabtak-tak-ca.cer` and `tabtak-tak.txt` from the folder beside `TABTAK.exe` and
start TABTAK. It connects when it is not in an Arma mission (`TakBuiltIn=always`
in `settings.ini` to use it in missions that hand out no account). A plugin
with its own TAK account is overridden by these files. The TAK Server page shows
a Data Sync error, because the hub has no missions; that is expected.

**ATAK / WinTAK**: add a server connection to the hub's address, port 8087,
protocol SSL. Import `truststore.p12` as the trust store and `<name>.p12` as the
client certificate; both passwords are `atakatak`. Do not use enrollment.

**Sending a 9-line from TABTAK** (0.9.46 or later): on the 9-line page choose
the jet under **Send to**. The default, Everyone, names no jet, so the hub puts
that 9-line in the unassigned queue and tells the sender. This has not been
tried between a real TABTAK and the hub.

To take one JTAC's access away, delete `eud-ca.pem` and `eud-ca.key`, run the
command again for everyone who stays, hand out the new folders and restart the
hub. Client certificates expire after 825 days.

## Routing rules

- A tasking goes to exactly one jet: the roster entry whose unit name,
  mission callsign, PPLI callsign or CoT uid matches. Never a broadcast.
- Coalition: each JTAC input has a coalition (`coalition` in the config,
  default `blue`) and only tasks jets on it.
- Not resolvable (no addressee, unknown jet, wrong coalition): the
  `unassigned` queue (status page) and a notice back to the JTAC
  (`cas_status` `unassigned`, or GeoChat).
- Jet without the mod linked: an F10 mark for that group plus group text,
  through the server hook (`routing.fallback = "f10"`), and `cas_status`
  `fallback` to the JTAC.
- A client may only answer taskings delivered to it, and may only send CoT
  for its own uid (`DCS-<unit>` and `DCS-<unit>.SPI`). The hub fills in the
  unit name; nothing the client says about itself is trusted.

## Jet list for ArmaTAK

ArmaTAK builds its stand-in DCS aircraft from the hub's jet list. A sender on
UDP 17200 asks for it, and keeps asking every 20 s:

```json
{"type":"dl_message","version":1,"kind":"subscribe","roster":true,"reply_to":"source"}
```

That also subscribes it to the jets' SPI. `{"type":"keepalive","roster":true}`
does the same. The sender's address is checked against `jtac_udp.allow` like
any other, and it only gets the jets of `jtac_udp.coalition`. Answers go to
the same place as other replies (`reply_to`, else `reply_port`):

```json
{"type":"roster","version":1,"seq":17,"part":1,"parts":1,"jets":[
  {"dcs_unit":"Hog 1-1","cot_uid":"DCS-Hog_1-1","callsign":"HOG11","side":"blue",
   "unit_type":"A-10C_2","linked":true,"lat":42.1,"lon":42.4,"alt_m":3000.0,
   "heading_deg":270.0,"speed_mps":150.0,"coord_frame":"wgs84",
   "video_url":"rtsp://media.example:8554/abc"}]}
```

- Sent at once on the first ask and when a jet joins, leaves, links or
  unlinks, and every `roster_interval_s` (3 s) otherwise. It stops
  `roster_subscribe_s` (90 s) after the last ask.
- A large list is split into datagrams of about 1200 bytes at most. Gather all
  `parts` with one `seq`, then replace the whole list: a jet that is not in it
  has left. `seq` only groups parts and restarts with the hub. No jets is
  `"jets":[]`.
- `side` is `blue`, `red` or `neutral`. `callsign` falls back to the unit name.
- `lat`, `lon`, `alt_m` (metres MSL), `heading_deg` (course over ground),
  `speed_mps` and `coord_frame` come from the jet's own position report. They
  are left out when the pilot has no mod linked or nothing arrived for 10 s.
- `video_url` is left out when the jet advertises no TGP stream.

`python tests/fake_bridge.py --roster --gateway <hub>:17200` prints the list.

## TGP video leases

With `[video] cloudtak_url` and `cloudtak_token` set in `sadl-hub.toml`, the
hub gets the CloudTAK video lease for a pilot's targeting pod stream
([tgp-video.md](tgp-video.md)), so pilots set nothing and no CloudTAK token
leaves the server:

1. The hub's `welcome` tells the client `video_lease: true`.
2. The pilot presses START STREAM; the client sends `{"type":"video_lease"}`.
3. The hub asks CloudTAK (`POST /api/video/lease`, 24 h by default) for a
   lease for that pilot, named from `video.name`, and answers
   `{"type":"video_lease","ok":true,"mediamtx":{"host","path","srt_port","rtsp_port",...},"expires":<unix s>,"name"}`
   or `{"ok":false,"reason":"..."}` (shown on the pilot's TGP tab).
4. The client streams to that address and advertises it in the jet's CoT.

Each pilot has one lease, tied to their DCS account (UCID) and not to the
jet. A pilot who changes jets keeps the same address, and the next pilot in
that jet gets a lease of their own, never the last pilot's. (A pilot with no
UCID is told apart by player name and jet.) The hub keeps the leases in
`<log_dir>/video-leases.json` and hands the same one out again (after asking
CloudTAK that it still exists) until it has less than `renew_min` minutes
left, across reconnects and hub restarts, so ATAK keeps one address per
pilot for the day. Leases kept by an older hub, which were per jet, are not
handed out again; they run out in CloudTAK by themselves. The status page
lists leases by player name. Lease paths are not written to the logs or the status page.
The token's account owns every lease; use an account made for the purpose.
Requests are limited to `rate_per_10s` (3) per pilot. The hub machine needs
outbound HTTPS to the CloudTAK server.

## Wire protocol (client link)

JSON text messages on the WebSocket.

| Direction | Message |
|---|---|
| client -> hub | `{"type":"hello","version":1,"code":"...","unit":"Hog 1-1","mod":"armatak-sadl","dll":"armatak_sadl 0.9.1"}` |
| hub -> client | `{"type":"welcome","version":1,"hub":"0.9.1","unit":"Hog 1-1","side":2,"cot_uid":"DCS-Hog_1-1","time_ms":1796700000000}` or `{"type":"error","reason":"..."}` |
| hub -> client | `{"type":"deliver","ref":"H1a2b...","msg":{cas_request or dl_message},"hub_ms":1796700000000}` |
| hub -> client | `{"type":"cot","ref":"H...","xml":"<event ...nineline...>","context":["<event IP point>", ...],"hub_ms":...}` |
| client -> hub | `cas_status` / `cas_response` / `dl_status` as on UDP 17201, plus `"ref"` |
| client -> hub | `spi` / `spi_stop` (as on UDP), `{"type":"cot_out","xml":"..."}` (PPLI, SPI) |
| both | `{"type":"ping"}` -> `{"type":"pong","time_ms":...}` every 15 s; silence for 45 s drops the link |
| hub -> client | `{"type":"bye","reason":"pilot changed slot"}` |

What the hub passes on from `cot_out` to EUDs and the TAK Server:

- `time`, `start` and `stale` are set from the hub's clock; how long the event
  lasts stays as the gateway sent it (10 s when it is unusable or over 300 s).
- `uid` stays `DCS-<unit>`; `type` and `<takv device>` say which aircraft it
  is (an aircraft the gateway does not know is `a-f-A-M` under its DCS name).
- When the pilot leaves the slot, the hub sends a delete (`t-x-d-d`, `<link>`
  to the jet, `<__forcedelete/>`) for the jet and its SPI. A lost link while
  the pilot is still in the slot sends none; the jet goes stale.

Only the hub's clock dates a tasking. `time_ms` tells the client how far its
own clock is from the hub's, and `hub_ms` says when the hub sent a tasking; a
jet refuses one that is then more than `max_age_s` old. The sender's
`received_ms` is compared with the hub's clock only, logged once per sender,
and refused when more than `[routing] max_skew_s` (3600) behind.

A 9-line that several ArmaTAK clients forward arrives several times. For
`[routing] repeat_s` (30) the hub delivers one with the same `id`, jet and
content only once, and sends every sender the same `cas_status` and
WILCO/CANTCO. A changed one is an edit and is delivered. Without a hub the
gateway applies the same rule to UDP (`link.repeat_s`).

Server hook <-> hub (localhost TCP, one JSON object per line; from another
machine the client link's WebSocket, one per message, opened with
`{"type":"hello","version":1,"role":"server","code":"<admin_token>"}` and kept
up with `ping`/`pong`):
`hello {token}` -> `welcome`; `roster {players:[{id, ucid, name, side, slot, unit,
callsign, group, group_id, unit_type}]}`; hub -> `pair {player_id, unit, line}`
and `fallback {ref, unit, group_id, lat, lon, lines}`.

## Defaults chosen (open decisions in the plan)

| Decision | Default | Change with |
|---|---|---|
| Hub on the server box or a VPS | Server box: the server hook talks to it on 127.0.0.1 | `server_hook.remote` on the hub, `url` and `pin` in the server's config |
| Jet identity | Fixed per slot: CoT uid `DCS-<unit name>`, mission callsign | Unit names in the mission |
| TAK Server | Off: the hub serves a minimal TAK-style TCP stream of its own | `[tak_server]` (see "TAK Server") |
| Unaddressed 9-lines | Unassigned queue + notice to the JTAC, no F10 broadcast | - |
| JTAC coalition | `blue` for every JTAC input | `coalition` per input |

## Not done yet

- Tested offline only: hub tests (`python -m unittest hub/test_hub.py
  hub/test_integration.py`, the second runs the real server-hook Lua on
  LuaSocket; `hub/test_tak_server.py` uses a stand-in TAK Server), Lua tests `test_hub_link.lua` and `test_hub_mode.lua`. The DLL's
  WinHTTP code compiles but has not run on Windows yet, and nothing has run in
  DCS multiplayer.
- To prove in game (milestone M1 gate): a client with the mod joins a
  pure-scripts server; the server's `net.send_chat_to` line reaches the
  client's `onChatMessage` with sender id 1 and stays hidden.
- The DCS server's link to a hub on another machine is tested with the real
  hook code between separate network namespaces, with LuaSec in place of the
  DLL. The DLL's second connection, and loading the DLL on a dedicated server,
  have not run on Windows yet.
- The TAK Server link has not yet run against a real TAK Server.
- TLS with client certificates on the EUD port is tested with a test client
  that does what TABTAK's code does (TLS 1.2, the CA from the account file).
  No real TABTAK, ATAK or WinTAK has connected to it yet.
- The private J/K add-on runs on the clients only; moving it to the hub is next.
- The JTAC's NMEA GPS feed, WinTAK detection in direct mode, a cockpit status
  line and the signed installer are separate items in the plan.
