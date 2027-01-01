#!/usr/bin/env bash
# Installs the pinned security scanners into $1 (default: $RUNNER_TEMP/bin), verifying every
# download against the SHA-256 published with that release. Linux x86_64 only (CI runners).
# A checksum mismatch or a failed download stops the job: the gate never runs unpinned tools.
set -euo pipefail
dest="${1:-${RUNNER_TEMP:?}/bin}"
mkdir -p "$dest"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

fetch() { # url file sha256
  curl -sSfL --retry 3 -o "$work/$2" "$1"
  echo "$3  $work/$2" | sha256sum -c --quiet -
}

fetch https://github.com/gitleaks/gitleaks/releases/download/v8.30.1/gitleaks_8.30.1_linux_x64.tar.gz \
  gitleaks.tgz 551f6fc83ea457d62a0d98237cbad105af8d557003051f41f3e7ca7b3f2470eb
tar -xzf "$work/gitleaks.tgz" -C "$dest" gitleaks

fetch https://github.com/trufflesecurity/trufflehog/releases/download/v3.100.1/trufflehog_3.100.1_linux_amd64.tar.gz \
  trufflehog.tgz b2460688116f29ce33f1afe16d14fef3fa3db928e74ba55a6c9fed392c60ad69
tar -xzf "$work/trufflehog.tgz" -C "$dest" trufflehog

fetch https://github.com/rhysd/actionlint/releases/download/v1.7.12/actionlint_1.7.12_linux_amd64.tar.gz \
  actionlint.tgz 8aca8db96f1b94770f1b0d72b6dddcb1ebb8123cb3712530b08cc387b349a3d8
tar -xzf "$work/actionlint.tgz" -C "$dest" actionlint

fetch https://github.com/google/osv-scanner/releases/download/v2.7.1/osv-scanner_linux_amd64 \
  osv-scanner fb7dab19a8bd9bbe5c3189f09d4b7ee1820c9553a23bac202648a56efd2f6ee8
install -m 0755 "$work/osv-scanner" "$dest/osv-scanner"

# pip accepts only a PEP 427 wheel filename, so keep the published name.
zizmor_wheel="zizmor-1.33.1-py3-none-manylinux_2_28_x86_64.whl"
fetch "https://files.pythonhosted.org/packages/py3/z/zizmor/$zizmor_wheel" \
  "$zizmor_wheel" 49eb92a95347e7da58c3123e4d5b297dbb6fe8ecc328e9db68df14c08e25e151
python3 -m pip install --quiet --no-deps --target "$work/zizmor" "$work/$zizmor_wheel"
install -m 0755 "$(find "$work/zizmor" -path '*bin/zizmor' -type f | head -1)" "$dest/zizmor"

echo "$dest" >> "${GITHUB_PATH:-/dev/null}"
"$dest/gitleaks" version; "$dest/trufflehog" --version 2>&1 | head -1; "$dest/actionlint" -version | head -1
"$dest/osv-scanner" --version | head -1; "$dest/zizmor" --version
