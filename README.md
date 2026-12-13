# IGS PolyGame Master CAVE core for Analogue Pocket

A fork of EmDav's IGS PolyGame Master core for the Analogue Pocket, focused on the three CAVE shooters for the PGM:

| Game | Set | Versions |
| --- | --- | --- |
| DoDonPachi Dai-Ou-Jou | `ddp3` | World and Japan releases, Black Label (all three), Blue Label Arrange |
| Ketsui: Kizuna Jigoku Tachi | `ket` | Master versions, Arrange and Mr. Stoic hacks, IKD 2007 Special |
| Espgaluda | `espgal` | 2003.10.15 Master |

Changes from EmDav's release:

- **All PGM CAVE games and their variations are supported**: Games are named after the MAME titles and include starting NVRAM saves.
- **Test mode and reset**: Available in the core menu, which gives access to each game's test menu (autofire, difficulty, continues, and so on) and to reset the current game.
- **NVRAM saving**: Allows test-menu settings and high scores to be saved. This also lets DoDonPachi Dai-Ou-Jou Black Label (and its variations) boot, and keep booting after their settings are changed.
- **Pause in Menu**: Gameplay pauses while the Pocket menu is open (can be turned off).
- **Pause button**: **L** pauses and resumes the game (can be remapped in the core menu).
- **Screen Rotation**: Includes a core menu setting to rotate the screen 90°, 180°, or 270° counter-clockwise.
- **Loading another game from the core menu**: This now works (it used to hang on the loading screen).
- **Memories (save states)**: Built on the MiSTer core's save-state engine.
- **Sleep and Wake Supported**: Quick press the power button during gameplay to put the Pocket to sleep. When woken up, the game is reloaded and the state is restored.
- **Updated ROM Builder Script**: A new cross-platform Python script for building your IGS PGM ROMs. It supports every game, so it can be used with EmDav's other PGM cores.

## Installing

Copy these folders from a build or release zip onto the SD card:

- `Assets/igspgm/EmDav.PGMCave`
- `Cores/EmDav.PGMCave`
- `Platforms`
- `Saves/igspgm/common`

**Don't let the release's `Saves` replace saves already on your card**, or your settings and high scores will be lost. In Finder, choose **Skip** for those files.

The games themselves are packed `.rom` images built from your own MAME ZIPs and placed in `Assets/igspgm/common`. The Python ROM builder in [`tools/rom_builder`](tools/rom_builder/README-pack_pgm.md) builds them for every version above and writes the menu entries and default saves too. It needs only Python 3.8 or newer:

```
python3 tools/rom_builder/pack_pgm.py <folder with your MAME ZIPs> <your SD card>
```

It builds every PGM game it finds in your ZIPs, for all of EmDav's PGM cores; the CAVE core uses only the DoDonPachi DOJ, Ketsui and Espgaluda entries. `tools/Pack-PgmSets.ps1` is EmDav's original packer.

## Pocket Menu Options

| Option | What it does |
| --- | --- |
| Load Arcade Game | Loads a new game |
| Test Mode (DIP) | PGM DIP 1. Enabling this setting boots into the board's test menu, where the CAVE games keep their settings. Turn it off and exit or reset again to play. |
| Pause in Menu | On by default: the game pauses while the Pocket menu is open. Turn it off to keep the game running behind the menu. |
| Screen Rotation (CCW) | Rotates the picture counter-clockwise by **90°**, **180°**, or **270°** (default is **0°**). Great for playing docked on a rotated display. |
| Reset Game | Resets the PGM without reloading the ROM. With **Pause in Menu** on, the game starts again once the menu is closed. |

The Pocket remembers the Test Mode, Pause in Menu and Screen Rotation settings. The core also accepts PGM DIPs 2–4 (Music, Voice, Free Play) at `0xF0000034`–`0xF000003C`. They aren't in the menu because these games ignore them and keep those settings in their own test menu.

## NVRAM Saving

The PGM's 128 KiB work RAM is battery-backed on the real board, and the CAVE games keep their test-menu settings and high scores there. The core treats it as a nonvolatile data slot (slot 2, bridge address `0x20000000`). The Pocket loads it when a game starts and writes it back when you quit the core or power off. (Sleep is enabled since Memories need it; see below.)

- **File:** `Saves/igspgm/common/<set>.sav`, a 128 KiB work RAM image in the same layout as MAME and MiSTer `.nv` files (16-bit words, low byte first), so those can be copied over and renamed.
- **Menu entries:** each one names its save file in slot 2.
- **Swapping with MiSTer:** MiSTer `.nvm` files load on the Pocket once renamed to `<set>.sav`, and Pocket saves keep the same layout.
- **Default saves:** DoDonPachi Dai-Ou-Jou, Ketsui, and their variants ship with MAME's default NVRAM as their first save. Espgaluda has no default, so it ships with a blank (all-zero) save instead: the Pocket only writes a save back to a file that already exists. DoDonPachi Dai-Ou-Jou Black Label (and its variations) show `ROM ERROR !` without their default.
- **How saving works:** the Pocket saves when the core is being left. Its first read of the slot holds the PGM in reset, which stops the 68000 and sprite DMA so work RAM can be streamed out unchanged. The Pocket buffers bridge reads: the word it stores for a read is the data the core shows at its next read, so `pgm_nvram.sv` latches each word on `bridge_rd` and holds it until then (as `core_bridge_cmd.v` does). Reads come back to back (about 500 ns per word), too fast to reach the SRAM, so they are answered from block RAM: the first KiB from a copy kept current by snooping every 68000 write to it (loading writes through to it too), and the rest from a 256-word ring that streams work RAM about 200 ns per word ahead of the Pocket and never overwrites a word the Pocket has not read yet. Every read of word 0 restarts the ring. The Pocket can pause mid-save while it writes the SD card, so the game stays stopped until reads have been idle for about 2 s. The core never touches work RAM while a game is running.
- **Boot:** the core reports "boot done" as soon as its clocks and SDRAM are up, as in EmDav's release. The work RAM is cleared afterwards, once the Pocket has loaded the save, and only the part the save didn't fill. (Waiting for the clear before "boot done" sometimes made the Pocket give up with `Error in framework RS: Host commands ignored`.)

## Clock and Pause

- **Clock:** the PGM's V3021 clock starts from the Pocket's time, which the Pocket sends once at boot, and then runs on its own. The game waits for that time (up to ~3 s).
- **Pause:** with **Pause in Menu** on, opening the Pocket menu stops the 68000, protection ARM, Z80, sound and clock chip at the next frame boundary (the pause MiSTer uses for its OSD), and the game carries on from the same frame when the menu closes.
- **Pause button:** **L** on player 1's controller toggles the same pause (it's ignored while the Pocket menu is open). A reset (a new game, **Reset Game**) or loading a Memory clears it, so the game carries on from the loaded state once the menu closes. After a load the game runs for up to two frames even behind the menu, so the 68000 can reload its registers and the sprite list is rebuilt before the picture is held. The picture is black until then, rather than showing video and palette RAM as they are rewritten.
- **Sound while paused:** the sound is muted while the game is paused (menu or **L**) and while a Memory is saved or loaded; the stopped sound chip otherwise left a faint static.

## Memories (Save States)

The Pocket's **Memories** save and load the whole machine with the MiSTer core's save-state logic, which this core now builds in. The Pocket only offers Memories to cores that set `sleep_supported` in `core.json` (sleep uses the same save states), so sleep is enabled too.

- **What's saved:** 68000 work RAM, video and palette RAM, the Z80 and its RAM, the ICS2115 sound chip, the IGS023/026 and the protection ARM. A state is 637,808 bytes, laid out like a MiSTer `.ss` file without the protection chips the CAVE games don't have, and stored padded to 640 KiB. MiSTer and Pocket states aren't interchangeable.
- **Wrong-game check:** the last 8 bytes of a state hold `PGMS` and an ID computed from the game's ROM, and the core refuses to load a state made with a different game or ROM version (the Pocket reports an error instead of the game crashing).
- **Where it lives:** the state is built in free space in CRAM0, the PSRAM that already holds the protection ARM's ROM and RAM (`0x3CE00000`; MiSTer uses DDR at `0x3E000000`).
- **Saving:** the core pauses the game (as the MiSTer OSD does), writes the state to CRAM0 and checks its header. All three games have the same hardware, so a state is always the same size; the Pocket sees a fixed 640 KiB (padding, then the ID) and anything larger is an error. The Pocket then reads it from bridge address `0x40000000`, served from a 256-word ring that is refilled from CRAM0 ahead of the Pocket, as for NVRAM.
- **Loading:** the Pocket writes the state to `0x40000000`. It is copied to CRAM0 as it arrives, then the core restores it and the game carries on from the saved frame.
- **Sleep:** at sleep the Pocket takes a savestate while the game runs (saved as `/System/user_sleepstate.sta`), then stops the core as it would when quitting (Reset Enter, then the NVRAM save). On wake it starts the core again and loads that state before the game ROM has streamed in (the core only streams it once the load is finished), so with no game running yet the core reports the load done as soon as the state is in CRAM0, and restores it once the game starts, if the state's game ID matches the ROM.
- **Work RAM:** it lives in the Pocket's SRAM rather than block RAM, so save-state accesses go through the SRAM controller's own port instead of MiSTer's block-RAM adaptor. Loading a state also loads its high scores and settings, which then reach the `.sav` file.
- **Fitting it in:** the save logic is large for the Pocket's FPGA, so the core sheds what the CAVE games never use: the IGS022, IGS025 and ASIC3 protection chips (other PGM games) are kept out of the save logic so synthesis still removes them, as is the protection ARM's second shared-RAM chip (type 3 boards only, saved as zeros); only Ketsui, Espgaluda and DDP DOJ are accepted, so the other type 1 games' ROM decryption is dropped; the loading screen is just a progress bar (the debug readouts are gone); and the core is synthesized for area (`OPTIMIZATION_TECHNIQUE AREA`, `BALANCED` mode) instead of EmDav's `AGGRESSIVE PERFORMANCE`. To keep timing that way, the SDRAM controller maps the video and sound fetch addresses as it serves them (giving those 50 MHz paths two 100 MHz periods instead of one) and checks for an overdue refresh a clock ahead, and the protection ROM cache keeps its valid bits in its tag RAM instead of a 512-entry register array. CRAM0's outputs are driven from registers in the FPGA's I/O cells, so their timing to the pins is the same in every build; the accesses take the same number of clocks as before.
- **Z80:** the Z80 is the MiSTer core's `tv80_auto_ss.sv` (the tv80 with generated savestate access, built with `USE_AUTO_SS`), as on MiSTer; the plain tv80 has no way to save its registers.
- **Files:** `pgm_savestate.sv` (bridge side, CRAM0 copy, Pocket commands), `pgm_work_sram.sv` (work RAM port), `vendor/pgm/rtl/PGM.sv`, `igs027a.sv` and `system_consts.sv` (save logic trimmed to the CAVE hardware), `vendor/pgm/rtl/tv80_auto_ss.sv` (Z80).

## Loading Games

The core asks the Pocket for the game's `.rom` itself (a deferred data slot), streaming it in 16 KiB blocks while the loading screen shows its progress. Before it can, it tells the Pocket "Ready to Run". On a normal launch the Pocket answers that once it has loaded the game's other files. When a game is picked from the core's own menu, the Pocket starts the core running without ever answering it, and the core used to wait for that answer forever, so the ROM was never requested. The core now stops waiting once the Pocket has started it running (after about 0.1 s), and the ROM loads as usual.

## Credits

- **Martin Donlon** for the original [IGS PolyGame Master core for MiSTer FPGA](https://github.com/MiSTer-devel/Arcade-IGSPGM_MiSTer). Based on commit [6f757e42779a93e940134018c25f08aafaf95b93](https://github.com/MiSTer-devel/Arcade-IGSPGM_MiSTer/commit/6f757e42779a93e940134018c25f08aafaf95b93).
- **EmDav** for [porting the MiSTer core to the Analogue Pocket](https://github.com/emdavfpga-code/openFPGA-PolyGameMaster). This fork is based on that work.

## License

See `LICENSE`. Vendored sources keep the notices in their own headers, and the Analogue framework and generated Intel FPGA files retain their original notices.
