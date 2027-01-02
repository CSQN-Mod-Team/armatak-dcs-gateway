# Messages between ArmaTAK and the gateway

One UDP datagram is one JSON object, UTF-8. ArmaTAK (or any JTAC tool) sends to
port **17200** of the pilot's gateway or of the hub. Replies go to port
**17201** of the sender, or to the port the request came from when it says
`"reply_to": "source"`. Unknown fields are ignored by both sides.

The exact messages are in `tests/fixtures/dcs/`: `requests/` is written by
ArmaTAK's tests, `replies/` by this repo's (`tests/test_wire.lua`,
`WireContractTest` in `hub/test_hub.py`). A renamed or new field changes a file
and fails a test. `python tools/update_fixtures.py <ArmaTAK checkout>` copies
each folder to the other repo; `UPDATE_FIXTURES=1` on the two tests rewrites
`replies/`.

## Positions

`coord_frame` names the frame of every `lat`/`lon` in the message (degrees,
WGS84 style, north and east positive):

| Value | Meaning |
|---|---|
| absent, `arma`, `arma:<worldName>` | ArmaTAK's projection of the Arma terrain; the gateway maps it onto the DCS theatre |
| `wgs84`, `dcs` | real positions on the DCS theatre, used as they are |

A `dl_message` without `coord_frame` is on the DCS theatre (the in-DCS composer
sends it that way).

## To the gateway

### `cas_request`: a 9-line

| Field | Type | Meaning |
|---|---|---|
| `type`, `version` | `"cas_request"`, `1` | |
| `id` | string, 64 at most | the 9-line's CoT uid; echoed in every reply |
| `via` | `direct`, `dest`, `broadcast` | sent to the jet's contact, named it in `<marti><dest>`, or named no jet |
| `source` | string | address of the JTAC's device |
| `received_ms` | number | when ArmaTAK got it, Unix time in milliseconds; old requests are dropped |
| `recipient` | object or null | `dcs_unit` (DCS unit name), `contact_uid` (`DCS-<unit>`), `callsign` |
| `dest` | object or null | `uid`, `callsign` from `<marti><dest>` |
| `reply_to` | `"source"` or absent | see above |
| `coord_frame` | string | see *Positions* |
| `nineline` | object | below; every value is a string, as ATAK wrote it |

| `nineline` field | Meaning |
|---|---|
| `uid`, `callsign` | the 9-line's uid and the target's name |
| `lat`, `lon` | target, degrees in `coord_frame` |
| `hae` | target height, metres above the WGS84 ellipsoid (from an Arma frame: the Arma terrain's height) |
| `ip_name`, `ip_uid` | line 1. `ip_uid` is empty for a keyhole point |
| `heading` | line 2, IP to target, degrees **magnetic** |
| `distance` | line 3 as entered: NM; km for rotary wing |
| `distance_m` | line 3 in metres |
| `description` | line 5 |
| `mark_type`, `laser_code` | line 7: ATAK's mark code, and the PRF code |
| `friendly_uid` | line 8: uid of the friendlies' marker |
| `egress_name`, `egress_uid`, `egress_heading`, `egress_distance`, `egress_pull` | line 9; heading in degrees magnetic |
| `munition`, `munition_category` | ordnance asked for; `Rotary` changes the unit of `distance` |
| `type_of_control`, `method_of_attack` | `1`/`2`/`3`; `BOT` or `BOC` |
| `has_fah`, `fah_offset`, `fah_width`, `fah_reciprocal`, `fah_tracks_friendly` | final attack heading settings |
| `block_low`, `block_high` | altitude block, feet |
| `remarks`, `sender`, `dci` | free text, the JTAC's callsign, data check identifier |

### `dl_message`

Every kind has `type`, `version` (`1`) and `kind`. All but `subscribe` also
have `id` (this message's own id, echoed in the reply), `from` (the sender's
callsign) and `recipient` (as in `cas_request`, not null). `reply_to` and
`coord_frame` are as above.

| `kind` | Other fields | Answer |
|---|---|---|
| `text` | `lines`: an array of strings | `dl_status` |
| `point` | `point_id` (names the point; ArmaTAK uses the marker's uid), `label`, `lat`, `lon`, `elev_ft` (feet MSL) | `dl_status` |
| `drop` | `point_id` of the point to remove, `*` for all | `dl_status` |
| `subscribe` | `roster: true` to also ask for the jet roster | none; SPI (and roster) follow |

The in-DCS composer also sends `nine_line`, `mission` and `idm_point`, and a
point may carry `format` (`J3.5` or `J12.6`); see the README, "Datalink
composer" and "AH-64D IDM 9-line".

### `keepalive`

`{"type":"keepalive"}`, every 20 s while a 9-line is unanswered, so a router
keeps the way back open. No answer.

## From the gateway

Every reply except `spi` / `spi_stop` / `roster` carries the request's `id`;
all but `roster` carry `dcs_unit` when a jet is known.

| `type` | `status` / `response` | Extra fields |
|---|---|---|
| `cas_status` | `delivered` | `sender_tn`, `own_tn` (SADL track numbers), `elevation_ft` (MSL, the height sent to the jet), `elevation_source` (`dcs_terrain`, `sender_msl`, `sender`) |
| `cas_status` | `rejected`, `expired` | `reason` |
| `cas_status` | `unassigned`, `fallback`, `cancelled` (hub only) | `reason` |
| `cas_response` | `WILCO`, `CANTCO`, `ACKNOWLEDGED` | `seconds` since delivery |
| `dl_status` | `delivered`, `rejected` | `kind`, `reason` when rejected |
| `spi` | | `lat`, `lon`, `coord_frame` (the frame the receiver works in), `alt_m` (metres above sea level), `source` (`TGP`, ...), `broadcast_set`, `broadcast_on`, `own_tn` |
| `spi_stop` | | `reason`, `own_tn` |
| `roster` (hub only) | | the jet list, see [hub.md](hub.md), "Jet list for ArmaTAK" |
