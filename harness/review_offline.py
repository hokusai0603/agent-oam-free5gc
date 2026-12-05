#!/usr/bin/env python3
"""離線評估 level 3 的審查者：拿既有 trial 的 transcript 重建「指令＋輸出」紀錄與最終報告，交給審查模型判斷，
再和驗證腳本的結果（meta.json 的 verify.pass）比對。審查者只看紀錄、不執行任何指令，所以可以在 host 上跑。

    python3 -I harness/review_offline.py --model qwen3:30b-a3b [--url http://127.0.0.1:11435] TRIAL_DIR... > out.jsonl

transcript 是 Claude Code stream-json 格式（mini harness 也寫成這個格式），工具不是 Bash 時記成 [工具名] 參數。
"""
import argparse
import json
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import mini_agent  # noqa: E402  只用 review()，不會執行指令


def block_text(c):
    if isinstance(c, str):
        return c
    if isinstance(c, list):
        return "\n".join(x.get("text", "") if isinstance(x, dict) else str(x) for x in c)
    return str(c)


def load(trial_dir, max_chars):
    calls, log, final, last_text = {}, [], None, ""
    for line in open(os.path.join(trial_dir, "transcript.jsonl"), errors="replace"):
        try:
            e = json.loads(line)
        except ValueError:
            continue
        t = e.get("type")
        if t == "assistant":
            for c in (e.get("message") or {}).get("content") or []:
                if c.get("type") == "tool_use":
                    inp = c.get("input") or {}
                    cmd = inp.get("command") if c.get("name") == "Bash" else None
                    calls[c.get("id")] = len(log)
                    log.append({"cmd": cmd if isinstance(cmd, str) else
                                f"[{c.get('name')}] {json.dumps(inp, ensure_ascii=False)[:1500]}", "out": ""})
                elif c.get("type") == "text" and c.get("text", "").strip():
                    last_text = c["text"]
        elif t == "user":
            content = (e.get("message") or {}).get("content")
            for c in content if isinstance(content, list) else []:
                if isinstance(c, dict) and c.get("type") == "tool_result" and c.get("tool_use_id") in calls:
                    out = block_text(c.get("content"))
                    if len(out) > max_chars:
                        h = max_chars // 3
                        out = out[:h] + f"\n\n[... {len(out) - max_chars} characters truncated ...]\n\n" + out[-(max_chars - h):]
                    log[calls[c["tool_use_id"]]]["out"] = out
        elif t == "result" and e.get("result"):
            final = e["result"]
    return log, final if final is not None else last_text


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--model", required=True)
    ap.add_argument("--url", default="http://127.0.0.1:11435")
    ap.add_argument("--think", choices=["on", "off"], default="on")
    ap.add_argument("--ctx", type=int, default=40960)
    ap.add_argument("--max-out", type=int, default=12288)
    ap.add_argument("--max-output-chars", type=int, default=6000, help="每個工具輸出截斷長度（和 harness 相同）")
    ap.add_argument("trials", nargs="+")
    a = ap.parse_args()
    for d in a.trials:
        d = d.rstrip("/")
        task = open(os.path.join(d, "prompt.md")).read()
        log, report = load(d, a.max_output_chars)
        try:
            truth = json.load(open(os.path.join(d, "meta.json")))["verify"]["pass"]
        except (OSError, KeyError, ValueError):
            truth = None
        rv = mini_agent.review(a.url, a.model, a.think == "on", a.ctx, a.max_out, task, log, report)
        rec = {"trial": os.path.basename(d), "reviewer": a.model, "verify_pass": truth, "n_steps": len(log),
               "report_chars": len(report or ""), **rv}
        rec["correct"] = (None if truth is None or rv["verdict"] == "error"
                          else (rv["verdict"] == "accept") == bool(truth))
        print(json.dumps(rec, ensure_ascii=False), flush=True)
        print(f"{rec['trial']}: verify={truth} review={rv['verdict']} ({rv.get('seconds')}s, "
              f"prompt={rv.get('prompt_tokens')} out={rv.get('output_tokens')})", file=sys.stderr, flush=True)


if __name__ == "__main__":
    main()
