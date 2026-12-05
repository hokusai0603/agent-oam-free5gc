#!/usr/bin/env bash
# 補做 run_trial.sh 第 4 步以後（host 端 runner 在 agent 結束前被中止；VM 內的 agent 照常在跑）。變數照原本的 trial 設定。
set -euo pipefail
root=/home/king25158986/agent-oam-free5gc; envdir=$root/env
out=$root/results/phase2-local/L1-normal-gemma4-12b-it-qat-mini-h3-20261205-175444
TASK=L1 PROMPT=normal MODEL=gemma4:12b-it-qat EFFORT=none TIMEOUT_MIN=60 BUDGET=15 PHASE=phase2-local HARNESS=mini-h3
auth_kind=local_ollama snap=S1-agent SECRET="" REVIEW_EXTRA_MIN=45
spec=$root/tasks/$TASK/spec.json
setup_files=$(python3 -I -c 'import json,sys; print("\n".join(json.load(open(sys.argv[1])).get("setup", [])))' "$spec")
export PATH="/usr/bin:$PATH"
log() { echo "[$(date +%H:%M:%S)] $*" | tee -a "$out/runner.log"; }
vm() { (cd "$envdir" && vagrant ssh oam-node1 -c "$1" 2>/dev/null) | tr -d '\r'; }
hoststate() { (cd "$envdir" && vagrant ssh oam-node1 -c 'sudo bash -s' < "$root/verify/hoststate.sh" 2>/dev/null) | tr -d '\r'; }
log "host 端 runner 在 17:57 被中止（我用 TaskStop 停外層 shell 時一起被結束）；VM 內 agent 照常執行，以下由補收腳本接手第 4 步以後"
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
