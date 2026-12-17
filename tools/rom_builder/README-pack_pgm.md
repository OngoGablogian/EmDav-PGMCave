# pack_pgm.py — cross-platform PGM ROM builder

`pack_pgm.py` (version 2.0.0) builds Analogue Pocket games for the PGMCave core (`Ongo.PGMCave`) and EmDav's IGS PolyGame Master cores from your MAME ZIPs. It uses only the Python standard library (3.8 or newer), so it runs on Windows, macOS and Linux with nothing else to install. With `-c` it builds the games for PGMCave; without it, the games for EmDav's PGM cores.

## Usage

Give the folder that holds your PGM ZIPs (games, parents and `pgm.zip`):

```
python3 tools/rom_builder/pack_pgm.py ~/MAME/roms -c
```

On Windows, type `py` instead of `python3`. If you leave out the ROM folder, the script asks for it, and you can drag the folder into the terminal window. Sub-folders are searched too, and chips are matched by CRC32, so merged, split and non-merged sets all work.

The output goes to a `PGM Pocket Output` folder next to the script, laid out like the SD card: copy what's inside it to the root of your card. Running it again adds to the same folder.

| Option | What it does |
|---|---|
| `-c`, `--cave` | Only the games for PGMCave (the CAVE games and DoDonPachi II - Bee Storm), as `.rom` files only. Their menu entries and saves come with the core's release. |
| `-o <folder>` | Write to another folder instead, for example straight to your SD card (`-o /Volumes/POCKET`, or `-o E:\` on Windows). The folder must already exist. |
| `--only ddp3 ket` | Build only these sets. |
| `--force` | Replace `.rom` files and menu entries that already exist. |
| `--json-only` | Write the menu entries only, without needing any ROMs (with `-c`, only PGMCave's). |
| `--include-oversize` | Also build sets that are too large for their profile. These won't load on the Pocket. |
| `--include-not-working` | Also build the games in `manifests/not_working`. |

## What it writes

PGMCave has its own platform, `igspgmcave`, and EmDav's cores use `igspgm`. The Pocket looks for a core's ROMs, menu entries and saves under its own platform, so the two modes write to different folders, and no `.rom` file is built twice.

- **With `-c` (PGMCave):** the `.rom` files for PGMCave's games in `Assets/igspgmcave/common`, and nothing else. Its menu entries and saves come with the core's release.
- **Without `-c` (EmDav's cores):** every PGM game it has ROMs for, except the ones in `manifests/not_working`, as `.rom` files in `Assets/igspgm/common`, with a menu entry (instance JSON) for each game in `Assets/igspgm/<core>/`. Nothing is written for PGMCave. This includes EmDav's stock Cave core (`EmDav.PGMCave`), which gets plain entries for the CAVE games (no save slot, bitstream choice or DIPs 5–8), even for versions it may not run, like Black Label; and DoDonPachi II - Bee Storm in EmDav's Bee Storm core. Existing entries in EmDav's stock Cave folder that came from an earlier version of PGMCave (installed as `EmDav.PGMCave`) are made plain again, and its Bee Storm entries there are removed.

`pack-results.json` in the output folder lists each game as built, missing (with the chips it needs), failed or not supported.

## NVRAM saves (PGMCave)

PGMCave's release ships every game's first save in `Saves/igspgmcave/common/`: MAME's default NVRAM for every game whose MRA includes one (all DoDonPachi DOJ and Ketsui versions, including Black Label and Blue Label Arrange), and a blank (all-zero) save for games without one, like Espgaluda and Bee Storm, because the Pocket only writes a save back to a file that already exists. The builder doesn't write saves. EmDav's cores have no save slot.

To regenerate PGMCave's menu entries (as in the repo's `dist` folder), run `--json-only -c`; each entry names its save file, `<set>.sav`. Each PGMCave entry also gets its game's MRA next to it, with the same name (`<title>.mra` beside `<title>.json`; moved or renamed along with the entry, and removed with it), so updaters can build the `.rom` with an MRA tool. The workflow checks that `dist` matches this output.

## Menu entry names

Each menu entry is named after its MRA file, for example `DoDonPachi III (World, 2002.05.15 Master Ver).json`. Entries from a release or from earlier runs that load the same `.rom` file are renamed and keep their contents, so no game shows up twice. Parent sets (the MRAs at the top of `manifests/`) go straight in the core's folder and every other version in its `_alternatives` subfolder, as on MiSTer; a few popular versions stay in the main folder too (DoDonPachi Dai-Ou-Jou V101, Blue Label Arrange and Black Label newer, and Ketsui IKD 2007 Special; `MAIN_FOLDER_SETS` in the script). Entries already in the output folder are moved into or out of `_alternatives` to match.

Each game's profile is chosen from its board ID, the first byte of the MRA (`SET_PROFILE` overrides it for the DoDonPachi Dai-Ou-Jou location test, a plain PGM board that goes in PGMCave and EmDav's Cave core). The instance JSON gets the packed size at `0xF0000020`, and on Cave and Type 1 the region byte at `0xF0000024`. PGMCave's CAVE entries also get PGM DIPs 5–8 at `0xF0000028` (bits 7–4, 1 = On), taken from the MRA's default switches.

## Checks

- Each file listed in `ROM-SHA256.txt` is checked against its hash. A mismatch is reported and the file is not written.
- Demon Front must match an independently verified image.
- ZIPs are read with Python's `zipfile`, so ZIP64, bzip2 and LZMA archives work too.

## Manifests

- `manifests/` holds the upstream MiSTer core's MRAs, with all 69 alternatives in `_alternatives/`, plus **DoDonPachi Dai-Ou-Jou - Blue Label Arrange** (`ddpdojblue`), the **Ketsui Deathtiny** (PS4) sets, the **DoDonPachi Dai-Ou-Jou location test** (`ddpdojp`) and three high-score save hacks (`keths`, `espgalhs`, `ddpdojblkp`) for PGMCave.
- MRA `<patch offset="…">` elements are applied the way MiSTer applies them: the hex bytes are written over the assembled ROM at that offset, after all the parts (`operation="xor"` XORs them in). The high-score hacks, Blue Label Arrange and the Ketsui Deathtiny sets use this, so they build from the standard MAME `ket`, `espgal` and `ddp3` sets: the high-score hacks patch their parent's program ROM (`ketsui_v100.u38`, `espgaluda_v100.u38`, and Black Label's `ddb10.u45` for `ddpdojblkp`), Blue Label Arrange patches Black Label's `ddb10_10_8_434f.u45` and two standard sprite ROMs, and the Deathtiny sets patch `ketsui_v100_alt_fill.u38` (`ket1`).
- **Xiyou Shi E Zhuan Super** (`olds103t`, Classic profile) is in the main folder.

## Untested on hardware

- EmDav has not tested any of the alternative versions for his cores. Versions that keep their parent's board ID and layout (DDP2 regions, KOV2/KOVSH/Gladiator/Demon Front revisions, Ketsui arranges, DOJ/Black Label) are the most likely to work.
- Bootlegs and conversions run on a different profile from their parent: Espgaluda and Ketsui bootleg carts and Xiyou Shi E Zhuan Super run on Classic, and DOJ Black Label on KOVSH hardware runs on Type 1.
- `manifests/not_working/` holds games known not to work on the Pocket: Dragon World Pretty Chance (`dwpc`), Happy 6-in-1 (`happy6`), Knights of Valour 2 Plus - Nine Dragons ver. 205 (`kov2p`) and Martial Masters (`martmast102c`). They are skipped (no `.rom` file or menu entry) unless you add `--include-not-working`. Menu entries for them written by an earlier version of the builder are left alone; delete them by hand if you like (they are in the `_alternatives` folders of `EmDav.IGSPGMType2` and `EmDav.IGSPGMType3`).
- **Martial Masters (ver. 102, 101, 101CN)** (`martmast102c`). Its 4 MB external ARM ROM (`mm_v101_u10.u10`, real data in both halves) puts it at 0x0542405C bytes, over the Type 2 core's 0x05224100 limit. Any set too large for its profile is skipped and listed as `unsupported` in pack-results.json; `--include-oversize` builds it anyway.
