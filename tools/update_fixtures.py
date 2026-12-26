"""Keep the wire fixtures the same in both repos (docs/WIRE.md).

usage: python tools/update_fixtures.py <ArmaTAK checkout>

Copies ArmaTAK's request datagrams here and this repo's replies to ArmaTAK,
and says what changed. Then run both test suites and commit what differs.
"""
import pathlib
import shutil
import sys

FOLDER = pathlib.Path("tests/fixtures/dcs")


def sync(src: pathlib.Path, dst: pathlib.Path) -> list:
    files = {p.name: p for p in src.glob("*.json")}
    if not files:
        raise SystemExit(f"no fixtures in {src}")
    dst.mkdir(parents=True, exist_ok=True)
    changed = []
    for old in dst.glob("*.json"):
        if old.name not in files:
            # not deleted: it may come from a pull request not merged yet
            changed.append(f"only in {dst}: {old.name}")
    for name, path in sorted(files.items()):
        out = dst / name
        # line endings differ between checkouts; only a real change counts
        if not out.exists() or out.read_bytes().replace(b"\r\n", b"\n") != path.read_bytes().replace(b"\r\n", b"\n"):
            shutil.copyfile(path, out)
            changed.append(f"wrote {out}")
    return changed


def main(argv):
    if len(argv) != 1:
        raise SystemExit(__doc__)
    here = pathlib.Path(__file__).resolve().parent.parent
    other = pathlib.Path(argv[0])
    changed = sync(other / FOLDER / "requests", here / FOLDER / "requests")
    changed += sync(here / FOLDER / "replies", other / FOLDER / "replies")
    print("\n".join(changed) or "both repos already match")


if __name__ == "__main__":
    main(sys.argv[1:])
