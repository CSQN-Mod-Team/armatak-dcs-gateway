"""Builds tests\\suite\\armatak_suite.miz: the EPLRS test mission (A-10C II client,
unit id 1) plus air-start client slots for the other supported aircraft:

    unit id 1   A-10C_2          "Player"
    unit id 11  FA-18C_hornet    "Suite Hornet"
    unit id 12  F-16C_50         "Suite Viper"
    unit id 13  AH-64D_BLK_II    "Suite Apache"

  python tests\\suite\\make_suite_mission.py

The unit tables are the minimum DCS needs; the jets take their default datalink
settings. Re-run after changing sadl_eplrs_test.miz.
"""
import os
import zipfile

HERE = os.path.dirname(os.path.abspath(__file__))
BASE = os.path.join(HERE, '..', 'sadl_eplrs_test.miz')
OUT = os.path.join(HERE, 'armatak_suite.miz')

GROUP = '''[{idx}] =
{{
    ["modulation"] = 0,
    ["tasks"] = {{}},
    ["radioSet"] = false,
    ["task"] = "CAS",
    ["uncontrolled"] = false,
    ["route"] =
    {{
        ["points"] =
        {{
            [1] =
            {{
                ["alt"] = {alt},
                ["action"] = "{action}",
                ["alt_type"] = "{alt_type}",
                ["speed"] = {speed},
                ["task"] = {{ ["id"] = "ComboTask", ["params"] = {{ ["tasks"] = {{}} }} }},
                ["type"] = "{wptype}",
                ["ETA"] = 0,
                ["ETA_locked"] = true,
                ["y"] = {y},
                ["x"] = {x},
                ["name"] = "",
                ["speed_locked"] = true,
                ["formation_template"] = "",
            }},
            [2] =
            {{
                ["alt"] = {alt},
                ["action"] = "Turning Point",
                ["alt_type"] = "{alt_type}",
                ["speed"] = {speed},
                ["task"] = {{ ["id"] = "ComboTask", ["params"] = {{ ["tasks"] = {{}} }} }},
                ["type"] = "Turning Point",
                ["ETA"] = 0,
                ["ETA_locked"] = false,
                ["y"] = {y2},
                ["x"] = {x},
                ["name"] = "",
                ["speed_locked"] = true,
                ["formation_template"] = "",
            }},
        }},
    }},
    ["groupId"] = {gid},
    ["hidden"] = false,
    ["units"] =
    {{
        [1] =
        {{
            ["alt"] = {alt},
            ["alt_type"] = "{alt_type}",
            ["skill"] = "Client",
            ["speed"] = {speed},
            ["type"] = "{type}",
            ["unitId"] = {uid},
            ["psi"] = -1.5707963267949,
            ["onboard_num"] = "{num}",
            ["y"] = {y},
            ["x"] = {x},
            ["name"] = "{name}",
            ["payload"] = {{ ["pylons"] = {{}}, ["fuel"] = {fuel}, ["flare"] = 30, ["chaff"] = 30, ["gun"] = 100 }},
            ["heading"] = 1.5707963267949,
            ["callsign"] = {{ [1] = {cs}, [2] = 1, [3] = 1, ["name"] = "{csname}11" }},
        }},
    }},
    ["y"] = {y},
    ["x"] = {x},
    ["name"] = "{name}",
    ["communication"] = true,
    ["start_time"] = 0,
    ["uncontrollable"] = false,
    ["frequency"] = {freq},
}}, -- end of [{idx}]
'''

# The A-10C II starts at x -284045, y 703011, heading east at 6000 m.
# The Apache starts on the ground with engines running, beside the EPLRS vehicles:
# with nobody on the controls an air-started helicopter crashes within seconds.
SLOTS = [
    dict(cat='plane', idx=2, gid=11, uid=11, type='FA-18C_hornet', name='Suite Hornet', num='311', alt=5000, alt_type='BARO', speed=200,
         x=-290000, y=703000, fuel=4900, cs=1, csname='Enfield', freq=305),
    dict(cat='plane', idx=3, gid=12, uid=12, type='F-16C_50', name='Suite Viper', num='412', alt=5500, alt_type='BARO', speed=200,
         x=-296000, y=703000, fuel=3249, cs=2, csname='Springfield', freq=305),
    dict(cat='helicopter', idx=1, gid=13, uid=13, type='AH-64D_BLK_II', name='Suite Apache', num='513', alt=0, alt_type='BARO', speed=0,
         action='From Ground Area Hot', wptype='TakeOffGroundHot', x=-285500, y=713300, fuel=1438, cs=3, csname='Uzi', freq=127.5),
]


def main():
    zin = zipfile.ZipFile(BASE)
    m = zin.read('mission').decode('utf-8')
    end_group = '\t\t\t\t\t\t}, -- end of ["group"]\n\t\t\t\t\t}, -- end of ["plane"]\n'
    assert m.count(end_group) == 1, 'base mission layout changed'
    planes = ''.join(GROUP.format(y2=s['y'] + 60000, **dict(dict(action='Turning Point', wptype='Turning Point'), **s)) for s in SLOTS if s['cat'] == 'plane')
    helis = ''.join(GROUP.format(y2=s['y'] + 60000, **dict(dict(action='Turning Point', wptype='Turning Point'), **s)) for s in SLOTS if s['cat'] == 'helicopter')
    m = m.replace(end_group, planes + end_group + '\t\t\t\t\t["helicopter"] =\n{\n["group"] =\n{\n' + helis
                  + '}, -- end of ["group"]\n}, -- end of ["helicopter"]\n')
    with zipfile.ZipFile(OUT, 'w', zipfile.ZIP_DEFLATED) as zout:
        for i in zin.infolist():
            zout.writestr(i.filename, m.encode('utf-8') if i.filename == 'mission' else zin.read(i.filename))
    print('wrote', OUT, os.path.getsize(OUT), 'bytes')


if __name__ == '__main__':
    main()
