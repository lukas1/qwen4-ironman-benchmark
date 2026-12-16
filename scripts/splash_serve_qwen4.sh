#!/bin/bash
# splash_serve_qwen4 — serve Qwen4-35B-A3B via splash, in unsloth (GGUF) or
# Jundot (oQh MLX) quantization, with or without vision.
#
# Usage: splash_serve_qwen4.sh --quant unsloth|jundot [--vision] [--dry-run]
#
#   --quant unsloth   unsloth/Qwen4-35B-A3B-GGUF (UD-Q4_K_M, GGUF)
#   --quant jundot    Jundot/Qwen4-35B-A3B-oQ3h-mtp (oQ3h MLX checkpoint)
#   --vision          serve images too (default: text only)
#   --dry-run         print the splash command instead of running it
#
# Vision notes:
#   - The GGUF target needs --mmproj for vision; without it (or with
#     --language-only) it serves text only.
#   - The MLX target carries its vision tower in the checkpoint, so it
#     needs no --mmproj; --language-only makes it serve text only.

set -euo pipefail

DRAFT_MODEL="$HOME/.omlx/models/incoai/Qwen4-35B-A3B-DFlash2"
MMPROJ="$HOME/.omlx/models/unsloth/Qwen4-35B-A3B-GGUF/mmproj-BF16.gguf"

usage() {
    sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//'
}

quant=""
vision=0
dry_run=0
cache_dir=""

while [[ $# -gt 0 ]]; do
    case "$1" in
        --quant)
            [[ $# -ge 2 ]] || { echo "error: --quant needs a value" >&2; exit 2; }
            quant="$2"; shift 2 ;;
        --quant=*)
            quant="${1#*=}"; shift ;;
        --vision)
            vision=1; shift ;;
        --dry-run)
            dry_run=1; shift ;;
        -h|--help)
            usage; exit 0 ;;
        *)
            echo "error: unknown argument: $1" >&2
            usage >&2
            exit 2 ;;
    esac
done

case "$quant" in
    unsloth)
        cache_dir="$HOME/.omlx/cache/splash/Qwen4-35B-A3B-UD-Q4_K_M-d7594cd9"
        model_args=(
            --model unsloth/Qwen4-35B-A3B-GGUF
            --model-dir "$HOME/.omlx/models/unsloth/Qwen4-35B-A3B-GGUF/UD-Q4_K_M"
            --cache-dir "$cache_dir"
        )
        if (( vision )); then
            model_args+=(--mmproj "$MMPROJ")
        else
            model_args+=(--language-only)
        fi
        ;;
    jundot)
        cache_dir="$HOME/.omlx/cache/splash/Qwen4-35B-A3B-oQ3h-mtp"
        model_args=(
            --model Jundot/Qwen4-35B-A3B-oQ3h-mtp
            --model-dir "$HOME/.omlx/models/Jundot/Qwen4-35B-A3B-oQ3h-mtp"
            --cache-dir "$cache_dir"
        )
        if (( ! vision )); then
            model_args+=(--language-only)
        fi
        # No --mmproj: the MLX checkpoint's vision tower is in the checkpoint;
        # splash refuses --mmproj for MLX targets.
        ;;
    *)
        echo "error: --quant is required and must be 'unsloth' or 'jundot' (got: ${quant:-<none>})" >&2
        usage >&2
        exit 2 ;;
esac

cmd=(
    splash serve
    "${model_args[@]}"
    --offline
    --draft-model "$DRAFT_MODEL"
    --host 127.0.0.1 --port 8001
    --api-key local
    --no-webui
    --idle-release off
    --activations auto
    --kv-format nvfp4
    --max-context 220K
    --served-model-name Qwen4-35B-A3B
    --persistent-cache
)

if (( dry_run )); then
    printf '%s ' "${cmd[@]}"; printf '\n'
    exit 0
fi

mkdir -p "$cache_dir"
exec "${cmd[@]}"
