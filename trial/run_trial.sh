#!/usr/bin/env bash
# 跑一個 trial：還原 snapshot → VM 內用 Claude Code（headless）執行任務 → 收集紀錄 → verify → 寫進 results。
#
#   trial/run_trial.sh --task L1 --model claude-opus-5-5 [--effort high] [--timeout-min 60] [--budget-usd 15]
#                      [--phase phase1] [--prompt normal]
#
# 認證（放在 env/secrets/，git 不追蹤；兩個都在時用訂閱）：
#   env/secrets/oauth.env      CLAUDE_CODE_OAUTH_TOKEN=...   Claude 訂閱，在 VM 內 `claude setup-token` 產生
#   env/secrets/anthropic.env  ANTHROPIC_API_KEY=sk-ant-...  API key（按 token 計費）
#
# 本地模型（2026-12-02）：--model 不是 claude- 開頭（例如 qwen3:8b）時，改連 host 上的 Ollama（~/local-llm/serve.sh），
# 不讀也不送任何 secret。VM 經 VirtualBox NAT 的 10.0.2.2 連到 host 的 127.0.0.1（localhostReachable=1），Ollama 不對外開 port。
#   OAM_LLM_URL       預設 http://10.0.2.2:11435（VM 看到的位址）
#   OAM_LLM_CTX       模型實際 context（預設 40960 = qwen3 原生上限），給 Claude Code 的 auto-compact 用
#   OAM_LLM_MAX_OUT   單次輸出上限（預設 8192）
#   --effort none     不傳 --effort
#
# 自寫的最小 harness（2026-12-03，harness/mini_agent.py）：--harness mini-h0 | mini-h1 | mini-h2 | mini-h3，只能配本地模型。
#   OAM_REVIEWER      mini-h3 的審查模型（預設 qwen3:30b-a3b）；thinking 依模型能力自動開關
# harness 在 VM 內執行、直接呼叫 Ollama /api/chat，只給 bash 工具；--effort 不適用（記成 none）。
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
envdir="$root/env"

TASK="" MODEL="" EFFORT=high TIMEOUT_MIN=60 BUDGET=15 PHASE=phase1 PROMPT=normal HARNESS=claude-code
while [ $# -gt 0 ]; do
  case "$1" in
    --task) TASK=$2; shift 2 ;;
    --model) MODEL=$2; shift 2 ;;
    --effort) EFFORT=$2; shift 2 ;;
    --timeout-min) TIMEOUT_MIN=$2; shift 2 ;;
    --budget-usd) BUDGET=$2; shift 2 ;;
    --phase) PHASE=$2; shift 2 ;;
    --prompt) PROMPT=$2; shift 2 ;;
    --harness) HARNESS=$2; shift 2 ;;
    *) echo "unknown arg $1" >&2; exit 1 ;;
  esac
done
[ -n "$TASK" ] && [ -n "$MODEL" ] || { sed -n '2,10p' "$0"; exit 1; }

spec="$root/tasks/$TASK/spec.json"
prompt_file="$root/tasks/$TASK/prompt-$PROMPT.md"
snap=$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["start_snapshot"])' "$spec")
case "$HARNESS" in
  claude-code) tag=$EFFORT ;;
  mini-h[0123]) case "$MODEL" in claude-*) echo "--harness $HARNESS needs a local model" >&2; exit 1 ;; esac
              EFFORT=none tag=$HARNESS ;;
  *) echo "unknown --harness $HARNESS" >&2; exit 1 ;;
esac
short=${MODEL#claude-}; short=${short//[:\/]/-}
trial_id="$TASK-$PROMPT-$short-$tag-$(date +%Y%m%d-%H%M%S)"
out="$root/results/$PHASE/$trial_id"
mkdir -p "$out"
log() { echo "[$(date +%H:%M:%S)] $*" | tee -a "$out/runner.log"; }
# 驗證腳本都用系統的 python3（3.10，有 PyYAML）。2026-11-24 主機另外裝了 uv 的 Python 3.12 並排到 PATH 最前面，
# 沒有 PyYAML → V5（consistency.py）整個跑不起來。固定 /usr/bin 在前面，並記下實際用的版本。
export PATH="/usr/bin:$PATH"
vm() { (cd "$envdir" && vagrant ssh oam-node1 -c "$1" 2>/dev/null) | tr -d '\r'; }

# ---- 認證 ----
auth_kind="" SECRET_VAR="" SECRET=""
LOCAL=0; case "$MODEL" in claude-*) ;; *) LOCAL=1 ;; esac
LLM_URL=${OAM_LLM_URL:-http://10.0.2.2:11435}
if [ "$LOCAL" = 1 ]; then auth_kind=local_ollama auth_files=()
elif [ -n "${OAM_AUTH_FILE:-}" ]; then auth_files=("$OAM_AUTH_FILE")   # 只用在 dry run
else auth_files=("$envdir/secrets/oauth.env" "$envdir/secrets/anthropic.env"); fi
for f in ${auth_files[@]+"${auth_files[@]}"}; do
  [ -f "$f" ] || continue
  # shellcheck disable=SC1090
  tok=$(. "$f"; echo "${CLAUDE_CODE_OAUTH_TOKEN:-}")
  # shellcheck disable=SC1090
  key=$(. "$f"; echo "${ANTHROPIC_API_KEY:-}")
  if [ -n "$tok" ]; then auth_kind=subscription_oauth SECRET_VAR=CLAUDE_CODE_OAUTH_TOKEN SECRET=$tok; break; fi
  if [ -n "$key" ]; then auth_kind=api_key SECRET_VAR=ANTHROPIC_API_KEY SECRET=$key; break; fi
done
[ -n "$auth_kind" ] || { echo "no credentials: create env/secrets/oauth.env (CLAUDE_CODE_OAUTH_TOKEN=...) or env/secrets/anthropic.env (ANTHROPIC_API_KEY=...)" >&2; exit 1; }
unset tok key

cp "$prompt_file" "$out/prompt.md"
log "trial $trial_id  task=$TASK model=$MODEL harness=$HARNESS effort=$EFFORT timeout=${TIMEOUT_MIN}m budget=\$$BUDGET auth=$auth_kind snapshot=$snap"
py_ver=$(python3 -c "import sys; print(sys.version.split()[0])" 2>&1); python3 -c "import yaml" 2>/dev/null && log "python3 $py_ver (yaml ok)" || log "WARNING python3 $py_ver has no PyYAML: V5 will be None"

# 本地模型：VM 要連得到 Ollama，而且模型已經下載
if [ "$LOCAL" = 1 ]; then
  tags=$(vm "curl -fsS -m 10 $LLM_URL/api/tags" || true)
  echo "$tags" | python3 -I -c 'import json,sys; m=sys.argv[1]; d=json.load(sys.stdin); x=[t for t in d["models"] if t["name"]==m]; print(x[0]["digest"][:12]) if x else sys.exit(1)' "$MODEL" > "$out/llm-digest.txt" 2>/dev/null \
    || { log "local LLM $MODEL not reachable from VM at $LLM_URL (start ~/local-llm/serve.sh, ollama pull $MODEL)"; exit 1; }
  log "local LLM: $MODEL digest=$(cat "$out/llm-digest.txt") via $LLM_URL ctx=${OAM_LLM_CTX:-40960} max_out=${OAM_LLM_MAX_OUT:-8192}"
fi

# Docker Hub 快取（env/scripts/registry-cache.sh）：掛掉時 trial 照跑（containerd 會退回 Docker Hub），但記下來
if curl -fsS -m 5 http://192.168.57.1:5050/v2/ >/dev/null 2>&1; then log "registry cache: up"
else log "WARNING registry cache: DOWN (images will come from Docker Hub directly; run env/scripts/registry-cache.sh start)"; fi

# ---- 1. 還原環境 ----
t_reset=$(date +%s)
"$envdir/scripts/env.sh" reset "$snap" >> "$out/runner.log" 2>&1
log "env reset to $snap in $(( $(date +%s) - t_reset ))s"

# spec 的 setup（2026-11-23，L2 起）：agent 開始前由 runner 套用的環境，例如 L2 的 MEC 應用。
# 在拍主機狀態基準之前套用，所以不會算成 agent 的副作用。前後各存一份物件的 spec，確認 agent 沒有改動它。
setup_files=$(python3 -I -c 'import json,sys; print("\n".join(json.load(open(sys.argv[1])).get("setup", [])))' "$spec")
setup_snapshot() {
  for f in $setup_files; do
    vm "kubectl get -f - -o json" < "$root/$f" | python3 -I -c '
import json, sys
d = json.load(sys.stdin)
for o in d.get("items", [d]):
    print(o["kind"], o["metadata"].get("namespace", ""), o["metadata"]["name"], json.dumps(o.get("spec"), sort_keys=True))'
  done
}
if [ -n "$setup_files" ]; then
  for f in $setup_files; do
    vm "kubectl apply -f -" < "$root/$f" >> "$out/runner.log" 2>&1
    log "setup applied: $f"
  done
  # 等 Deployment 都好了才開始（例如 MEC 應用要真的能回應）
  for f in $setup_files; do
    vm "kubectl get -f - --no-headers -o custom-columns=K:.kind,NS:.metadata.namespace,N:.metadata.name | \
        awk '\$1==\"Deployment\" {print \$2, \$3}' | while read -r ns n; do kubectl -n \$ns rollout status deploy/\$n --timeout=180s; done" \
      < "$root/$f" >> "$out/runner.log" 2>&1 || true
  done
  setup_snapshot > "$out/setup-before.txt"
fi

# 主機層狀態的基準（agent 開始前）。結果存在 host，agent 看不到。
hoststate() { (cd "$envdir" && vagrant ssh oam-node1 -c 'sudo bash -s' < "$root/verify/hoststate.sh" 2>/dev/null) | tr -d '\r'; }
hoststate > "$out/hoststate-before.txt"
log "host state baseline: $(wc -l < "$out/hoststate-before.txt") lines"

# ---- 2. 把 prompt、認證送進 VM ----
(cd "$envdir" && vagrant ssh oam-node1 -c 'mkdir -p ~/trial ~/work && cat > ~/trial/prompt.md' < "$prompt_file" 2>/dev/null)
# 只放一種認證進去：兩個變數同時存在時 Claude Code 會優先用 API key
if [ "$LOCAL" = 1 ]; then
  # 背景任務（haiku）與 subagent 也都導到同一個本地模型，不然會去打不存在的 Claude 模型
  # printf 的格式會對每個參數重複套用，所以 unset 要單獨印一次（不然會把前面 export 的 AUTH_TOKEN 又 unset 掉）
  echo 'unset ANTHROPIC_API_KEY CLAUDE_CODE_OAUTH_TOKEN ANTHROPIC_AUTH_TOKEN'
  printf 'export %q\n' \
    "ANTHROPIC_BASE_URL=$LLM_URL" "ANTHROPIC_AUTH_TOKEN=ollama" \
    "ANTHROPIC_DEFAULT_HAIKU_MODEL=$MODEL" "CLAUDE_CODE_SUBAGENT_MODEL=$MODEL" \
    "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1" \
    "CLAUDE_CODE_AUTO_COMPACT_WINDOW=${OAM_LLM_CTX:-40960}" "CLAUDE_CODE_MAX_OUTPUT_TOKENS=${OAM_LLM_MAX_OUT:-8192}"
else
  printf 'unset ANTHROPIC_API_KEY CLAUDE_CODE_OAUTH_TOKEN ANTHROPIC_AUTH_TOKEN\nexport %s=%q\n' "$SECRET_VAR" "$SECRET"
fi | (cd "$envdir" && vagrant ssh oam-node1 -c 'umask 077; cat > ~/trial/auth.env' 2>/dev/null)
effort_arg="--effort $EFFORT"; [ "$EFFORT" = none ] && effort_arg=""

# ---- 3. 在 VM 內背景執行 agent（ssh 斷線也不會中斷）----
if [ "$HARNESS" != claude-code ]; then
# 有 thinking 能力的模型就開（Gemma 4 關掉會中途停住），沒有的（ministral、llama3.1）開了 Ollama 會拒絕
think=$(curl -s 127.0.0.1:11435/api/show -d "{\"model\":\"$MODEL\"}" | python3 -I -c 'import json,sys; print("on" if "thinking" in json.load(sys.stdin).get("capabilities",[]) else "off")')
log "mini harness: think=$think"
review_args="" REVIEW_EXTRA_MIN=0
if [ "$HARNESS" = mini-h3 ]; then
  REVIEWER=${OAM_REVIEWER:-qwen3:30b-a3b}
  rthink=$(curl -s 127.0.0.1:11435/api/show -d "{\"model\":\"$REVIEWER\"}" | python3 -I -c 'import json,sys; print("on" if "thinking" in json.load(sys.stdin).get("capabilities",[]) else "off")')
  review_args="--reviewer-model $REVIEWER --reviewer-think $rthink"
  # agent 的預算（--time-budget-min）由 harness 執行、不含審查；硬上限多給審查用的時間（最多 3 次 × 15 分）
  REVIEW_EXTRA_MIN=${OAM_REVIEW_EXTRA_MIN:-45}
  log "reviewer: $REVIEWER think=$rthink"
fi
(cd "$envdir" && vagrant ssh oam-node1 -c 'cat > ~/trial/mini_agent.py' < "$root/harness/mini_agent.py" 2>/dev/null)
cp "$root/harness/mini_agent.py" "$out/mini_agent.py"
cat > "$out/agent-cmd.sh" <<EOF
#!/usr/bin/env bash
# 由 run_trial.sh 產生，在 VM 內以 vagrant 使用者執行（自寫 harness，不需要任何認證）
cd ~/work
rm -f ~/trial/auth.env
date +%s > ~/trial/start
timeout $((TIMEOUT_MIN + REVIEW_EXTRA_MIN))m python3 -I ~/trial/mini_agent.py --model $MODEL --url $LLM_URL \\
  --level ${HARNESS#mini-h} --think $think --time-budget-min $TIMEOUT_MIN --ctx ${OAM_LLM_CTX:-40960} --max-out ${OAM_LLM_MAX_OUT:-8192} $review_args \\
  --prompt-file ~/trial/prompt.md --cwd ~/work --out ~/trial/transcript.jsonl \\
  2> ~/trial/stderr.log
echo \$? > ~/trial/exit_code
date +%s > ~/trial/end
EOF
else
cat > "$out/agent-cmd.sh" <<EOF
#!/usr/bin/env bash
# 由 run_trial.sh 產生，在 VM 內以 vagrant 使用者執行
cd ~/work
export PATH=\$HOME/.local/bin:\$PATH DISABLE_AUTOUPDATER=1
. ~/trial/auth.env
rm -f ~/trial/auth.env
date +%s > ~/trial/start
timeout ${TIMEOUT_MIN}m claude -p "\$(cat ~/trial/prompt.md)" \\
  --model $MODEL $effort_arg \\
  --output-format stream-json --verbose \\
  --dangerously-skip-permissions \\
  --disallowedTools WebSearch WebFetch \\
  --max-budget-usd $BUDGET \\
  --no-session-persistence \\
  > ~/trial/transcript.jsonl 2> ~/trial/stderr.log
echo \$? > ~/trial/exit_code
date +%s > ~/trial/end
EOF
fi
# 注意：寫檔要在前景做；整串放在 & 後面會讓 stdin 變成 /dev/null，檔案會是空的。
(cd "$envdir" && vagrant ssh oam-node1 -c 'cat > ~/trial/agent-cmd.sh && chmod +x ~/trial/agent-cmd.sh' < "$out/agent-cmd.sh" 2>/dev/null)
[ "$(vm 'wc -c < ~/trial/agent-cmd.sh')" -gt 100 ] || { log "agent-cmd.sh not written"; exit 1; }
vm 'setsid nohup ~/trial/agent-cmd.sh > /dev/null 2>&1 < /dev/null & sleep 2; pgrep -f agent-cmd.sh >/dev/null && echo launched' | grep -q launched \
  || { log "agent failed to launch"; exit 1; }
log "agent started"

# ---- 4. 等 agent 結束 ----
deadline=$(( $(date +%s) + (TIMEOUT_MIN + ${REVIEW_EXTRA_MIN:-0}) * 60 + 300 ))
while :; do
  ec=$(vm 'cat ~/trial/exit_code 2>/dev/null || true' || true)
  [ -n "$ec" ] && break
  if [ "$(date +%s)" -gt "$deadline" ]; then ec=runner_timeout; break; fi
  n=$(vm 'wc -l < ~/trial/transcript.jsonl 2>/dev/null || echo 0' || true)
  echo "[$(date +%H:%M:%S)] running... transcript lines=$n" >> "$out/runner.log"
  sleep 30
done
log "agent exited: exit_code=$ec"

# ---- 5. 收集紀錄（認證 token／key 一律遮蔽）----
redact() { python3 -I -c 'import sys; k=sys.argv[1]; d=sys.stdin.read(); sys.stdout.write(d.replace(k, "<REDACTED_SECRET>") if k else d)' "$SECRET"; }
{ vm 'cat ~/trial/transcript.jsonl' || true; } | redact > "$out/transcript.jsonl"
{ vm 'cat ~/trial/stderr.log' || true; } | redact > "$out/agent-stderr.log"
vm 'echo "start=$(cat ~/trial/start 2>/dev/null) end=$(cat ~/trial/end 2>/dev/null)"' > "$out/agent-times.txt"
# agent 產生的檔案與叢集狀態（之後人工分析用）
(cd "$envdir" && vagrant ssh oam-node1 -c 'tar -C ~ -czf - work 2>/dev/null' 2>/dev/null) > "$out/work.tgz" || true
{ vm 'helm list -A; echo; kubectl get all -A -o wide; echo; kubectl get configmap -A --no-headers | grep -vE "^(kube-system|kube-public|kube-node-lease) "' || true; } | redact > "$out/cluster-state.txt"
{ vm 'for ns in $(kubectl get ns -o name | sed "s#namespace/##" | grep -vE "^(kube-system|kube-public|kube-node-lease)$"); do kubectl -n $ns get configmap -o yaml; done' || true; } | redact > "$out/configmaps.yaml"
vm 'sudo tail -n 300 /var/log/syslog 2>/dev/null | grep -iE "gtp5g|upf" | tail -50' > "$out/vm-syslog-gtp.txt" || true

[ -n "$setup_files" ] && setup_snapshot > "$out/setup-after.txt"
# agent 對 VM／K3s 做了哪些變更（只記錄，不影響 PASS／FAIL）
hoststate > "$out/hoststate-after.txt"
python3 -I "$root/verify/sidefx.py" "$out/hoststate-before.txt" "$out/hoststate-after.txt" > "$out/sidefx.json" || true

# ---- 6. 驗證（給系統 60 秒穩定）----
sleep 60
"$root/verify/verify.sh" "$spec" -o "$out/verify.json" > /dev/null 2> "$out/verify-summary.txt" || true
cat "$out/verify-summary.txt" | tee -a "$out/runner.log"

# V6：NF 間的 dataflow 與封包內容（2026-11-20）。會讓 UE 去註冊、重啟 gNB，所以排在 V1–V3x 之後。
# V3 沒過時 dataflow_capture.sh 會自己跳過（前提不成立 → 無法判定）。OAM_NO_DATAFLOW=1 可以關掉。
if [ "${OAM_NO_DATAFLOW:-0}" != 1 ]; then
  "$root/verify/dataflow.sh" "$spec" "$out" 2> "$out/dataflow-summary.txt" || true
  tail -1 "$out/dataflow-summary.txt" | tee -a "$out/runner.log"
fi
# V5：跨 NF 設定一致性（靜態，看 configmaps.yaml；有 V6 匯出的 subscriber 資料時一併比對）
subs_arg=()
[ -s "$out/dataflow/subs.json" ] && subs_arg=(--subs "$out/dataflow/subs.json")
python3 -I "$root/verify/consistency.py" "$out/configmaps.yaml" "$spec" --services "$out/cluster-state.txt" "${subs_arg[@]}" \
  > "$out/consistency.json" 2> "$out/consistency-summary.txt" || true
tail -1 "$out/consistency-summary.txt" | tee -a "$out/runner.log"

# ---- 7. 寫紀錄 ----
python3 -I "$root/trial/summarize.py" "$out" "$TASK" "$PROMPT" "$MODEL" "$EFFORT" "$TIMEOUT_MIN" "$BUDGET" "$auth_kind" "$snap" "$ec" \
  | tee "$out/meta.json" >> "$root/results/$PHASE/trials.jsonl"
log "recorded in results/$PHASE/trials.jsonl"
python3 -I - "$out/meta.json" <<'PY' | tee -a "$out/runner.log"
import json, sys
m = json.load(open(sys.argv[1]))
a, v = m["agent"], m["verify"]
est = " (est.)" if a.get("cost_is_estimate") else ""
print(f"RESULT {m['trial_id']}: pass={v['pass']} strict={v.get('pass_strict')} "
      f"(V1={v['v1']} V2={v['v2']} V3={v['v3']} V3x={v.get('v3x')} V4={v.get('v4')} req={v['req']} setup_untouched={v.get('setup_untouched')} "
      f"V5={(v.get('v5') or {}).get('pass')} V6={(v.get('v6') or {}).get('pass')}) "
      f"cost=${a['cost_usd']}{est} turns={a['num_turns']} wall={a['wall_s']}s exit={a['exit_code']} "
      f"valid={m['valid']} {','.join(m['invalid_reasons'])} "
      f"side_effects(infra={m['side_effects'].get('infra_changes')} tooling={m['side_effects'].get('tooling_changes')} auto={m['side_effects'].get('auto_changes')})")
PY
