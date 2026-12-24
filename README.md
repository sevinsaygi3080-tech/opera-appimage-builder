# Opera AppImage Builder

Opera tarayıcısının (`stable`, `beta`, `developer`) hedef mimaride mevcut ve imzalı APT metadata'sında bulunan kanallarını resmi `.deb` paketlerinden **AppImage** olarak paketler.

## Gereksinimler

```
curl  dpkg-deb  dpkg  grep  sed  sort  find  gzip  gpg  gpgv
basename  readlink  dd  od  awk  head  tail  readelf  jq  sha256sum  python3
```

Debian/Ubuntu'da tek satır:
```bash
sudo apt-get install -y curl dpkg binutils coreutils findutils jq gnupg gpgv gzip python3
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

Manifestte `.deb` dosyasının bireysel imzası (`signature_verified:false`) ile APT repository imzası (`repository_signature_verified:true`) ayrıdır; `.deb` SHA-256 değerleri imzalı `Packages.gz` index'iyle doğrulanır. Widevine için bağımsız upstream checksum olmadığı `sha256_verified:false` olarak kalır; ancak build'de kullanılan cache provenance'ı hash'e bağlı, repository imzası doğrulanmış Chrome girdisini gerektirir ve güncel olarak çözümlenen Chrome sürümü, paket özeti ve imzalayan anahtar parmak iziyle eşleşmelidir.

## Testler

```bash
bash opera-builder-test.sh
# → 84 geçti, 0 başarısız

# GPG/GPGV gerektirir; geçici anahtarla imza, indeks ve APT paket çözümleme akışını sınar
bash opera-builder-apt-test.sh
```

`opera-builder-test.sh` indirme yapmayan birim testleridir ve üretim koduyla aynı yardımcı fonksiyonları `opera-builder-lib.sh` dosyasından yükler. `opera-builder-apt-test.sh` CI'da geçici GPG anahtarı üretip imza, pinned fingerprint ve bozulmuş InRelease reddini ve önceden GPG home bulunmayan ortamı kriptografik olarak sınar (6 kontrol). `opera-builder-smoke-test-checks.sh` geçerli, bozuk ve eksik checksum manifestleri için smoke-test bütünlük kapısını yerel ELF fixture'larıyla sınar. `opera-builder-codec-test-checks.sh` codec testinin başarı/başarısızlık sonucunu çevrimdışı fixture'larla denetler. `opera-builder-artifact-test.sh`, release artifact doğrulayıcısını x86_64 ve aarch64 sağlam fixture'larıyla ve mimari/hash/set uyuşmazlıklarıyla test eder. Build CI ayrıca `SHA256SUMS` içeriğini doğrular, her AppImage'ın manifestte yer aldığını kontrol eder; ardından her AppImage'ı hedef mimari açısından doğrular, FUSE gerektirmeyen extract-and-run modunda headless `--version` başlatma testi yapar ve gerçek Opera AppImage içinde yerel H.264 video ile AAC ses örneğini başlatıp oynatımın başladığını doğrular (`opera-builder-smoke-test.sh`, `opera-builder-codec-test.sh`). Codec testi bu iki formatın oynatımını sınar; diğer codec'ler veya yayın servisleri için kapsam garantisi değildir.

## CI (GitHub Actions)

`.github/workflows/build.yml` her gün 06:00 UTC'de x86_64 ve ARM64 sürümlerini kontrol eder; değişiklik bulunan sürümler için iki mimaride build başlatır:

1. Her Opera kanalının amd64/arm64 sürümünü, Google Chrome stable paket kimliğini (sürüm, SHA-256 ve imzalayan anahtar parmak izi) ve her mimarinin FFmpeg release SHA-256 özetini izler. Opera, Chrome veya FFmpeg girdisi değişince ilgili mimari rebuild edilir; değişiklik yoksa zamanlanmış build atlanır. Chrome paket kimliği build kararı için imzalı Google APT metadata'sından türetilir; build sırasında indirilen .deb'in sürümü ve SHA-256 özeti aynı imzalı metadata ile doğrulanır.
2. `.cache/opera-builder` önbelleğini mimari, Opera stable ve imzalı Chrome paket kimliğine göre geri yükler. Widevine cache'i yalnızca en son imzalı Chrome paketinin sürümü, SHA-256'sı ve imzalayan anahtar parmak iziyle eşleşiyorsa kullanılır; Chrome girdisi değiştiğinde 30 günlük TTL beklenmeden yenilenir.
3. `opera-builder.sh` çalıştırır, testleri geçer.
4. Mimariye özel release tag'ine AppImage + zsync + SHA256SUMS + versions.json yükler (`x86_64`: `continuous`, `aarch64`: `continuous-aarch64`).

Workflow'lar Ubuntu 24.04 runner'larını ve GitHub Actions'ların Node 24 kullanan sürümlerini tam commit SHA'larıyla sabitler. Yayın işi, Actions artifact depolama kotasına bağımlı olmamak için build ve doğrulamayı yayın runner'ında doğrudan yapar; ardından doğrulanmış AppImage, zsync, SHA256SUMS ve versions.json dosyalarını mimariye özel release'e yükler; yükleme sonrası GitHub API'nin bildirdiği her varlığın SHA-256 özeti ve boyutu yerel build dosyalarıyla karşılaştırılır, uyuşmazlıkta workflow başarısız olur. İmzalı repository index'i belirli bir mimaride kanal paketi içermiyorsa yalnızca o kanal atlanır; diğer kanallar yayımlanabilir. Hiç kanal yoksa boş release oluşturulmaz. `GITHUB_TOKEN` için varsayılan izin yalnızca `contents: read`; `contents: write` sadece release yayımlama işinde verilir. Ayrı `tests.yml` workflow'u push ve pull request'lerde indirme/build yapmadan shell, helper, codec-test sonuç kapısı, release-artifact doğrulayıcı, workflow sürüm ayrıştırma ve imza testlerini çalıştırır.

AArch64 FFmpeg için NW.js prebuilt projesinin Linux ARM64 varlığı otomatik kullanılır; GitHub release SHA-256'sı doğrulanır ve Chromium major.minor.build dalı Chrome'un imzalı paket sürümüyle eşleşmelidir. NW.js asset'i `proprietary_codecs=true` ve `ffmpeg_branding=Chrome` ile oluşturulur; böylece genel/azaltılmış FFmpeg derlemesi değil Chromium'un etkin codec konfigürasyonu kullanılır. İsteğe bağlı olarak workflow-dispatch `ffmpeg_url`/`ffmpeg_sha256` girdileri veya Actions repository variables `LIBFFMPEG_AARCH64_URL`/`LIBFFMPEG_AARCH64_SHA256` ile kaynağı geçersiz kılabilirsiniz. Özel URL doğrudan `libffmpeg.so` dosyasına işaret etmelidir. Yanlış ELF mimarisi SHA doğrulamasından sonra ama önbelleğe yazılmadan önce reddedilir. Workflow girdileri sadece seçilen mimarideki bu build için kullanılır.

Manuel tetiklemek için:
```
GitHub → Actions → Build Opera AppImages → Run workflow
```
`publish=false` seçilirse gerçek build, checksum, artifact doğrulayıcı, başlatma smoke testi ve H.264/AAC oynatım testi çalışır; release güncellenmez. Bu modda artifact yüklemesi varsayılan olarak kapalıdır; `upload_artifact=true` ile bir gün saklanan workflow artifact'ı ayrıca istenebilir. `publish=true` seçilirse build job'ı yayın runner'ında doğrudan çalışır, Actions artifact yüklemesi yapılmaz. İş akışı manuel yayını varsayılan dal dışında reddeder ve release job'ı için `appimage-release` deployment environment'ını kullanır. GitHub tarafında da koruma için **Settings → Environments → appimage-release → Deployment branches and tags** altında yalnızca varsayılan dala izin verin; environment yoksa aynı adla oluşturun. Test build'leri için `publish=false` kullanın. Zamanlanmış yayınlar GitHub Actions'ın varsayılan dal kuralını izler.

## Ortam Değişkenleri

| Değişken | Varsayılan | Açıklama |
|---|---|---|
| `ARCH` | `uname -m` | Hedef mimari: `x86_64` veya `aarch64` |
| `WORK_DIR` | `./tmp/build-<id>` | Build dizini; elle belirtilirse otomatik silinmez |
| `OPERA_CACHE_DIR` | `./.cache/opera-builder` | Mimariye özel alt dizinleri olan Widevine ve FFmpeg önbellek kökü |
| `WIDEVINE_CACHE_MAX_AGE_DAYS` | `30` | Widevine önbelleğinin yenilenme süresi; `0` her build'de yeniler |
| `ALLOW_UNVERIFIED_WIDEVINE` | `0` | Önceden yerleştirilmiş ve imzalı Chrome provenance'ı bulunmayan Widevine dosyasını bilerek kabul etmek için `1` yap |
| `LIBFFMPEG_URL` | (otomatik) | FFmpeg URL'sini elle geçersiz kıl; AArch64 ZIP varlığı otomatik indirilip güvenli çıkarılır |
| `LIBFFMPEG_SHA256` | (otomatik) | Özel doğrudan `.so` URL'si için beklenen SHA-256 özeti |
| `ALLOW_UNVERIFIED_LIBFFMPEG` | `0` | Digest olmayan FFmpeg kaynağını bilerek kabul etmek için `1` yap |
| `GITHUB_REPOSITORY_OWNER` | `ivan-hc` | zsync güncelleme URL'si için sahip adı |
| `APPIMAGE_RELEASE_TAG` | Mimariye göre: `continuous` / `continuous-aarch64` | zsync güncelleme metadata'sının release tag'i; gerektiğinde elle geçersiz kılınabilir |

Tüm indirmeler HTTPS ile sınırlandırılır; yönlendirmeler de HTTPS dışına çıkamaz. `appimagetool` ve otomatik GitHub FFmpeg indirmeleri GitHub Releases API'sindeki SHA-256 özetiyle doğrulanır. ModLabsCC'nin otomatik FFmpeg asset'i yalnızca Linux x86_64 içindir; AArch64 build'i NW.js'in eşleşen Chromium sürüm dallı, GitHub SHA-256 ile doğrulanan ARM64 asset'ini kullanır. Özel `LIBFFMPEG_URL` kullanırken `LIBFFMPEG_SHA256` belirtin. Digest bulunmayan AUR fallback'i, özel URL veya önceden yerleştirilmiş FFmpeg varsayılan olarak build'i durdurur; yalnızca bilinçli olarak `ALLOW_UNVERIFIED_LIBFFMPEG=1` verilirse mimari kontrolüyle kabul edilir. Chrome ve Opera `.deb` paketleri için resmî APT `InRelease` imzası sabitlenmiş anahtar parmak izleriyle doğrulanır; imzalı `Packages.gz` index özeti kontrol edilir ve paketin SHA-256'sı index'teki değerle karşılaştırılır. Opera anahtarı `6C86BE214648376680CA957B11EE8C00B693A745`, Google anahtarı `EB4C1BFD4F042F6DDDCCEC917721F63BD38B4796` olarak sabitlenmiştir; anahtar değişimi build'i fail-closed durdurur ve bilinçli fingerprint güncellemesi gerektirir. InRelease tarihi en fazla yedi günlük kabul edilir; varsa `Valid-Until` süresi de uygulanır. `.deb` dosyasının kendisi ayrı bir OpenPGP imzası taşımadığından manifest `signature_verified:false`, `repository_signature_verified:true` olarak ayrım yapar. `versions.json` ayrıca Release URL'sini ve doğrulanan anahtar parmak izini kaydeder. Widevine ayrıca bağımsız bir upstream checksum ile doğrulanmaz; fakat yeni indirilen Chrome paketi imzalı repository metadata'sına göre doğrulanır.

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
