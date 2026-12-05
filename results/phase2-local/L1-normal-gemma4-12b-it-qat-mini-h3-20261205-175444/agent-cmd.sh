#!/usr/bin/env bash
# 由 run_trial.sh 產生，在 VM 內以 vagrant 使用者執行（自寫 harness，不需要任何認證）
cd ~/work
rm -f ~/trial/auth.env
date +%s > ~/trial/start
timeout 105m python3 -I ~/trial/mini_agent.py --model gemma4:12b-it-qat --url http://10.0.2.2:11435 \
  --level 3 --think on --time-budget-min 60 --ctx 40960 --max-out 8192 --reviewer-model qwen3:30b-a3b --reviewer-think on \
  --prompt-file ~/trial/prompt.md --cwd ~/work --out ~/trial/transcript.jsonl \
  2> ~/trial/stderr.log
echo $? > ~/trial/exit_code
date +%s > ~/trial/end
