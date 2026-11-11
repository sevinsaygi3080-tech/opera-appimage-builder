name: Build Opera AppImages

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
            wget \
            file \
            binutils \
            gh \
            python3
          rm -rf /var/lib/apt/lists/*

      - name: Build Opera AppImages
        env:
          GITHUB_REPOSITORY_OWNER: ${{ github.repository_owner }}
        shell: bash
        run: |
          chmod +x ./opera-builder.sh
          bash ./opera-builder.sh

      - name: Delete previous build artifacts
        env:
          GH_TOKEN: ${{ github.token }}
        shell: bash
        run: |
          python3 - <<'PY'
          import json, os, subprocess

          repo = os.environ["GITHUB_REPOSITORY"]

          result = subprocess.check_output(
              ["gh", "api", f"repos/{repo}/actions/artifacts?per_page=100"],
              text=True,
          )
          artifacts = json.loads(result).get("artifacts", [])

          for artifact in artifacts:
              if artifact.get("name") == "opera-appimages":
                  artifact_id = artifact["id"]
                  print(f"Deleting previous artifact {artifact_id}")
                  subprocess.run(
                      ["gh", "api", "--method", "DELETE",
                       f"repos/{repo}/actions/artifacts/{artifact_id}"],
                      check=True,
                  )
          PY

      - name: Upload Artifacts
        uses: actions/upload-artifact@v4
        with:
          name: opera-appimages
          path: |
            ./*.AppImage
            ./*.AppImage.zsync
          if-no-files-found: error
          retention-days: 1

      - name: Publish GitHub Release after a successful scheduled or manual build
        if: success() && (github.event_name == 'schedule' || github.event_name == 'workflow_dispatch')
        uses: softprops/action-gh-release@v2
        with:
          tag_name: opera-${{ github.run_number }}
          files: |
            ./*.AppImage
            ./*.AppImage.zsync
          generate_release_notes: true
          fail_on_unmatched_files: true
