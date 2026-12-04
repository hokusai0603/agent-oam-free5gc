#!/usr/bin/env python3
"""把 analyze.py 的一行 JSON 印成一行摘要（stdin → stdout）。"""
import json, sys, time
r = json.loads(sys.stdin.read())
print(f"[{time.strftime('%T')}] {r['model']:22} {r['cwd_mode']:7} #{r['rep']} pass={r['pass']} score={r['score']} "
      f"turns={r['turns']} {r['secs']}s cd_fail={r['cd_fail']} exists={r['already_exists']} dup={r['dup_cmds']} "
      f"clones={r['clones']} claimed={r['claimed_success']} false_claim={r['false_claim']}")
