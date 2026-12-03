#!/usr/bin/env bash
# Powers off every web VM in one zone and records who answers for three minutes.
# Usage: scripts/failover.sh <url> [zone]   (default zone: 1)
# For a self-signed certificate, set CURL_CA_BUNDLE to its .crt file.
set -euo pipefail

url="${1:?usage: failover.sh <url> [zone]}"
zone="${2:-1}"
[[ "$zone" =~ ^[123]$ ]] || { echo "zone must be 1, 2 or 3" >&2; exit 1; }

tf="$(cd "$(dirname "$0")/../terraform" && pwd)"
rg="$(terraform -chdir="$tf" output -raw resource_group)"

ids="$(az vm list -g "$rg" --query "[?zones[0]=='$zone'].id" -o tsv)"
[[ -n "$ids" ]] || { echo "no VM in zone $zone" >&2; exit 1; }

log="$(mktemp)"
restore() {
  echo "starting zone $zone again" >&2
  # A VM may already have been replaced by automatic repair.
  # shellcheck disable=SC2086
  az vm start --ids $ids --no-wait >/dev/null || true
}
trap restore EXIT

echo "powering off zone $zone"
# shellcheck disable=SC2086
az vm stop --ids $ids --skip-shutdown --no-wait >/dev/null

end=$((SECONDS + 180))
while ((SECONDS < end)); do
  body="$(curl -s -f -m 2 "$url/" || true)"
  answer="$(sed -n 's/.*"zone": "\([0-9]\)".*/zone \1/p' <<<"$body")"
  echo "$(date -u +%H:%M:%S) ${answer:-FAILED}" | tee -a "$log"
  sleep 0.5
done

echo
echo "answers:"
cut -d' ' -f2- "$log" | sort | uniq -c
echo "full log: $log"
