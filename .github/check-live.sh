#!/usr/bin/env bash
set -euo pipefail

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
site=https://lyonspsychologicalservices.com
host=${site#https://}

# Cloudflare sometimes challenges Actions runners. Keep public redirect
# assertions mandatory. For challenged content, verify the TLS origin separately.
used_origin=false
check_url() {
  local url=$1 expected=$2 actual status
  if actual=$(curl -sS -D "$work/headers" --connect-timeout 5 --max-time 10 -o "$work/body" \
    -w '%{http_code} %{redirect_url}' "$url"); then
    if [[ "$actual" == '403 ' && "$url" == "$site/"* && "${GITHUB_ACTIONS:-}" == true ]] &&
       grep -iq '^cf-ray:' "$work/headers"; then
      used_origin=true
      echo "::warning::Cloudflare returned 403 for $url on this runner. Checking xmit directly. Verify public access separately."
      actual=$(curl -sS --connect-to "$host:443:268.xmit.co:443" \
        --connect-timeout 5 --max-time 10 -o "$work/body" -w '%{http_code} %{redirect_url}' "$url") || return 1
    fi
    if [[ "$actual" != "$expected" ]]; then
      echo "$url returned $actual (expected $expected)"
      return 1
    fi
  else
    status=$?
    case $status in
      35|60) echo "$url TLS failed (curl $status). Check the certificate for this hostname." ;;
      *) echo "$url could not be reached (curl $status)." ;;
    esac
    return 1
  fi
}

verify() {
  local from actual
  # Every other Lyons name must end at the primary site, whoever redirects it.
  for from in www.lyonspsychologicalservices.com lyonsbehavioralservices.com www.lyonsbehavioralservices.com; do
    actual=$(curl -sS -L --max-redirs 5 --connect-timeout 5 --max-time 20 -o /dev/null -w '%{url_effective}' "https://$from/legal/") || return 1
    [[ "$actual" == "$site/legal/" ]] || { echo "https://$from/legal/ ended at $actual (expected $site/legal/)"; return 1; }
  done
  # lyons.chat carries the same build on xmit.
  actual=$(curl -sS --connect-to 'lyons.chat:443:268.xmit.co:443' --connect-timeout 5 --max-time 10 -o "$work/body" \
    -w '%{http_code}' https://lyons.chat/xmit-release.txt) || return 1
  [[ "$actual" == 200 ]] && grep -Fxq "$GITHUB_SHA" "$work/body" || { echo "lyons.chat does not serve $GITHUB_SHA on xmit"; return 1; }
  check_url "$site/admin" '301 https://app.pagescms.org/github/adamdjbrett/lyons-1/master' || return 1
  check_url "$site/admin/" '301 https://app.pagescms.org/github/adamdjbrett/lyons-1/master' || return 1
  check_url "$site/" '200 ' || return 1
  grep -Fq "rel=\"canonical\" href=\"$site/\"" "$work/body" || { echo "Unexpected homepage canonical"; return 1; }
  check_url "$site/legal/" '200 ' || return 1
  grep -Fq "$site/legal/" "$work/body" || { echo "Unexpected privacy page URL"; return 1; }
  check_url "$site/xmit-release.txt" '200 ' || return 1
  grep -Fxq "$GITHUB_SHA" "$work/body" || { echo "Live release differs from $GITHUB_SHA"; return 1; }
}

for attempt in {1..12}; do
  if verify "$@"; then
    echo "Site checks passed. Used origin fallback: $used_origin"
    exit 0
  fi
  if (( attempt < 12 )); then sleep 10; fi
done
echo '::error::Public checks failed. Inspect DNS and TLS, then rerun verification without uploading.'
exit 1
