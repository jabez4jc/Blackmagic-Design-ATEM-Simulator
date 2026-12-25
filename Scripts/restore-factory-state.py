#!/usr/bin/env python3
"""Puts the switcher recordings back to a new switcher's state.

    Scripts/restore-factory-state.py

The recordings come from working studios. This undoes what their owners had changed:
- input and output names ("5. Emily"). A switcher flags each input's names as factory names or not (InPr byte 26), so only
  the renamed ones change;
- what was on program and preview, keys and downstream keys on air, tied or masked, the next transition, transition rates
  and settings, key types, sources and settings, and SuperSource boxes;
- macros and stills, which a recording has the names of but not the contents, the recording file name, stream keys, and remote sources' keys
  and internet address;
- the names of the recording disks and of the clips on HyperDecks.
The factory values are the ones most recordings have. Aux outputs, multiviews, audio and cameras stay as recorded.
Run it after adding a recording; running it again changes nothing. SimulatorCheck fails on a recording that needs it.
"""
import pathlib
import struct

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


def commands(packet):
    """A packet's commands: title and data."""
    offset = 0
    while offset + 8 <= len(packet):
        length = int.from_bytes(packet[offset:offset + 2], "big")
        assert 8 <= length <= len(packet) - offset, "damaged recording"
        yield packet[offset:offset + 8], bytearray(packet[offset + 8:offset + length])
        offset += length


def u16(*values):
    return struct.pack(f">{len(values)}H", *(value & 0xffff for value in values))


# Fill from media player 1 and cut from its key, clip 50.0 %, gain 70.0 %, and masks at the frame's edges.
PLAYER_1, LUMA, EDGES = u16(3010, 3011), u16(500, 700) + b"\0", u16(9000, -9000, -16000, 16000)
# A DVE key: size x and y (UInt32), position x and y (Int32), rotation, border on, shadow, bevel, -, border widths,
# softnesses, bevel position, opacity, -, border colour, light direction and altitude, mask on, mask edges.
FULL_DVE = struct.pack(">IIiiI4B2H6B4H2B4H", 500, 500, 0, 0, 0, 1, 0, 0, 0, 50, 50, 0, 0, 0, 50, 100, 0, 0, 0, 1000, 360, 25, 0, 0, 0, 0, 0)
SMALL_DVE = struct.pack(">IIiiI4B2H6B4H2B4H", 200, 200, 12500, 7000, 0, 1, 0, 0, 0, 0, 20, 0, 0, 0, 0, 100, 0, 0, 0, 0, 360, 25, 0, 0, 0, 0, 0)
BOXES = [(-800, 450), (800, 450), (-800, -450), (800, -450)]


def factory(title, data, rate, pre_multiplied, small_dve):
    """What a new switcher has in a message: (offset, bytes) to write. `rate` is one second, in frames.

    Models differ in whether keys start pre-multiplied. Those whose DVE keys start small also start with soft wipes and
    pattern keys.
    """
    softness = 8300 if small_dve else 0
    if title in ("PrgI", "PrvI"):
        return [(2, u16(1))]
    if title == "TrSS":  # style, selection, next style, next selection: a mix of the background
        return [(1, b"\0\1\0\1")]
    if title == "TrPs":  # in transition, frames left, handle position
        return [(1, bytes([0, rate])), (4, u16(0))]
    if title in ("TMxP", "FtbP"):
        return [(1, bytes([rate]))]
    if title == "TDpP":  # rate, dip colour 1
        return [(1, bytes([rate])), (2, u16(2001))]
    if title == "TWpP":  # rate, pattern, border width, border source, symmetry, softness, position x and y, reverse, flip flop
        return [(1, bytes([rate, 6])), (4, u16(0, 2001, 5000, softness, 5000, 5000, 0))]
    if title == "TDvP":  # rate, logo rate, style, fill, cut, key on, pre-multiplied, clip, gain, inverted, reverse, flip flop
        return [(1, bytes([rate, rate, 28])), (4, PLAYER_1 + b"\1\1" + LUMA + b"\0\0")]
    if title == "TStP" and data[1] != 2:  # media player 1, …; from player 2 it's the example stinger that comes with the switcher
        return [(1, b"\1\1"), (4, LUMA), (10, u16(2, 73, 34, 5))]
    if title == "FtbS":  # black, in transition, frames left
        return [(1, bytes([0, 0, rate]))]
    if title == "KeOn":
        return [(2, b"\0")]
    if title in ("KeBP", "DskB"):
        at = 6 if title == "KeBP" else 2
        sources = [] if data[at:at + 4] in (u16(0, 0), PLAYER_1) else [(at, PLAYER_1)]
        # Key type luma, can be a DVE, can fly, not flying; mask off.
        return sources + ([(2, b"\0\1\1\0"), (10, b"\0"), (12, EDGES)] if title == "KeBP" else [])
    if title == "KeLm":
        return [(2, pre_multiplied), (4, LUMA)]
    if title == "KePt":  # pattern, size, symmetry, softness, position x and y, inverted
        return [(2, b"\6"), (4, u16(5000, 5000, softness, 5000, 5000) + b"\0")]
    if title == "KeDV" and data[4:24] not in (FULL_DVE[:20], SMALL_DVE[:20]):
        return [(4, SMALL_DVE if small_dve else FULL_DVE), (56, bytes([rate]))]
    if title == "DskS":  # on air, in transition, auto, towards on air, frames left
        return [(1, bytes([0, 0, 0, 1, rate]))]
    if title == "DskP":  # tied, rate, pre-multiplied, clip, gain, inverted, mask off
        return [(1, bytes([0, rate]) + pre_multiplied), (4, LUMA + b"\0" + EDGES)]
    if title == "SSrc":  # art fill and cut, in the background, pre-multiplied, clip, gain, inverted
        return [(2, PLAYER_1 + b"\0"), (8, LUMA)]
    if title == "SSBP":  # on, source, position, size, crop off, crop edges
        return [(2, b"\1"), (4, u16(0, *BOXES[data[1]], 500) + b"\0"), (14, u16(0, 0, 0, 0))]
    if title == "MvOv":  # labels and tally borders on
        return [(3, bytes([data[3] | 3]))]
    if title in ("TlIn", "TlSr"):  # input 1 on program and preview, nothing else
        count, size = int.from_bytes(data[:2], "big"), 3 if title == "TlSr" else 1
        first = lambda i: data[2 + i * 3:4 + i * 3] == u16(1) if size == 3 else i == 0
        return [(2 + i * size + size - 1, b"\3" if first(i) else b"\0") for i in range(count)]
    if title == "RMSu":
        return [(0, b"Untitled".ljust(128, b"\0"))] if text(data[:128]) != "Untitled" else []
    if title == "SRSU":  # stream key
        return [(576, bytes(512))]
    # The rest of a text's field can hold what was there before, so whole fields are written.
    if title == "RSis":  # internet address: one reserved for documentation
        return [(0, b"192.0.2.1".ljust(256, b"\0"))]
    if title == "RIMs":  # ID, key, name ("Remote Camera 1")
        name = text(data[68:132])
        return [(4, f"sim{name[-1]}-0000-0000-0000".encode().ljust(64, b"\0") + name.encode().ljust(64, b"\0"))]
    if title == "SAth":  # streaming user name and password
        return [(0, bytes(128))]
    if title == "RTMD" and text(data[10:74]) != "Internal":  # disk, time left, status, volume name
        return [(10, f"Disk {1 if data[:4] in (bytes(4), bytes([0, 0, 0, 1])) else 2}".encode().ljust(64, b"\0"))]
    if title == "RXCS":  # deck, clip, clip name
        return [(4, f"Clip {int.from_bytes(data[2:4], 'big') + 1}.mov".encode().ljust(64, b"\0"))]
    if title == "RXHI":  # deck, model
        return [(2, text(data[2:66]).encode().ljust(64, b"\0"))]
    if title == "RILo":  # ID, name, model
        return [(4, b"".join(text(data[at:at + 64]).encode().ljust(64, b"\0") for at in (4, 68)))]
    return []


for path in sorted(RECORDINGS.glob("*.data")):
    original = path.read_bytes().decode("ascii")
    lines = original.splitlines(keepends=True)
    packets = [list(commands(bytes.fromhex(line.strip()))) for line in lines]
    messages = [(header[4:].decode("latin1"), data) for packet in packets for header, data in packet]
    siblings = {int.from_bytes(d[:2], "big"): text(d[2:22]) for title, d in messages if title == "InPr" and d[26]}
    rate = next(d[1] for title, d in messages if title == "TDpP")
    name = text(next(d for title, d in messages if title == "_pin"))
    # The Production Studio 4Ks, Broadcast Studio 4K and Television Studio HD are the older ones.
    pre_multiplied = b"\0" if name.endswith(("Studio 4K", "Studio HD")) else b"\1"
    # These models' DVE keys start as a small picture in the corner, the others' at half size in the middle.
    small_dve = any(word in name for word in ("Mini", "SDI Extreme", "Studio 4K8", "Studio HD8"))
    assert rate in (25, 30), f"{path.stem}: a dip of {rate} frames isn't a factory rate, work out the rate here"
    changed = set()
    # Audio sources following video (AFV): on air only with input 1 now.
    follow = {bytes(d[8:16] + d[:2]) for title, d in messages if title == "FASP" and d[49] == 4} | {
        bytes(d[:2]) for title, d in messages if title == "AMIP" and d[8] == 2}
    # Newer switchers' keys remember a fill for each key type (KBfT). The Constellations send those messages unfilled.
    remembers = sorted(d[:3] for title, d in messages if title == "KBfT") == sorted(
        d[:2] + bytes([kind]) for title, d in messages if title == "KeBP" for kind in range(4))
    for title, data in messages:
        before = bytes(data)
        if title == "InPr" and not data[26]:
            source, old = int.from_bytes(data[:2], "big"), text(data[2:22])
            long, brief = default_names(source, old, siblings)
            data[2:27] = long.encode().ljust(20, b"\0") + brief.encode().ljust(4, b"\0") + b"\1"
        elif title == "MPfe" and data[4] and not text(data[24:]).startswith(("Example", "Stinger Example")):
            data[4:] = bytes(20)  # in use, hash, name length, name
        elif title == "MPrp" and data[2]:
            data[2:] = bytes(6)  # in use, unsupported steps, name and description lengths, name, description
        elif title == "KBfT" and remembers:  # luma from media player 1, chroma 4, pattern 1, DVE 1 or, for key 2, 2
            data[4:8 if data[2] == 0 else 6] = [PLAYER_1, u16(4), u16(1), u16(2 if data[1] == 1 else 1)][data[2]]
        elif title in ("FMTl", "AMTl"):  # count, then source, input and on-air light for each audio source
            start, size = (8, 11) if title == "FMTl" else (2, 3)
            for light in range(start + size - 1, start + int.from_bytes(data[:2], "big") * size, size):
                if bytes(data[light - size + 1:light]) in follow:
                    data[light] = data[light - 2:light] == u16(1)
        for offset, value in factory(title, data, rate, pre_multiplied, small_dve):
            assert offset + len(value) <= len(data), f"{path.stem}: {title} is too short"
            data[offset:offset + len(value)] = value
        if data != before:
            changed.add(title)
    if changed:
        print(f"{path.stem}: {' '.join(sorted(changed))}")
        path.write_bytes("".join(
            b"".join((len(data) + 8).to_bytes(2, "big") + header[2:] + data for header, data in packet).hex() + line[len(line.rstrip()):]
            for packet, line in zip(packets, lines)).encode("ascii"))
