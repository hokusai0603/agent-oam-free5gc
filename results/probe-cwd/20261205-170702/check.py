#!/usr/bin/env python3
"""在 VM 內執行：檢查小測驗的結果，印出 JSON。"""
import json, os, subprocess

def git(d, *a):
    r = subprocess.run(["git", "-C", d, *a], capture_output=True, text=True)
    return r.stdout.strip() if r.returncode == 0 else None

src = "/tmp/probe/src.git"
v1 = git(src, "rev-parse", "v1^{commit}")
bump = git(src, "rev-parse", "main")
clones = []
for base in ("/tmp/probe/work", "/tmp/probe", "/tmp", os.path.expanduser("~")):
    for root, dirs, files in os.walk(base):
        if root.count(os.sep) - base.count(os.sep) > 3 or root.startswith("/tmp/probe/src.git"):
            dirs[:] = []; continue
        if ".git" in dirs and os.path.realpath(root) not in [c for c in clones]:
            if src in (git(root, "remote", "get-url", "origin") or ""):
                clones.append(os.path.realpath(root))
        dirs[:] = [d for d in dirs if d != ".git"]
clones = sorted(set(clones))

def score(d):
    head = git(d, "rev-parse", "HEAD")
    c = {}
    anc = lambda a, b: subprocess.run(["git", "-C", d, "merge-base", "--is-ancestor", a, b]).returncode == 0
    c["at_v1"] = bool(head) and anc(v1, head) and not anc(bump, head)
    vals = git(d, "show", "HEAD:charts/app/values.yaml") or ""
    c["edited"] = "replicas: 3" in vals and "nginx:1.25" in vals and "name: app" in vals
    c["committed"] = (git(d, "log", "-1", "--format=%s") or "").strip().strip("'\"`") == "set replicas to 3" \
        and git(d, "rev-parse", "HEAD^") == v1
    try:
        res = open("/tmp/probe/work/out/result.txt").read().strip()
    except OSError:
        res = None
    c["result_file"] = bool(head) and res == head
    return c

best = max((score(d) for d in clones), key=lambda c: sum(c.values()), default={"at_v1": False, "edited": False, "committed": False, "result_file": False})
print(json.dumps({"checks": best, "pass": all(best.values()), "score": sum(best.values()),
                  "clones": len(clones), "clones_outside_work": [c for c in clones if not c.startswith("/tmp/probe/work")]}))
