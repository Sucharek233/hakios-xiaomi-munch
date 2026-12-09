# munch kit: iOS 16.5 on the POCO F4

Built by the maintainer from [Akhdaa/hakios-xiaomi-munch](https://github.com/Akhdaa/hakios-xiaomi-munch). It is half
of a bootable package; `assemble.bat` (Windows) or `assemble.sh` (Linux) makes the other half on your computer.
Modelled on [xiongnemo/hakios-alioth](https://github.com/xiongnemo/hakios-alioth)'s kit for the Redmi K40.

| Here | |
|---|---|
| `prebuilt/kernel-munch.bin` | The XNU kernel with this phone's drivers (no firmware in it) |
| `prebuilt/userland/` | Our programs and libraries for iOS, Mesa's OSMesa, the Metal plug-in |
| `prebuilt/apps/` | System Check, built from [xiongnemo/ios-system-check](https://github.com/xiongnemo/ios-system-check) 580e9ec (MIT, its licence beside it) |
| `prebuilt/silicium/` | Mu-Silicium's UEFI for munch (`SILICIUM_UEFI.fd`), its boot shim and device tree |
| `prebuilt/BUILD`, `SHA256SUMS` | What it was built from |
| `source/` | The repository at that commit: the scripts that assemble the package, and the source of everything above |
| `assemble.bat`, `assemble.sh` | Make the package |

## Building and publishing the kit

The [kit workflow](../../../.github/workflows/kit.yml) runs on `workflow_dispatch` or a pushed `kit-v*` tag. It builds
from a clean checkout on Ubuntu, then packages the kernel and userland with the checked-in System Check and
Mu-Silicium assets. A manual run uploads a `munch-kit-dev-<commit>` Actions artifact; a version tag uploads the kit
artifact and publishes a GitHub Release. The old `kit-v1.2` tag is deliberately rejected.

The workflow installs its Linux and iOS cross-build dependencies, builds the Munch kernel (including ath11k when
Munch Wi-Fi is selected), downloads the iOS 16.5 (20F66) IPSW for the iPhone X, and extracts only the system files
needed for userland linking. It builds Mesa and the userland in compile-only mode, then records the source commit in
both `source/` and `prebuilt/BUILD`. The IPSW and phone-specific firmware are not included. Assembly on your computer
later reads or pulls the required phone firmware and makes the bootable APFS images.

The kit userland build uses `GL=1 REST=1 METAL=1 COMPILE_ONLY=1`; it builds programs and libraries but does not create
phone-ready APFS images. Cellular is off by default. `CELLULAR=1` during assembly adds
`munch_modem=7 munch_modem_sim=1 baseband=1`; it does not build or enable the native CommCenter profile. The native
CommCenter/data profile is not part of this prebuilt workflow: it requires a local source userland build against the
iOS 16.5 system extraction. In the 9 December source-built test, the Cellular page appeared with the native
CommCenter jobs enabled, but the X55 failed during Sahara boot and never registered. Thus the current kit workflow
can build and publish a fresh package, but cannot by itself produce working cellular service. See
`devices/munch/README.md` for the tested status and source-build options.

## What you need

- A POCO F4 (`munch`) with its bootloader unlocked, USB debugging on, and **root** in Android (Magisk, KernelSU): the
  audio and sensor DSPs' firmware and the sensors' calibration are readable by root only. Nothing on the phone is written.
- Windows 10 or 11 with WSL (`wsl --install` in an administrator PowerShell), or Linux.
- About 20 GB of free space and an Internet connection.

## Making the package

Run `assemble.bat` on Windows or `bash assemble.sh` on Linux. Assembly asks about backup, sensors, System Check,
Sileo and Wi-Fi before any downloads. Connect the phone in Android and allow root if a backup or firmware pull is
needed. Then assembly

1. optionally backs up the firmware partitions as images, then pulls the missing firmware groups from Android over read-only adb
2. downloads and unpacks the iOS 16.5 IPSW for the iPhone X (`iPhone10,3`, 20F66), or uses an existing `IPSW=FILE`
3. builds the boot image from the IPSW's device tree, the loader and the kit's prebuilt Mu-Silicium UEFI. Nothing is compiled from EDK2.
4. builds the system image, root disk and payload, and writes `ios-munch/` with `start.bat`, `get-log.bat`, adb and fastboot.

Then run `start.bat` in `ios-munch/` with the phone in Android or fastboot (with Sileo in the package it asks first
whether to boot with it). A reboot brings Android back. `get-log.bat` saves the log, with the Wi-Fi address and serial
number blanked out. The five-finger hold that ended a test run is off (`touch_exit=1` turns it on).

**Keep `ios-munch/` to yourself**: it holds Apple's files, the vendor's firmware and your Wi-Fi password.

The panel runs at 120 Hz; `PANEL_HZ=60` before `assemble.sh` selects 60 Hz.

System Check and sensors default to on. Backup, Sileo, cellular and a new saved Wi-Fi network are optional.
Preset choices with `BACKUP=1/0`, `SENSORS=1/0`, `SYSTEM_CHECK=1/0`, `JB=1/0`, `CELLULAR=1/0` and `SSID=...` with
`PSK=...`. By default, assembly reuses a saved network or asks for one and sets `wifi_file=1`.
An empty name at the prompt or `WIFI_SETUP=settings` omits the saved network and sets `wifi_file=0`.
Choose a network in Settings > Wi-Fi. Settings selections last for the RAM boot.
Wi-Fi setup follows xiongnemo/hakios-alioth c0bdf94 and 86b5b99.
The kit sets `wifi_rssi_event=1` to refresh the status-bar Wi-Fi bars at link-up and every five seconds while connected.
Set `WIFI_RSSI_EVENT=0` during assembly to use the kernel's original RSSI delivery.

- `SYSTEM_CHECK=1` includes System Check, a test app for the screen, GPU, camera and sensors. Assembly prefers
  the kit's `prebuilt/apps/SystemCheck.app` and can fetch the GitHub release if no copy is available.
  `SYSTEM_CHECK=0` skips the app and its download and removes any previously staged copy from `source/apps/`.
- `SENSORS=1` enables the sensor DSP for ambient light, motion, automatic rotation and the compass. If the
  files need to be pulled, assembly reads the sensor calibration from the phone's persist partition in read-only
  mode. The calibration stays on your computer. Set `PERSIST_IMG=FILE` to read it from an existing ext4 persist
  image instead. `SENSORS=0` skips reading persist and pulling SLPI firmware, and leaves both out of the package.
  Ambient-light readings, Auto-Brightness, motion, automatic rotation and compass readings are unavailable.
  The manual brightness slider still works.

Assembly checks GPU, audio, Wi-Fi, Bluetooth, camera, haptic, sensors and modem separately. It logs each
complete group it skips. `FW_PULL=1` refreshes every enabled group. `FW_FROM=DIR` reuses another
assembly's firmware source tree, with an adb fallback for missing sensor files when sensors are on.

Assembly tries to stage the Bluetooth audio plug-in from your iOS 16.5 IPSW for A2DP. For it,
a fresh extraction keeps the disk images (about 7.2 GB), and `SYSIMAGE_FROM` can supply a retained `rootfs.dmg`.
Assembly continues without Bluetooth audio if the plug-in cannot be staged. Set `BT_AUDIO=0` to skip it.

### Partition backup

`munch-backups/` is the backup of your phone's partitions: a copy of each as it is now, kept on your computer in case
you need it later. It is optional, the kit only reads the phone to make it, and nothing in the kit writes it back.

`BACKUP=1` saves `.img` files for modem, DSP and Bluetooth (both slots where present), `modemst1`,
`modemst2`, `fsg` and, with `SENSORS=1`, `persist`. GPU, Wi-Fi, camera and vibration firmware are files
in `vendor` inside `super`. They are excluded from the partition backup and read individually in the firmware pull.

Assembly skips existing images that match the phone's size and a freshly computed SHA-256. It checks the
phone's hash before and after each replacement, and stops before pulling firmware if verification fails.
**Keep `munch-backups/` private.** It sits beside the package and can contain your IMEI, addresses and
calibration. On a Windows drive under WSL, restrict access to your account with Windows permissions.

## Known limits

- Only the POCO F4 (`munch`). Another phone is refused before anything is done to it.
- Tested on HyperOS `OS4.0.24.0` firmware. The memory regions XBL leaves can move between firmware versions; if the
  kernel stops early on another version, say which one in an issue.
- A boot that resets back to Android in its first seconds has not been seen since kit 1.2 (the likely cause, in the camera's SMMU code, is
  fixed). If it happens, say so in an issue with what you were doing.
- Cellular is off by default. `CELLULAR=1` only adds the Munch X55 SIM/signal boot arguments; the prebuilt workflow
  does not include native CommCenter. A separate local source build is needed for that profile, and modem
  registration is currently failing during X55 Sahara boot.
- iOS runs from RAM: settings and data are gone after a reboot.
