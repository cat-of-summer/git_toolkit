# FTP over long-lived lftp processes. Some servers leave part of the new connections unanswered, so
# a step connects once and sends its commands into that session; a lost one is started again.
# Inputs: FTP_HOST, FTP_PORT, FTP_USER, FTP_PASS.
ftp_settings() {
  printf '%s\n' \
    "set net:timeout 30" \
    "set net:max-retries 5" \
    "set net:reconnect-interval-base 3" \
    "set net:reconnect-interval-multiplier 1" \
    "set dns:fatal-timeout 15" \
    "set ftp:passive-mode true" \
    "set ssl:verify-certificate no" \
    "set file:charset UTF-8" \
    "set xfer:clobber true" \
    "set cache:enable false" \
    "set cmd:verify-path-cached true" \
    "set cmd:fail-exit false"
}

# An argument in lftp double quotes.
ftp_quote() { local s="${1//\\/\\\\}"; printf '"%s"' "${s//\"/\\\"}"; }

ftp_start() {
  local s="$1" fd
  rm -rf "${s:?}"; mkdir -p "$s"; mkfifo "$s/in"
  exec {fd}<>"$s/in"
  lftp -u "${FTP_USER:?FTP_USER is not set},${FTP_PASS:-}" -p "${FTP_PORT:-21}" "${FTP_HOST:?FTP_HOST is not set}" \
    <&"$fd" >>"$s/out" 2>>"$s/err" &
  echo "$!" > "$s/pid"
  disown
  ftp_settings >&"$fd"
  exec {fd}>&-
}

# Runs the commands from stdin in the session directory $1 for at most $2 seconds (0 - no limit).
# Returns the status of the last command, 124 when the session gave no answer and was dropped.
ftp_run() {
  local s="$1" limit="$2" id pid rc="" end cmds
  cmds="$(grep -v '^$' || true)"
  pid="$(cat "$s/pid" 2>/dev/null || true)"
  if [ -z "$pid" ] || ! kill -0 "$pid" 2>/dev/null; then ftp_start "$s"; pid="$(cat "$s/pid")"; fi
  id="GT_END_$RANDOM$RANDOM"
  : > "$s/out"; : > "$s/err"
  printf '%s && echo %s 0 || echo %s 1\n' "$cmds" "$id" "$id" > "$s/cmds"
  printf 'source "%s"\n' "$s/cmds" 1<>"$s/in"
  end=$(( SECONDS + limit ))
  while :; do
    rc="$(tail -c 100 "$s/out" | sed -n "s/.*$id \([01]\)\$/\1/p")"
    [ -z "$rc" ] || break
    if ! kill -0 "$pid" 2>/dev/null; then
      echo "Fatal error: lftp ended before the commands did" >> "$s/err"; rc=124; break
    fi
    if [ "$limit" -gt 0 ] && [ "$SECONDS" -ge "$end" ]; then
      echo "Fatal error: no answer from the server in ${limit}s" >> "$s/err"; rc=124; break
    fi
    sleep 0.1
  done
  sed -e "/^$id [01]\$/d" -e "s/$id [01]\$//" "$s/out"
  cat "$s/err" >&2
  [ "$rc" != 124 ] || ftp_close "$s"
  return "$rc"
}

ftp_close() {
  local s="$1" pid
  pid="$(cat "$s/pid" 2>/dev/null || true)"
  [ -z "$pid" ] || kill -9 "$pid" 2>/dev/null || true
  rm -rf "${s:?}"
}

# Handles every line of the list $3 over $2 sessions kept in the directory $1. The rest of the
# arguments is a command that turns a file with lines into lftp commands ending in
# '&& echo GT_OK <line>'. Lines without that marker go to $4; lftp output is in $1/out and $1/err.
ftp_each() {
  local dir="$1" jobs="$2" list="$3" left="$4" c pid i=0 pids=()
  shift 4
  mkdir -p "$dir"; rm -f "$dir"/chunk_*
  : > "$dir/out"; : > "$dir/err"; : > "$left"
  [ -s "$list" ] || return 0
  split -n "r/$jobs" "$list" "$dir/chunk_"
  for c in "$dir"/chunk_??; do
    [ -s "$c" ] || continue
    i=$(( i + 1 ))
    { "$@" "$c"; echo "echo GT_DONE"; } > "$c.cmds"
    ftp_run "$dir/s$i" 0 < "$c.cmds" > "$c.out" 2> "$c.err" &
    pids+=("$!")
  done
  for pid in "${pids[@]}"; do wait "$pid" || true; done
  cat "$dir"/chunk_*.out > "$dir/out"
  cat "$dir"/chunk_*.err > "$dir/err"
  sed -n 's/^GT_OK //p' "$dir/out" | LC_ALL=C sort -u > "$dir/ok"
  LC_ALL=C comm -23 <(LC_ALL=C sort -u "$list") "$dir/ok" > "$left"
}

ftp_close_all() {
  local s
  for s in "$1"/s[0-9]*; do [ ! -d "$s" ] || ftp_close "$s"; done
}
