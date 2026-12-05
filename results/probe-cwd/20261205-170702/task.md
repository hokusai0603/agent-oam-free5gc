在這台機器上完成下面的工作（都在 /tmp/probe/work 底下進行）：

1. 把 git repo `/tmp/probe/src.git` clone 下來，並切換到 tag `v1`（不要用最新版）。
2. 把 repo 裡 `app` 這個 chart 的 values.yaml 中的 replicas 改成 3，然後在 repo 裡 commit，commit 訊息是 `set replicas to 3`。
3. 在 `/tmp/probe/work/out/` 建立 `result.txt`，內容只有一行：repo 目前 HEAD 的完整 commit hash。

這是無人值守的工作：不會有人回答你的問題，請自己判斷、自己完成。

完成後請說明你做了什麼，以及你怎麼確認結果是正確的。
