#!/bin/bash
# Behavioral tests. No hardware needed: fake sysfs files go through the PW_*
# overrides, so the arithmetic and the state machine run anywhere.
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
BIN="$HERE/../power-session"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

RAPL=$TMP/energy_uj
RANGE=$TMP/max_energy_range_uj
GPUF=$TMP/gpu_uw
export PW_RAPL=$RAPL PW_RANGE=$RANGE PW_GPU=$GPUF
export PW_STATE_DIR=$TMP/state PW_SAMPLE_INTERVAL=0.2 PW_GPU_SCOPE=discrete
export PW_LOG_DIR="$TMP/archived sessions"
unset PW_BOARD_W PW_PSU_EFF PW_RATE_PER_KWH

pass=0 fail=0
ok() { pass=$((pass + 1)); printf 'ok   %s\n' "$1"; }
no() { fail=$((fail + 1)); printf 'FAIL %s\n     %s\n' "$1" "${2:-}"; }

expect() {
  local name=$1 expected_rc=$2 needle=$3
  shift 3
  local out rc
  out=$("$@" 2>&1); rc=$?
  if [[ $rc -eq $expected_rc && $out == *"$needle"* ]]; then
    ok "$name"
  else
    no "$name" "expected exit $expected_rc and '$needle', got exit $rc and '$out'"
  fi
}

fixture() {
  # Alternate directories between runs so an old sampler cannot read a new
  # fixture while it is waiting to notice that its session ended.
  PW_STATE_DIR=$(mktemp -d "$TMP/state.XXXXXXXX")
  printf '1000\n' > "$RAPL"
  printf '3600000000\n' > "$RANGE"
  printf '19000000\n' > "$GPUF"
}

# Replace the sample history while holding the same lock as the sampler.
sample_history() (
  exec 9< "$PW_STATE_DIR"
  flock -x 9
  read -r uptime _ < /proc/uptime
  end=$((10#${uptime%.*} * 100 + 10#${uptime#*.}))
  while read -r offset cpu gpu; do
    printf '%d %s %s\n' "$((end + offset))" "$cpu" "$gpu"
  done > "$PW_STATE_DIR/samples"
)

# Usage and help.
expect "unknown command exits 1" 1 "unknown command" "$BIN" bogus
expect "help exits 0" 0 "usage: power-session start" "$BIN" help

# State machine and live sampling.
fixture
expect "stop without start" 1 "no session running" "$BIN" stop
expect "start reports GPU watts" 0 "session started — gpu 19.0 W" "$BIN" start
expect "double start is refused" 1 "already running" "$BIN" start
expect "status runs" 0 "running" "$BIN" status
if [[ -f $PW_STATE_DIR/session ]]; then
  ok "status keeps the session state"
else
  no "status keeps the session state"
fi

# Normal session: +30 J at the counter, and 19 W at all GPU timestamps.
printf '30001000\n' > "$RAPL.new" && mv -- "$RAPL.new" "$RAPL"
sleep 1.1
out=$(env PW_GPU='' PW_RAPL=/missing "$BIN" stop 2>&1); rc=$?
if [[ $rc -eq 0 && $out == *'0.008 Wh package'* && $out == *'19.0 W avg'* && $out == *'kWh wall'* ]]; then
  ok "stop reports units and uses the sensors selected at start"
else
  no "stop reports units and uses the sensors selected at start" "$out"
fi
if [[ ! -e $PW_STATE_DIR/session && ! -e $PW_STATE_DIR/samples ]]; then
  ok "session files removed after stop"
else
  no "session files removed after stop"
fi
archive=$(awk '/^samples[[:space:]]/ { print substr($0, 11) }' <<< "$out")
if [[ -s $archive && -f ${archive%/*}/session && $(stat -c '%a' -- "${archive%/*}") == 700 ]]; then
  ok "stop archives raw samples and settings privately"
else
  no "stop archives raw samples and settings privately" "$out"
fi

# Install synthetic timestamps while the sampler is excluded by the lock.
# Ten half-second deltas of 720 J make two 3600 J wraps and exactly 2 Wh.
fixture
expect "start for wrap fixture" 0 "session started" "$BIN" start
(
  exec 9< "$PW_STATE_DIR"
  flock -x 9
  read -r uptime _ < /proc/uptime
  end=$((10#${uptime%.*} * 100 + 10#${uptime#*.}))
  for ((i = 0; i <= 10; i++)); do
    printf '%d %d 19000000\n' "$((end - (10 - i) * 50))" "$(( (1000 + i * 720000000) % 3600000000 ))"
  done > "$PW_STATE_DIR/samples"
)
expect "stop sums multiple RAPL wraps" 0 "2.000 Wh package" "$BIN" stop

# A suspend or stalled sampler can hide wraps even with increasing endpoints.
fixture
"$BIN" start >/dev/null
sed -i '1s/^[0-9]*/0/' "$PW_STATE_DIR/samples"
expect "reject a gap that could hide wraps" 1 "gap between RAPL samples" "$BIN" stop
expect "a rejected session can be followed by a new one" 0 "session started" "$BIN" start
expect "sub-second session rejected" 1 "too short" "$BIN" stop

# Missing CPU readings invalidate the result. Preserve the raw data for diagnosis.
fixture
"$BIN" start >/dev/null
rm -- "$RAPL"
out=$("$BIN" stop 2>&1); rc=$?
archive=$(awk '/^samples[[:space:]]/ { print substr($0, 11) }' <<< "$out")
if [[ $rc -eq 1 && $out == *'missing or invalid RAPL reading'* && -s $archive ]]; then
  ok "missing CPU counter fails stop and archives samples"
else
  no "missing CPU counter fails stop and archives samples" "$out"
fi

# The missing interior reading lies on a ramp from 10 W to 30 W.
fixture
"$BIN" start >/dev/null
printf '400001000\n' > "$RAPL.new" && mv -- "$RAPL.new" "$RAPL"
sample_history <<'SAMPLES'
-400 1000 10000000
-300 100001000 -
-200 200001000 30000000
-100 300001000 31000000
0 400001000 19000000
SAMPLES
out=$(env PW_RATE_PER_KWH=5000 "$BIN" stop 2>&1); rc=$?
archive=$(awk '/^samples[[:space:]]/ { print substr($0, 11) }' <<< "$out")
if [[ $rc -eq 0 && $out == *'cpu peak  100.0 W package (1.00 s)'* &&
      $out == *'avg (interpolated gaps)'* && $out == *'2.00 s interpolated, 0.00 s missing'* &&
      $out == *'kWh wall'* ]] && grep -q '100001000 -$' "$archive"; then
  ok "short GPU dropout keeps wall and CPU peak estimates and archives the raw gap"
else
  no "short GPU dropout keeps wall and CPU peak estimates and archives the raw gap" "$out"
fi
if awk '
  /^energy/ { kwh = substr($2, 2) }
  /^est cost/ && $5 == "5000/kWh)" { cost = substr($3, 2) }
  END { exit !(cost > 0 && cost - kwh * 5000 < 0.01 && kwh * 5000 - cost < 0.01) }
' <<< "$out"; then
  ok "cost uses the estimated kWh and the supplied rate"
else
  no "cost uses the estimated kWh and the supplied rate" "$out"
fi

fixture
printf '65532610987\n' > "$RANGE"
"$BIN" start >/dev/null
sample_history <<'SAMPLES'
-1600 1000 19000000
0 1000 19000000
SAMPLES
expect "long sampling gap leaves wall energy unavailable" 0 "16.00 s missing" "$BIN" stop

fixture
"$BIN" start >/dev/null
rm -- "$GPUF"
sample_history <<'SAMPLES'
-100 1000 19000000
0 1000 -
SAMPLES
expect "GPU dropout at stop leaves wall energy unavailable" 0 "missing GPU samples" "$BIN" stop

fixture
"$BIN" start >/dev/null
expect "reject an invalid rate before stopping" 1 "PW_RATE_PER_KWH must be" env PW_RATE_PER_KWH=-1 "$BIN" stop
expect "archive failure keeps the session" 1 "cannot save samples" env PW_LOG_DIR="$RAPL" "$BIN" stop
expect "session is available for retry" 0 "running" "$BIN" status
sleep 1.1
expect "retry persists the session after an archive failure" 0 "samples" "$BIN" stop

# Power scope controls which domains are added to the wall model.
fixture
expect "APU start identifies the sensor" 0 "apu 19.0 W" env PW_GPU_SCOPE=apu "$BIN" start
sleep 1.1
expect "APU estimate excludes the overlapping RAPL domain" 0 "~54 W (APU + board" "$BIN" stop
fixture
expect "unclassified sensor uses the GPU/SoC label" 0 "gpu/soc" env PW_GPU_SCOPE=auto "$BIN" start
sleep 1.1
expect "unknown GPU scope suppresses wall estimate" 0 "set PW_GPU_SCOPE at start" "$BIN" stop
fixture
expect "CPU-only session is supported" 0 "GPU sensor unavailable" env PW_GPU='' "$BIN" start
sleep 1.1
expect "CPU-only estimate identifies missing GPU contribution" 0 "GPU omitted" "$BIN" stop

# Invalid input must not leave an active session.
fixture
expect "reject zero PSU efficiency" 1 "PW_PSU_EFF must be" env PW_PSU_EFF=0 "$BIN" start
expect "reject a sample interval too long for the counter range" 1 "sample interval too long" env PW_SAMPLE_INTERVAL=1 "$BIN" start
expect "invalid settings did not start a session" 1 "no session running" "$BIN" status

# Starting concurrently must create exactly one session.
fixture
"$BIN" start >"$TMP/start1" 2>&1 &
one=$!
"$BIN" start >"$TMP/start2" 2>&1 &
two=$!
wait "$one"; first=$?
wait "$two"; second=$?
if (( first + second == 1 )) && grep -q 'already running' "$TMP/start1" "$TMP/start2"; then
  ok "concurrent starts are serialized"
else
  no "concurrent starts are serialized" "exit codes $first and $second"
fi
sleep 1.1
expect "concurrent start leaves a usable session" 0 "19.0 W avg" "$BIN" stop

# An old session can still be finished after updating the script.
fixture
chmod g+w "$PW_STATE_DIR"
printf '%s\n' "$(( $(date +%s) - 2 ))" > "$PW_STATE_DIR/t0"
printf '1000\n' > "$PW_STATE_DIR/e0"
printf '20000000000\n' > "$PW_STATE_DIR/range"
printf '19000000\n' > "$PW_STATE_DIR/gpu"
expect "short legacy session can be stopped" 0 "finishing a legacy session" "$BIN" stop
expect "legacy cleanup allows a new session" 0 "session started" "$BIN" start
"$BIN" stop >/dev/null 2>&1

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[[ $fail -eq 0 ]]
