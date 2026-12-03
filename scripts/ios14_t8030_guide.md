# iOS 14.0 (`iPhone12,1` / T8030) Boot & IPSW Preparation Guide for ChefKiss Inferno

This guide documents the **source-verified** `ChefKissInc/QEMUAppleSilicon` (**Inferno**) `t8030` command-line flags, NVMe/ANS storage layout, NVRAM, SEP, and IPSW preparation workflow for booting official Apple iOS 14.0 (`iPhone11,8,iPhone12,1_14.0_18A373_Restore.ipsw`) with `scripts/prepare_ios14.sh` and `scripts/boot_ios14_vnc.sh`.

All flags and constraints below were verified directly against `ChefKissInc/Inferno` (`master`):
- `hw/arm/apple-silicon/t8030.c` & `include/hw/arm/apple-silicon/a13.h`
- `hw/arm/apple-silicon/boot.c`
- `hw/arm/apple-silicon/sep.c` & `hw/arm/apple-silicon/sep-sim.c`
- `hw/block/apple-silicon/ans.c`
- `hw/nvme/ns.c`
- `hw/nvram/apple_nvram.c`

---

## 1. Verified `t8030` Machine Properties & Hardware Limits

### CPU & RAM
- **CPU (`t8030.c:3092`, `a13.h`)**: `default_cpu_type` is `apple-a13-cpu` (`TYPE_APPLE_A13`). **Do not pass `-cpu max`** — omit `-cpu` so QEMU uses `apple-a13-cpu`.
- **SMP (`t8030.c:2744-2754`, `a13.h`)**: `A13_MAX_CPU = 6`.
  - **Simulated SEP (default)**: `1` to `6` vCPUs (`-smp 4` on Galaxy A05, `-smp 6` on PC).
  - **Real SEP (`sep-rom` + `sep-fw`)**: `2` to `7` vCPUs (1 core is dedicated to SEP; up to 6 AP cores).
- **RAM (`t8030.c:3018-3027`, `3094`)**: Maximum supported SoC RAM is `4 GiB` (`-m 4G`). Exceeding `4G` causes a fatal error.
  - On **Samsung Galaxy A05 (4 GB RAM)**: default is `IOS_RAM=2G` to prevent Android LMKD OOM kills.
  - On **Linux PC / WSL2**: override with `IOS_RAM=4G`.

### `-M t8030,...` Machine Options (`t8030.c:3098-3183`)
| Property | Type | Default | Purpose |
| :--- | :--- | :--- | :--- |
| `boot-mode` | string | `auto` | `auto`, `enter_recovery` (ramdisk restore), or `exit_recovery` (normal NVMe boot) |
| `kaslr-off` | bool | `false` | Disables KASLR (`kaslr-off=true` recommended for stable emulation) |
| `trustcache` | path | none | IM4P (`trst`/`rtsc`) or raw TrustCache v1/v2 (`boot.c:696-762`) |
| `ticket` | path | none | Compiled AP Ticket (`root_ticket.der`) |
| `sep-rom` | path | none | SEP ROM (`AppleSEPROM-Cebu-B1`); **must be paired with `sep-fw`** |
| `sep-fw` | path | none | **Decrypted** SEP firmware; **must be paired with `sep-rom`** |
| `ecid` | uint64 | `0x1122334455667788` | Emulated device ECID |
| `disp-width` | uint32 | `828` | Framebuffer width (iPhone 11 native: `828`) |
| `disp-height` | uint32 | `1792` | Framebuffer height (iPhone 11 native: `1792`) |
| `usb-conn-type` | enum | none | Optional USB TCP/Unix bridge (`unix`, `ipv4`) for `idevicerestore` |
| `usb-conn-addr` | string | none | USB bridge socket path or IPv4 address (e.g. `127.0.0.1`) |
| `usb-conn-port` | uint16 | none | USB bridge port (e.g. `8030`) |

---

## 2. Required Apple ANS NVMe Namespaces (`nvme-bus.0`)

Inferno instantiates an internal Apple NAND Storage controller (`apple-ans` -> `nvme-bus.0`, 4096-byte logical/physical blocks) and **requires** the `apple-nvram` device with **`id=nvram`** (resolved at `/machine/peripheral/nvram` in `t8030.c:527`).

| Namespace | File (`$WORK/nvme/`) | Default Size | QEMU Device | `nsid` | `nstype` | Notes |
| :--- | :--- | :--- | :--- | :---: | :---: | :--- |
| Root / Data | `root` | `16G` (min `>= 1G`) | `nvme-ns` | `1` | `1` | `hw/nvme/ns.c:774` errors if `< 1 GiB` |
| Firmware | `firmware` | `8M` | `nvme-ns` | `2` | `2` | Firmware/NOR partition |
| SysCfg | `syscfg` | `128K` | `nvme-ns` | `3` | `3` | Factory calibration / sysconfig |
| Control Bits | `ctrl_bits` | `8K` | `nvme-ns` | `4` | `4` | Low-level storage control flags |
| **Apple NVRAM** | `nvram` | `8K` | **`apple-nvram`** | `5` | `5` | **Must include `id=nvram`** |
| Effaceable | `effaceable` | `4K` | `nvme-ns` | `6` | `6` | Effaceable key storage |
| Panic Log | `panic_log` | `1M` | `nvme-ns` | `7` | **`8`** | Note: `nstype=8` (not `7`) |

All 7 namespaces use `bus=nvme-bus.0,logical_block_size=4096,physical_block_size=4096`.

---

## 3. File Requirements for Official iOS 14.0 IPSW

Download the official Apple IPSW for iPhone 11 (`iPhone12,1`, board `n104ap`):
- `iPhone11,8,iPhone12,1_14.0_18A373_Restore.ipsw`

Inferno's `hw/arm/apple-silicon/boot.c` natively parses **IM4P** containers and decompresses **LZFSE/LZSS** for:
- **KernelCache**: `kernelcache.release.iphone12b` (or `kernelcache.research.iphone12b` if using a research build)
- **DeviceTree**: `Firmware/all_flash/DeviceTree.n104ap.im4p`
- **TrustCache**: `Firmware/<dmg>.trustcache` (the IPSW contains separate trustcaches for the RestoreRamDisk and the OS rootfs DMG; `prepare_ios14.sh` parses `BuildManifest.plist` to record both in `manifest_n104ap.env`)
- **Restore Ramdisk**: `<ramdisk>.dmg` (IM4P `rdsk` or raw DMG, extracted automatically by `prepare_ios14.sh`)

### Additional Files Needed Outside the IPSW
1. **`root_ticket.der` (AP Ticket)**:
   - Required to satisfy AP ticket verification during restore and normal boot.
   - Place at `$WORK/root_ticket.der` (or override via `TICKET=/path/to/root_ticket.der`).
2. **SEP (Simulated vs. Real)**:
   - **Simulated SEP (default, easiest)**: Requires **no extra files**. `boot_ios14_vnc.sh` omits `sep-rom`, `sep-fw`, and `pflash` drives automatically.
   - **Real SEP (optional)**: Requires **both** `AppleSEPROM-Cebu-B1` (`SEP_ROM`) and a **decrypted** `sep-firmware.n104` image (`SEP_FW`). The raw `sep-firmware.n104.RELEASE.im4p` inside the IPSW is encrypted and cannot be passed directly. When both `SEP_ROM` and `SEP_FW` are provided, `boot_ios14_vnc.sh` also attaches the two required `if=pflash` drives (`$WORK/sep/sep_nvram` and `$WORK/sep/sep_ssc`, 64 KiB each, per `sep.c:4339-4361`).

---

## 4. Step-by-Step Usage

### Step 1: Prepare IPSW & NVMe Storage
```bash
./scripts/prepare_ios14.sh /path/to/iPhone11,8,iPhone12,1_14.0_18A373_Restore.ipsw ./ios14-work
```
This extracts the `n104ap` kernelcache, DeviceTree, trustcaches, and RestoreRamDisk, writes `./ios14-work/manifest_n104ap.env`, and creates all 7 raw sparse NVMe namespace files in `./ios14-work/nvme/`.

Copy your `root_ticket.der` into `./ios14-work/root_ticket.der`.

### Step 2: Ramdisk Restore Boot (`--restore`)
```bash
./scripts/boot_ios14_vnc.sh ./ios14-work --restore
```
- Sets `boot-mode=enter_recovery` and attaches `-initrd <RestoreRamDisk.dmg>`.
- Inferno automatically prepends `-restore rd=md0 nand-enable-reformat=1 ` to `-append` (`t8030.c:578`).
- When a restore completes and sets `auto-boot=true` in NVRAM, Inferno prints:
  `Detected potentially-completed restore process. Turning off so the filesystem patches can be performed.`
  and exits cleanly (`exit(0)`, `t8030.c:553-561`) so you can apply any required post-restore rootfs patches to `./ios14-work/nvme/root`.

### Step 3: Normal NVMe Boot (`--normal`)
```bash
./scripts/boot_ios14_vnc.sh ./ios14-work --normal
```
- Sets `boot-mode=exit_recovery`, omits `-initrd`, selects the rootfs static trustcache, and boots directly from NVMe `nsid=1` Partition 1 (`t8030.c:624-630`).
- On subsequent boots, `--auto` (the default) follows the `auto-boot` flag stored in `nvme/nvram`.

### Step 4: Connect via VNC
- Default display: `-display vnc=127.0.0.1:0` (TCP port **5900**, localhost only).
- Open **AVNC** or **RealVNC** on the phone (or a VNC viewer on PC) and connect to `127.0.0.1:5900`.
- On Galaxy A05 (via `scripts/a05m_run_ios.sh`), `IOS_RAM=2G` and `IOS_SMP=4` are applied automatically.

---

## 5. Troubleshooting

| Error Message | Cause & Fix |
| :--- | :--- |
| `Failed to find NVRAM device` | Missing `-device apple-nvram,...,id=nvram` (`t8030.c:527`). Handled automatically by `boot_ios14_vnc.sh`. |
| `ANS Root Namespace is empty or under 1GiB` | `nvme/root` is missing or `< 1 GiB` (`ns.c:774`). Re-run `prepare_ios14.sh` or resize with `truncate -s 16G`. |
| `You need to specify both the SEPROM and the decrypted SEPFW` | Only one of `sep-rom` or `sep-fw` was passed (`t8030.c:2738`). Provide both or leave both unset for simulated SEP. |
| `Too many CPU cores specified for simulated SEP!` | `-smp` > 6 without real SEP (`t8030.c:2746`). Use `IOS_SMP=4` or `6`. |
| `Specified RAM size exceeds supported SoC maximum (4 GiB)` | `-m` > `4G` (`t8030.c:3021`). Set `IOS_RAM=2G` (A05) or `IOS_RAM=4G` (PC). |
| `RAM Disk required for recovery, please specify it via -initrd` | NVRAM `auto-boot` is false and no `-initrd` was passed (`t8030.c:568`). Run with `--restore` and ensure `INITRD` points to the ramdisk DMG. |
