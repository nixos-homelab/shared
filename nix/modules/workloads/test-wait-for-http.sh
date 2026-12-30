# shellcheck shell=bash
# The sourced probe calls the curl and sleep stubs.
# shellcheck disable=SC2329
set -euo pipefail
unset SECONDS
# shellcheck source=/dev/null
source "$1"

curl() {
  case $SECONDS in
    0) return 6 ;;
    5) return 7 ;;
    10) echo 503 ;;
    *) echo 200 ;;
  esac
}
sleep() { SECONDS=$((SECONDS + $1)); }

SECONDS=0
wait_for_http http://app/ping
(( SECONDS == 15 ))

curl() { echo 401; }
SECONDS=0
if wait_for_http http://app/ping; then exit 1; fi
(( SECONDS == 0 ))

curl() { echo 503; }
SECONDS=0
if wait_for_http http://app/ping; then exit 1; fi
(( SECONDS == 300 ))
