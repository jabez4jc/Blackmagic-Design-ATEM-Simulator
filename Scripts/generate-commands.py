#!/usr/bin/env python3
"""Generates Sources/Simulation/Generated/Commands.swift from Sofie atem-connection's command definitions.

    Scripts/generate-commands.py <path to an atem-connection checkout>

A switcher answers each settings command (for example `CTWp`, wipe settings) by changing the fields the command's
mask selects in the matching state message (`TWpP`) and sending that message to every controller. atem-connection
describes both sides as TypeScript classes: the settings command writes `this.properties.<field>` at byte offsets and
lists its mask bits in `MaskFlags`; the state message reads `<field>: rawCommand.read…(<offset>)`. This script pairs
the two by field name and emits the byte ranges, so the simulator can apply any settings command without
hand-written code per command. Commands whose layout depends on the protocol version are emitted once per version.
"""
import re
import subprocess
import sys
from pathlib import Path

SIZES = {"8": 1, "16": 2, "32": 4, "64": 8}
VERSIONS = {  # atem-connection's ProtocolVersion, as 0xMMMMmmmm
    "V7_2": 0x00020016, "V7_5_2": 0x0002001B, "V8_0": 0x0002001C, "V8_0_1": 0x0002001D,
    "V8_1_1": 0x0002001E, "V9_4": 0x0002001F, "V9_6": 0x00020020,
}
WRITE = re.compile(r"buffer\.write(?:U?[Ii]nt|Uint|BigInt|BigUInt)(8|16|32|64)(?:BE)?\((.*),\s*(\d+)\)\s*$")
WRITE_STRING = re.compile(r"buffer\.write\(this\.properties\.(\w+)[^,]*,\s*(\d+),\s*(\d+)")
READ_FIELD = re.compile(r"^\s*(\w+):.*?rawCommand\.read(?:U?[Ii]nt|Uint|BigInt|BigUInt)(8|16|32|64)(?:BE)?\((\d+)\)")
READ_BYTE_PAIR = re.compile(r"^\s*(\w+):\s*\(rawCommand\.readUInt8\((\d+)\)\s*<<\s*8\)\s*\|\s*\(?rawCommand\.readUInt8\(\d+\)")
READ_STRING = re.compile(r"^\s*(\w+):\s*(?:Util\.)?bufToNullTerminatedString\(rawCommand,\s*(\d+),\s*(\d+)\)")
# Handled by hand in Sources/Simulation: data transfers, multiview, and commands that start a behaviour.
HAND_WRITTEN = {"FTDa", "LOCK", "CMvP", "CMvI", "CMvO", "SaMw", "StMw", "VuMo", "MvBC", "VuMS", "CTPs", "Time"}
# Index fields atem-connection keeps among the properties (multiview windows, SuperSource boxes, the locked store),
# or reads at a version-dependent offset (SSBP: SuperSource, box from protocol 2.28).
INDEX = {title: [(0, 1), (1, 1)] for title in ("MvIn", "MvOv", "VuMC", "SaMw", "StMw", "SSBP", "SSSB")}
INDEX["LKST"] = [(0, 2)]
INDEX["STAB"] = []  # symmetric: both bitrates are properties, not an index
INDEX["TlIn"] = []  # tally by input: not in atem-connection, which reads only TlSr
# Commands whose fields also appear in another state message of the same folder.
TARGETS = {"CKMs": "KeBP"}
READ_INDEX = re.compile(r"const (\w+) = rawCommand\.read(?:U?[Ii]nt|Uint|BigInt|BigUInt)(8|16|32|64)(?:BE)?\((\d+)\)")


def classes(source):
    starts = [m.start() for m in re.finditer(r"export class \w+", source)]
    for start, end in zip(starts, starts[1:] + [len(source)]):
        block = source[start:end]
        raw = re.search(r"rawName = '(\w{4})'", block)
        if not raw:
            continue
        version = re.search(r"minimumVersion = ProtocolVersion\.(\w+)", block)
        yield {"title": raw.group(1), "version": VERSIONS[version.group(1)] if version else 0, "block": block}


def setting(block):
    """Mask, index and fields written by a settings command, or None when it isn't a plain field-per-offset command."""
    body = re.search(r"serialize\((.*?)\)\s*:\s*Buffer\s*\{(.*?)\n\t\}", block, re.S)
    if not body or body.group(1).strip():  # serialize(version) changes layout per version: handled by hand
        return None
    flags = {}
    masks = re.search(r"MaskFlags = \{(.*?)\}", block, re.S)
    if masks:
        for name, value in re.findall(r"(\w+):\s*([^,\n]+)", masks.group(1)):
            shift = re.fullmatch(r"1\s*<<\s*(\d+)", value.strip())
            flags[name] = 1 << int(shift.group(1)) if shift else int(value.strip(), 0)
    mask, index, fields = None, [], {}
    for line in body.group(2).splitlines():
        line = line.strip()
        if m := WRITE_STRING.search(line):
            fields[m.group(1)] = (int(m.group(2)), int(m.group(3)))
        elif m := WRITE.search(line):
            value, offset, size = m.group(2), int(m.group(3)), SIZES[m.group(1)]
            if "this.flag" in value:
                mask = (offset, size)
            elif p := re.search(r"this\.properties\.(\w+)", value):
                fields[p.group(1)] = (offset, size)
            elif i := re.fullmatch(r"this\.(\w+)", value.strip()):
                index.append((i.group(1), offset, size))
    if not fields:
        return None
    return {"mask": mask, "flags": flags, "index": index, "fields": fields}


def state(block):
    body = re.search(r"static deserialize\((.*?)\n\t\}", block, re.S)
    if not body:
        return None
    # The index fields (mix effect, keyer, input …) are the constructor arguments before the properties.
    construct = re.search(r"return new \w+\(([^)]*)\)", body.group(1))
    arguments = [a.strip() for a in construct.group(1).split(",")] if construct else []
    index, fields = [], {}
    for line in body.group(1).splitlines():
        if (m := READ_INDEX.search(line)) and m.group(1) in arguments[:-1]:
            index.append((m.group(1), int(m.group(3)), SIZES[m.group(2)]))
        elif m := READ_BYTE_PAIR.search(line):  # (readUInt8(n) << 8) | readUInt8(n + 1): a 16-bit field
            fields[m.group(1)] = (int(m.group(2)), 2)
        elif m := READ_STRING.search(line):
            fields[m.group(1)] = (int(m.group(2)), int(m.group(3)))
        elif m := READ_FIELD.search(line):
            fields.setdefault(m.group(1), (int(m.group(3)), SIZES[m.group(2)]))
    return {"index": index, "fields": fields}


def main(root):
    commit = subprocess.run(["git", "-C", root, "rev-parse", "--short", "HEAD"], capture_output=True, text=True).stdout.strip()
    settings, indexes = [], {}
    paths = [p for p in sorted(Path(root, "src", "commands").rglob("*.ts")) if "__tests__" not in p.parts]
    found = {p: list(classes(p.read_text())) for p in paths}
    states = {p: [(c, s) for c in found[p] if (s := state(c["block"]))] for p in paths}
    for p in paths:
        for c, s in states[p]:
            indexes.setdefault(c["title"], {})[c["version"]] = INDEX.get(c["title"], [(o, n) for _, o, n in s["index"]])
    # State messages atem-connection doesn't parse, from every protocol version.
    for title in ("TlIn",):
        indexes.setdefault(title, {0: INDEX[title]})
    # Each layout of a message applies from its minimum protocol version until the next layout's.
    versions = {}
    for p in paths:
        for c in found[p]:
            kind = "state" if state(c["block"]) else "set"
            versions.setdefault((kind, c["title"]), set()).add(c["version"])
    def until(key, version):
        return min([v for v in versions.get(key, ()) if v > version], default=0xFFFFFFFF)

    for path in paths:
        # The state message is usually in the same file. Otherwise look in the same folder, but only at messages that
        # have every field the command writes: a lone `rate` would otherwise match every transition's settings.
        nearby = [x for p in paths if p.parent == path.parent and p != path for x in states[p]]
        for c in found[path]:
            w = setting(c["block"])
            if not w or c["title"] in HAND_WRITTEN or "DataTransfer" in path.parts:
                continue
            candidates = [(t, s) for t, s in states[path] if any(f in s["fields"] for f in w["fields"])]
            candidates = candidates or [(t, s) for t, s in nearby if all(f in s["fields"] for f in w["fields"])]
            if c["title"] in TARGETS:
                candidates = [(t, s) for t, s in candidates if t["title"] == TARGETS[c["title"]]]
            for target, s in candidates:
                shared = [f for f in w["fields"] if f in s["fields"]]
                index = []
                for position, (name, offset, size) in enumerate(w["index"]):
                    # By name, else by position; else the index listed by hand in INDEX (fields atem-connection keeps among the properties).
                    listed = [(None, o, n) for o, n in INDEX.get(target["title"], [])]
                    match = next((x for x in s["index"] if x[0] == name), s["index"][position] if position < len(s["index"]) else None)
                    match = match or (listed[position] if position < len(listed) else None)
                    if match:
                        index.append((offset, match[1], min(size, match[2])))
                fields = [(w["flags"].get(f), w["fields"][f], s["fields"][f]) for f in shared]
                low = max(c["version"], target["version"])
                high = min(until(("set", c["title"]), c["version"]), until(("state", target["title"]), target["version"]))
                if low < high:
                    settings.append((c["title"], target["title"], low, high, w["mask"], index, fields, path.relative_to(root)))

    out = [
        f"// Generated by Scripts/generate-commands.py from Sofie atem-connection {commit} (MIT). Do not edit.",
        "// Each settings command copies the fields its mask selects into its state message; see SwitcherState.swift.",
        "",
        "extension SettingCommand {",
        "\tstatic let generated: [SettingCommand] = [",
    ]
    slot = lambda r: f"Slot({r[0]}, {r[1]})"
    for title, target, low, high, mask, index, fields, source in settings:
        masked = ", ".join(f"Field(bit: {'nil' if b is None else b}, set: {slot(s)}, state: {slot(t)})" for b, s, t in fields)
        pairs = ", ".join(f"Pair(set: {o}, state: {t}, size: {n})" for o, t, n in index)
        out.append(f"\t\t// {source}")
        out.append(f"\t\tSettingCommand(\"{title}\", state: \"{target}\", protocols: 0x{low:08x} ..< 0x{high:08x}, mask: {slot(mask) if mask else 'nil'},")
        out.append(f"\t\t\tindex: [{pairs}],")
        out.append(f"\t\t\tfields: [{masked}]),")
    out += ["\t]", "}", "", "extension SwitcherState {", "\t/// Byte ranges that identify one instance of each state message (mix effect, keyer, input …), by minimum protocol version.",
            "\tstatic let generatedIndex: [String: [UInt32: [Slot]]] = ["]
    for title in sorted(indexes):
        variants = ", ".join(f"0x{v:08x}: [{', '.join(slot(r) for r in ranges)}]" for v, ranges in sorted(indexes[title].items()))
        out.append(f"\t\t\"{title}\": [{variants}],")
    out += ["\t]", "}", ""]
    target = Path(__file__).resolve().parent.parent / "Sources/Simulation/Generated/Commands.swift"
    target.parent.mkdir(exist_ok=True)
    target.write_text("\n".join(out))
    print(f"{len(settings)} settings commands, {len(indexes)} state messages → {target}")


if __name__ == "__main__":
    main(sys.argv[1])
