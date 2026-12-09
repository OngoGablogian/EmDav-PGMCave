# pack_pgm.py — cross-platform PGM ROM builder

`pack_pgm.py` (version 1.3.4) is a Python port of EmDav's `Pack-PgmSets.ps1` + `pack-pgm.mjs`. It uses only the Python standard library (3.8 or newer), so it runs on Windows, macOS and Linux with no Node.js or PowerShell. It builds games for all of EmDav's PGM cores, not just the CAVE core.

## Usage

Give the folder that holds your PGM ZIPs (games, parents and `pgm.zip`), then where to write, usually your SD card.

From the EmDav-PGMCave repo:

```
python3 tools/rom_builder/pack_pgm.py ~/MAME/roms /Volumes/POCKET
```

From the standalone builder zip, or from the `rom_builder` folder of EmDav's release zip:

```
python3 rom_builder/pack_pgm.py ~/MAME/roms /Volumes/POCKET
```

On Windows, type `py` instead of `python3`, with the card's drive as the destination (for example `E:\`). If you leave out the ROM folder, the script asks for it, and you can drag the folder into the terminal window.

Outside the repo, the destination can be left out: it then defaults to the folder that contains `rom_builder`, and you copy its `Assets` and `Saves` folders onto the card afterwards. From the repo, a destination is required (the card, or an empty folder).

The script builds every game it has ROMs for. It puts the `.rom` files in `Assets/igspgm/common`, adds a menu entry for each new game in `Assets/igspgm/<core>/` and writes default saves to `Saves/igspgm/common/`. The CAVE core uses only the `EmDav.PGMCave` entries; the others are for EmDav's other PGM cores.

`pack-results.json` lists each game as built, missing (with the chips it needs), failed or not supported.

| Option | What it does |
|---|---|
| `--only ddp3 ket` | Build only these sets. |
| `--force` | Replace `.rom` files and menu entries that already exist. |
| `--json-only` | Write the menu entries only, without needing any ROMs. |
| `--include-oversize` | Also build sets that are too large for their profile. These won't load on the Pocket. |

## NVRAM saves (EmDav-PGMCave)

Every run gives each Cave menu entry its save file, `<set>.sav`, and updates older entries to match. It also writes MAME's default NVRAM as the first save, in `Saves/igspgm/common/`, for every game whose MRA includes one (all DoDonPachi DOJ and Ketsui versions, including Black Label and Blue Label Arrange). Games without one, like Espgaluda, get a blank (all-zero) save instead, because the Pocket only writes a save back to a file that already exists. This happens whether or not that game is built this run, even with `--only`. Only the small `.nv` files are read from your ZIPs, and a save that already exists is never replaced.

These entries are for this fork's CAVE core. EmDav's stock Cave core has no save slot.

Copy the `Saves` folder to the SD card along with `Assets`, unless you're writing straight to the card.

## Menu entry names

Each menu entry (instance JSON) is named after its MRA file, for example `DoDonPachi III (World, 2002.05.15 Master Ver).json`. Entries from the release or from earlier runs that load the same `.rom` file are renamed and keep their contents, so no game shows up twice.

## Differences from the PowerShell/Node version

- Packed output is byte-for-byte identical. This was tested on all 94 manifests.
- Each file listed in `ROM-SHA256.txt` is checked against its hash. A mismatch is reported and the file is not written.
- It needs only the ROM folder. Sub-folders are searched, and ROMs and menu entries are written straight to `Assets/igspgm`.
- ZIPs are read with Python's `zipfile`, so ZIP64, bzip2 and LZMA archives work too.

## Added manifests

- `_alternatives/` now contains all 69 alternative MRAs from the upstream MiSTer core, plus **DoDonPachi Dai-Ou-Jou - Blue Label Arrange** (`ddpdojblue`, Cave profile).
- **Xiyou Shi E Zhuan Super** (`olds103t`, Classic profile) is in the main folder.

Each game's profile is chosen from its board ID, the first byte of the MRA. The instance JSON gets the same memory writes as the release's own JSONs: packed size at `0xF0000020`, and on Cave and Type 1 the region byte at `0xF0000024`. For the 24 games in the release, the generated JSONs match the shipped ones exactly.

## Untested on hardware

- EmDav has not tested any of the alternative versions. Versions that keep their parent's board ID and layout (DDP2 regions, KOV2/KOVSH/Gladiator/Demon Front revisions, Ketsui arranges, DOJ/Black Label) are the most likely to work.
- Bootlegs and conversions run on a different profile from their parent: Espgaluda and Ketsui bootleg carts and Xiyou Shi E Zhuan Super run on Classic, and DOJ Black Label on KOVSH hardware runs on Type 1.
- **Martial Masters (ver. 102, 101, 101CN)** (`martmast102c`) is in `not_working/`. Its 4 MB external ARM ROM (`mm_v101_u10.u10`, real data in both halves) puts it at 0x0542405C bytes, over the Type 2 core's 0x05224100 limit. Any set too large for its profile is skipped and listed as `unsupported` in pack-results.json; `--include-oversize` builds it anyway.
- The Blue Label MRA's `rom index="8"` (Cave NVRAM defaults) is not used on the Pocket, the same as for the other Cave games.
