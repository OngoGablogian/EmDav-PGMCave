#!/usr/bin/env python3
"""
pack_pgm.py - cross-platform ROM builder for the PGMCave core (Ongo.PGMCave)
and EmDav's IGS PolyGame Master openFPGA cores on the Analogue Pocket.
It needs nothing beyond the Python standard library (3.8 or newer) and runs
on Windows, macOS and Linux.

Usage
    python3 pack_pgm.py ROM_FOLDER              EmDav's PGM cores (not PGMCave)
    python3 pack_pgm.py ROM_FOLDER -c           only the games for the PGMCave core
    python3 pack_pgm.py ROM_FOLDER -o /Volumes/POCKET
    python3 pack_pgm.py                         ask for the ROM folder

ROM_FOLDER holds your MAME ZIPs (games, parents, pgm.zip); sub-folders are
searched and chips are matched by CRC32, so merged/split/non-merged sets all
work. The output goes to "PGM Pocket Output" next to this script (or -o),
laid out like the SD card. With -c: the .rom files for PGMCave (platform
igspgmcave) in Assets/igspgmcave/common; its menu entries and saves come with
its release. Without -c: every game for EmDav's PGM cores (platform igspgm),
.rom files in Assets/igspgm/common and a menu entry (instance JSON) per game
in Assets/igspgm/<core>, including plain entries for the CAVE games in EmDav's
stock Cave core. Results are written to pack-results.json.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import sys
import uuid
import zipfile
import zlib
import xml.etree.ElementTree as ET
from collections import Counter

__version__ = "2.0.0"

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))

NVRAM_BYTES = 0x20000   # PGM work RAM, saved as nonvolatile slot 2

# Independently verified Demon Front image the packed file must match.
DEMON_FRONT_SHA256 = "3a591b6818532713b10ce90b147e84c68db20d6e367400610c1287cf8b55af89"

# ---------------------------------------------------------------------------
# Pocket profiles (one openFPGA core per profile).
#
# Board ID = first byte of ROM index 0 in the MRA ("SYSTEM INFO" part).
# The board -> profile split mirrors EmDav's releases (Assets/igspgm/*).
# platform: the core's platform_ids entry, which names its Assets/ and Saves/
# folders (igspgm unless given).
# memory_writes follow the same release JSONs:
#   0xF0000020 = packed file size        (write_size)
#   0xF0000024 = region DIP byte         (write_region)
#   0xF0000028 = PGM DIPs 5-8            (write_dip)
# nvram: the core keeps work RAM as nonvolatile slot 2 (PGMCave), so the
# instance JSON names the save file (<set>.sav) and MAME's default NVRAM (MRA
# rom index 8) becomes the first save.
# bitstream: the core folder holds several bitstreams (core.json "cores"), so
# each entry selects its own with core_select; PGMCave's folder has
# pgmcave.rbf_r (0) and beestorm.rbf_r (1).
# also: write the game's entries into another core folder too, with this
# profile's contents, selecting that folder's bitstream with this id (Bee Storm
# runs in both EmDav's own Bee Storm core and PGMCave).
# mirror: write the game's entries into another core folder too, with that
# core's own contents (the CAVE games also go to EmDav's stock Cave core, which
# has no save slot, bitstream choice or DIPs 5-8). A profile with no boards
# is only reached this way.
# Size limits come from each core's data.json (they are re-read from
# ../Cores when the script runs from inside the release folder).
# ---------------------------------------------------------------------------
PROFILES = {
    "EmDav.IGSPGMClassic":   dict(label="Classic",     boards={0x00, 0x09, 0x0A},             size_max=0x04000000, write_size=True,  write_region=False, upper=True),
    "EmDav.PGMType1":        dict(label="Type 1",      boards=set(),                          size_max=0x03F24053, write_size=True,  write_region=True,  upper=False),
    "EmDav.IGSPGMType2":     dict(label="Type 2",      boards={0x0D, 0x0E, 0x10, 0x11, 0x12}, size_max=0x05224100, write_size=True,  write_region=False, upper=False),
    "EmDav.PGMBeeStorm":     dict(label="Bee Storm",   boards={0x0F},                         size_max=0x05224100, write_size=True,  write_region=False, upper=False, also={"Ongo.PGMCave": 1}),
    "EmDav.IGSPGM":          dict(label="Demon Front", boards={0x13},                         size_exact=0x03C2405C, write_size=False, write_region=False, upper=False),
    "EmDav.IGSPGMGladiator": dict(label="Gladiator",   boards={0x14},                         size_exact=0x03AA405C, write_size=False, write_region=False, upper=False),
    "EmDav.IGSPGMType3":     dict(label="Type 3",      boards={0x15, 0x19, 0x1A},             write_size=False, write_region=False, upper=False),
    "EmDav.PGMCave":         dict(label="Cave (EmDav)", boards=set(),                         size_max=0x02C24053, write_size=True,  write_region=True,  upper=False),
    "Ongo.PGMCave":          dict(label="PGMCave",     boards={0x16, 0x17, 0x18},             size_max=0x02C24053, write_size=True,  write_region=True,  upper=False, nvram=True, bitstream=0, write_dip=True,
                                  platform="igspgmcave", mirror=("EmDav.PGMCave",)),
    "Ongo.PGM":              dict(label="PGM",         boards={0x0B, 0x0C, 0x1C, 0x1D},       size_max=0x03F24053, write_size=True,  write_region=True,  upper=False, nvram=True, bitstream=0, write_dip=True,
                                  platform="pgm", mirror=("EmDav.PGMType1",)),
}
DEFAULT_PLATFORM = "igspgm"


# This repo's core, for -c: the same script serves PGMCave (Ongo.PGMCave) and
# the PGM core (Ongo.PGM); only this line differs between the two repos.
THIS_CORE = "Ongo.PGMCave"
CAVE_CORE = THIS_CORE          # (older name, used below)
# Cores whose menu entries and saves come with their own releases: a full run
# (without -c) writes none of them, only EmDav's cores.
OWN_CORES = {"Ongo.PGMCave", "Ongo.PGM"}
# Core folders whose menu entries get their game's MRA next to them, with the
# same name (<title>.mra beside <title>.json), so updaters can build the .rom
# with an MRA tool (the .rom is plain MRA output).
MRA_CORES = set(OWN_CORES)
DEFAULT_OUTPUT = os.path.join(SCRIPT_DIR, "PGM Pocket Output")
NOT_WORKING_DIR = "not_working"   # manifests/not_working: skipped unless --include-not-working


class PackError(Exception):
    pass


# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------
def to_int(value, what="number"):
    """Parse like JavaScript Number(): '0x..' hex or plain decimal."""
    s = str(value).strip()
    try:
        return int(s, 16) if s.lower().startswith("0x") else int(s, 10)
    except ValueError:
        raise PackError("Invalid %s %r" % (what, value))


def sha256(data):
    return hashlib.sha256(data).hexdigest()


def crc_hex(n):
    return "%08x" % (n & 0xFFFFFFFF)


def log(*a):
    print(*a, flush=True)


def err(*a):
    print(*a, file=sys.stderr, flush=True)


def load_core_limits(cores_dirs):
    """Refresh PROFILES size limits from Cores/*/data.json.
    For each core the first folder in cores_dirs that has its data.json wins."""
    for core, prof in PROFILES.items():
        slots = None
        for cores_dir in cores_dirs:
            path = os.path.join(cores_dir, core, "data.json") if cores_dir else ""
            try:
                with open(path, encoding="utf-8") as fh:
                    slots = json.load(fh)["data"]["data_slots"]
                break
            except (OSError, ValueError, KeyError, TypeError):
                continue
        if slots is None:
            continue
        for slot in slots:
            if slot.get("id") == 1:
                prof.pop("size_max", None)
                prof.pop("size_exact", None)
                if "size_exact" in slot:
                    prof["size_exact"] = int(slot["size_exact"], 16)
                if "size_maximum" in slot:
                    prof["size_max"] = int(slot["size_maximum"], 16)


# ---------------------------------------------------------------------------
# MRA reading
# ---------------------------------------------------------------------------
def read_part(node):
    part = {"kind": node.tag}
    part.update(node.attrib)
    if node.tag == "interleave":
        part["parts"] = [read_part(p) for p in node.findall("part")]
    else:
        part["text"] = "".join(node.itertext())
    return part


def read_patch(node):
    """A <patch offset="..."> element, as MiSTer applies it: hex bytes written
    over the assembled ROM at that offset (operation="xor" XORs them in)."""
    offset = to_int(node.get("offset"), "patch offset")
    hexstr = re.sub(r"[\s,]", "", "".join(node.itertext()))
    if not re.fullmatch(r"(?:[0-9a-fA-F]{2})+", hexstr):
        raise PackError("Invalid patch data at 0x%X" % offset)
    return {"offset": offset, "data": bytes.fromhex(hexstr), "xor": node.get("operation") == "xor"}


def apply_patches(assembled, patches):
    if not patches:
        return assembled
    out = bytearray(assembled)
    for p in patches:
        start, data = p["offset"], p["data"]
        if start < 0 or start + len(data) > len(out):
            raise PackError("Patch at 0x%X runs past the end of the ROM" % start)
        if p["xor"]:
            out[start:start + len(data)] = bytes(x ^ y for x, y in zip(out[start:start + len(data)], data))
        else:
            out[start:start + len(data)] = data
    return bytes(out)


def parse_switch_info(root):
    sw = root.find("switches")
    default = (sw.get("default") if sw is not None else "") or ""
    region_dip = None
    if sw is not None:
        for dip in sw.findall("dip"):
            if (dip.get("name") or "").strip().lower() == "region":
                ids = [x.strip() for x in (dip.get("ids") or "").split(",")]
                vals = dip.get("values")
                vals = [to_int(v) for v in vals.split(",")] if vals else list(range(len(ids)))
                region_dip = dict(zip(ids, vals))
    return default, region_dip


def read_manifests(root_dir):
    rows, problems = [], []
    paths = []
    for dirpath, dirnames, filenames in os.walk(root_dir):
        dirnames.sort()
        for fn in sorted(filenames):
            if fn.lower().endswith(".mra"):
                paths.append(os.path.join(dirpath, fn))
    for path in paths:
        rel = os.path.relpath(path, root_dir)
        try:
            root = ET.parse(path).getroot()
            rom = root.find("rom[@index='0']")
            if rom is None:
                raise PackError("ROM 0 missing")
            default, region_dip = parse_switch_info(root)
            nv = root.find("rom[@index='8']")
            rows.append({
                "set": (root.findtext("setname") or "").strip(),
                "title": (root.findtext("name") or "").strip(),
                "manifest": rel,
                "path": path,
                "archives": (rom.get("zip") or "").split("|"),
                "parts": [read_part(p) for p in rom if p.tag != "patch"],
                "patches": [read_patch(p) for p in rom if p.tag == "patch"],
                "nv_parts": [read_part(p) for p in nv] if nv is not None else [],
                "switches": default,
                "region_dip": region_dip,
            })
        except (ET.ParseError, PackError) as e:
            problems.append({"manifest": rel, "status": "invalid", "reason": "MRA: %s" % e})
            err("INVALID", rel, e)
    return rows, problems


# ---------------------------------------------------------------------------
# ZIP index
# ---------------------------------------------------------------------------
class ZipIndex:
    def __init__(self, archive_dirs, recursive=False):
        self.entries = []
        self._open = {}
        for adir in archive_dirs:
            for path in self._zip_paths(adir, recursive):
                try:
                    zf = zipfile.ZipFile(path)
                except (zipfile.BadZipFile, OSError) as e:
                    raise PackError("Invalid ZIP %s: %s" % (path, e))
                self._open[path] = zf
                zipname = os.path.basename(path).lower()
                for info in zf.infolist():
                    if info.is_dir():
                        continue
                    self.entries.append({
                        "file": path,
                        "zip": zipname,
                        "name": info.filename.replace("\\", "/").rsplit("/", 1)[-1].lower(),
                        "crc": crc_hex(info.CRC),
                        "length": info.file_size,
                        "info": info,
                    })
        self._cache = {}

    @staticmethod
    def _zip_paths(adir, recursive):
        if recursive:
            for dirpath, dirnames, filenames in os.walk(adir):
                dirnames.sort()
                for fn in sorted(filenames):
                    if fn.lower().endswith(".zip"):
                        yield os.path.join(dirpath, fn)
        else:
            for fn in sorted(os.listdir(adir)):
                p = os.path.join(adir, fn)
                if fn.lower().endswith(".zip") and os.path.isfile(p):
                    yield p

    def read(self, entry):
        key = (entry["file"], entry["info"].filename)
        if key in self._cache:
            return self._cache[key]
        try:
            data = self._open[entry["file"]].read(entry["info"])
        except (zipfile.BadZipFile, NotImplementedError, zlib.error, OSError) as e:
            raise PackError("Damaged chip %s (%s)" % (entry["name"], e))
        if len(data) != entry["length"] or crc_hex(zlib.crc32(data)) != entry["crc"]:
            raise PackError("Damaged chip " + entry["name"])
        self._cache[key] = data
        return data

    def clear_cache(self):
        self._cache.clear()

    def close(self):
        for zf in self._open.values():
            zf.close()


def leaves(m):
    out = []
    for p in m["parts"]:
        for q in (p.get("parts") or [p]):
            if q.get("name"):
                out.append(q)
    return out


def nv_leaves(m):
    return [p for p in m.get("nv_parts", []) if p["kind"] == "part" and p.get("name")]


def build_checksums(manifests):
    sums = {}
    for m in manifests:
        for p in leaves(m) + nv_leaves(m):
            if p.get("crc"):
                sums.setdefault(p["name"].lower(), set()).add(p["crc"].lower())
    return sums


def resolve_chip(p, m, index, checksums):
    name = p["name"].lower()
    refs = checksums.get(name)
    expected = (p.get("crc") or "").lower() or (next(iter(refs)) if refs and len(refs) == 1 else None)
    scopes = [a.lower() for a in m["archives"]]
    if expected:
        cands = [e for e in index.entries if e["crc"] == expected]
    else:
        cands = [e for e in index.entries if e["zip"] in scopes and e["name"] == name]
        if len({e["crc"] for e in cands}) > 1:
            raise PackError("Ambiguous reference " + p["name"])
    cands.sort(key=lambda e: (e["zip"] not in scopes, e["name"] != name))
    if not cands:
        raise PackError(p["name"] + (" [%s]" % expected if expected else " [no reference CRC]"))
    return cands[0]


def part_bytes(p, selected, index):
    if p["kind"] == "interleave":
        sub = p.get("parts") or []
        if p.get("output") != "16" or len(sub) != 2 or sorted(x.get("map") for x in sub) != ["01", "10"]:
            raise PackError("Unsupported lane map")
        a, b = (part_bytes(next(x for x in sub if x.get("map") == lane), selected, index) for lane in ("01", "10"))
        if len(a) != len(b):
            raise PackError("Unequal byte lanes")
        out = bytearray(len(a) * 2)
        out[0::2] = a
        out[1::2] = b
        return bytes(out)
    if p["kind"] != "part":
        raise PackError("Unexpected element " + p["kind"])
    if p.get("name"):
        whole = index.read(selected[id(p)])
        start = to_int(p.get("offset", 0), "offset")
        end = start + to_int(p["length"], "length") if p.get("length") else len(whole)
        if start < 0 or end < start or end > len(whole):
            raise PackError("Invalid slice " + p["name"])
        return whole[start:end]
    hexstr = re.sub(r"\s", "", p.get("text") or "")
    if not re.fullmatch(r"(?:[0-9a-fA-F]{2})+", hexstr):
        raise PackError("Invalid inline data")
    data = bytes.fromhex(hexstr)
    repeat = to_int(p.get("repeat", 1), "repeat")
    if repeat < 1:
        raise PackError("Invalid repeat")
    return data * repeat


def parse_regions(assembled):
    regions, i = [], 2
    while i < len(assembled):
        if i + 9 > len(assembled):
            raise PackError("Truncated region header at %d" % i)
        rid = assembled[i]
        size = int.from_bytes(assembled[i + 1:i + 5], "big")
        base = int.from_bytes(assembled[i + 5:i + 9], "big")
        if rid > 10 or not size or i + 9 + size > len(assembled):
            raise PackError("Invalid region at %d ID %d size %d" % (i, rid, size))
        regions.append({"id": rid, "size": size, "base": base})
        i += 9 + size
    return regions


def output_stem(m):
    # The MRA's set name is the .rom file name, as with other MRA tools. (Both
    # Puzzli 2 MRAs were "puzzli2" in MAME; the Taiwan one's set name is
    # "puzzli2-tw" here so every tool names it the way its menu entry loads it.)
    return m["set"]


def load_reference_hashes(path):
    refs = {}
    if path and os.path.isfile(path):
        with open(path, encoding="utf-8") as fh:
            for line in fh:
                parts = line.split()
                if len(parts) >= 2 and re.fullmatch(r"[0-9a-fA-F]{64}", parts[0]):
                    refs[parts[1].lstrip("*").lower()] = parts[0].lower()
    return refs


# ---------------------------------------------------------------------------
# Pocket instance JSONs
# ---------------------------------------------------------------------------
def manifest_layout(m):
    """Board ID and packed size, computed from the MRA's headers alone."""
    first = next((p for p in m["parts"] if p["kind"] == "part" and not p.get("name")), None)
    if first is None:
        raise PackError("No system info part")
    hdr = bytes.fromhex(re.sub(r"\s", "", first["text"]))
    if len(hdr) != 2:
        raise PackError("Unexpected system info part")
    size = 2
    for p in m["parts"]:
        if p["kind"] == "part" and not p.get("name") and p is not first and not p.get("repeat"):
            b = re.sub(r"\s", "", p.get("text") or "")
            if len(b) == 18:
                size += 9 + int(b[2:10], 16)
    return hdr[0], hdr[1], size


# Sets that go to another core than their board ID says. The DoDonPachi
# Dai-Ou-Jou location test is a plain PGM board (board ID 0, like the Classic
# games), but it is a CAVE game, so it goes in the CAVE core.
SET_PROFILE = {
    "ddpdojp": "Ongo.PGMCave",
    # The three CAVE bootlegs are the only vertical games on these boards, and
    # Ongo.PGM has no Screen Rotation, so they stay out of it (planned for
    # PGMCave instead). Until then they only get EmDav's own cores' entries.
    "ddpdojblkbl": "EmDav.PGMType1",      # DOJ Black Label on a KOV Super Heroes board
    "espgalbl": "EmDav.IGSPGMClassic",    # Espgaluda bootleg (plain PGM board)
    "ketbl": "EmDav.IGSPGMClassic",       # Ketsui bootleg (plain PGM board)
}


def profile_for(board, setname=None):
    if setname in SET_PROFILE:
        core = SET_PROFILE[setname]
        return core, PROFILES[core]
    for core, prof in PROFILES.items():
        if board in prof["boards"]:
            return core, prof
    return None, None


def region_byte(m):
    """0xF0000024 value: the MRA's default region DIP (byte 2 of switches),
    with Taiwan picked for '(…, TW)' titles as the release does for Puzzli 2."""
    sw = (m.get("switches") or "").strip()
    value = int(sw[2:4], 16) if re.fullmatch(r"[0-9a-fA-F]{4,}", sw) else 0xFF
    dip = m.get("region_dip") or {}
    if re.search(r"\bTW\b|Taiwan", m["title"]) and "Taiwan" in dip:
        value = dip["Taiwan"]
    return value


def dip_hi(m):
    """0xF0000028 value (PGMCave): PGM DIP switches 5-8 that are On in the
    MRA's default (bits 7:4, 1 = On). MRA DIP bits are inverted (0 = switch
    On), e.g. the Espgaluda save hack's default "7fff" turns DIP 8 on."""
    sw = (m.get("switches") or "").strip()
    value = int(sw[0:2], 16) if re.fullmatch(r"[0-9a-fA-F]{2,}", sw) else 0xFF
    return ~value & 0xF0


def check_profile_size(prof, size):
    if "size_exact" in prof and size != prof["size_exact"]:
        return "packed size 0x%08X but profile needs exactly 0x%08X" % (size, prof["size_exact"])
    if "size_max" in prof and size > prof["size_max"]:
        return "packed size 0x%08X exceeds profile limit 0x%08X" % (size, prof["size_max"])
    return None


def instance_json(m, stem, size, prof, bitstream=None, save_slot=None):
    fmt = "0x%08X" if prof["upper"] else "0x%08x"
    writes = []
    if prof["write_size"]:
        writes.append({"address": "0xF0000020", "data": fmt % size})
    if prof["write_region"]:
        writes.append({"address": "0xF0000024", "data": fmt % region_byte(m)})
    if prof.get("write_dip"):
        # Written by every entry (usually 0) so it never carries over.
        writes.append({"address": "0xF0000028", "data": fmt % dip_hi(m)})
    return {"instance": {
        "magic": "APF_VER_1",
        "core_select": ({"id": bitstream, "select": True} if bitstream is not None
                        else {"id": 0, "select": False}),
        # Data files are in Assets/<platform>/common. The Pocket assumes this
        # when it's missing, but the openFPGA validator requires the field.
        "data_path": "",
        "data_slots": [{"id": 1, "filename": stem + ".rom"}] +
                      ([{"id": 2, "filename": stem + ".sav"}]
                       if (prof.get("nvram") if save_slot is None else save_slot) else []),
        "memory_writes": writes,
    }}


def safe_filename(title):
    """Menu label -> file name that is valid on exFAT/FAT32 (the Pocket's SD card)."""
    name = title.replace("???", "unk").replace(": ", " - ").replace("/", ".")
    name = re.sub(r'[<>:"\\|?*\x00-\x1f]', "", name)
    name = re.sub(r"\s+", " ", name).strip().rstrip(".")
    return name or "untitled"


def existing_rom_refs(assets_dir):
    """Map core folder -> {rom filename (lower case): [JSON paths that load it,
    relative to the core folder, e.g. '_alternatives/Ketsui ... .json']}."""
    refs = {}
    if not os.path.isdir(assets_dir):
        return refs
    for core in sorted(os.listdir(assets_dir)):
        cdir = os.path.join(assets_dir, core)
        if not os.path.isdir(cdir) or core == "common":
            continue
        found = []
        for dirpath, dirnames, filenames in os.walk(cdir):
            dirnames.sort()
            found += [os.path.relpath(os.path.join(dirpath, f), cdir) for f in sorted(filenames)]
        for fn in found:
            if not fn.lower().endswith(".json"):
                continue
            try:
                with open(os.path.join(cdir, fn), encoding="utf-8") as fh:
                    slots = json.load(fh)["instance"]["data_slots"]
                for s in slots:
                    refs.setdefault(core, {}).setdefault(s.get("filename", "").lower(), []).append(fn)
            except (OSError, ValueError, KeyError, TypeError, AttributeError):
                pass
    return refs


# Sets whose MRA is an alternative but whose menu entry stays in the core's main
# folder, next to the parent sets (versions players most often look for).
MAIN_FOLDER_SETS = {
    "ddpdoj",      # DoDonPachi Dai-Ou-Jou (Japan, 2002.04.05.Master Ver, 68k Label V101)
    "ddpdojblue",  # DoDonPachi Dai-Ou-Jou - Blue Label Arrange
    "ddpdojblk",   # DoDonPachi Dai-Ou-Jou Black Label (Japan, 2002.10.07.Black Ver, newer)
    "ketikd",      # Ketsui - Kizuna Jigoku Tachi (IKD 2007 Special - 2007 Cave Matsuri Version)
}


def json_name(m):
    """Menu entry path in its core folder: the MRA's file name, e.g.
    'Ketsui - Kizuna Jigoku Tachi (2003.01.01. Master Ver.).json'. Parent sets
    (MRAs at the top of manifests/) and MAIN_FOLDER_SETS go in the core folder
    itself; every other set goes in its '_alternatives' subfolder, as the
    MiSTer MRAs are laid out."""
    stem = os.path.splitext(os.path.basename(m["manifest"]))[0]
    name = safe_filename(stem) + ".json"
    parent = os.path.dirname(m["manifest"]) == ""
    if parent or m["set"] in MAIN_FOLDER_SETS:
        return name
    return os.path.join("_alternatives", name)


def platform_of(core):
    return PROFILES[core].get("platform", DEFAULT_PLATFORM)


def game_folders(m, only_core=None, skip_core=None):
    """Every core folder that gets the game: [(folder, contents profile,
    folder profile, bitstream)], its own core first, then "also" and "mirror"
    folders. Only only_core, if given; never skip_core. Raises PackError for
    a bad MRA."""
    board, _variant, _ = manifest_layout(m)
    core, prof = profile_for(board, m["set"])
    if not core:
        return []
    folders = [(core, prof, prof, prof.get("bitstream"))]
    folders += [(o, prof, PROFILES[o], b) for o, b in prof.get("also", {}).items()]
    folders += [(o, PROFILES[o], PROFILES[o], PROFILES[o].get("bitstream")) for o in prof.get("mirror", ())]
    return [f for f in folders if (not only_core or f[0] == only_core) and f[0] not in (skip_core or ())]


def write_instance(dest, refs, m, stem, size, force=False, rename_only=False, only_core=None, skip_core=None):
    """Create or rename the menu entry for one game, in its core folder and in
    the "also" and "mirror" folders of its profile (only in only_core, if
    given; never in skip_core). Returns the (status, detail) of the first
    entry written."""
    board, _variant, _ = manifest_layout(m)
    if not profile_for(board, m["set"])[0]:
        return "no-profile", "board ID 0x%02X has no Pocket profile" % board
    result = None
    for folder, prof, limits, bitstream in game_folders(m, only_core, skip_core):
        r = write_one(dest, refs, m, stem, size, folder, prof, limits, bitstream, force, rename_only)
        result = result or r
    return result or ("skipped", "not for " + (only_core or "these cores"))


def for_cave_core(m):
    """True if the game has a menu entry in PGMCave's folder."""
    try:
        return bool(game_folders(m, CAVE_CORE))
    except PackError:
        return False


def is_not_working(m):
    return m["manifest"].replace("\\", "/").split("/")[0] == NOT_WORKING_DIR


def only_for_cave_core(m):
    """True if PGMCave is the only core folder the game goes in (none today:
    every CAVE game also goes to EmDav's stock Cave core)."""
    try:
        folders = game_folders(m)
    except PackError:
        return False
    return bool(folders) and all(f[0] == CAVE_CORE for f in folders)


def remove_stray_entries(dest, refs, manifests):
    """Delete menu entries for a game from a core folder that no longer takes
    it, e.g. Bee Storm entries left in EmDav.PGMCave by an install from before
    PGMCave had its own core folder (they select a bitstream EmDav's stock
    Cave core does not have). Only core folders this script writes to, and only
    entries for games it knows. Returns how many were deleted."""
    allowed = {}
    for m in manifests:
        try:
            allowed[(output_stem(m) + ".rom").lower()] = {f[0] for f in game_folders(m)}
        except PackError:
            continue
    removed = 0
    for core, roms in refs.items():
        if core not in PROFILES:
            continue
        cdir = os.path.join(dest, "Assets", platform_of(core), core)
        for romfile, names in roms.items():
            if romfile not in allowed or core in allowed[romfile]:
                continue
            for name in list(names):
                try:
                    os.unlink(os.path.join(cdir, name))
                    removed += 1
                except OSError:
                    pass
                drop_mra(cdir, name)
                names.remove(name)
    return removed


def mra_beside(json_path):
    return os.path.splitext(json_path)[0] + ".mra"


def sync_mra(m, json_path):
    """Put the game's MRA next to its menu entry (same name), if it isn't
    there already or differs."""
    target = mra_beside(json_path)
    with open(m["path"], "rb") as fh:
        data = fh.read()
    try:
        with open(target, "rb") as fh:
            if fh.read() == data:
                return
    except OSError:
        pass
    os.makedirs(os.path.dirname(target), exist_ok=True)
    with open(target, "wb") as fh:
        fh.write(data)


def drop_mra(cdir, json_name_):
    """Delete the MRA beside a menu entry that was renamed, moved or removed."""
    try:
        os.unlink(mra_beside(os.path.join(cdir, json_name_)))
    except OSError:
        pass


def write_one(dest, refs, m, stem, size, core, prof, limits, bitstream, force, rename_only):
    """One menu entry in one core folder. prof decides the entry's contents,
    limits (the folder's own profile) the size it accepts."""
    problem = check_profile_size(limits, size)
    if problem:
        return "too-large", problem
    romfile = (stem + ".rom").lower()
    cdir = os.path.join(dest, "Assets", platform_of(core), core)
    name = json_name(m)
    path = os.path.join(cdir, name)
    current = refs.setdefault(core, {}).setdefault(romfile, [])
    old = [fn for fn in current if fn != name]
    status = "exists" if name in current else None
    if not force and status is None and old:
        # Rename an existing entry (e.g. the release's short name) to the MRA
        # name, or move it into or out of _alternatives, keeping its contents.
        os.makedirs(os.path.dirname(path), exist_ok=True)
        os.replace(os.path.join(cdir, old[0]), path)
        drop_mra(cdir, old[0])
        current.remove(old[0])
        current.append(name)
        status = "renamed"
        old = old[1:]
    for fn in old:
        # Leftover duplicates pointing at the same .rom would show the game twice.
        os.unlink(os.path.join(cdir, fn))
        drop_mra(cdir, fn)
        current.remove(fn)
    if core in MRA_CORES:
        sync_mra(m, path)
    # An entry in a folder whose data.json has the NVRAM slot always names its
    # own save file, even if its own bitstream has no NVRAM yet (Bee Storm in
    # PGMCave's folder): an entry without slot 2 leaves the Pocket's slot 2 on
    # the previous game's save, and quitting then writes this bitstream's
    # answer (zeros) over that game's save.
    save_slot = bool(prof.get("nvram") or limits.get("nvram"))
    if status and not force and entry_outdated(path, prof, bitstream, save_slot):
        # Entry from a release or an older packer: add or drop the NVRAM save
        # slot, DIP 5-8 write or bitstream selection to match the core.
        status = None
        force_update = True
    else:
        force_update = False
    if status and not force:
        return status, os.path.join(core, name)
    if rename_only and not force_update:
        return "absent", os.path.join(core, name)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8", newline="\n") as fh:
        json.dump(instance_json(m, stem, size, prof, bitstream, save_slot), fh, indent=2)
        fh.write("\n")
    if name not in current:
        current.append(name)
    return ("updated" if force_update else "written"), os.path.join(core, name)


def entry_outdated(path, prof, bitstream, save_slot):
    """True if an existing entry's NVRAM save slot, DIP 5-8 write or bitstream
    selection does not match its core (e.g. a PGMCave entry copied into EmDav's
    stock Cave folder, or an entry from before PGMCave had them)."""
    if save_slot != has_save_slot(path):
        return True
    if bool(prof.get("write_dip")) != has_write(path, "0xF0000028"):
        return True
    try:
        with open(path, encoding="utf-8") as fh:
            sel = json.load(fh)["instance"].get("core_select") or {}
        if bitstream is None:
            return sel.get("select") is True
        return not (sel.get("select") is True and int(str(sel.get("id")), 0) == bitstream)
    except (OSError, ValueError, KeyError, TypeError, AttributeError):
        return True


def has_write(path, address):
    try:
        with open(path, encoding="utf-8") as fh:
            writes = json.load(fh)["instance"].get("memory_writes") or []
        return any(int(str(w.get("address")), 0) == int(address, 0) for w in writes)
    except (OSError, ValueError, KeyError, TypeError, AttributeError):
        return False


def has_save_slot(path):
    try:
        with open(path, encoding="utf-8") as fh:
            slots = json.load(fh)["instance"]["data_slots"]
        return any(s.get("id") == 2 for s in slots)
    except (OSError, ValueError, KeyError, TypeError, AttributeError):
        return False


def write_default_save(m, stem, index, checksums, saves_dir):
    """Write the game's first save: MAME's default NVRAM (MRA rom index 8), or
    a blank (all-zero) image for games without one. The Pocket only writes a
    nonvolatile slot back to a file that already exists, so every game needs
    one. An existing save is never touched. Returns a short status string."""
    path = os.path.join(saves_dir, stem + ".sav")
    if os.path.exists(path):
        return "kept existing save"
    if not m.get("nv_parts"):
        os.makedirs(saves_dir, exist_ok=True)
        with open(path, "xb") as fh:
            fh.write(bytes(NVRAM_BYTES))
        return "blank NVRAM written"
    nvm = dict(m, parts=m["nv_parts"])
    try:
        selected = {id(p): resolve_chip(p, nvm, index, checksums) for p in nv_leaves(m)}
        data = b"".join(part_bytes(p, selected, index) for p in m["nv_parts"])
    except PackError as e:
        return "no default NVRAM (%s)" % e
    finally:
        index.clear_cache()
    if len(data) != NVRAM_BYTES:
        return "default NVRAM is %d bytes, expected %d; skipped" % (len(data), NVRAM_BYTES)
    os.makedirs(saves_dir, exist_ok=True)
    temp = "%s.%s.tmp" % (path, uuid.uuid4())
    with open(temp, "xb") as fh:
        fh.write(data)
    os.replace(temp, path)
    return "default NVRAM written"


# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------
# Size limits come from the core's data.json when the script runs from the
# repo (tools/rom_builder, next to dist/Cores) or from a folder next to
# Cores/; otherwise the built-in PROFILES limits are used.
CORES_DIRS = [os.path.normpath(os.path.join(SCRIPT_DIR, "..", "Cores")),
              os.path.normpath(os.path.join(SCRIPT_DIR, "..", "..", "dist", "Cores"))]


def clean_path(text):
    """Accept paths pasted or dragged into a terminal (quotes, '\\ ' escapes, ~)."""
    text = text.strip()
    if len(text) >= 2 and text[0] == text[-1] and text[0] in "'\"":
        text = text[1:-1]
    elif os.sep == "/":
        text = re.sub(r"\\(.)", r"\1", text)
    return os.path.expanduser(text)


def main(argv=None):
    ap = argparse.ArgumentParser(
        prog="pack_pgm.py",
        usage="%(prog)s [ROM_FOLDER] [-o OUTPUT] [-c] [options]",
        description="Build Analogue Pocket games for PGMCave and EmDav's IGS PGM cores from your MAME ZIPs.",
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog=(
            "examples:\n"
            "  python3 pack_pgm.py ~/MAME/roms                     EmDav's PGM cores (not PGMCave)\n"
            "  python3 pack_pgm.py ~/MAME/roms -c                  only PGMCave's games\n"
            "  python3 pack_pgm.py ~/MAME/roms -o /Volumes/POCKET  straight onto the SD card\n"
            "  python3 pack_pgm.py                                 ask for the ROM folder\n"
            "\n"
            "The output is laid out like the SD card: copy what's inside it to the card's\n"
            "root. With -c it holds only the .rom files for PGMCave (CAVE games and\n"
            "DoDonPachi II - Bee Storm), whose menu entries and saves come with the core's\n"
            "release. Without -c it holds the .rom files and a menu entry for each game\n"
            "for EmDav's PGM cores, and nothing for PGMCave."))
    ap.add_argument("roms", nargs="?", metavar="ROM_FOLDER",
                    help="folder with your PGM ZIPs: games, parents and pgm.zip (sub-folders are searched too)")
    ap.add_argument("-o", "--output", metavar="OUTPUT",
                    help='where to write (an SD card root or any folder; default: "%s" next to this script)'
                    % os.path.basename(DEFAULT_OUTPUT))
    ap.add_argument("-c", "--cave", action="store_true",
                    help="only the games for PGMCave (CAVE games and DoDonPachi II - Bee Storm), .rom files only")
    ap.add_argument("--only", nargs="+", metavar="SET", help="only build these sets, e.g. --only ddp3 ket")
    ap.add_argument("--force", action="store_true", help="replace .rom files and menu entries that already exist")
    adv = ap.add_argument_group("advanced")
    adv.add_argument("--json-only", action="store_true",
                     help="only write menu entries (with -c, only PGMCave's); no ROMs needed")
    adv.add_argument("--include-oversize", action="store_true",
                     help="also build sets too large for their Pocket profile (they will not load)")
    adv.add_argument("--include-not-working", action="store_true",
                     help="also build the games in manifests/not_working (known not to work on the Pocket)")
    adv.add_argument("--manifests", default=os.path.join(SCRIPT_DIR, "manifests"), help=argparse.SUPPRESS)
    adv.add_argument("--hashes", default=os.path.join(SCRIPT_DIR, "ROM-SHA256.txt"), help=argparse.SUPPRESS)
    adv.add_argument("--cores", action="append", default=None, help=argparse.SUPPRESS)
    adv.add_argument("--version", action="version", version="%(prog)s " + __version__)
    args = ap.parse_args(argv)

    if not args.json_only and not args.roms:
        if not sys.stdin.isatty():
            ap.error("give the folder with your PGM ZIPs")
        try:
            args.roms = input("Folder with your PGM ZIPs (you can drag it here): ")
        except EOFError:
            args.roms = ""
        if not args.roms.strip():
            ap.error("no ROM folder given")
    if args.roms:
        args.roms = clean_path(args.roms)
        if not os.path.isdir(args.roms):
            ap.error("ROM folder not found: %s" % args.roms)
    dest = clean_path(args.output) if args.output else DEFAULT_OUTPUT
    if args.output and not os.path.isdir(dest):
        ap.error("output folder not found: %s" % dest)
    if not os.path.isdir(args.manifests):
        ap.error("manifests folder not found next to the script: %s" % args.manifests)
    os.makedirs(dest, exist_ok=True)

    # -c is PGMCave only; without it, every one of EmDav's cores but not
    # PGMCave (its menu entries and saves come with its release).
    only_core = CAVE_CORE if args.cave else None
    skip_core = None if args.cave else OWN_CORES
    platforms = sorted({platform_of(c) for c in PROFILES} | {DEFAULT_PLATFORM})

    def rom_dir(platform):
        return os.path.join(dest, "Assets", platform, "common")

    def saves_dir(platform):
        return os.path.join(dest, "Saves", platform, "common")

    load_core_limits(args.cores or CORES_DIRS)
    manifests, problems = read_manifests(args.manifests)
    checksums = build_checksums(manifests)  # from every manifest, before --only
    if not args.include_not_working:
        skipped = [m for m in manifests if is_not_working(m)]
        manifests = [m for m in manifests if not is_not_working(m)]
        if skipped and not args.cave:
            log("Skipping %d games known not to work on the Pocket (manifests/%s): %s" % (
                len(skipped), NOT_WORKING_DIR, " ".join(m["set"] for m in skipped)))
    if args.cave:
        manifests = [m for m in manifests if for_cave_core(m)]
        problems = []
    else:
        manifests = [m for m in manifests if not only_for_cave_core(m)]
    all_manifests = list(manifests)
    if args.only:
        wanted = {s.lower() for s in args.only}
        manifests = [m for m in manifests if m["set"].lower() in wanted or output_stem(m).lower() in wanted]
        problems = []
        if not manifests:
            err("No game matches --only", " ".join(args.only))
            return 1

    refs = {}
    for platform in platforms:
        refs.update(existing_rom_refs(os.path.join(dest, "Assets", platform)))
    # Rename every existing menu entry to its MRA name, built this run or not.
    # Entries for the NVRAM cores also gain the save slot here. With -c the
    # menu entries and saves come with the core's release, so none are touched.
    fixed = Counter()
    for m in ([] if args.cave else all_manifests):
        try:
            _, _, size = manifest_layout(m)
            fixed[write_instance(dest, refs, m, output_stem(m), size, rename_only=True,
                                 skip_core=skip_core)[0]] += 1
        except (PackError, OSError):
            pass
    if fixed["renamed"]:
        log("Renamed %d menu entries to their MRA names" % fixed["renamed"])
    if fixed["updated"]:
        log("Updated %d existing menu entries (NVRAM save slot, DIP write or bitstream selection)" % fixed["updated"])
    stray = 0 if args.cave else remove_stray_entries(dest, refs, all_manifests)
    if stray:
        log("Removed %d menu entries from core folders that no longer run those games" % stray)

    if args.json_only:
        counts = Counter()
        for m in manifests:
            try:
                _, _, size = manifest_layout(m)
                status, detail = write_instance(dest, refs, m, output_stem(m), size, args.force,
                                                only_core=only_core, skip_core=skip_core)
            except PackError as e:
                status, detail = "invalid", str(e)
            counts[status] += 1
            if status not in ("exists",):
                log("%-10s %-12s %s" % (status.upper(), output_stem(m), detail))
        log("Totals", dict(counts))
        return 0

    reference = load_reference_hashes(args.hashes)
    index = ZipIndex([args.roms], recursive=True)

    # Default NVRAM saves for every game that has one, built this run or not.
    # Only the small .nv files are read; existing saves are never touched.
    # A game needs a first save on each platform where a core folder it is
    # written into keeps NVRAM (Bee Storm in PGMCave's folder too).
    nv_saves, save_platforms = {}, set()
    for m in ([] if args.cave else all_manifests):
        try:
            _, _, size = manifest_layout(m)
            folders = game_folders(m, skip_core=skip_core)
        except PackError:
            continue
        for platform in sorted({platform_of(f) for f, _p, limits, _b in folders
                                if limits.get("nvram") and not check_profile_size(limits, size)}):
            status = write_default_save(m, output_stem(m), index, checksums, saves_dir(platform))
            nv_saves.setdefault(output_stem(m), status)
            if status != "kept existing save":
                nv_saves[output_stem(m)] = status
            save_platforms.add(platform)
    written = sorted(k for k, v in nv_saves.items() if v == "default NVRAM written")
    blank = sorted(k for k, v in nv_saves.items() if v == "blank NVRAM written")
    if written:
        log("Wrote %d default NVRAM saves: %s" % (len(written), " ".join(written)))
    if blank:
        log("Wrote %d blank NVRAM saves: %s" % (len(blank), " ".join(blank)))
    written += blank
    log("Found %d files in %d ZIPs; %d games to build" % (len(index.entries), len(index._open), len(manifests)))

    order = {"theglad": 0, "dmnfrnt": 1}
    ordered = sorted(manifests, key=lambda m: order.get(m["set"], 2))
    rows, used = list(problems), set()
    invalid = len(problems)
    try:
        for m in ordered:
            row = {"set": m["set"], "title": m["title"], "manifest": m["manifest"]}
            try:
                board, _variant, size = manifest_layout(m)
            except PackError:
                board, size = None, None
            core, prof = profile_for(board, m["set"]) if board is not None else (None, None)
            problem = check_profile_size(prof, size) if prof else None
            if problem and not args.include_oversize:
                rows.append(dict(row, status="unsupported", profile=core, reason=problem))
                continue
            selected, missing = {}, []
            for p in leaves(m):
                try:
                    selected[id(p)] = resolve_chip(p, m, index, checksums)
                except PackError as e:
                    missing.append(str(e))
            if missing:
                rows.append(dict(row, status="missing", missing=missing))
                continue
            temp = None
            try:
                assembled = apply_patches(b"".join(part_bytes(p, selected, index) for p in m["parts"]),
                                          m.get("patches"))
                index.clear_cache()
                regions = parse_regions(assembled)
                digest = sha256(assembled)
                if m["set"] == "dmnfrnt" and digest != DEMON_FRONT_SHA256:
                    raise PackError("Mismatch against independently verified Demon Front")
                stem = output_stem(m)
                if not re.fullmatch(r"[a-z0-9_-]+", stem) or stem in used:
                    raise PackError("Duplicate or invalid output stem " + stem)
                used.add(stem)
                fname = stem + ".rom"
                expected = reference.get(fname)
                if expected and expected != digest:
                    raise PackError("SHA-256 %s does not match ROM-SHA256.txt (%s)" % (digest, expected))
                # The .rom goes to the common folder of the platform of each
                # core folder this run writes for the game: igspgmcave with
                # -c, igspgm without.
                rom_platforms = sorted({platform_of(f) for f, _p, limits, _b in game_folders(m, only_core, skip_core)
                                        if args.include_oversize or not check_profile_size(limits, len(assembled))}
                                       or {platform_of(core) if core else DEFAULT_PLATFORM})
                for platform in rom_platforms:
                    os.makedirs(rom_dir(platform), exist_ok=True)
                    path = os.path.join(rom_dir(platform), fname)
                    if os.path.exists(path) and not args.force:
                        with open(path, "rb") as fh:
                            if sha256(fh.read()) != digest:
                                raise PackError("A different %s already exists (use --force to replace it)" % path)
                        continue
                    temp = "%s.%s.tmp" % (path, uuid.uuid4())
                    with open(temp, "xb") as fh:
                        fh.write(assembled)
                    with open(temp, "rb") as fh:
                        if sha256(fh.read()) != digest:
                            raise PackError("Readback failure " + path)
                    os.replace(temp, path)
                    temp = None
                out = dict(row, status="packed", filename=fname, bytes=len(assembled), sha256=digest,
                           board=assembled[0], variant=assembled[1], regions=regions,
                           reference="match" if expected else "unlisted", profile=core,
                           platforms=rom_platforms)
                if problem:
                    out["warning"] = problem
                if not args.cave:
                    status, detail = write_instance(dest, refs, m, stem, len(assembled), args.force,
                                                    skip_core=skip_core)
                    out["instance"] = status if status in ("written", "exists", "renamed", "updated") else "%s: %s" % (status, detail)
                if nv_saves.get(stem):
                    out["nvram"] = nv_saves[stem]
                rows.append(out)
                log("BUILT   %-12s %s%s" % (stem, "verified" if expected else "ok",
                                            "  WARNING: " + problem if problem else ""))
            except PackError as e:
                invalid += 1
                rows.append(dict(row, status="invalid", reason=str(e)))
                err("FAILED  %-12s %s" % (m["set"], e))
            finally:
                index.clear_cache()
                if temp and os.path.exists(temp):
                    os.unlink(temp)
    finally:
        index.close()

    report = os.path.join(dest, "pack-results.json")
    with open(report, "w", encoding="utf-8", newline="\n") as fh:
        json.dump(rows, fh, indent=2)
        fh.write("\n")
    counts = Counter(r["status"] for r in rows)
    log("")
    log("Built %d, missing ROMs for %d, failed %d, not supported on Pocket %d" % (
        counts["packed"], counts["missing"], counts["invalid"], counts["unsupported"]))
    log("Copy what's inside %s to the root of your SD card." % dest if not args.output
        else "ROMs%s are in %s" % ("" if args.cave else " and menu entries",
                                   os.path.join(dest, "Assets")))
    if written:
        log("Default NVRAM saves are in %s" % ", ".join(saves_dir(p) for p in sorted(save_platforms)))
    if counts["missing"]:
        log("See %s for which chips each missing game needs." % report)
    return 1 if invalid else 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except PackError as e:
        err("ERROR:", e)
        sys.exit(1)
    except KeyboardInterrupt:
        sys.exit(130)
