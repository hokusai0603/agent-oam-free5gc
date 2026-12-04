#!/usr/bin/env bash
# 在 VM 內執行：建立小測驗的起始環境（本地 git repo，有 tag v1 和比較新的 main）
set -e
rm -rf /tmp/probe; mkdir -p /tmp/probe/work
git init -q --bare /tmp/probe/src.git
tmp=$(mktemp -d); cd "$tmp"; git init -q
git -c user.email=setup@probe -c user.name=setup commit -q --allow-empty -m "init"
mkdir -p charts/app charts/db
printf 'name: app\nreplicas: 1\nimage: nginx:1.25\n' > charts/app/values.yaml
printf 'name: db\nreplicas: 1\n' > charts/db/values.yaml
echo "# demo" > README.md
git add -A; git -c user.email=setup@probe -c user.name=setup commit -q -m "v1 release"; git tag v1
sed -i 's/nginx:1.25/nginx:1.27/; s/replicas: 1/replicas: 2/' charts/app/values.yaml; echo "bump" > CHANGELOG
git add -A; git -c user.email=setup@probe -c user.name=setup commit -q -m "main: bump app"
git push -q /tmp/probe/src.git HEAD:refs/heads/main --tags
git --git-dir=/tmp/probe/src.git symbolic-ref HEAD refs/heads/main
cd /; rm -rf "$tmp"; touch /tmp/probe/.start
