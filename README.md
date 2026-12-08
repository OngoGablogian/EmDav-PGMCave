# EmDav IGS PGM Type 1 for Analogue Pocket

The Type 1 arcade logic selects a cartridge address map and decryption key from the packed image header. Each game instance supplies the image length and region. Both core folders share an FPGA bitstream. The CAVE entry configures vertical video and the other entry configures horizontal video.

| Core entry | Game | Image |
| --- | --- | --- |
| EmDav.PGMCave | Ketsui (2003.01.01 Master) | ket.rom |
| EmDav.PGMCave | Espgaluda (2003.10.15 Master) | espgal.rom |
| EmDav.PGMCave | DoDonPachi DaiOuJou (World, 2002.05.15 Master) | ddp3.rom |
| EmDav.PGMType1 | Knights of Valour Super Heroes (ver. 104, China) | kovsh.rom |
| EmDav.PGMType1 | Photo Y2K (ver. 105) | photoy2k.rom |
| EmDav.PGMType1 | Puzzle Star (ver. 100MG, World) | puzlstar.rom |
| EmDav.PGMType1 | Puzzli 2 (ver. 100, World) | puzzli2.rom |
| EmDav.PGMType1 | Puzzli 2 (ver. 100, Taiwan) | puzzli2-tw.rom |

## Build and prepare game data

Use Quartus Prime Lite 23.1 with Cyclone V support and run Build.ps1. The build checks the fitter result and static timing at four operating corners before exporting one shared bitstream to both core folders.

Use PowerShell and Node.js 22.16+ to prepare private images from your game and BIOS archives.

```powershell
./tools/Pack-PgmSets.ps1 -ArchiveDirectory C:/roms/pgm-archives -OutputDirectory C:/roms/pgm-packed
```

The packer verifies individual chip CRCs and reports each output SHA-256 in pack-results.json. Verified images for the hardware test belong in Assets/igspgm/common. See sim/game/README.md for the board simulator and controls.

## Credits

Pocket integration by EmDav. The game manifests and arcade logic derive from MiSTer-devel/Arcade-IGSPGM_MiSTer at commit 6f757e42779a93e940134018c25f08aafaf95b93. See vendor/pgm/LICENSE and individual source headers. The Analogue framework and generated Intel FPGA files retain their original notices.

## Pocket menu options (0.0.3)

Both core folders now have Core Settings in the Pocket menu (`interact.json`). Every option is saved per core.

| Option | What it does |
| --- | --- |
| Test Mode (DIP) | PGM DIP 1. Then use **Reset Game** to boot into the board's test menu. That is where the CAVE games keep their own settings, including autofire. |
| Free Play / Music / Voice (DIP) | PGM DIPs 4, 2 and 3. Apply on the next reset. |
| Reset Game | Resets the PGM without reloading the ROM. |

The settings that the CAVE games keep in their test menu are still lost at power-off, because the core doesn't save the battery-backed work RAM yet.

## Building with GitHub Actions

`.github/workflows/build.yml` installs Quartus Prime Lite 23.1std (Cyclone V only) in an Ubuntu 22.04 container and caches the install. It runs the same flow as `Build.ps1`:

1. map, fit and assemble;
2. a separate `quartus_sta` run for each of the four corners in `tools/Check-Corner.tcl`;
3. the fit, assembly and timing checks, then bit reversal, in `tools/finish_build.py`.

The run uploads `dist/` (both core folders with `bitstream.rbf_r`) as an artifact. Pushing a `v*` tag also attaches a zip to the release. To build locally on Linux with Docker, run `tools/ci-build.sh`.
