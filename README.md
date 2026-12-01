# Opera AppImage Builder

Opera tarayıcısının üç kanalını (`stable`, `beta`, `developer`) resmi `.deb` paketlerinden **AppImage** olarak paketler.

## Gereksinimler

```
curl  dpkg-deb  grep  sed  sort  find
basename  readlink  dd  od  awk  head  tail
```

Debian/Ubuntu'da tek satır:
```bash
sudo apt-get install -y curl dpkg binutils coreutils findutils
```

## Kullanım

```bash
# x86_64 (varsayılan)
bash opera-builder.sh

# arm64
ARCH=aarch64 bash opera-builder.sh

# Önbellek dizinini özelleştir (CI için)
OPERA_CACHE_DIR=/var/cache/opera-builder bash opera-builder.sh
```

Çıktılar betikle aynı dizine yazılır:

| Dosya | İçerik |
|---|---|
| `Opera-Web-Browser-<kanal>-<versiyon>-<mimari>.AppImage` | Çalıştırılabilir AppImage |
| `Opera-Web-Browser-<kanal>-<versiyon>-<mimari>.AppImage.zsync` | Delta güncelleme meta verisi |
| `SHA256SUMS` | Tüm AppImage'ların SHA-256 özeti |
| `versions.json` | Kanal/versiyon/hash/boyut — makine okunabilir |

## Testler

```bash
bash opera-builder-test.sh
# → 6 geçti, 0 başarısız
```

Testler indirme yapmaz; `_ver_sort`, `_safe_move`, `_verify_elf` fonksiyonlarını doğrular.

## CI (GitHub Actions)

`.github/workflows/build.yml` her gün 06:00 UTC'de çalışır:

1. Opera sunucusundan sürüm kontrol eder — değişmediyse build atlanır.
2. `.cache/opera-builder` önbelleğini geri yükler (Chrome 145 MB yeniden indirilmez).
3. `opera-builder.sh` çalıştırır, testleri geçer.
4. `continuous` release'e AppImage + zsync + SHA256SUMS + versions.json yükler.

Manuel tetiklemek için:
```
GitHub → Actions → Build Opera AppImages → Run workflow
```

## Ortam Değişkenleri

| Değişken | Varsayılan | Açıklama |
|---|---|---|
| `ARCH` | `uname -m` | Hedef mimari: `x86_64` veya `aarch64` |
| `WORK_DIR` | `./tmp/build-<id>` | Geçici build dizini |
| `OPERA_CACHE_DIR` | `./.cache/opera-builder` | Widevine ve FFmpeg önbelleği |
| `LIBFFMPEG_URL` | (otomatik) | FFmpeg URL'sini elle geçersiz kıl |
| `GITHUB_REPOSITORY_OWNER` | `ivan-hc` | zsync güncelleme URL'si için sahip adı |

## Önbellek

İlk build'de `~300 MB` indirilir (Chrome + FFmpeg). Sonraki build'lerde önbellekten alınır:

```
.cache/opera-builder/
├── libwidevinecdm.so   ← Chrome'dan çıkarılır, saklanır
└── libffmpeg.so        ← GitHub API'den indirilir, saklanır
```

Önbelleği sıfırlamak için dizini sil:
```bash
rm -rf .cache/opera-builder/
```

## Mimari Destek

| Mimari | `.deb` | Widevine | AppImage |
|---|---|---|---|
| `x86_64` | `amd64` | `linux_x64` | `x86_64` |
| `aarch64` | `arm64` | `linux_arm64` | `aarch64` |

## Lisans

Bu betik MIT lisansı ile dağıtılmaktadır.
Opera tarayıcısı Opera Software AS'a aittir ve kendi lisans koşullarına tabidir.
