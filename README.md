# Qwen4-35B-A3B Ironman Benchmark

### 🚀 **[View the live benchmark report →](https://lukas1.github.io/qwen4-ironman-benchmark/)** — results table, animations, and settings

A benchmark comparing two quantizations of **Qwen4-35B-A3B** served through the
splash inference engine:

| Model | Format | Vision |
|---|---|---|
| `Jundot/Qwen4-35B-A3B-oQ3h-mtp` | oQ3h MLX (original weights precision) | text-only and vision (built-in vision tower) |
| `unsloth/Qwen4-35B-A3B-GGUF` (UD-Q4_K_M) | GGUF 4-bit K-quant mixed | text-only and vision (via mmproj) |

Each configuration was run **3 times** (12 runs total). In every run the model, driven
through the `pi` agent, had to build a 2D JavaScript animation of Ironman on a
skateboard, kickflipping, pushed forward by his blasters:

> Make a 2D animation in javascript. The animation should be an infinite loop of Ironman on a skateboard that is pushing forward with the help of his blasters and does a kickflip.

Measured per run (server-side from splash `/metrics`, exact prefill/decode split):
prefill tokens & time, decode tokens & time, throughput, and MTP speculative-draft
acceptance. All runs were performed on a **MacBook Pro M6 with 32 GB** of memory.

## Headline results

- **Best prefill:** unsloth UD-Q4_K_M text-only — 943 avg prefill tok/s (best single run: 1,480 tok/s)
- **Best decode:** Jundot oQ3h-mtp vision — 112.7 avg tok/s (best single run: 120.3 tok/s)
- **Least tokens generated:** Jundot oQ3h-mtp vision — 14,920 avg total tokens per run

The unsloth build has a much higher MTP draft acceptance ratio (0.53–0.61 vs
0.35–0.41), but Jundot still decodes faster per token (~8.3–10 ms/tok vs ~11–12.5 ms/tok).

Full tables, per-run data, and the splash inference settings (220K context, NVFP4 KV
cache, int8 cached states, DFlash2 MTP draft model, persistent SSD cache) are in the
**[live report](https://lukas1.github.io/qwen4-ironman-benchmark/)** — every run's final
Ironman animation is linked there.

## Repository contents

- `index.html` — the benchmark report (also served as the GitHub Pages site root)
- `<model>-run<N>/` — one folder per run: `benchmark-result.txt` (measurements),
  `metrics-before.txt` / `metrics-after.txt` (raw splash metrics snapshots),
  `pi-output.txt` (agent log), `pi-session.jsonl` (full pi session transcript),
  the produced animation HTML, and image policy for text runs
- `summary.tsv` — machine-readable summary of all runs
- `engine-*.log` — splash engine startup/runtime logs per configuration
- `scripts/ironman_benchmark.sh` — the benchmark harness (runs pi against the engine,
  diffs splash metrics, writes the per-run results)
- `scripts/splash_serve_qwen4.sh` — the engine serve script with all inference settings

## Reproducing

```bash
./scripts/ironman_benchmark.sh            # all 4 configs x 3 repeats
./scripts/ironman_benchmark.sh --only jundot --repeats 1
```

Requirements: `pi`, `splash`, `curl`, `jq`, `python3`. See the script headers for details.