#!/usr/bin/env python3
"""最小 agent harness：在 VM 內執行，直接呼叫 Ollama 的 /api/chat，只給模型一個 bash 工具。

用途是「小模型＋harness 由小到大」（2026-11-26 會議）：harness 本身是研究變數，每一層功能都可以單獨開關、比較。
只用標準函式庫（VM 是 Ubuntu 22.04 的 python3.10），由 trial/run_trial.sh --harness mini-h0|mini-h1 啟動。

工作目錄（--cwd-mode）：
  persist  上一個指令 cd 到哪裡，下一個就從哪裡開始（和 Claude Code 相同）
  reset    每個指令都從 --cwd 開始（2026-12-04：qwen3:8b 在 persist 下一直搞錯自己在哪個目錄）

層級（--level）：
  0  基本迴圈：送出對話 → 執行模型要求的每個 bash 指令 → 把結果接回去，直到模型不再呼叫工具
  1  0 ＋ 一次只執行一個指令（其餘回覆「未執行」）＋ 同一個指令重複太多次就不執行、要求換方法
  2  1 ＋（2026-12-04，兩個都是跨模型看到的問題，內容不提任何領域知識）
     - 回覆異常時提醒重送，不當成結束：tool call 被寫成文字（gemma4、llama3.1）、空回覆、
       輸出被截斷（qwen3:4b thinking 停不下來）。連續最多 --recover-max 次。
     - 完成閘門：模型不再呼叫工具時，要求它先用指令檢查完成條件、只根據輸出回報，
       沒完成且還能做就繼續（小測驗中 16 次失敗全部謊報成功；ministral 還有 55 分鐘就放棄）。
       每個 trial 最多 --gate-max 次；有 --time-budget-min 時一併告知剩餘時間。

transcript 寫成和 Claude Code stream-json 相同的事件格式（system/assistant/user/result），
所以 trial/summarize.py 可以直接使用。
"""
import argparse
import json
import os
import re
import signal
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request

VERSION = "0.4"

CWD_RULE = {
    "persist": "- Each bash call runs in a new shell. The working directory carries over between calls; environment variables and shell functions do not.\n",
    "reset": "- Each bash call runs in a new shell that always starts in {cwd}. A `cd` does not carry over to the next call, and neither do environment variables; to work in another directory, write `cd <dir> && <command>`.\n",
}
SYSTEM_PROMPT = """You are an autonomous agent operating a Linux machine through the `bash` tool.
{cwd_rule}- Use non-interactive commands. Start long-running programs in the background with nohup and redirect their output to a file.
- Long outputs are truncated; filter them (grep, tail, head) when you only need part of them.
- Look at each command's output before deciding the next step.
- When the task is finished, or you cannot make further progress, reply without calling any tool and give your final report."""

BASH_TOOL = {
    "type": "function",
    "function": {
        "name": "bash",
        "description": "Run a bash command on the machine and return its exit code and output (stdout and stderr combined).",
        "parameters": {
            "type": "object",
            "properties": {
                "command": {"type": "string", "description": "The bash command to run."},
                "timeout": {"type": "integer", "description": "Timeout in seconds (default 300, max 1800)."},
            },
            "required": ["command"],
        },
    },
}

CWD_MARK = "__MINI_HARNESS_CWD__"
CURRENT = {"proc": None}   # 正在執行的 bash（收到 SIGTERM 時要一起結束，不能留著繼續改環境）

# 寫成文字、沒有被 Ollama 解析成 tool call 的工具呼叫（gemma4 的原生格式、llama3.1 的 JSON 等）。
# 一般的 ```bash 程式碼區塊不算：最後報告常會列出驗證指令。
TEXT_CALL_RE = re.compile(r'call:\s*bash\s*\{|<\|?/?tool_call|tool_call\|>|"name"\s*:\s*"bash"|'
                          r'<function[=:]\s*bash|\bbash\s*\(\s*command\s*=', re.I)
RECOVER_MSG = {
    "text_call": "Your last message contains a tool call written as plain text, so nothing was executed. "
                 "To run a command, call the bash tool through the tool-calling interface.",
    "empty": "Your last message was empty. Continue the task: call the bash tool with the next command, "
             "or give your final report if the task is finished.",
    "truncated": "Your last message was cut off because it was too long, so nothing was executed. "
                 "Keep your reasoning short and call the bash tool with the next command.",
}
GATE_MSG = ("Before you finish: check the task's completion conditions by running commands, and base your final "
            "report only on what their output shows. If a condition is not met and you can still make progress, "
            "keep working instead of reporting.")


class Transcript:
    def __init__(self, path, model):
        self.f = open(path, "a", buffering=1)
        self.model = model

    def emit(self, ev):
        self.f.write(json.dumps(ev, ensure_ascii=False) + "\n")


def chat(url, payload, timeout_s):
    req = urllib.request.Request(url.rstrip("/") + "/api/chat", data=json.dumps(payload).encode(),
                                 headers={"Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=timeout_s) as r:
        return json.load(r)


def run_bash(command, cwd, timeout_s, max_chars):
    """在新的 bash 執行；工作目錄由 harness 記住。輸出寫到暫存檔（不用 pipe），背景程式不會讓呼叫卡住。"""
    script = f'cd {json.dumps(cwd)} 2>/dev/null || cd ~\n{command}\n__ec=$?\necho; echo "{CWD_MARK}$(pwd)"\nexit $__ec\n'
    with tempfile.TemporaryFile() as out:
        p = subprocess.Popen(["bash", "-c", script], stdin=subprocess.DEVNULL, stdout=out, stderr=subprocess.STDOUT,
                             start_new_session=True)
        CURRENT["proc"] = p
        timed_out = False
        try:
            ec = p.wait(timeout=timeout_s)
        except subprocess.TimeoutExpired:
            timed_out = True
            try:
                os.killpg(p.pid, 9)
            except ProcessLookupError:
                pass
            ec = p.wait()
        out.seek(0)
        text = out.read().decode("utf-8", "replace")
    new_cwd = cwd
    if CWD_MARK in text:
        text, _, tail = text.rpartition(CWD_MARK)
        new_cwd = tail.strip() or cwd
        text = text[:-1] if text.endswith("\n") else text
    text = text.rstrip("\n")
    if len(text) > max_chars:
        head = max_chars // 3
        text = (text[:head] + f"\n\n[... {len(text) - max_chars} characters truncated ...]\n\n"
                + text[-(max_chars - head):])
    if timed_out:
        text += f"\n[command timed out after {timeout_s}s and was killed]"
    return ec, text, new_cwd


def est_tokens(messages):
    return sum(len(m.get("content") or "") + len(json.dumps(m.get("tool_calls") or "")) for m in messages) // 3


def shrink(messages, budget_tokens, keep_last=6):
    """context 快滿時，從最舊的開始把工具輸出換成一行說明（system 與任務本身不動）。"""
    elided = 0
    for m in messages[2:-keep_last]:
        if est_tokens(messages) <= budget_tokens:
            break
        if m["role"] == "tool" and not m.get("_elided"):
            m["content"] = "[old output elided to save context]"
            m["_elided"] = True
            elided += 1
    return elided


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--model", required=True)
    ap.add_argument("--url", default="http://10.0.2.2:11435")
    ap.add_argument("--prompt-file", required=True)
    ap.add_argument("--cwd", default=os.path.expanduser("~/work"))
    ap.add_argument("--out", required=True, help="transcript.jsonl")
    ap.add_argument("--level", type=int, default=0, choices=[0, 1, 2])
    ap.add_argument("--recover-max", type=int, default=3, help="level>=2：回覆異常時連續提醒幾次")
    ap.add_argument("--gate-max", type=int, default=2, help="level>=2：完成閘門最多觸發幾次")
    ap.add_argument("--time-budget-min", type=float, default=0, help="整個任務的時間上限（告知剩餘時間用；0＝不告知）")
    ap.add_argument("--cwd-mode", choices=["persist", "reset"], default="persist")
    ap.add_argument("--max-cmd-timeout", type=int, default=1800)
    ap.add_argument("--think", choices=["on", "off"], default="on")
    ap.add_argument("--ctx", type=int, default=40960)
    ap.add_argument("--max-out", type=int, default=8192)
    ap.add_argument("--max-turns", type=int, default=200)
    ap.add_argument("--max-output-chars", type=int, default=6000)
    ap.add_argument("--repeat-limit", type=int, default=3, help="level>=1：同一個指令最多執行幾次")
    ap.add_argument("--temperature", type=float, default=0.6)
    ap.add_argument("--api-retries", type=int, default=3, help="API 錯誤時同一輪最多重試幾次")
    a = ap.parse_args()

    os.makedirs(a.cwd, exist_ok=True)
    tr = Transcript(a.out, a.model)
    task = open(a.prompt_file).read()
    system_prompt = SYSTEM_PROMPT.format(cwd_rule=CWD_RULE[a.cwd_mode].format(cwd=a.cwd))
    messages = [{"role": "system", "content": system_prompt}, {"role": "user", "content": task}]
    opts = {"num_ctx": a.ctx, "num_predict": a.max_out, "temperature": a.temperature, "top_p": 0.95, "top_k": 20}
    tr.emit({"type": "system", "subtype": "init", "harness": "mini-harness", "harness_version": VERSION,
             "harness_level": a.level, "cwd_mode": a.cwd_mode, "model": a.model, "tools": ["Bash"], "cwd": a.cwd,
             "options": {**opts, "think": a.think, "max_turns": a.max_turns, "max_output_chars": a.max_output_chars,
                         "repeat_limit": a.repeat_limit if a.level >= 1 else None,
                         "recover_max": a.recover_max if a.level >= 2 else None,
                         "gate_max": a.gate_max if a.level >= 2 else None, "time_budget_min": a.time_budget_min},
             "system_prompt": system_prompt})

    t0 = time.time()

    cwd = a.cwd
    usage = {"input_tokens": 0, "output_tokens": 0}
    cmd_counts = {}
    turns = 0
    final, subtype, is_error = "", "success", False
    n_call = 0
    recover_streak, gates = 0, 0

    # runner 用 timeout 結束 harness（SIGTERM）時，照樣寫出 result 事件，逾時的 trial 才有輪數與 token
    def on_term(signum, frame):
        p = CURRENT["proc"]
        if p is not None and p.poll() is None:
            try:
                os.killpg(p.pid, 9)
            except ProcessLookupError:
                pass
        tr.emit({"type": "result", "subtype": "error_timeout", "is_error": True, "num_turns": turns,
                 "duration_ms": int((time.time() - t0) * 1000), "total_cost_usd": 0, "usage": usage, "result": ""})
        tr.f.flush()
        os._exit(124)
    signal.signal(signal.SIGTERM, on_term)

    def inject(text, kind):
        """harness 自己插進對話的提醒（以 user 身分），transcript 標記 harness_injected"""
        messages.append({"role": "user", "content": text})
        tr.emit({"type": "user", "harness_injected": kind,
                 "message": {"role": "user", "content": [{"type": "text", "text": text}]}})

    while True:
        if turns >= a.max_turns:
            subtype, is_error = "error_max_turns", True
            break
        budget = int(a.ctx * 0.75) - a.max_out // 2
        if est_tokens(messages) > budget:
            n = shrink(messages, budget)
            tr.emit({"type": "system", "subtype": "context_shrink", "elided_tool_outputs": n,
                     "est_tokens": est_tokens(messages)})
        wire = [{k: v for k, v in m.items() if not k.startswith("_")} for m in messages]
        r, err = None, None
        # Ollama 解析不了模型產生的 tool call 時會回 500；重新抽樣通常就好了，不讓整個 trial 因此結束
        for attempt in range(1, a.api_retries + 2):
            try:
                r = chat(a.url, {"model": a.model, "messages": wire, "tools": [BASH_TOOL], "stream": False,
                                 "think": a.think == "on", "options": opts}, timeout_s=1800)
                break
            except urllib.error.HTTPError as e:
                body = e.read().decode("utf-8", "replace")[:500] if e.fp else ""
                err = f"HTTP {e.code}: {body}"
            except (urllib.error.URLError, TimeoutError, OSError, ValueError) as e:
                err = str(e)[:500]
            tr.emit({"type": "system", "subtype": "api_error", "attempt": attempt, "error": err})
            time.sleep(2)
        if r is None:
            subtype, is_error, final = "error_api", True, f"API error: {err}"
            break
        turns += 1
        msg = r.get("message", {})
        calls = msg.get("tool_calls") or []
        usage["input_tokens"] += r.get("prompt_eval_count") or 0
        usage["output_tokens"] += r.get("eval_count") or 0
        content = []
        if msg.get("thinking"):
            content.append({"type": "thinking", "thinking": msg["thinking"]})
        if (msg.get("content") or "").strip():
            content.append({"type": "text", "text": msg["content"]})
        ids = []
        for c in calls:
            n_call += 1
            ids.append(f"call_{n_call}")
            content.append({"type": "tool_use", "id": ids[-1], "name": "Bash",
                            "input": (c.get("function") or {}).get("arguments") or {}})
        tr.emit({"type": "assistant", "message": {
            "model": a.model, "role": "assistant", "content": content,
            "stop_reason": "tool_use" if calls else ("max_tokens" if r.get("done_reason") == "length" else "end_turn"),
            "usage": {"input_tokens": r.get("prompt_eval_count"), "output_tokens": r.get("eval_count")}},
            "timing": {"prompt_s": round((r.get("prompt_eval_duration") or 0) / 1e9, 2),
                       "gen_s": round((r.get("eval_duration") or 0) / 1e9, 2)}})
        # 思考內容不放回歷史（Qwen3 的建議做法，也省 context）
        messages.append({"role": "assistant", "content": msg.get("content") or "", "tool_calls": calls} if calls
                        else {"role": "assistant", "content": msg.get("content") or ""})
        if not calls:
            text = msg.get("content") or ""
            if a.level >= 2:
                kind = ("truncated" if r.get("done_reason") == "length" else
                        "empty" if not text.strip() else
                        "text_call" if TEXT_CALL_RE.search(text) else None)
                if kind and recover_streak < a.recover_max:
                    recover_streak += 1
                    inject(RECOVER_MSG[kind], kind)
                    continue
                if not kind and gates < a.gate_max:
                    gates += 1
                    msg_txt = GATE_MSG
                    if a.time_budget_min > 0:
                        left = a.time_budget_min - (time.time() - t0) / 60
                        msg_txt += f" About {max(0, int(left))} minutes of the time budget remain."
                    inject(msg_txt, "completion_gate")
                    continue
            final = text
            break
        recover_streak = 0

        results = []
        for i, c in enumerate(calls):
            fn = c.get("function") or {}
            args = fn.get("arguments") or {}
            if isinstance(args, str):
                try:
                    args = json.loads(args)
                except ValueError:
                    args = {}
            cmd = args.get("command") if isinstance(args, dict) else None
            if fn.get("name") != "bash" or not isinstance(cmd, str) or not cmd.strip():
                ec, out = 1, f"error: unknown tool '{fn.get('name')}' or missing 'command'. The only tool is bash(command)."
            elif a.level >= 1 and i > 0:
                ec, out = 1, ("not executed: only one command is run per turn. "
                              "Look at the result of the first command, then decide the next one.")
            elif a.level >= 1 and cmd_counts.get(cmd.strip(), 0) >= a.repeat_limit:
                ec, out = 1, (f"not executed: this exact command has already been run {cmd_counts[cmd.strip()]} times. "
                              "Repeating it will not change the result; try a different approach.")
            else:
                cmd_counts[cmd.strip()] = cmd_counts.get(cmd.strip(), 0) + 1
                try:
                    to = max(1, min(int(args.get("timeout") or 300), a.max_cmd_timeout))
                except (TypeError, ValueError):
                    to = 300
                ec, out, new_cwd = run_bash(cmd, cwd, to, a.max_output_chars)
                if a.cwd_mode == "persist":
                    cwd = new_cwd
                out = f"exit code: {ec}\n{out}" if out else f"exit code: {ec}"
            results.append({"type": "tool_result", "tool_use_id": ids[i], "content": out, "is_error": ec != 0})
            messages.append({"role": "tool", "tool_name": "bash", "content": out})
        tr.emit({"type": "user", "message": {"role": "user", "content": results}})

    tr.emit({"type": "result", "subtype": subtype, "is_error": is_error, "num_turns": turns,
             "duration_ms": int((time.time() - t0) * 1000), "total_cost_usd": 0, "usage": usage, "result": final})
    return 0 if not is_error else 1


if __name__ == "__main__":
    sys.exit(main())
