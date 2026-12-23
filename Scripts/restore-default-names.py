#!/usr/bin/env python3
"""Puts back the factory names of the inputs and outputs in the switcher recordings.

    Scripts/restore-default-names.py

The recordings come from working studios, whose owners had renamed inputs ("5. Emily"). A switcher flags each input's
names as factory names or not (InPr byte 26), so only the renamed ones are changed, in place. Run it after adding a
recording; running it again changes nothing. SimulatorCheck fails on a recording with renamed inputs.
"""
import pathlib

RECORDINGS = pathlib.Path(__file__).resolve().parent.parent / "Sources/Simulation/Recordings"


def short(prefixes, number):
    """CAM1 … CAM9, CM10 …: four characters at most."""
    return f"{prefixes[0]}{number}" if number < 10 else f"{prefixes[1]}{number}"


def default_names(source, long, siblings):
    """The factory long and short name of a source; `siblings` are the recording's sources that still have theirs.

    Every pattern here is what recordings with untouched names have for the same source.
    """
    if source == 0:
        return "Black", "BLK"
    if 1 <= source <= 40:
        return f"Camera {source}", short(("CAM", "CM"), source)
    if source == 6000:
        return "SuperSource", "SSRC"
    if 8001 <= source <= 8099:
        n = source - 8000
        # Constellations call them outputs, the other switchers with renamed ones auxiliaries.
        if any(name.startswith("Output ") for s, name in siblings.items() if 8001 <= s <= 8099):
            return f"Output {n}", short(("OUT", "OT"), n)
        return f"Auxiliary {n}", short(("AUX", "AX"), n)
    if source == 9001:
        return "Multi View", "MVW"
    if 10010 <= source <= 10041:
        me, preview = (source - 10000) // 10, source % 10
        if preview:
            return f"ME {me} PVW", f"PVW{me}"
        # Newer firmware says "ME 2", older "ME 2 PGM".
        plain = any(name == f"ME {(s - 10000) // 10}" for s, name in siblings.items())
        return f"ME {me}" if plain else f"ME {me} PGM", f"M/E{me}"
    raise SystemExit(f"No factory name known for source {source} ({long!r}): add it to default_names")


def text(data):
    return data.split(b"\0")[0].decode("utf-8", "replace")


def inputs(packet):
    """Where each InPr command's data starts: source (2), long name (20), short name (4), names are factory names (1), …"""
    offset = 0
    while offset + 8 <= len(packet):
        length = int.from_bytes(packet[offset:offset + 2], "big")
        if length < 8 or offset + length > len(packet):
            break
        if packet[offset + 4:offset + 8] == b"InPr" and length >= 8 + 27:
            yield offset + 8
        offset += length


for path in sorted(RECORDINGS.glob("*.data")):
    original = path.read_bytes().decode("ascii")
    lines = original.splitlines(keepends=True)
    packets = [bytearray.fromhex(line.strip()) for line in lines]
    found = [(packet, at) for packet in packets for at in inputs(packet)]
    siblings = {int.from_bytes(p[at:at + 2], "big"): text(p[at + 2:at + 22]) for p, at in found if p[at + 26]}
    for packet, at in found:
        if packet[at + 26]:
            continue
        source, old = int.from_bytes(packet[at:at + 2], "big"), text(packet[at + 2:at + 22])
        long, brief = default_names(source, old, siblings)
        packet[at + 2:at + 22] = long.encode().ljust(20, b"\0")
        packet[at + 22:at + 26] = brief.encode().ljust(4, b"\0")
        packet[at + 26] = 1
        print(f"{path.stem}: {source} {old!r} -> {long!r} ({brief})")
    changed = "".join(packet.hex() + line[len(line.rstrip()):] for packet, line in zip(packets, lines))
    if changed.lower() != original.lower():
        path.write_bytes(changed.encode("ascii"))
