Aşağıdaki iki dosyanın içeriğini belirtilen yollarla değiştirin.

**`opera-builder.sh`**

```bash
#!/usr/bin/env bash
set -Eeuo pipefail
umask 022

APP=opera
SCRIPT_ROOT=$(CDPATH= cd "$(dirname "$0")" && pwd)
WORK_DIR="${WORK_DIR:-$SCRIPT_ROOT/tmp}"
APPIMAGE_OWNER="${GITHUB_REPOSITORY_OWNER:-ivan-hc}"

_die() {
    printf '%s\n' "opera-builder: $*" >&2
    exit 1
}

require_cmd() {
    command -v "$1" >/dev/null 2>&1 || _die "Required command not found: $1"
}

for cmd in curl grep sed sort tail head find dpkg-deb basename readlink; do
    require_cmd "$cmd"
done

_download_file() {
    local url="$1"
    local target="$2"
    local tmp="${target}.part"

    rm -f "$tmp"
    curl -fL --retry 5 --retry-delay 2 --retry-all-errors --retry-connrefused \
        --connect-timeout 15 --max-time 300 -C - \
        -o "$tmp" "$url" \
        || _die "Could not download $url"
    [ -s "$tmp" ] || _die "Downloaded file is empty: $url"
    mv "$tmp" "$target" || _die "Could not install $target"
}

shopt -s nullglob
mkdir -p "$WORK_DIR"
cd "$WORK_DIR"

if [ ! -s ./appimagetool ] || [ ! -x ./appimagetool ]; then
    tool_tmp="$WORK_DIR/appimagetool.part"
    _download_file "https://github.com/pkgforge-dev/appimagetool/releases/latest/download/appimagetool-x86_64-linux" "$tool_tmp"
    chmod a+x "$tool_tmp"
    mv "$tool_tmp" ./appimagetool || _die "Could not install appimagetool"
fi

if [ ! -s ./libwidevinecdm.so ]; then
    chrome_deb="$WORK_DIR/google-chrome-stable_current_amd64.deb"
    chrome_tmp="$chrome_deb.part"
    extract_dir="$WORK_DIR/chrome-extract"

    rm -rf "$extract_dir"
    rm -f "$chrome_tmp"
    mkdir -p "$extract_dir"

    _download_file "https://dl.google.com/linux/direct/google-chrome-stable_current_amd64.deb" "$chrome_tmp"
    dpkg-deb -f "$chrome_tmp" Package >/dev/null || _die "Downloaded Chrome package is invalid"
    mv "$chrome_tmp" "$chrome_deb" || _die "Could not store Chrome package"

    dpkg-deb -x "$chrome_deb" "$extract_dir" || _die "Could not extract Chrome package"

    widevine="$extract_dir/opt/google/chrome/WidevineCdm/_platform_specific/linux_x64/libwidevinecdm.so"
    [ -s "$widevine" ] || _die "Widevine library not found in Chrome package"

    cp "$widevine" ./libwidevinecdm.so || _die "Could not copy Widevine library"
fi

if [ ! -s ./libffmpeg.so ]; then
    LIBFFMPEG_URL="${LIBFFMPEG_URL:-}"

    if [ -z "$LIBFFMPEG_URL" ]; then
        for aurl in \
            "https://aur.archlinux.org/cgit/aur.git/plain/.SRCINFO?h=opera" \
            "https://aur.archlinux.org/cgit/aur.git/plain/.SRCINFO?h=opera-beta" \
            "https://aur.archlinux.org/cgit/aur.git/plain/.SRCINFO?h=opera-developer"; do
            srcinfo=$(curl -fsSL --retry 5 --retry-delay 2 --retry-all-errors --retry-connrefused \
                --connect-timeout 15 --max-time 300 "$aurl" 2>/dev/null) || continue
            LIBFFMPEG_URL=$(printf '%s\n' "$srcinfo" \
                | grep -Eo 'https?://[^[:space:]]+libffmpeg\.so[^[:space:]]*' \
                | head -n 1 || true)
            [ -n "$LIBFFMPEG_URL" ] && break
        done
    fi

    [ -n "$LIBFFMPEG_URL" ] || _die "Could not find libffmpeg.so URL. Set LIBFFMPEG_URL manually."

    ffmpeg_tmp="$WORK_DIR/libffmpeg.so.part"
    _download_file "$LIBFFMPEG_URL" "$ffmpeg_tmp"
    mv "$ffmpeg_tmp" ./libffmpeg.so || _die "Could not store libffmpeg.so"
fi

_build_channel() {
    channel=$1
    base_url="https://deb.opera.com/opera-${channel}/pool/non-free/o/opera-${channel}/"

    printf 'Building Opera %s...\n' "$channel"

    page=$(curl -fsSL --retry 5 --retry-delay 2 --retry-all-errors --retry-connrefused \
        --connect-timeout 15 --max-time 300 "$base_url" 2>/dev/null) \
        || _die "Could not read Opera $channel package index"

    package_name=$(printf '%s\n' "$page" \
        | grep -Eo 'href="[^"]+\.deb"' \
        | sed -E 's/^href="(.*)"$/\1/' \
        | while IFS= read -r link; do
            link="${link%%\?*}"
            link="${link%%#*}"
            basename "$link"
          done \
        | grep -E "^opera-${channel}_[^/]+_amd64\.deb$" \
        | sort -Vu \
        | tail -n 1 || true)

    [ -n "$package_name" ] || _die "No amd64 .deb package found for Opera $channel"

    pkg_path="$WORK_DIR/${channel}.deb"
    pkg_tmp="$pkg_path.part"
    _download_file "${base_url}/${package_name}" "$pkg_tmp"

    version=$(dpkg-deb -f "$pkg_tmp" Version) || _die "Downloaded package is invalid for $channel"
    architecture=$(dpkg-deb -f "$pkg_tmp" Architecture) || _die "Could not read package architecture for $channel"
    [ "$architecture" = amd64 ] || _die "Unexpected package architecture for Opera $channel: $architecture"
    [ -n "$version" ] || _die "Version is empty for $channel"
    mv "$pkg_tmp" "$pkg_path" || _die "Could not store Opera $channel package"

    extract_dir="$WORK_DIR/${channel}-extract"
    appdir="$WORK_DIR/${channel}.AppDir"
    rm -rf "$extract_dir" "$appdir"
    mkdir -p "$extract_dir" "$appdir"

    dpkg-deb -x "$pkg_path" "$extract_dir" || _die "Could not extract Opera $channel package"

    found_runtime=0
    for runtime_dir in "$extract_dir"/usr/lib/x86_64-linux-gnu/oper*; do
        [ -d "$runtime_dir" ] || continue
        for item in "$runtime_dir"/* "$runtime_dir"/.[!.]*; do
            [ -e "$item" ] || continue
            cp -a "$item" "$appdir/" || _die "Could not copy Opera runtime file: $item"
            found_runtime=1
        done
    done
    [ "$found_runtime" -eq 1 ] || _die "Opera runtime directory was not found in $package_name"

    desktop_candidates=()
    if [ -d "$extract_dir/usr/share/applications" ]; then
        while IFS= read -r candidate; do
            desktop_candidates+=("$candidate")
        done < <(find "$extract_dir/usr/share/applications" -maxdepth 1 -type f -name '*.desktop' 2>/dev/null | sort)
    fi

    if [ "${#desktop_candidates[@]}" -eq 0 ]; then
        desktop_candidates=("$appdir"/*.desktop)
    fi

    if [ "${#desktop_candidates[@]}" -eq 0 ]; then
        _die "No .desktop file found for Opera $channel"
    fi

    desktop_file="${desktop_candidates[0]}"
    desktop_name=$(basename "$desktop_file")
    desktop_dest="$appdir/$desktop_name"
    if [ "$desktop_file" != "$desktop_dest" ]; then
        cp "$desktop_file" "$desktop_dest" || _die "Could not copy desktop file"
    fi

    for candidate in "$appdir"/*.desktop; do
        [ -e "$candidate" ] || continue
        sed -i '/TargetEnvironment/d' "$candidate"
    done

    icon_file=""
    for candidate in \
        "$extract_dir"/usr/share/icons/hicolor/*/apps/*.png \
        "$extract_dir"/usr/share/pixmaps/*.png \
        "$extract_dir"/usr/share/pixmaps/*/*.png
    do
        [ -e "$candidate" ] || continue
        icon_file="$candidate"
        break
    done

    [ -n "$icon_file" ] || _die "No PNG icon found for Opera $channel"
    cp "$icon_file" "$appdir/.DirIcon" || _die "Could not copy .DirIcon"

    cp "$WORK_DIR/libwidevinecdm.so" "$appdir/" || _die "Could not add Widevine to Opera $channel"
    if [ -f "$appdir/libffmpeg.so" ]; then
        mv "$appdir/libffmpeg.so" "$appdir/libffmpeg.so.old" || _die "Could not back up old libffmpeg.so"
    fi
    cp "$WORK_DIR/libffmpeg.so" "$appdir/libffmpeg.so" || _die "Could not add FFmpeg to Opera $channel"

    binary="$APP"
    if [ "$channel" != stable ]; then
        binary="${APP}-${channel}"
    fi
    if [ ! -x "$appdir/$binary" ]; then
        for candidate in opera opera-stable opera-beta opera-developer; do
            if [ -x "$appdir/$candidate" ]; then
                binary=$candidate
                break
            fi
        done
    fi
    [ -x "$appdir/$binary" ] || _die "Opera executable not found at AppDir root (channel: $channel)"

    cat > "$appdir/AppRun" <<EOF
#!/bin/sh
HERE="\$(dirname "\$(readlink -f "\$0")")"
export UNION_PRELOAD="\$HERE"
exec "\$HERE/$binary" "\$@"
EOF
    chmod a+x "$appdir/AppRun"

    appimage_name="Opera-Web-Browser-${channel}-${version}-x86_64.AppImage"

    APPIMAGE_ARCH=x86_64 VERSION="$version" "$WORK_DIR/appimagetool" \
        -u "gh-releases-zsync|$APPIMAGE_OWNER|Opera-appimage|continuous|*-${channel}-*x86_64.AppImage.zsync" \
        -n "$appimage_name" \
        "$appdir" \
        || _die "appimagetool failed for Opera $channel"

    output_path="$WORK_DIR/$appimage_name"
    [ -s "$output_path" ] || _die "AppImage was not created for Opera $channel"

    mv "$output_path" "$SCRIPT_ROOT/" || _die "Could not move AppImage to repo root"
    if [ -f "${output_path}.zsync" ]; then
        mv "${output_path}.zsync" "$SCRIPT_ROOT/" || _die "Could not move AppImage zsync metadata"
    fi
}

_build_channel stable
_build_channel beta
_build_channel developer

printf 'All Opera AppImages built successfully in %s\n' "$SCRIPT_ROOT"
```

**`.github/workflows/build-opera.yml`**

```yaml
name: Build Opera AppImages

concurrency:
  group: opera-appimages
  cancel-in-progress: false

on:
  workflow_dispatch:
  schedule:
    - cron: '0 0 * * 1'
  push:
    branches:
      - main

jobs:
  build-opera:
    runs-on: ubuntu-latest
    container:
      image: node:24-trixie
    timeout-minutes: 180
    permissions:
      contents: write
      actions: write

    steps:
      - name: Checkout repository
        uses: actions/checkout@v4

      - name: Install required system packages
        run: |
          apt-get update
          apt-get install -y --no-install-recommends \
            ca-certificates \
            curl \
            dpkg-dev \
            file \
            binutils \
            gh \
            python3
          rm -rf /var/lib/apt/lists/*

      - name: Preparation - delete all previous Opera AppImages artifacts (required)
        env:
          GH_TOKEN: ${{ github.token }}
        shell: bash
        run: |
          set -Eeuo pipefail

          artifact_ids="$(
            gh api --paginate \
              --jq '.artifacts[] | select(.name == "opera-appimages") | .id' \
              "repos/${GITHUB_REPOSITORY}/actions/artifacts?per_page=100"
          )"

          if [[ -z "$artifact_ids" ]]; then
            echo "No previous opera-appimages artifacts found."
            exit 0
          fi

          while IFS= read -r artifact_id; do
            [[ -n "$artifact_id" ]] || continue
            echo "Deleting previous artifact: ${artifact_id}"
            gh api --method DELETE \
              "repos/${GITHUB_REPOSITORY}/actions/artifacts/${artifact_id}"
          done <<< "$artifact_ids"

      - name: Build Opera AppImages
        env:
          GITHUB_REPOSITORY_OWNER: ${{ github.repository_owner }}
        shell: bash
        run: |
          chmod +x ./opera-builder.sh
          bash ./opera-builder.sh

      - name: Upload latest artifacts
        uses: actions/upload-artifact@v4
        with:
          name: opera-appimages
          path: |
            ./*.AppImage
            ./*.AppImage.zsync
          if-no-files-found: error
          retention-days: 14

      - name: Publish GitHub Release after every successful build
        if: success()
        uses: softprops/action-gh-release@v2
        with:
          tag_name: opera-${{ github.run_number }}
          files: |
            ./*.AppImage
            ./*.AppImage.zsync
          generate_release_notes: true
          fail_on_unmatched_files: true
```
