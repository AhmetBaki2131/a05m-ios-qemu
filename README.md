# a05m-ios-qemu

Samsung Galaxy A05 (`SM-A055F` / ARM64) ve Linux PC üzerinde **ChefKiss Inferno (`ChefKissInc/QEMUAppleSilicon`)** kullanarak gerçek Apple **iOS (`t8030` / iPhone 11)** başlatma projesi.

## Mimari
- **QEMU Kaynağı:** `ChefKissInc/QEMUAppleSilicon` (Inferno, `t8030` makine hedefi)
- **GitHub Actions CI:** Hem **ARM64 (`ubuntu-24.04-arm`, Galaxy A05 root chroot / Termux proot için)** hem de **x86_64 (`ubuntu-24.04`, PC/WSL2 için)** `qemu-system-aarch64` binary'lerini otomatik derler.
- **Görüntüleme:** `-display vnc=127.0.0.1:0` (telefonda AVNC / RealVNC ile doğrudan kendi ekranında görüntülenir).
- **RAM Ayarı (Galaxy A05 4 GB RAM):** Varsayılan `IOS_RAM=2G` (Android LMKD'nin QEMU'yu kapatmaması için; PC'de `IOS_RAM=4G` kullanılabilir).

## Adımlar
1. GitHub Actions -> **Build ChefKiss Inferno QEMU (ARM64 + x86_64)** çıktısını indir.
2. Resmi Apple iOS 14.0 (`iPhone12,1`, iPhone 11) IPSW dosyasını indir ve `scripts/prepare_ios14.sh` ile çıkar.
3. `scripts/boot_ios14_vnc.sh` ile başlat ve VNC'den `127.0.0.1:5900` adresine bağlan.
