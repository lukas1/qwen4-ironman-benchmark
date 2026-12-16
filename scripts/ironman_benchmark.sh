#!/usr/bin/env bash
# ironman_benchmark.sh
#
# Benchmarks the splash Qwen4-35B-A3B engines (jundot / unsloth, text / vision)
# by having pi generate the Ironman kickflip animation, and measures:
#   - average prefill time   (server-side, from splash /metrics counters)
#   - average decode time    (server-side, from splash /metrics counters)
#   - tokens generated       (prefill input tokens + decode output tokens)
#
# The splash server tracks prefill and decode separately
# (splash_prefill_wall_milliseconds_total / splash_decode_wall_milliseconds_total),
# so prefill and decode are measured exactly, not estimated. Pi's own session
# JSONL is also parsed for a cross-check (per-turn durationMs and output tokens).
#
# Usage:
#   ./ironman_benchmark.sh                 # all 4 configs x 3 repeats = 12 runs
#   ./ironman_benchmark.sh --repeats 2     # fewer repeats
#   ./ironman_benchmark.sh --only jundot   # only configs whose alias contains "jundot"
#   ./ironman_benchmark.sh --keep-engine   # don't restart the engine between runs
#   ./ironman_benchmark.sh --allow-images  # allow images even for text-only runs
#
# Images: blocked by default for text-only runs (those engines reject image
# input with a 400, and the agent likes to screenshot its own animation).
# Vision runs keep images allowed; --allow-images forces images on everywhere.
#
# Requirements: pi (~/.pi/agent/bin/pi), splash, curl, jq, python3.
# The engine is started with /Users/lukas/splash_serve_qwen4.sh, which is what
# the zsh aliases qwen4_jundot[_vision] / qwen4_unsloth[_vision] wrap.

set -euo pipefail

# ---------------------------------------------------------------------------
# Configuration
# ---------------------------------------------------------------------------
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SERVE_SCRIPT="$HOME/splash_serve_qwen4.sh"
PI_BIN="$HOME/.pi/agent/bin/pi"
MODELS_JSON="$HOME/.pi/agent/models.json"
SESSIONS_ROOT="$HOME/.pi/agent/sessions"

HOST="127.0.0.1"
PORT="8001"
API_KEY="local"                      # splash serve uses --api-key local
BASE_URL="http://$HOST:$PORT"

PROMPT="Make a 2D animation in javascript. The animation should be an infinite loop of Ironman on a skateboard that is pushing forward with the help of his blasters and does a kickflip."

REPEATS=3
ONLY=""
KEEP_ENGINE=0
ALLOW_IMAGES=0                  # 1 = let the agent send images (e.g. screenshots) to the model
READY_TIMEOUT=1800                  # seconds to wait for the engine to load
RESULTS_DIR="$SCRIPT_DIR/ironman-benchmark-results"

# The four benchmark configurations.
#   alias      : the zsh alias this reproduces
#   quant      : --quant flag for splash_serve_qwen4.sh
#   vision     : 0/1
#   pi_model   : model id as configured for pi's splash-8001 provider
#   slug       : folder-name identifier for the model used
CONFIGS=(
  "qwen4_jundot|jundot|0|Jundot/Qwen4-35B-A3B-oQ3h-mtp|Jundot-Qwen4-35B-A3B-oQ3h-mtp"
  "qwen4_jundot_vision|jundot|1|Jundot/Qwen4-35B-A3B-oQ3h-mtp|Jundot-Qwen4-35B-A3B-oQ3h-mtp-vision"
  "qwen4_unsloth|unsloth|0|unsloth/Qwen4-35B-A3B-GGUF|unsloth-Qwen4-35B-A3B-UD-Q4_K_M"
  "qwen4_unsloth_vision|unsloth|1|unsloth/Qwen4-35B-A3B-GGUF|unsloth-Qwen4-35B-A3B-UD-Q4_K_M-vision"
)

# ---------------------------------------------------------------------------
# Arguments
# ---------------------------------------------------------------------------
while [[ $# -gt 0 ]]; do
  case "$1" in
    --repeats) REPEATS="$2"; shift 2 ;;
    --only)    ONLY="$2"; shift 2 ;;
    --keep-engine) KEEP_ENGINE=1; shift ;;
    --allow-images) ALLOW_IMAGES=1; shift ;;
    -h|--help) sed -n '2,25p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "error: unknown argument: $1" >&2; exit 2 ;;
  esac
done

export SPLASH_API_KEY="$API_KEY"    # pi provider config reads this via !printenv

log() { printf '[%s] %s\n' "$(date +%H:%M:%S)" "$*"; }
die() { echo "error: $*" >&2; exit 1; }

command -v curl >/dev/null || die "curl not found"
command -v jq >/dev/null || die "jq not found"
command -v python3 >/dev/null || die "python3 not found"
[[ -x "$SERVE_SCRIPT" ]] || die "serve script not found: $SERVE_SCRIPT"
[[ -x "$PI_BIN" ]] || PI_BIN="$(command -v pi || true)"
[[ -n "$PI_BIN" ]] || die "pi not found"

# ---------------------------------------------------------------------------
# Engine lifecycle
# ---------------------------------------------------------------------------
ENGINE_PID=""
ENGINE_LOG=""

port_in_use() {
  curl -s -o /dev/null --max-time 2 "$BASE_URL/health" 2>/dev/null
}

start_engine() {
  local quant="$1" vision="$2"
  if port_in_use; then
    if (( KEEP_ENGINE )); then
      log "engine already running on $BASE_URL — reusing it"
      return 0
    fi
    die "something is already listening on $BASE_URL; stop it first (or use --keep-engine)"
  fi
  local args=(--quant "$quant")
  if (( vision )); then args+=(--vision); fi
  local vtag=""
  if (( vision )); then vtag="-vision"; fi
  ENGINE_LOG="$RESULTS_DIR/engine-${quant}${vtag}-$(date +%s).log"
  log "starting engine: $SERVE_SCRIPT ${args[*]}"
  "$SERVE_SCRIPT" "${args[@]}" >"$ENGINE_LOG" 2>&1 &
  ENGINE_PID=$!
  log "engine pid $ENGINE_PID, waiting for ready (up to ${READY_TIMEOUT}s)..."
  local waited=0
  while true; do
    if ! kill -0 "$ENGINE_PID" 2>/dev/null; then
      die "engine died during startup; see $ENGINE_LOG"
    fi
    if [[ "$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 "$BASE_URL/ready")" == "200" ]]; then
      log "engine ready after ${waited}s"
      return 0
    fi
    sleep 5
    waited=$((waited + 5))
    if (( waited >= READY_TIMEOUT )); then die "engine not ready after ${READY_TIMEOUT}s; see $ENGINE_LOG"; fi
  done
}

stop_engine() {
  [[ -n "$ENGINE_PID" ]] || return 0
  kill -0 "$ENGINE_PID" 2>/dev/null || { ENGINE_PID=""; return 0; }
  log "stopping engine (pid $ENGINE_PID)"
  kill "$ENGINE_PID" 2>/dev/null || true
  local waited=0
  while kill -0 "$ENGINE_PID" 2>/dev/null && (( waited < 60 )); do
    sleep 2; waited=$((waited + 2))
  done
  kill -9 "$ENGINE_PID" 2>/dev/null || true
  ENGINE_PID=""
}

trap 'stop_engine; rm -rf "$BENCH_TMP"' EXIT INT TERM

# ---------------------------------------------------------------------------
# Pi model catalog: make sure both model ids exist under splash-8001
# ---------------------------------------------------------------------------
ensure_pi_model() {
  local model_id="$1"
  jq -e --arg id "$model_id" \
    '.providers["splash-8001"].models | map(.id) | index($id)' "$MODELS_JSON" \
    >/dev/null 2>&1 && return 0
  log "adding model $model_id to $MODELS_JSON (backup taken)"
  cp "$MODELS_JSON" "$MODELS_JSON.bench-$(date +%s).bak"
  local tmp
  tmp="$(jq --arg id "$model_id" '
    .providers["splash-8001"].models += [{
      id: $id,
      reasoning: true,
      thinkingLevelMap: { off: "none" },
      input: ["text", "image"],
      contextWindow: (if ($id | startswith("unsloth")) then 131072 else 225280 end),
      maxTokens: 32768,
      compat: { supportsMidConvoSystemMessages: true }
    }]' "$MODELS_JSON")" || die "failed to edit $MODELS_JSON"
  printf '%s\n' "$tmp" > "$MODELS_JSON"
}

# ---------------------------------------------------------------------------
# Splash metrics helpers (Prometheus text format)
# ---------------------------------------------------------------------------
METRICS_BEFORE=""
METRICS_AFTER=""

fetch_metrics() {  # $1 = output file
  curl -sS --max-time 10 -H "x-api-key: $API_KEY" "$BASE_URL/metrics" >"$1" \
    || die "failed to fetch $BASE_URL/metrics"
}


# ---------------------------------------------------------------------------
# Python helpers, written to temp files up front.
# NOTE: the system bash on macOS is 3.2, which mangles heredocs nested inside
# command substitutions. So no heredoc may ever appear inside $( ... ); the
# programs live in files and are invoked with plain command substitutions.
# ---------------------------------------------------------------------------
BENCH_TMP="$(mktemp -d)"
PYDIFF="$BENCH_TMP/metrics_diff.py"
PYSESS="$BENCH_TMP/session_summary.py"

cat >"$PYSESS" <<'PYEOF'
import json, sys
turns = out = dur = 0
with open(sys.argv[1]) as fh:
    for line in fh:
        line = line.strip()
        if not line:
            continue
        try:
            e = json.loads(line)
        except json.JSONDecodeError:
            continue
        m = e.get("message") or {}
        if e.get("type") == "message" and m.get("role") == "assistant":
            u = m.get("usage") or {}
            o = u.get("output", 0) or 0
            d = m.get("durationMs", 0) or 0
            if o > 0:
                turns += 1
                out += o
                dur += d
print(turns, out, dur)
PYEOF

cat >"$PYDIFF" <<'PYEOF'
import sys

def load(path):
    vals = {}
    try:
        with open(path) as fh:
            for line in fh:
                parts = line.split()
                if len(parts) == 2:
                    try:
                        vals[parts[0]] = float(parts[1])
                    except ValueError:
                        pass
    except OSError:
        pass
    return vals

before = load(sys.argv[1])
after = load(sys.argv[2])

def delta(name):
    return after.get(name, 0.0) - before.get(name, 0.0)

def fmt(v):
    return f"{v:g}"

def ratio(num, den, spec):
    return format(num / den, spec) if den else "n/a"

pt = delta("splash_prefill_input_tokens_total")
pm = delta("splash_prefill_wall_milliseconds_total")
dt = delta("splash_decode_output_tokens_total")
dm = delta("splash_decode_wall_milliseconds_total")
dc = delta("splash_decode_cycle_milliseconds_total")
dr = delta("splash_drafted_tokens_total")
ac = delta("splash_accepted_draft_tokens_total")

print(f"prefill_tokens={fmt(pt)}")
print(f"prefill_ms={fmt(pm)}")
print(f"decode_tokens={fmt(dt)}")
print(f"decode_ms={fmt(dm)}")
print(f"decode_cycle_ms={fmt(dc)}")
print(f"drafted={fmt(dr)}")
print(f"accepted={fmt(ac)}")
print(f"ttft_p50={fmt(after.get('splash_ttft_p50_milliseconds', 0.0))}")
print(f"itl_p50={fmt(after.get('splash_itl_p50_milliseconds', 0.0))}")
print(f"avg_prefill_ms_per_tok={ratio(pm, pt, '.2f')}")
print(f"avg_decode_ms_per_tok={ratio(dm, dt, '.2f')}")
print(f"prefill_tok_s={ratio(pt, pm / 1000, '.1f')}")
print(f"decode_tok_s={ratio(dt, dm / 1000, '.1f')}")
print(f"mtp_ratio={ratio(ac, dr, '.3f')}")
PYEOF

# ---------------------------------------------------------------------------
# Pi session JSONL cross-check
# ---------------------------------------------------------------------------
session_summary() {  # $1 = session file -> "turns output_tokens duration_ms"
  python3 "$PYSESS" "$1"
}

# ---------------------------------------------------------------------------
# One benchmark run
# ---------------------------------------------------------------------------
run_benchmark() {
  local alias="$1" quant="$2" vision="$3" pi_model="$4" slug="$5" run_n="$6"

  local run_dir="$RESULTS_DIR/${slug}-run${run_n}"
  rm -rf "$run_dir"              # start clean so re-runs don't inherit old files
  mkdir -p "$run_dir"
  # Text-only engines 400 on image input (the agent likes to screenshot its own
  # animation), so block images for text runs. Vision engines can handle images,
  # so vision runs keep the default behavior and may use them.
  if (( ! ALLOW_IMAGES && ! vision )); then
    mkdir -p "$run_dir/.pi"
    # Project settings require --approve (pi only loads project .pi/settings.json
    # for trusted projects; in print mode the default "ask" policy means untrusted).
    printf '{\n  "images": {\n    "blockImages": true\n  }\n}\n' >"$run_dir/.pi/settings.json"
  fi
  log "=== [$alias run $run_n/$REPEATS] $run_dir ==="

  ensure_pi_model "$pi_model"
  start_engine "$quant" "$vision"

  # --- metrics before ---
  METRICS_BEFORE="$run_dir/metrics-before.txt"
  fetch_metrics "$METRICS_BEFORE"

  # --- run pi in the run folder ---
  log "running pi ($pi_model) in $run_dir"
  local pi_log="$run_dir/pi-output.txt"
  local start_epoch
  start_epoch="$(date +%s)"
  local pi_rc=0
  (
    cd "$run_dir"
    "$PI_BIN" --print --approve --model "splash-8001/$pi_model" "$PROMPT"
  ) >"$pi_log" 2>&1 || pi_rc=$?
  local end_epoch
  end_epoch="$(date +%s)"
  log "pi exited rc=$pi_rc after $((end_epoch - start_epoch))s"

  # --- metrics after ---
  METRICS_AFTER="$run_dir/metrics-after.txt"
  fetch_metrics "$METRICS_AFTER"

  # --- find the pi session file for this run folder ---
  # pi names session dirs: strip leading /, replace / with -, wrap in --...--
  local sess_dir_name
  sess_dir_name="--$(printf '%s' "$run_dir" | sed 's|^/||; s|/|-|g')--"
  local session_file=""
  if [[ -d "$SESSIONS_ROOT/$sess_dir_name" ]]; then
    session_file="$(ls -t "$SESSIONS_ROOT/$sess_dir_name"/*.jsonl 2>/dev/null | head -1)"
  fi

  # --- compute results ---
  # Splash metrics are floats; all diff/format math happens in the python
  # helper (bash $(( )) cannot handle decimals, and heredocs inside command
  # substitutions are broken on macOS bash 3.2).
  local prefill_tokens prefill_ms decode_tokens decode_ms decode_cycle_ms
  local drafted accepted ttft_p50 itl_p50
  local avg_prefill_ms_per_tok avg_decode_ms_per_tok decode_tok_s prefill_tok_s mtp_ratio
  eval "$(python3 "$PYDIFF" "$METRICS_BEFORE" "$METRICS_AFTER")"

  # --- pi session cross-check ---
  local sess_line="no session file found" s_turns=0 s_out=0 s_dur=0
  if [[ -n "$session_file" ]]; then
    sess_line="$(session_summary "$session_file")"
    read -r s_turns s_out s_dur <<<"$sess_line"
  fi

  # --- check animation was produced ---
  local anim_files
  anim_files="$(find "$run_dir" -maxdepth 2 \( -name '*.html' -o -name '*.js' \) ! -name 'pi-output.txt' | sort || true)"

  # --- write report ---
  cat >"$run_dir/benchmark-result.txt" <<EOF
Ironman animation benchmark — result
====================================

Alias:        $alias
Quant:        $quant$(if (( vision )); then echo " (vision)"; fi)
Pi model:     $pi_model
Run:          $run_n of $REPEATS
Run folder:   $run_dir
Pi exit code: $pi_rc
Wall time:    $((end_epoch - start_epoch)) s
Image policy: $(if (( ALLOW_IMAGES )); then echo "images allowed (--allow-images)"; elif (( vision )); then echo "images allowed (vision engine)"; else echo "images blocked (project .pi/settings.json)"; fi)

Server-side measurements (splash /metrics, exact prefill/decode split)
----------------------------------------------------------------------
Prefill input tokens:            $prefill_tokens
Prefill wall time:               $prefill_ms ms
Average prefill time/token:      $avg_prefill_ms_per_tok ms
Prefill throughput:              $prefill_tok_s tok/s

Decode output tokens:            $decode_tokens
Decode wall time:                $decode_ms ms
Average decode time/token:       $avg_decode_ms_per_tok ms
Decode throughput:               $decode_tok_s tok/s
Decode cycle wall time:          $decode_cycle_ms ms

TTFT p50 (last window):          $ttft_p50 ms
Inter-token latency p50:         $itl_p50 ms
Speculative draft acceptance:    $mtp_ratio ($accepted/$drafted)

Pi session cross-check ($session_file)
--------------------------------------
Assistant turns: $s_turns, output tokens: $s_out, durationMs sum: $s_dur ms

Animation files produced:
$(if [[ -n "$anim_files" ]]; then echo "$anim_files"; else echo "  (none found!)"; fi)
EOF

  # --- append to summary ---
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
    "$alias" "$run_n" "$pi_rc" "$prefill_tokens" "$prefill_ms" "$avg_prefill_ms_per_tok" \
    "$decode_tokens" "$decode_ms" "$avg_decode_ms_per_tok" "$decode_tok_s" \
    "$ttft_p50" "$mtp_ratio" >>"$RESULTS_DIR/summary.tsv"

  log "done: prefill ${prefill_tokens} tok / ${prefill_ms} ms, decode ${decode_tokens} tok / ${decode_ms} ms (${decode_tok_s} tok/s)"

  if (( ! KEEP_ENGINE )); then
    stop_engine
  fi
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------
mkdir -p "$RESULTS_DIR"
printf 'alias\trun\tpi_rc\tprefill_tokens\tprefill_ms\tavg_prefill_ms_per_tok\tdecode_tokens\tdecode_ms\tavg_decode_ms_per_tok\tdecode_tok_s\tttft_p50_ms\tmtp_accept_ratio\n' \
  >"$RESULTS_DIR/summary.tsv"

log "results dir: $RESULTS_DIR"
for cfg in "${CONFIGS[@]}"; do
  IFS='|' read -r alias quant vision pi_model slug <<<"$cfg"
  if [[ -n "$ONLY" && "$alias" != *"$ONLY"* ]]; then
    continue
  fi
  for (( n = 1; n <= REPEATS; n++ )); do
    run_benchmark "$alias" "$quant" "$vision" "$pi_model" "$slug" "$n"
  done
done

log "all done. summary: $RESULTS_DIR/summary.tsv"