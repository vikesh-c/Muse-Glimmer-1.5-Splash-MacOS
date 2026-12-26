# Muse Glimmer 1.5 · Apple Silicon · Splash

[Muse Glimmer 1.5 30B](https://huggingface.co/meta-models/Muse-Glimmer-1.5-30B) on a 48 GB Mac, served by [Splash](https://github.com/incoai/splash) with the DFlash 2 draft published alongside the model: twelve concurrent requests, a 256K context cap each, vision and video input enabled.

| Measured on a MacBook Pro (M5 Pro, 20-core GPU, 48 GB) | |
|---|---|
| Decode, one stream | 62.8 tok/s on prose, 83.6 tok/s on code |
| Decode, four streams | 185.8 tok/s on prose, 205.5 tok/s on code, all streams together |
| Decode, twelve streams | 263.9 tok/s on prose, 313.7 tok/s on code, all streams together |
| Prefill | 938–992 tok/s at 4K–16K prompt tokens; 556 tok/s at 192K |
| Memory | a 36 GiB budget: 18.79 GiB fixed, 17.21 GiB dynamic, a 16.86 GiB KV pool of 2,625,440 int8 tokens |
| Vision | on: text, image, PDF and video inputs through the INT4 projector |

Measured on a MacBook Pro (M5 Pro, 20-core GPU, 48 GB) on 2026-12-26 with Splash 1.9.2 and SparkDash 2.91.0. See [Performance](#performance), [Benchmark](#benchmark), and [Limits](#limits).

## Quick start

```bash
./scripts/bootstrap.sh
```

This checks the machine, installs Splash through Homebrew when needed, downloads the pinned weights (about 19.1 GB the first time), verifies every file's sha256, and starts the server. It is safe to re-run.

- **Server:** loopback-only by default; it serves the OpenAI-compatible API under `/v1` (Chat Completions, Responses and Completions). Anthropic Messages works too. Model name `muse-glimmer-1.5`; the API key is created on first start in `~/.config/muse-glimmer/splash.key` and never printed.
- **Commands:** `./scripts/status.sh` shows the memory plan, `./scripts/probe.sh` runs three API checks (reasoning, reasoning effort none, tool call), and `./scripts/stop.sh` stops the server.
- **Settings:** copy `config/profile.example.json` to `config/profile.json` to change them; that file is never committed. See [SECURITY.md](SECURITY.md) for the bind policy.

## Requirements

- macOS 26.4 or later, an Apple M3 or newer, 48 GB of unified memory (the only measured tier), `python3`, and Homebrew.
- Splash 1.9.2, installed by `bootstrap`. Every number here was measured on it; `bootstrap` and `start` refuse other versions unless `SPLASH_ALLOW_UNTESTED=1` is set.
- One Splash model at a time: stop any other Splash server before starting this one.

## Configuration

| Setting | Value |
|---|---|
| Model | `meta-models/Muse-Glimmer-1.5-30B-GGUF:INT4-Q4_K` at a pinned revision (the INT4-Q4_K GGUF plus the INT4 vision projector) |
| Draft | `meta-models/Muse-Glimmer-1.5-30B-INT4-assistant` at a pinned revision — the INT4 DFlash 2 draft, 1.75 GB on disk, 1.48 GiB resident — for speculative decoding |
| Context | 262,144 tokens (256K) per request; the model's native window is 1,048,576 |
| Concurrency | 12 requests at once; further requests wait in the queue (32 entries) |
| Memory | `--max-memory 36G`, with int8 KV and auto activations |
| Vision | on (`mmproj-Muse-Glimmer-1.5-30B-INT4.gguf`); text, image, PDF and video inputs, with image and video encoding using temporary scratch |
| Cache | the prefix cache is held in memory only (no `--persistent-cache`); weights stay loaded between requests |

The INT4-Q4_K GGUF is the quantization Meta published for this model. The model's Hub repository also ships a `dflash-*.gguf` file; the launch flags of record do not use it — Splash loads the pinned INT4 assistant draft instead, which is what the measured numbers below were taken with.

Image and video input share the INT4 vision projector. Video arrives as a `video_url` content part (or its `input_video` or `video` aliases) carrying a base64 `data:video/mp4` or `data:video/quicktime` URL of at most 64 MiB; Splash samples it at 2 fps to at most 600 frames.

## Memory and context

The serving configuration is **12 concurrent requests with a 262,144-token (256K) context cap each**. After 18.79 GiB of fixed runtime (including the 1.55 GiB INT4 vision projector), one 16.86 GiB pool serves requests and the prefix cache at 2,625,440 tokens: 82,432 pages of 32 tokens at 219,648 bytes per page (52 attention layers, int8 KV) would hold 2,637,824 tokens, and 387 pages (12,384 tokens) are reserved for lane state and shared buffers. Splash reports `maximum_batch_width: 12`, `concurrent_requests: 12`, and `default_lanes_context_tokens: 0`.

256K is a cap, not a preallocation: pages are allocated on demand and shared with the prefix cache. Twelve lanes at the full 256K cap would need 3,145,728 tokens — 520,288 more than the pool; that excess spills to the SSD cache, and Splash evicts cached prefixes before queuing requests.

A 48 GB Mac on macOS 26.4 reports a 37.44 GiB recommended GPU working set and a 36.44 GiB automatic budget, so the explicit `36G` governs; [`results/status-default-wired-limit.json`](results/status-default-wired-limit.json) records the plan. If macOS refuses memory first ([incoai/splash#856](https://github.com/incoai/splash/issues/856)), keep `--max-memory` below the ceiling.

## Performance

Measured on 2026-12-26 with SparkDash 2.91.0 against the vision-enabled configuration above, using text-only prompts. One job per prompt type. Every figure, with the job IDs behind it, is in [`results/sparkdash-2026-12-26.json`](results/sparkdash-2026-12-26.json). The sanitized `/status` snapshot is in [`results/status-default-wired-limit.json`](results/status-default-wired-limit.json).

**Decode**, tok/s, one SparkDash job per prompt type. SparkDash settings: temperature 0.7, thinking on; every stream generates exactly 400 tokens, reasoning included:

| Parallel requests | Prose per stream | Prose total | Code per stream | Code total |
|---:|---:|---:|---:|---:|
| 1 | 62.8 | 62.8 | 83.6 | 83.6 |
| 2 | 53.3 | 99.1 | 72.2 | 140.1 |
| 3 | 53.7 | 147.5 | 72.3 | 193.4 |
| 4 | 49.7 | 185.8 | 57.8 | 205.5 |
| 5 | 40.4 | 184.3 | 51.6 | 210.7 |
| 6 | 40.1 | 212.0 | 50.4 | 270.9 |
| 8 | 34.4 | 243.2 | 41.0 | 286.1 |
| 12 | 24.9 | 263.9 | 31.4 | 313.7 |

**Prefill**, single stream, cold prompts:

| Prompt tokens | Prefill | Time to first token |
|---:|---:|---:|
| 4,265 | 991.6 | 4.37 s |
| 16,560 | 938.4 | 17.75 s |
| 65,706 | 792.9 | 83.08 s |
| 131,241 | 654.8 | 200.70 s |
| 196,778 | 556.4 | 353.97 s |

- Twelve streams decode at 4.2 times one stream on prose and 3.8 times on code; four streams reach 3.0 times on prose and 2.5 times on code. Mean time to first token is 176 ms (prose) and 224 ms (code) at one lane, 468 ms and 349 ms at four, and 819 ms and 778 ms at twelve.
- Reasoning was on: every stream reported exactly 397 reasoning chunks. Completion tokens include reasoning. The 192K prompt was one sample.

## Benchmark

The benchmark is [SparkDash](https://github.com/MiaAI-Lab/sparkDash) 2.91.0 by Mia's AI Lab, run through its API against this serving configuration. This repo contains no benchmark code; [`results/sparkdash-2026-12-26.json`](results/sparkdash-2026-12-26.json) holds the settings, job IDs and per-run data.

- **Decode:** one job per prompt type (prose and code) with waves of 1, 2, 3, 4, 5, 6, 8 and 12 streams. Each stream uses `max_tokens: 400`, `min_tokens: 400`, `ignore_eos: true`, `temperature: 0.7`, `top_p: 1`, `thinking: true` and `stream: true`.
- **Prefill and definitions:** one job, single stream, context targets 4K–192K (three samples to 16K, two at 64K and 131K, one at 192K) using SparkDash's unique prompt prefix; method is server timing with 0 cached tokens recorded on every prompt. SparkDash's own definitions: decode rate is `completion_tokens - 1` over client first-to-last token time; wave total is all completion tokens over the earliest-first to latest-last window; prefill is prompt tokens over the server's own prompt time. Fixed decode prompts repeat across waves, so cache hits can affect later waves. All requests completed; no spill was observed.

## Limits

- One machine and one Splash version; figures come from SparkDash 2.91.0, with no independent harness. Decode uses SparkDash's fixed prose and code prompts at 400 tokens, temperature 0.7 and thinking on, so draft acceptance and speed will vary.
- The decode and prefill tables use text-only prompts. Vision is enabled on the server, but image, PDF and video request latency was not benchmarked; image and video input were each checked in a round-trip.
- The 12-lane plan serves the full 1M context, but a load approaching the 2.63M-token pool spills KV to SSD; long 12-agent sessions were not soak-tested. The committed example profile stays loopback-only and `validate.sh` enforces it.

## Install notes

- **The first run downloads about 19.1 GB** anonymously unless `HF_TOKEN` is set (INT4-Q4_K GGUF 15.69 GB, INT4 vision projector 1.66 GB, INT4 draft 1.75 GB). Splash has no install command, so `bootstrap` runs one online start, stops it, verifies recorded pins and every file's sha256, then starts offline.
- **Later starts are offline.** The draft model and revision are pinned explicitly with `--draft-model` and `--draft-revision`, so the selection hash includes them.

### Troubleshooting

- **`401 … Repository Not Found` during install.** Splash sends the saved `hf auth login` token; an expired token turns a public fetch into a 401. Unless `HF_TOKEN` is set, the scripts download anonymously; `hf auth login` renews it.
- **Greedy or seeded answers differ between runs.** That is `--verify-rows auto`; set `"verifyRows": "all"` in `config/profile.json` to make them repeat.
- **Another Splash server is already using the configured endpoint.** Only one model fits in 48 GB at a time; stop the other server first.

## Repository layout

```
.github/   validate workflow
scripts/   bootstrap, start, stop, status, probe, validate, common
config/    profile.example.json: pins, sizes, sha256 values and launch flags
results/   sparkdash-2026-12-26.json and status-default-wired-limit.json
```

`./scripts/validate.sh` is what CI runs: script syntax, JSON validity, profile invariants, the README tables against the results file, and forbidden content.

## Credits

- **Muse Glimmer 1.5** by Meta, Apache-2.0. This repo serves the INT4-Q4_K GGUF and the INT4 assistant draft and redistributes no weights; see the model cards for their terms.
- **Splash** is by [Inco AI](https://inco.ai), Apache-2.0.
- The benchmark was measured with [SparkDash](https://github.com/MiaAI-Lab/sparkDash) 2.91.0 by Mia's AI Lab, Apache-2.0.

This project is not affiliated with or endorsed by Meta or Inco AI.

## License

[MIT + NO CLAUDE License (MITNC-1.0)](LICENSE) for repository material. Model weights, draft weights and Splash keep their upstream terms; this repo redistributes none of them. The exclusion in Section 2 of the licence covers repository material only (scripts, configuration, documentation and benchmark results) and does not change the terms of the upstream model weights.
