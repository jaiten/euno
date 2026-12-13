#!/usr/bin/env bash
# Downloads the prebuilt sherpa-onnx iOS xcframeworks (with onnxruntime) into Vendor/sherpa-onnx.
# Run once before `xcodegen generate`. The download is pinned and checksum-verified.
set -euo pipefail

VERSION="v1.12.20"
ARCHIVE="sherpa-onnx-${VERSION}-ios-no-tts.tar.bz2"
SHA256="09fd8d60340ccc191a70abb8c896695cdb4cf0511137fe4db6428d90bc1a70c2"
URL="https://github.com/k2-fsa/sherpa-onnx/releases/download/${VERSION}/${ARCHIVE}"

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEST="${ROOT}/Vendor/sherpa-onnx"
STAMP="${DEST}/.version"

if [[ -f "${STAMP}" && "$(cat "${STAMP}")" == "${VERSION}" ]]; then
  echo "sherpa-onnx ${VERSION} already present in ${DEST}"
  exit 0
fi

TMP="$(mktemp -d)"
trap 'rm -rf "${TMP}"' EXIT
echo "Downloading ${URL}"
curl --fail --location --retry 3 --output "${TMP}/${ARCHIVE}" "${URL}"

if command -v shasum >/dev/null; then
  ACTUAL="$(shasum -a 256 "${TMP}/${ARCHIVE}" | cut -d' ' -f1)"
else
  ACTUAL="$(sha256sum "${TMP}/${ARCHIVE}" | cut -d' ' -f1)"
fi
if [[ "${ACTUAL}" != "${SHA256}" ]]; then
  echo "Checksum mismatch for ${ARCHIVE}: expected ${SHA256}, got ${ACTUAL}" >&2
  exit 1
fi

rm -rf "${DEST}"
mkdir -p "${DEST}"
tar -xjf "${TMP}/${ARCHIVE}" -C "${DEST}"
echo "${VERSION}" > "${STAMP}"
echo "Installed sherpa-onnx ${VERSION} into ${DEST}"
