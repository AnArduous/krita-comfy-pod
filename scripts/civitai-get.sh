#!/bin/bash
# Download one Civitai file:  civitai-get.sh <versionId> <fileId> <outfile>
# The API key comes only from $CIVITAI_TOKEN (set it from a provider secret). It is never printed or saved.
set -euo pipefail
OUT=$3
if [ -s "$OUT" ]; then echo "already there: $OUT"; exit 0; fi
T=$(printf '%s' "${CIVITAI_TOKEN:-}" | tr -cd 'A-Za-z0-9_-')
if [ -z "$T" ]; then echo "CIVITAI_TOKEN is not set - skipped $OUT"; exit 1; fi
HDR=$(mktemp); chmod 600 "$HDR"; trap 'rm -f "$HDR"' EXIT
printf 'Authorization: Bearer %s\n' "$T" > "$HDR"
RES=$(curl -s -o /dev/null -w '%{http_code} %{redirect_url}' -H @"$HDR" "https://civitai.com/api/download/models/$1?fileId=$2")
URL=${RES#* }
if [ -z "$URL" ]; then echo "Civitai refused it: HTTP ${RES%% *} (401 = key not accepted)"; exit 1; fi
mkdir -p "$(dirname "$OUT")"
aria2c -q -c -x 16 -s 16 --file-allocation=none --max-tries=5 --retry-wait=5 \
  -d "$(dirname "$OUT")" -o "$(basename "$OUT").part" "$URL"
mv "$OUT.part" "$OUT"
ls -l "$OUT"
echo "DOWNLOAD OK"
