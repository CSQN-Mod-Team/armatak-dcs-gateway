# DCS SADL message fields (internal text format)

DCS's A-10C II SADL passes "J-series" messages between jets as comma-separated
text, not as MIL-STD-6016 bits. This is what `avSADL::parseIncomingMsg` takes
and what the gateway injects. Worked out offline on 2026-12-08 from DCS 2.9.30's
`wRadio.dll` (not packed):

- `SADL_msgsParser::<msg>::getIdx(field)` gives, for each message, the column of
  every field id in one shared field vocabulary (tool:
  `recon/sadl_field_index.cpp`).
- The `SADL_msgsPacker::pack*` functions, run with marker values
  (`recon/pack9_harness.cpp`, `recon/pack_tracks_harness.cpp`), show which packer
  argument lands in which field.

Because the field ids are shared, a meaning learnt in one message carries over:
the packers put latitude and longitude in fields `27`/`28` everywhere, and in
the PPLI and track packers the three other numbers go to `29` (printed as an
integer, so altitude/elevation), `2B` and `3C` (course and speed: the argument
order is alt, lat, lon, course, speed in `packAirPPLI`).

## Field id → column

| Field | J12.0 | J12.6 | J3.5 | J3.2/J3.3 | J2.2 | J2.0 | K05.01 | K05.19 | Meaning (confidence) |
|---|---|---|---|---|---|---|---|---|---|
| 01 | 1 | 1 | 1 | 1 | 1 | 1 | | | sender TN (certain) |
| 02 | 2 | | | | | | | | addressee TN (certain) |
| 09 | | | 2 | 2 | | | | | track TN (strong) |
| 0A | | | | | 16 | | 1 | 1 | sender id for K-series (strong) |
| 0F | 3 | | | | | | | | always `41`: mission assignment type? |
| 19 | 4 | 3 | | | | | | | |
| 10 | 5 | | | | | | | | text, empty in DCS's own J12.0 |
| 27 | 6 | 5 | 5 | 4 | 17 | 4 | 3 | 4 | latitude, `%.5f` (certain) |
| 28 | 7 | 6 | 6 | 5 | 18 | 5 | 4 | 5 | longitude (certain) |
| 2B | 8 | | 7 | 6 | 19 | 6 | 5 | 6 | course / heading (strong); J12.0 packer arg "a", tested with 5 |
| 3C | 9 | | 8 | 7 | 20 | 7 | 6 | 7 | speed (strong) |
| 04 | 10 | 7 | | | | | | | |
| 29 | 11 | 8 | 4 | 3 | 15 | 3 | 2 | 3 | elevation / altitude, ft, integer (strong); J12.0 quantises to 25 ft |
| 2A | 12 | | | | | | | | second elevation (J12.0 packer writes the same value) |
| 1A | 13 | 9 | 9 | 8 | | | | | |
| 1D | 14 | | 11 | 10 | | | | | J12.0 packer int "b", tested with 7 |
| 05 | 15 | 10 | | | | | | | |
| 06 | 16 | 11 | | | | | | | |
| 12 | 17 | | | | | | | | text, empty |
| 3E | 18 | | 14 | | | | | | text, empty |
| 2C, 2D | 19, 20 | | | | | | | | numbers, `0` |
| 39, 3A, 4E, 4F | 21-24 | | | | | | | | text, empty |
| 1B | | | 10 | 9 | 24 | 8 | 7 | | |
| 25 | | | 12 | 11 | 4 | 2 | | | |

K05.01 (ground PPLI) is fully known: in Transport.dll, DCS's ground vehicles
fill it with their TN (field `0A`, 4-digit decimal), altitude MSL in feet (`29`),
lat/lon, course in degrees (`2B`), ground speed in knots (`3C`) and a platform
code in field `1B` (5 for "SAM"/"SAM TR", 6 for "Tanks", else 0). The gateway
injects it for ATAK JTACs (README, "JTAC position on the TAD").

Empty cells: the message has no such field. J12.0 has 24 columns, J12.6 12,
J3.5 15, J2.2 40.

## What is still unknown, and how to find out

The meaning of J12.0 columns 3-5, 8-10, 13-24 can only be seen in the jet: what
the TAD, the MSN page and the MSG page show. The composer's **J12.0 LAB** field
(TGT/MSN only) overrides any of columns 3-24 for one send, e.g.
`8=69 14=3 17=ADA_SITE`, so each column can be tried from inside DCS against your
own jet. Good first tries: column 8 with the run-in heading, column 14 with 1-9,
columns 17/18 with short text.

The ATAK plugin's own JREAP-C J12.0 (real Link 16) is handled by the private
J/K add-on, not by this repository.
