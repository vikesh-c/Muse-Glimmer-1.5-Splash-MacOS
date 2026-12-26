#!/bin/bash
# validate.sh -- static repo validation (CI and local).
#
#   ./scripts/validate.sh
#
# Checks: bash syntax of all scripts, JSON validity of every config and result
# file, the profile's identity and safety invariants, that the README's
# performance tables and prose ratios match results/sparkdash-2026-12-26.json
# and the status snapshot (including the measured vision/draft sizes and the
# recorded decode request settings), and forbidden content in every tracked
# text file: credentials, absolute user paths, private network addresses, and
# binaries or logs. Exits 0 when clean.
# The gitignored local config/profile.json is never committed and is excluded
# from the forbidden-content scan because it may carry a private bind.

set -u
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ERRORS=0
add_error() { ERRORS=$((ERRORS+1)); echo "ERROR: $1" >&2; }

# --- bash syntax -----------------------------------------------------------------
while IFS= read -r -d '' f; do
    if ! bash -n "$f" 2>/dev/null; then
        add_error "bash syntax: $f"
    fi
done < <(find "$ROOT/scripts" -name '*.sh' -type f -print0 2>/dev/null)

# --- JSON validity -----------------------------------------------------------------
while IFS= read -r -d '' f; do
    if ! python3 -c 'import json, sys; json.load(open(sys.argv[1]))' "$f" 2>/dev/null; then
        add_error "JSON parse failed: $f"
    fi
done < <(find "$ROOT" -name '*.json' -type f -not -path '*/.git/*' -print0 2>/dev/null)

# --- Required files and script modes -------------------------------------------------
for rel in README.md SECURITY.md LICENSE config/profile.example.json \
    results/sparkdash-2026-12-26.json results/status-default-wired-limit.json \
    .github/workflows/validate.yaml; do
    [[ -f "$ROOT/$rel" ]] || add_error "Missing required file: $rel"
done
for f in "$ROOT"/scripts/*.sh; do
    [[ -x "$f" ]] || add_error "Script is not executable: ${f#"$ROOT"/}"
done

# --- Recipe script smoke tests (run under /bin/bash, Bash 3.2 on macOS) -------------
SMOKE_DIR="$(mktemp -d)" || { echo "ERROR: mktemp failed" >&2; exit 1; }
trap 'rm -rf "$SMOKE_DIR"' EXIT
if ! ( . "$ROOT/scripts/common.sh"; splash_serve_args "$ROOT/config/profile.example.json" ) >/dev/null 2>&1; then
    add_error "splash_serve_args failed on the committed example profile"
fi
python3 - "$ROOT/config/profile.example.json" "$SMOKE_DIR" <<'PY'
import json, sys
base = json.load(open(sys.argv[1]))
for name, host, hosts in (
    ("public.json", "0.0.0.0", ["*"]),
    ("wildcard.json", "100.64.0.1", ["*.example.internal"]),
    ("private.json", "100.64.0.1", ["example.internal"]),
    ("v6.json", "::1", []),
):
    p = dict(base)
    p["host"] = host
    p["allowedHosts"] = hosts
    p["safety"] = dict(base.get("safety", {}), launchRequiresLoopback=False)
    json.dump(p, open(f"{sys.argv[2]}/{name}", "w"))
PY
if ( . "$ROOT/scripts/common.sh"; splash_serve_args "$SMOKE_DIR/public.json" ) >/dev/null 2>&1; then
    add_error "splash_serve_args accepted a public bind"
fi
if ( . "$ROOT/scripts/common.sh"; splash_serve_args "$SMOKE_DIR/wildcard.json" ) >/dev/null 2>&1; then
    add_error "splash_serve_args accepted a wildcard allowedHosts entry"
fi
if ! ( . "$ROOT/scripts/common.sh"; splash_serve_args "$SMOKE_DIR/private.json" ) >/dev/null 2>&1; then
    add_error "splash_serve_args rejected an explicit private-network bind"
fi
if ! ( . "$ROOT/scripts/common.sh"; splash_serve_args "$SMOKE_DIR/v6.json" ) >/dev/null 2>&1; then
    add_error "splash_serve_args rejected a loopback IPv6 bind"
fi
# verify_installed_artifacts hashes the real Hub cache (several GB, not
# available in CI), so test its logic on a synthetic HOME-shaped cache:
# every pinned file is written at its recorded size and sha256, except the
# target GGUF, which is deliberately wrong. Exactly that one file must be
# flagged, and it must be flagged as BAD.
VERIFY_DIR="$(mktemp -d)" || { echo "ERROR: mktemp failed" >&2; exit 1; }
python3 - "$ROOT/config/profile.example.json" "$VERIFY_DIR" <<'PY'
import hashlib, json, os, sys
base = json.load(open(sys.argv[1]))
cache = os.path.join(sys.argv[2], ".cache", "huggingface", "hub")
def snap(repo, rev):
    return os.path.join(cache, "models--" + repo.replace("/", "--"), "snapshots", rev)
for key in ("modelFiles", "draftFiles"):
    repo = base["artifacts"]["modelRepo" if key == "modelFiles" else "draftRepo"]
    rev = base["artifacts"]["modelRevision" if key == "modelFiles" else "draftRevision"]
    for entry in base["artifacts"][key]:
        path = os.path.join(snap(repo, rev), entry["name"])
        os.makedirs(os.path.dirname(path), exist_ok=True)
        if key == "modelFiles" and entry["name"] == "Muse-Glimmer-1.5-30B-INT4-Q4_K.gguf":
            with open(path, "wb") as f:
                f.write(b"corrupted")
            entry["bytes"] = 11
            entry["sha256"] = hashlib.sha256(b"expected").hexdigest()
        else:
            data = b"test-content"
            with open(path, "wb") as f:
                f.write(data)
            entry["bytes"] = len(data)
            entry["sha256"] = hashlib.sha256(data).hexdigest()
json.dump(base, open(os.path.join(sys.argv[2], "profile.json"), "w"))
PY
VERIFY_OUT="$( HOME="$VERIFY_DIR"; . "$ROOT/scripts/common.sh"; verify_installed_artifacts "$VERIFY_DIR/profile.json" 2>/dev/null || true )"
if [[ "$VERIFY_OUT" != *$'BAD\t'$VERIFY_DIR/.cache/huggingface/hub/models--meta-models--Muse-Glimmer-1.5-30B-GGUF/snapshots/*/Muse-Glimmer-1.5-30B-INT4-Q4_K.gguf* ]]; then
    add_error "verify_installed_artifacts did not flag only the corrupted synthetic artifact"
fi
VERIFY_COUNT="$(printf '%s\n' "$VERIFY_OUT" | grep -c '^BAD' || true)"
[[ "$VERIFY_COUNT" == 1 ]] || add_error "verify_installed_artifacts must flag exactly one BAD artifact on the synthetic cache (got $VERIFY_COUNT)"
rm -rf "$VERIFY_DIR"

# --- Profile invariants ------------------------------------------------------------
PROFILE="${ROOT}/config/profile.example.json"
if [[ ! -f "$PROFILE" ]]; then
    add_error "Missing profile: $PROFILE"
else
    python3 - "$PROFILE" <<'PY' || add_error "Profile invariant violation"
import json, re, sys
p = json.load(open(sys.argv[1]))
errors = []
if p.get('schema') != 1 or p.get('profile') != 'muse-glimmer-1.5-splash-int4-q4-k-dflash2':
    errors.append('profile identity/schema')
if not str(p.get('engine', {}).get('requires', '')).startswith('macOS '):
    errors.append('engine.requires must start with macOS <version> or later')
if p.get('host') not in ('127.0.0.1', 'localhost'):
    errors.append('host must be loopback in the committed example profile')
if p.get('allowedHosts') != []:
    errors.append('committed example profile must not name allowedHosts')
if p.get('parallel') != 12:
    errors.append('parallel must be 12 (the measured lane count)')
if p.get('context') != 262144 or p.get('maxContext') != 1048576:
    errors.append('context must be 262144 of the 1048576 native window')
m = p.get('memory', {})
if m.get('ramTierGb') != 48 or m.get('measured', {}).get('kvCapacityTokens') != 2625440:
    errors.append('memory tier must be the measured 48 GB vision plan (2,625,440 KV tokens)')
if m.get('measured', {}).get('maximumBatchWidth') != 12:
    errors.append('measured maximumBatchWidth must be 12')
s = p.get('splash', {})
if (s.get('offline') is not True or s.get('maxMemory') != '36G'
        or s.get('kvFormat') != 'int8' or s.get('languageOnly') is not False):
    errors.append('splash must start offline with vision enabled, --max-memory 36G and int8 KV')
a = p.get('artifacts', {})
for key in ('modelRepo', 'modelRevision', 'draftRepo', 'draftRevision'):
    if not a.get(key):
        errors.append(f'artifacts.{key} missing')
for key in ('modelRevision', 'draftRevision'):
    if not re.fullmatch(r'[0-9a-f]{40}', a.get(key, '')):
        errors.append(f'artifacts.{key} must be a full 40-hex commit hash')
for key in ('modelFiles', 'draftFiles'):
    for entry in a.get(key, []):
        if not re.fullmatch(r'[0-9a-f]{64}', entry.get('sha256', '')):
            errors.append(f"artifacts.{key}: {entry['name']} needs a sha256 value")
if 'mmproj-Muse-Glimmer-1.5-30B-INT4.gguf' not in {entry.get('name') for entry in a.get('modelFiles', [])}:
    errors.append('artifacts.modelFiles must include mmproj-Muse-Glimmer-1.5-30B-INT4.gguf for vision')
if p.get('safety', {}).get('apiKeyMustStayOutsideRepository') is not True:
    errors.append('api key must stay outside the repository')
if p.get('safety', {}).get('launchRequiresLoopback') is not True:
    errors.append('launch must require loopback')
if errors:
    sys.stderr.write('profile: ' + ', '.join(errors) + '\n')
    sys.exit(1)
PY
fi

# --- Benchmark results against the README and status snapshot ------------------------
# Every row of the README's performance tables must be the row this file
# produces from results/sparkdash-2026-12-26.json, and the status snapshot must
# agree with the profile's measured memory plan.
python3 - "$ROOT" <<'PY' || add_error "README and benchmark results disagree"
import json, os, sys
root = sys.argv[1]
try:
    profile = json.load(open(os.path.join(root, "config", "profile.example.json")))
    results = json.load(open(os.path.join(root, "results", "sparkdash-2026-12-26.json")))
    status_wrapper = json.load(open(os.path.join(root, "results", "status-default-wired-limit.json")))
    readme = open(os.path.join(root, "README.md"), encoding="utf-8").read()
except (OSError, ValueError) as exc:
    sys.stderr.write(f"results: {exc}\n")
    sys.exit(1)
errors = []
def require(ok, message):
    if not ok:
        errors.append(message)
expected_machine = {"model": "MacBook Pro", "chip": "Apple M5 Pro", "gpu_cores": 20, "memory_gb": 48, "macos": "26.4"}
require(results.get("machine") == expected_machine, "benchmark machine metadata must match the measured MacBook Pro (M5 Pro, 20-core GPU, 48 GB)")
require(status_wrapper.get("machine") == expected_machine, "status machine metadata must match the measured MacBook Pro (M5 Pro, 20-core GPU, 48 GB)")
require(results.get("harness", {}).get("tool") == "sparkDash", "benchmark harness must be sparkDash")
require(results.get("harness", {}).get("version") == "2.91.0", "benchmark harness version must be 2.91.0")
require(results.get("server", {}).get("vision") is True, "benchmark server must have vision enabled")
require(results.get("decode_jobs", {}).get("runs_per_prompt_type") == 1, "benchmark must record one decode job per prompt type")
require(results.get("decode_jobs", {}).get("failed_requests") == 0, "decode jobs must have zero failed requests")
for prompt_type in ("prose", "code"):
    jobs = results.get("decode_jobs", {}).get("ids", {}).get(prompt_type, [])
    require(len(jobs) == 1, f"decode_jobs.ids.{prompt_type} must have 1 job ID")
    for entry in results.get("decode", {}).get(prompt_type, []):
        require(len(entry.get("per_stream_tok_s", {}).get("runs", [])) == 1, f"decode {prompt_type} parallel {entry.get('parallel')} needs 1 run")
        require(len(entry.get("total_tok_s", {}).get("runs", [])) == 1, f"decode {prompt_type} parallel {entry.get('parallel')} needs 1 total run")
        require(len(entry.get("time_to_first_token_ms", {}).get("runs", [])) == 1, f"decode {prompt_type} parallel {entry.get('parallel')} needs 1 TTFT run")
prefill = results.get("prefill", [])
require(len(prefill) == len(results.get("prefill_job", {}).get("request", {}).get("contextSizes", [])), "prefill rows must match configured context sizes")
require(results.get("prefill_job", {}).get("failed_requests") == 0, "prefill job must have zero failed requests")
s = status_wrapper.get("status", {})
b = s.get("memory_plan", {}).get("budget", {})
measured = profile.get("memory", {}).get("measured", {})
require(s.get("vision") is True, "status snapshot must have vision enabled")
require(s.get("input_modalities") == ["text", "image", "pdf", "video"], "status snapshot must advertise text, image, PDF and video inputs")
require(b.get("kv_capacity_tokens") == measured.get("kvCapacityTokens") == 2625440, "status KV capacity must match profile measured value")
for measured_key, budget_key in (("fixedRuntimeGiB", "fixed_runtime_bytes"), ("dynamicBudgetGiB", "dynamic_budget_bytes"), ("kvCapacityGiB", "kv_capacity_bytes")):
    require(abs(measured.get(measured_key, -1) - b.get(budget_key, -1) / 1024 ** 3) < 0.02, f"profile measured {measured_key} must match the status snapshot's {budget_key}")
require(b.get("maximum_batch_width") == profile.get("parallel") == 12, "status maximum batch width must match profile parallel")
require(b.get("concurrent_requests") == 12, "status concurrent requests must be 12")
require(b.get("default_lanes_context_tokens") == 0, "status default lane context must be 0")
# The status weight fields are resident (loaded) sizes, not file sizes: the
# vision projector loads within a few MB of its file size, the INT4
# (fractional_q4) draft loads to about 91% of its file size, and Splash
# 1.9.2's plan reports target weights at about 92% of the target GGUF file.
# Bound them against the pinned file sizes rather than equating them.
mmproj = next((e for e in profile.get("artifacts", {}).get("modelFiles", []) if e.get("name") == "mmproj-Muse-Glimmer-1.5-30B-INT4.gguf"), {})
draft_file = next((e for e in profile.get("artifacts", {}).get("draftFiles", []) if e.get("name") == "model.safetensors"), {})
target_file = next((e for e in profile.get("artifacts", {}).get("modelFiles", []) if e.get("name") == "Muse-Glimmer-1.5-30B-INT4-Q4_K.gguf"), {})
require(0.9 * mmproj.get("bytes", 0) <= b.get("vision_weights_bytes", 0) <= 1.05 * mmproj.get("bytes", 0), "status vision_weights_bytes must be within 10% of the pinned mmproj file size")
require(0.85 * draft_file.get("bytes", 0) <= b.get("draft_weights_bytes", 0) <= 1.05 * draft_file.get("bytes", 0), "status draft_weights_bytes must be within 85-105% of the pinned draft file size (resident, not file, size)")
require(0.9 * target_file.get("bytes", 0) <= b.get("target_weights_bytes", 0) <= 1.05 * target_file.get("bytes", 0), "status target_weights_bytes must be within 10% of the pinned target GGUF file size")
# KV page arithmetic: 219,648 bytes per 32-token page, 32 tokens per page.
# kv_capacity_bytes covers all 82,432 pages; kv_capacity_tokens excludes
# the 387-page window floor (kv_window.floor_pages in the live /status).
require(b.get("kv_capacity_bytes") == 82432 * 219648, "kv_capacity_bytes must be 82,432 pages at 219,648 bytes")
require(b.get("kv_capacity_tokens") == (82432 - 387) * 32, "kv_capacity_tokens must be (82,432 - 387) pages of 32")
require(status_wrapper.get("status", {}).get("memory_plan", {}).get("model", {}).get("kv_page_bytes") in (None, 219648), "status kv_page_bytes must be 219648 where reported")
require("instance" not in s and "device_name" not in json.dumps(status_wrapper), "status snapshot must not contain host or device identifiers")
flags = status_wrapper.get("launch_flags", "")
for flag in ("--max-memory 36G", "--max-context 262144", "--max-concurrent-requests 12", "--kv-format int8", "--activations auto", "--idle-release off"):
    require(flag in flags, f"status launch_flags missing {flag}")
require("--language-only" not in flags, "status launch_flags must not include --language-only")
# The decode request settings must be recorded, not asserted from memory.
request = results.get("decode_jobs", {}).get("request", {})
for key, value in (("maxTokens", 400), ("minTokens", 400), ("ignoreEos", True), ("temperature", 0.7), ("topP", 1), ("thinking", True), ("stream", True)):
    require(request.get(key) == value, f"decode_jobs.request.{key} must be recorded as {value!r}")
for prompt_type in ("prose", "code"):
    for entry in results.get("decode", {}).get(prompt_type, []):
        chunks = entry.get("reasoning_chunks", {})
        require(chunks.get("min") == chunks.get("median") == chunks.get("max") == 397, f"decode {prompt_type} parallel {entry.get('parallel')} must record reasoning chunks 397")
require(results.get("prefill_job", {}).get("cached_tokens") == 0, "prefill_job.cached_tokens must be recorded as 0")
require("0 cached tokens" in readme, "README must state the 0 cached tokens on every prefill prompt")
missing = []
for prose, code in zip(results["decode"]["prose"], results["decode"]["code"]):
    row = (f"| {prose['parallel']} | {prose['per_stream_tok_s']['mean']:.1f} | {prose['total_tok_s']['mean']:.1f} | "
           f"{code['per_stream_tok_s']['mean']:.1f} | {code['total_tok_s']['mean']:.1f} |")
    if row not in readme:
        missing.append(row)
for entry in prefill:
    row = f"| {entry['prompt_tokens']:,} | {entry['tok_s']:,.1f} | {entry['time_to_first_token_s']:,.2f} s |"
    if row not in readme:
        missing.append(row)
by_p = {e["parallel"]: e for e in results["decode"]["prose"]}
by_c = {e["parallel"]: e for e in results["decode"]["code"]}
summary_rows = [
    f"| Decode, one stream | {by_p[1]['per_stream_tok_s']['mean']:.1f} tok/s on prose, {by_c[1]['per_stream_tok_s']['mean']:.1f} tok/s on code |",
    f"| Decode, four streams | {by_p[4]['total_tok_s']['mean']:.1f} tok/s on prose, {by_c[4]['total_tok_s']['mean']:.1f} tok/s on code, all streams together |",
    f"| Decode, twelve streams | {by_p[12]['total_tok_s']['mean']:.1f} tok/s on prose, {by_c[12]['total_tok_s']['mean']:.1f} tok/s on code, all streams together |",
    f"| Prefill | {min(e['tok_s'] for e in prefill[:2]):,.0f}–{max(e['tok_s'] for e in prefill[:2]):,.0f} tok/s at 4K–16K prompt tokens; {prefill[-1]['tok_s']:,.0f} tok/s at 192K |",
]
for row in summary_rows:
    if row not in readme:
        missing.append(row)
# The stream-count speedups in prose must be the ratios of the recorded totals,
# checked here after by_p/by_c are built from the results.
def ratio(a, b):
    return f"{a / b:.1f} times"
require(f"{ratio(by_p[12]['total_tok_s']['mean'], by_p[1]['total_tok_s']['mean'])} one stream on prose" in readme, "README prose 12-stream ratio must match the results")
require(f"{ratio(by_c[12]['total_tok_s']['mean'], by_c[1]['total_tok_s']['mean'])} on code" in readme, "README code 12-stream ratio must match the results")
require(f"{ratio(by_p[4]['total_tok_s']['mean'], by_p[1]['total_tok_s']['mean'])} on prose" in readme, "README prose 4-stream ratio must match the results")
require(f"{ratio(by_c[4]['total_tok_s']['mean'], by_c[1]['total_tok_s']['mean'])} on code" in readme, "README code 4-stream ratio must match the results")
require("exactly 397 reasoning chunks" in readme, "README must state every stream reported exactly 397 reasoning chunks")
for row in missing:
    sys.stderr.write(f"ERROR: README lacks the benchmark row {row}\n")
for message in errors:
    sys.stderr.write(f"ERROR: {message}\n")
sys.exit(1 if missing or errors else 0)
PY

# --- Forbidden content -----------------------------------------------------------------
python3 - "$ROOT" <<'PY' || add_error "Forbidden content"
import os, re, subprocess, sys
root = sys.argv[1]
rules = (
    ('GitHub token', re.compile(r'\bgh[pousr]_[A-Za-z0-9]{20,}|\bgithub_pat_[A-Za-z0-9_]{20,}')),
    ('private key block', re.compile(r'-----BEGIN (?:[A-Z0-9 ]+ )?PRIVATE KEY-----')),
    ('Hugging Face token', re.compile(r'\bhf_[A-Za-z0-9]{20,}')),
    ('AWS access key', re.compile(r'\bAKIA[0-9A-Z]{16}\b')),
    ('OpenAI-style key', re.compile(r'\bsk-[A-Za-z0-9_-]{20,}')),
    ('bare hex credential', re.compile(r'(?<![0-9a-fA-F])[0-9a-f]{48}(?![0-9a-fA-F])')),
    ('absolute user path', re.compile(r'(?<![A-Za-z0-9])/(?:Users|home)/[A-Za-z0-9_.-]+|(?<![A-Za-z0-9])/root/')),
    ('private network address', re.compile(r'\b(?:10\.(?:[0-9]{1,3}\.){2}[0-9]{1,3}|172\.(?:1[6-9]|2[0-9]|3[01])\.(?:[0-9]{1,3}\.){1}[0-9]{1,3}|192\.168\.(?:[0-9]{1,3}\.){1}[0-9]{1,3}|100\.(?:6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7])\.[0-9]{1,3}\.[0-9]{1,3})\b(?!/\d)')),
)
banned_ext = ('.gguf', '.safetensors', '.exe', '.dll', '.zip', '.log', '.bin', '.pyc', '.pid', '.key', '.pem', '.secret', '.token', '.env', '.p12', '.pfx')
problems = 0
try:
    out = subprocess.check_output(["git", "-C", root, "ls-files", "-z"], stderr=subprocess.DEVNULL)
    files = [p.decode("utf-8") for p in out.split(b"\0") if p]
    tracked = True
except Exception:
    files = []
    tracked = False
    for dirpath, dirnames, filenames in os.walk(root):
        dirnames[:] = sorted(d for d in dirnames if d not in ('.git', '__pycache__'))
        for name in sorted(filenames):
            files.append(os.path.relpath(os.path.join(dirpath, name), root))
if tracked and 'config/profile.json' in files:
    print("ERROR: config/profile.json must not be committed", file=sys.stderr)
    problems += 1
for rel in sorted(files):
    if rel == 'config/profile.json' and not tracked:
        continue
    path = os.path.join(root, rel)
    name = os.path.basename(rel)
    if name.endswith(banned_ext):
        print(f"ERROR: binary, log or key file present: {rel}", file=sys.stderr)
        problems += 1
        continue
    if rel == 'scripts/validate.sh':
        continue  # this file declares the patterns it searches for
    try:
        data = open(path, 'rb').read()
    except OSError:
        continue
    try:
        text = data.decode('utf-8')
    except UnicodeDecodeError:
        continue
    for label, pattern in rules:
        hit = pattern.search(text)
        if hit:
            line = text.count('\n', 0, hit.start()) + 1
            print(f"ERROR: {label} in {rel}:{line} ({len(hit.group(0))} chars)", file=sys.stderr)
            problems += 1
sys.exit(1 if problems else 0)
PY

if [[ "$ERRORS" -gt 0 ]]; then
    echo "Repository validation failed with $ERRORS error(s)." >&2
    exit 1
fi
echo 'Repository validation passed.'
exit 0
