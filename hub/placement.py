"""Where the Arma terrain sits on the DCS theatre (issue 41).

One setting, the mission's SRS_A3_Map.hpp (or the same values in the hub
config), used both ways: Arma positions are shifted onto the theatre on the
way in, and the jets' positions are shifted back for consumers that work in
the Arma frame. "Arma positions" are the lat/lon ArmaTAK's projection gives.
Keep lua/armatak_placement.lua in step with this file.
"""
from __future__ import annotations

import math
import os
import re
from dataclasses import dataclass
from typing import Optional

WORLD_RE = re.compile(r"^[A-Za-z0-9_]{1,64}$")
POINT_RE = re.compile(r"<point\b[^>]*>")


@dataclass(frozen=True)
class Placement:
    world: str          # Arma worldName, lower case
    mode: int           # ArmaTAK projection mode the shift was made with
    dlat: float         # degrees added to an Arma position to reach the theatre
    dlon: float

    @property
    def frame(self) -> str:
        return "arma:" + self.world

    def check_world(self, coord_frame: str) -> Optional[str]:
        """None, or why an 'arma[:world]' position cannot be placed."""
        _, _, world = str(coord_frame).partition(":")
        if world and world.lower() != self.world:
            return f"position is on {world}, the mission placement is for {self.world}"
        return None

    def to_dcs(self, lat: float, lon: float) -> tuple[float, float]:
        return round(lat + self.dlat, 7), round(lon + self.dlon, 7)

    def to_arma(self, lat: float, lon: float) -> tuple[float, float]:
        return round(lat - self.dlat, 7), round(lon - self.dlon, 7)

    def shift_cot(self, xml: str, to_dcs: bool) -> str:
        """The event with its <point> moved; other attributes are kept."""
        move = self.to_dcs if to_dcs else self.to_arma

        def point(m: re.Match) -> str:
            tag = m.group(0)
            lat = re.search(r"""\blat\s*=\s*(["'])(.*?)\1""", tag)
            lon = re.search(r"""\blon\s*=\s*(["'])(.*?)\1""", tag)
            try:
                a, b = float(lat.group(2)), float(lon.group(2))
            except (AttributeError, ValueError):
                return tag
            if not (math.isfinite(a) and math.isfinite(b)):
                return tag
            a, b = move(a, b)
            for found, value in sorted(((lat, a), (lon, b)), key=lambda f: -f[0].start()):
                tag = tag[:found.start(2)] + f"{value:.7f}" + tag[found.end(2):]
            return tag

        return POINT_RE.sub(point, xml, count=1)


def make(world, mode, shift) -> Placement:
    """Checked placement; ValueError says what is wrong."""
    if not isinstance(world, str) or not WORLD_RE.match(world):
        raise ValueError("placement: world must be the Arma worldName")
    if int(mode) not in (0, 1):
        raise ValueError("placement: mode must be 0 or 1")
    if not isinstance(shift, (list, tuple)) or len(shift) != 2:
        raise ValueError("placement: shift must be {latitude, longitude} in degrees")
    dlat, dlon = float(shift[0]), float(shift[1])
    if not (abs(dlat) <= 180 and abs(dlon) <= 360):
        raise ValueError("placement: shift out of range")
    return Placement(world.lower(), int(mode), dlat, dlon)


def parse_hpp(text: str) -> Placement:
    """SRS-A3's SRS_A3_Map.hpp:  class SRS_A3_Map { world = "..."; mode = 0; shift[] = {"..",".."}; };"""
    text = re.sub(r"//[^\n]*|/\*.*?\*/", "", text, flags=re.S)
    start = re.search(r"class\s+SRS_A3_Map\s*\{", text)
    body = text[start.end():] if start else ""
    world = re.search(r'\bworld\s*=\s*"([^"]*)"\s*;', body)
    mode = re.search(r"\bmode\s*=\s*(\d+)\s*;", body)
    shift = re.search(r'\bshift\[\]\s*=\s*\{\s*"?([-+\d.eE]+)"?\s*,\s*"?([-+\d.eE]+)"?\s*\}\s*;', body)
    if not (world and mode and shift):
        raise ValueError("placement: not an SRS_A3_Map.hpp (needs class SRS_A3_Map with world, mode and shift[])")
    return make(world.group(1), int(mode.group(1)), [shift.group(1), shift.group(2)])


def load(cfg: Optional[dict], base_dir: str = "") -> Optional[Placement]:
    """The hub's [placement] table: `file` (the mission's SRS_A3_Map.hpp) or
    `world`, `mode`, `shift`. None when nothing is set."""
    cfg = cfg or {}
    path = cfg.get("file")
    if path:
        if cfg.get("world") or cfg.get("shift"):
            raise ValueError("placement: set either file or world/shift, not both")
        with open(os.path.join(base_dir, path), encoding="utf-8-sig") as f:
            return parse_hpp(f.read())
    if not cfg.get("world") and not cfg.get("shift"):
        return None
    return make(cfg.get("world"), cfg.get("mode", 0), cfg.get("shift"))
