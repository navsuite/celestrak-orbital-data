#!/usr/bin/env bash
# Mirror today's CelesTrak GP data, following https://celestrak.org/usage-policy.php:
# - each file is downloaded once per UTC day; later runs only fill in what is still missing
# - one request per group per run: CelesTrak allows one download of a group per 2-hour update,
#   whatever the format, so a group's second format comes from a later run
# - any response other than 200 or "not updated yet" stops all requests
# Exits 1 when a request failed, so the workflow can retry from another runner.
set -uo pipefail

BASE_URL=${CELESTRAK_URL:-https://celestrak.org/NORAD/elements/gp.php}
DAY=${DAY:-$(date -u +%Y/%j)}
CONSTELLATIONS=(starlink oneweb kuiper qianfan iridium-NEXT globalstar orbcomm eutelsat)
# OMM XML first: since 2026-07-11 new satellites have 6-digit catalog numbers TLE can't carry
FORMATS=(xml tle)

valid() { # format file
    case $1 in
    xml) head -c 512 "$2" | grep -q "<ndm" && tail -c 64 "$2" | grep -q "</ndm>" ;;
    tle) tr -d '\r' <"$2" | awk '(NR % 3 == 2 && !/^1 /) || (NR % 3 == 0 && !/^2 /) { bad = 1 }
                                 END { exit bad || NR == 0 || NR % 3 }' ;;
    esac
}

tmp=$(mktemp)
trap 'rm -f "$tmp"' EXIT

for group in "${CONSTELLATIONS[@]}"; do
    for format in "${FORMATS[@]}"; do
        file="$group/$DAY/$group.$format"
        [ -f "$file" ] && valid "$format" "$file" && continue

        for wait in 15 60 0; do # retry only network failures, which never reached CelesTrak
            code=$(curl -sS --compressed --max-time 300 -o "$tmp" -w '%{http_code}' \
                "$BASE_URL?GROUP=$group&FORMAT=$format") && break
            [ "$wait" = 0 ] || sleep "$wait"
        done

        if [ "$code" = 200 ] && valid "$format" "$tmp"; then
            mkdir -p "$(dirname "$file")"
            cp "$tmp" "$file"
            echo "saved $file"
        elif [ "$code" = 403 ] && grep -q "has not updated" "$tmp"; then
            echo "not updated since this IP's last download, next run retries: $file"
        else
            echo "::error::$file: HTTP $code, stopping all requests: $(head -c 300 "$tmp")"
            exit 1
        fi
        break # one request per group per run
    done
done
