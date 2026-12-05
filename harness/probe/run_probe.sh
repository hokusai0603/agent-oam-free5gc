#!/usr/bin/env bash
# 小測驗：同一個多目錄 git 任務，比較不同模型、不同 cwd 模式的行為（2026-12-04）。
#   harness/probe/run_probe.sh -n 3 -m "qwen3:8b llama3.1:8b" -c "persist reset"
#   -x "其他 harness 參數"，例如 -x "--level 3 --reviewer-model qwen3:30b-a3b --time-budget-min 10"
# 結果：results/probe-cwd/<時間>/<模型>-<模式>-<次>/ 和 summary.jsonl。只動 VM 的 /tmp/probe，不碰叢集。
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd); root=$(cd "$here/../.." && pwd); envdir="$root/env"
N=3 MODELS="qwen3:8b" MODES="persist reset" TIMEOUT_MIN=15 MAX_TURNS=40 EXTRA=""
while [ $# -gt 0 ]; do case "$1" in
  -n) N=$2; shift 2 ;; -m) MODELS=$2; shift 2 ;; -c) MODES=$2; shift 2 ;;
  -t) TIMEOUT_MIN=$2; shift 2 ;; --max-turns) MAX_TURNS=$2; shift 2 ;; -x) EXTRA=$2; shift 2 ;; *) echo "unknown $1" >&2; exit 1 ;; esac; done
export PATH="/usr/bin:$PATH"
out="$root/results/probe-cwd/$(date +%Y%m%d-%H%M%S)"; mkdir -p "$out"
vm() { (cd "$envdir" && vagrant ssh oam-node1 -c "$1" 2>/dev/null) | tr -d '\r'; }
(cd "$envdir" && vagrant ssh oam-node1 -c 'mkdir -p ~/probe && cat > ~/probe/mini_agent.py' < "$root/harness/mini_agent.py" 2>/dev/null)
for f in setup.sh check.py task.md; do (cd "$envdir" && vagrant ssh oam-node1 -c "cat > ~/probe/$f" < "$here/$f" 2>/dev/null); done
cp "$root/harness/mini_agent.py" "$here/analyze.py" "$here/setup.sh" "$here/check.py" "$here/task.md" "$out/"
echo "[$(date +%T)] probe start models=[$MODELS] modes=[$MODES] n=$N extra=[$EXTRA] -> $out" | tee "$out/run.log"
for m in $MODELS; do
  # 有 thinking 能力的模型就開 thinking（Gemma 4 關掉會中途停住），沒有的不能開
  think=$(curl -s 127.0.0.1:11435/api/show -d "{\"model\":\"$m\"}" | python3 -I -c 'import json,sys; print("on" if "thinking" in json.load(sys.stdin).get("capabilities",[]) else "off")')
  for mode in $MODES; do for i in $(seq 1 "$N"); do
    rd="$out/${m//[:\/]/-}-$mode-$i"; mkdir -p "$rd"
    printf '{"model":"%s","cwd_mode":"%s","rep":%d,"think":"%s","extra":"%s"}\n' "$m" "$mode" "$i" "$think" "$EXTRA" > "$rd/meta.json"
    vm "bash ~/probe/setup.sh && cd /tmp/probe/work && timeout ${TIMEOUT_MIN}m python3 -I ~/probe/mini_agent.py --model $m \
        --prompt-file ~/probe/task.md --cwd /tmp/probe/work --cwd-mode $mode --think $think --max-turns $MAX_TURNS \
        --max-cmd-timeout 120 $EXTRA --out /tmp/probe/transcript.jsonl 2> /tmp/probe/stderr.log; echo \$? > /tmp/probe/ec" > /dev/null || true
    vm 'cat /tmp/probe/transcript.jsonl' > "$rd/transcript.jsonl" || true
    vm 'cat /tmp/probe/stderr.log; echo exit=$(cat /tmp/probe/ec)' > "$rd/stderr.log" || true
    vm 'python3 -I ~/probe/check.py' > "$rd/check.json" || true
    { python3 -I "$here/analyze.py" "$rd" | tee -a "$out/summary.jsonl" | python3 -I "$here/fmt.py" | tee -a "$out/run.log"; } || echo "[$(date +%T)] analyze failed for $rd" | tee -a "$out/run.log"
  done; done
done
echo "[$(date +%T)] probe done" | tee -a "$out/run.log"
