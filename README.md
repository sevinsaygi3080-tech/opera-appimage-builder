# Opera AppImage Builder

Opera tarayıcısının üç kanalını (`stable`, `beta`, `developer`) resmi `.deb` paketlerinden **AppImage** olarak paketler.

## Gereksinimler

```
curl  dpkg-deb  grep  sed  sort  find
basename  readlink  dd  od  awk  head  tail  readelf  jq  sha256sum
```

Debian/Ubuntu'da tek satır:
```bash
sudo apt-get install -y curl dpkg binutils coreutils findutils jq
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
| `versions.json` | Kanal sürümleri ve hash’leri; build girdilerinin kaynakları ve SHA-256 özetleri |

Manifestteki `signature_verified` ve `sha256_verified` alanları, metadata/local hash ile upstream kriptografik doğrulamayı ayırır. Opera ve Chrome `.deb` imzaları doğrulanmaz; Widevine için burada upstream checksum doğrulaması yoktur. Bu nedenle ilgili doğrulama bayrakları `false` olarak kaydedilir; SHA-256 alanları yalnızca indirilen/build girdisi için hesaplanan yerel özettir.

## Testler

```bash
bash opera-builder-test.sh
# → 37 geçti, 0 başarısız
```

`opera-builder-test.sh` indirme yapmayan birim testleridir ve üretim koduyla aynı yardımcı fonksiyonları `opera-builder-lib.sh` dosyasından yükler. CI ayrıca oluşturulan her AppImage'ı hedef mimari açısından doğrular ve FUSE gerektirmeyen extract-and-run modunda headless `--version` başlatma testi yapar (`opera-builder-smoke-test.sh`).

## CI (GitHub Actions)

`.github/workflows/build.yml` her gün 06:00 UTC'de x86_64 ve ARM64 sürümlerini kontrol eder; değişiklik bulunan sürümler için iki mimaride build başlatır:

1. Her kanalın amd64 ve arm64 paket sürümünü ayrı ayrı kontrol eder — değişiklik yoksa zamanlanmış build atlanır.
2. `.cache/opera-builder` önbelleğini mimariye göre geri yükler (Chrome 145 MB yeniden indirilmez).
3. `opera-builder.sh` çalıştırır, testleri geçer.
4. Mimariye özel release tag'ine AppImage + zsync + SHA256SUMS + versions.json yükler (`x86_64`: `continuous`, `aarch64`: `continuous-aarch64`).

Manuel tetiklemek için:
```
GitHub → Actions → Build Opera AppImages → Run workflow
```

## Ortam Değişkenleri

| Değişken | Varsayılan | Açıklama |
|---|---|---|
| `ARCH` | `uname -m` | Hedef mimari: `x86_64` veya `aarch64` |
| `WORK_DIR` | `./tmp/build-<id>` | Build dizini; elle belirtilirse otomatik silinmez |
| `OPERA_CACHE_DIR` | `./.cache/opera-builder` | Mimariye özel alt dizinleri olan Widevine ve FFmpeg önbellek kökü |
| `WIDEVINE_CACHE_MAX_AGE_DAYS` | `30` | Widevine önbelleğinin yenilenme süresi; `0` her build'de yeniler |
| `LIBFFMPEG_URL` | (otomatik) | FFmpeg URL'sini elle geçersiz kıl |
| `LIBFFMPEG_SHA256` | (GitHub release API'den otomatik) | Özel FFmpeg URL'si için beklenen SHA-256 özeti |
| `ALLOW_UNVERIFIED_LIBFFMPEG` | `0` | Digest olmayan FFmpeg kaynağını bilerek kabul etmek için `1` yap |
| `GITHUB_REPOSITORY_OWNER` | `ivan-hc` | zsync güncelleme URL'si için sahip adı |
| `APPIMAGE_RELEASE_TAG` | Mimariye göre: `continuous` / `continuous-aarch64` | zsync güncelleme metadata'sının release tag'i; gerektiğinde elle geçersiz kılınabilir |

`appimagetool` ve otomatik GitHub FFmpeg indirmeleri GitHub Releases API'sindeki SHA-256 özetiyle doğrulanır. Özel `LIBFFMPEG_URL` kullanırken `LIBFFMPEG_SHA256` belirtin. Digest bulunmayan AUR fallback'i, özel URL veya önceden yerleştirilmiş FFmpeg varsayılan olarak build'i durdurur; yalnızca bilinçli olarak `ALLOW_UNVERIFIED_LIBFFMPEG=1` verilirse mimari kontrolüyle kabul edilir. Chrome ve Opera `.deb` paketlerinde beklenen paket adı, mimari ve sürüm alanları kontrol edilir; bu kontroller imza/doğrulanmış upstream checksum yerine geçmez.

## Önbellek

İlk build'de `~300 MB` indirilir (Chrome + FFmpeg). Sonraki build'lerde önbellekten alınır; varsayılan olarak 30 günden eski Widevine kopyası Chrome paketinden yenilenir (`WIDEVINE_CACHE_MAX_AGE_DAYS` ile ayarlanabilir):

```
.cache/opera-builder/
├── x86_64/
│   ├── libwidevinecdm.so   ← x86_64 Chrome'dan çıkarılır
│   ├── widevine-provenance.json ← içerik hash'iyle eşleştirilmiş kaynak metadata'sı
│   └── libffmpeg.so        ← x86_64 Opera ile uyumlu FFmpeg
└── aarch64/
    ├── libwidevinecdm.so   ← ARM64 Chrome'dan çıkarılır
    ├── widevine-provenance.json ← içerik hash'iyle eşleştirilmiş kaynak metadata'sı
    └── libffmpeg.so        ← ARM64 Opera ile uyumlu FFmpeg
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
