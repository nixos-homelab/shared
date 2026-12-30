# shellcheck shell=bash
wait_for_http() {
  local url=$1 status deadline=$((SECONDS + 300))
  while (( SECONDS < deadline )); do
    if status=$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 "$url"); then
      case $status in
        2??|3??) return 0 ;;
        408|429|5??) ;;
        *) echo "Readiness check for $url failed with HTTP $status" >&2; return 1 ;;
      esac
    fi
    sleep 5 || return 1
  done
  echo "Timed out waiting for $url (last HTTP status: $status)" >&2
  return 1
}
