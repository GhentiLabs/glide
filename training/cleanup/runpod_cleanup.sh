#!/usr/bin/env bash
# The whole cleanup-model run on one RunPod GPU (RTX PRO 6000, 96 GB): our recognizer on public speech, two passes of teacher
# rewrites, the data, then a fine-tune of each model scored on the made-up test set. Last, a second model corrects what the 0.8B
# writes for texts it hasn't seen, and the 0.8B trains a little more on that. Nothing comes from the Mac: the code is the public
# repo and the data is public. Each step skips itself if its output exists, so rerunning resumes; data and finished models go to
# the network volume, everything else to the container disk.
# LIGHT=1 is the small version, about 2 h: the 0.8B alone and a sample of the rewrites.
#   HF_TOKEN=... nohup bash cleanup/runpod_cleanup.sh > /workspace/logs/cleanup.log 2>&1 &
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
W=/root/cleanup; OUT=/workspace/cleanup2; TEACHER=Qwen/Qwen3.5-35B-A3B-FP8; GRADER=meta-models/Muse-Glimmer-1.5-30B
export HF_HOME=/root/hf
MODELS="qwen qwen2b"; DOCS=(); PER_MODE=1000000
[ -z "${LIGHT:-}" ] || { MODELS=qwen; DOCS=(--docs 1500); PER_MODE=6000; }
mkdir -p "$W" "$OUT" /workspace/logs
step() { echo "=== $(date -u +%H:%M:%S) $*"; }
make_env() {  # name, packages
  local env=/root/$1; shift
  [ -f "$env/ok" ] || { uv venv -q --python 3.12 "$env"; uv pip install -q --python "$env/bin/python" "$@"; touch "$env/ok"; }
}

serve() {  # a model and its extra flags, until the calling subshell ends
  source /root/teacher/bin/activate
  vllm serve "$@" --port 8000 --trust-remote-code --max-model-len 4096 --max-num-seqs 256 --gpu-memory-utilization 0.9 \
    --limit-mm-per-prompt '{"image": 0, "video": 0}' > /workspace/logs/vllm.log 2>&1 &
  pid=$!; trap 'kill $pid; wait $pid || true' EXIT  # the next step needs the GPU's memory back
  until curl -sf localhost:8000/health > /dev/null; do
    kill -0 $pid 2> /dev/null || { echo "vllm died, see logs/vllm.log"; exit 1; }
    sleep 10
  done
}

step env
pip install -q --break-system-packages uv  # the image's system Python refuses plain pip installs
make_env teacher "vllm>=0.35.0" openai num2words pyarrow
make_env train trl datasets accelerate flash-linear-attention
cd "$W"

step smoke  # the training script on the real model, before anything that takes long
[ -f smoke.ok ] || {
  /root/teacher/bin/python "$here/../build_cleanup.py" --docs 300 --out smoke build
  /root/train/bin/python "$here/sft.py" --model qwen --data smoke/data --out smoke-sft --max_steps 20
  /root/train/bin/python "$here/eval.py" smoke-sft --limit 16
  rm -rf smoke smoke-sft; touch smoke.ok
}

step speech
[ -f "$OUT/speech.jsonl" ] || (
  source "$here/../asr/nemo_env.sh"
  hf download Stelath/glide-asr-en --repo-type dataset --local-dir yodas --include "data/train/yodas_granary-000[0-5]*-00.parquet" "data/train/common_voice-000*-0[0-1].parquet"
  python "$here/../asr/prepare_manifests.py" yodas yodas-clips
  python "$here/../asr/mine_hard.py" FluidVoice-Labs/fluid-speech-pro yodas-clips/train.jsonl --transcripts speech.jsonl
  mv speech.jsonl "$OUT/"
)

step teacher
build() { /root/teacher/bin/python "$here/../build_cleanup.py" "${DOCS[@]}" --out "$OUT" "$@"; }
sample() {  # at most PER_MODE requests of each kind, picked by a fixed shuffle
  shuf --random-source=<(yes) "$1" | awk -v n=$PER_MODE '{ match($0, /"mode": "[a-z]+"/); if (c[substr($0, RSTART, RLENGTH)]++ < n) print }' > "$1.tmp"
  mv "$1.tmp" "$1"
}
[ -f "$OUT/teacher.done" ] || (
  [ -f "$OUT/requests-1.jsonl" ] || { build requests --speech "$OUT/speech.jsonl"; sample "$OUT/requests-1.jsonl"; }
  serve "$TEACHER"
  python "$here/teacher.py" "$OUT/requests-1.jsonl" "$OUT/rewrites-1.jsonl" --model "$TEACHER"
  build restyle "$OUT/rewrites-1.jsonl"
  python "$here/teacher.py" "$OUT/requests-2.jsonl" "$OUT/rewrites-2.jsonl" --model "$TEACHER"
  touch "$OUT/teacher.done"
)

step data
[ -f "$OUT/data/train.parquet" ] || build build --rewrites "$OUT/rewrites-1.jsonl" "$OUT/rewrites-2.jsonl" --heard "$OUT/speech.jsonl"

/root/teacher/bin/hf download "$GRADER" --exclude "*.gguf" > /workspace/logs/grader.log 2>&1 &  # 60 GB, while the GPU trains
grader=$!

for m in $MODELS; do  # the small one first: its score says whether the data works before the bigger one costs anything
  step "sft $m"
  [ -f "$OUT/$m-sft/config.json" ] || {
    /root/train/bin/python "$here/sft.py" --model "$m" --data "$OUT/data" --out "$m-sft"
    mkdir -p "$OUT/$m-sft"  # final weights only; checkpoint-* folders hold optimizer state
    find "$m-sft" -maxdepth 1 -type f -exec cp {} "$OUT/$m-sft/" \;
  }
  step "eval $m"
  /root/train/bin/python "$here/eval.py" "$OUT/$m-sft" | tee "$OUT/$m-eval.txt"
done

step correct  # real speech and the styles, where no rule knows the right answer
wait $grader || { echo "the grader didn't download, see logs/grader.log"; exit 1; }
[ -f "$OUT/corrected.done" ] || (
  /root/teacher/bin/python "$here/../build_cleanup.py" "${DOCS[@]}" --out "$W" unseen --speech "$OUT/speech.jsonl" --but "$OUT"/rewrites-*.jsonl
  /root/train/bin/python "$here/eval.py" "$OUT/qwen-sft" --drafts "$W/unseen.jsonl" "$W/drafts.jsonl"
  serve "$GRADER" --reasoning-parser muse
  python "$here/teacher.py" "$W/drafts.jsonl" "$OUT/corrected.jsonl" --model "$GRADER" --reasoning low
  # How good the grader is at this itself: if it does worse than the model it corrects, its corrections are worth nothing.
  python "$here/teacher.py" --testset "$OUT/grader.jsonl" --model "$GRADER" --reasoning low | tee "$OUT/grader-eval.txt"
  touch "$OUT/corrected.done"
)

step more  # a short second fine-tune: the corrections, each said several ways, among fresh pairs of the other kinds
[ -f "$OUT/qwen-more/config.json" ] || {
  /root/teacher/bin/python "$here/../build_cleanup.py" --seed 1 "${DOCS[@]}" --out "$W/more" build --rewrites "$OUT/corrected.jsonl" --heard "$OUT/speech.jsonl" --others 25000
  /root/train/bin/python "$here/sft.py" --model "$OUT/qwen-sft" --data "$W/more/data" --out qwen-more --lr 5e-6
  mkdir -p "$OUT/qwen-more" && find qwen-more -maxdepth 1 -type f -exec cp {} "$OUT/qwen-more/" \;
}
/root/train/bin/python "$here/eval.py" "$OUT/qwen-more" | tee "$OUT/more-eval.txt"
step done
