# Add-on interface

The gateway speaks CoT only. Other datalink formats plug in as **add-ons**:
Lua modules that the hook loads at start (`addons` in
`Saved Games\DCS\Config\ArmaTAK-SADL.lua`, default `{ 'armatak_links_addon' }`).
An add-on that is not installed is skipped and logged as `addon <name>: not
installed`. The private J-series / K-series add-on is the first user.

An add-on installs its Lua into `Mods\tech\ArmaTAK-SADL\lua\` and any DLL into
`Mods\tech\ArmaTAK-SADL\bin\`; the hook's `package.path` / `package.cpath`
already cover both.

## The module

```lua
local M = { name = 'links', inputs = { 'jseries', 'kseries' } }
function M.init(api) ... return true end           -- false, why: not loaded
function M.on_datagram(d, now) ... end             -- d = { data, from, via }
function M.on_tick(now) end                        -- optional, every poll
function M.on_output(pos, spi, now) end            -- optional, own-ship tick
function M.on_start() end  function M.on_stop() end  -- optional, per mission
return M
```

Each name in `inputs` is a UDP listener the hook opens from
`cfg[name .. '_input']` (`{ host, port [, group, iface] }`) when
`cfg.input_modes[name]` is true. It gets the same bind retry, 10013 hint and
60 s statistics as the CoT input. Datagrams on it go to `on_datagram`.

`pos` and `spi` in `on_output` are the own-ship tables described in the README
(`ARMATAK_OWNSHIP()` and the SADL's SPI while it is transmitting).

## The api (version 1)

| Field | What |
|---|---|
| `version` | 1 |
| `native` | the gateway DLL (`armatak_sadl`): `listen`, `send_to`, `send_from`, `log`, ... |
| `cfg` | the gateway config table; an add-on may add defaults for its own keys |
| `log(s)` | a line in `ArmaTAK-SADL.log`, prefixed with the add-on name |
| `hex(s [, max])` | hex dump for logging |
| `translator` | the `armatak_link_in` module: `envelope(id, src, now, origin, unit, nineline [, positions])`, `dist_m`, `bearing`, `THEATRE_MAGVAR` |
| `link()` | the current CoT translator (new each mission). `link():hold(req, lat, lon, prio, input)` queues a `cas_request` for `hold_s` and returns false when it is a duplicate; `link().magvar` is the theatre's variation |
| `request(req, input, now)` | inject a `cas_request` into this client's jet now (no hold) |
| `send_from(name, port, host, dport, data)` | send from listener `name`'s source port; with that input off, opens a send socket `<name>_out` bound to `port` |

## Priorities

`hold(req, lat, lon, prio, input)` waits `link.hold_s` seconds, then the hook
injects the request into the player's jet. A request is dropped when, within
`link.match_m` of its target and `link.match_s` seconds, there was a CoT
9-line (CoT is above every add-on), a released request of higher priority, or a
held one of higher priority. A held request of lower priority for the same
target is replaced. The J/K add-on uses K = 2, J = 1.
