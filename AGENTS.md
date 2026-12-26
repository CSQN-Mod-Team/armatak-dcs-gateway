# For AI sessions

Read [CONTRIBUTING.md](CONTRIBUTING.md) first. Its rules on branches, pull
requests and releases apply to you as well.

## What pilots and TAK users see

The code already does these. Keep them working when you change the code named
here, and ask the maintainer before you change one.

| Rule | Where it lives |
|---|---|
| A 9-line's distance (line 3) is in nautical miles. The one exception is a helicopter munition, which is in kilometres, from a battle position (BP) or a keyhole. The Apache shows it in km. | `line3_metres` in `lua/armatak_sadl_format.lua`, `lua/armatak_link_in.lua`, `nine_line_texts` in `lua/armatak_idm.lua` |
| A jet shows on TAK maps as the aircraft it is, unless `cot_output.type` says otherwise. | `lua/armatak_cot_out.lua` |

Still to be checked in a jet: the distance in a helicopter 9-line that starts
from a BP. The gateway reads it as kilometres.

ArmaTAK reads line 3 the same way, in `line3_metres` in
`src/dcs_bridge.rs`. Change both or neither.

The gateway, ArmaTAK and SRS-A3 each have to work without the others.
