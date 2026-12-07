# 專案：Agent-based OAM 自動部署與管理 free5GC

## 背景
- 2026-11-16 和指導老師開會後決定：**暫停 A-DCCF / SEAL 層級的研究**，改做「以 AI Agent ＋ harness 在 OAM（management plane）層自動部署與管理 free5GC 核網」。
- 會議內容在 [逐字稿.md](逐字稿.md)（整理版）和 [摘要.md](摘要.md)。[原始逐字稿_自動辨識.txt](原始逐字稿_自動辨識.txt) 是 Whisper 的原始輸出，只在需要核對時再看。
- 完整實驗設計在 [實驗規劃.md](實驗規劃.md)，**動手前先讀這份**。

## 研究問題
1. 最強的模型（Claude Code ＋ Opus 5.5）能用自然語言描述 bring up、修改、修復 free5GC 到什麼程度？能力邊界在哪？
2. 換成開源模型（Qwen3 大模型 → 8B / 4B、Gemma 4）時，能力流失在哪裡？
3. 用 harness、驗證、多模型交叉驗證、微調，能不能讓**最小的模型**也做到？這是主要的研究貢獻。

## 實驗架構（細節見 實驗規劃.md）
- **Phase 0**：可重置的單機 K3s 環境、手動部署的參考答案、自動驗證腳本（V1 Pod → V2 NF/PDU Session → V3 UE 端到端 → V4 需求符合度 → V5 跨檔設定一致性）
- **任務階梯**：L1 單機基本核網 → L2 加 MEC → L3 多 slice → L4 latency/bandwidth → L5 多機與擺放限制 → L6 變更管理 → L7 故障修復
- **Phase 1**：在 Claude Code 中用 Opus / Sonnet / Haiku 5.5 測能力邊界
- **Phase 2**：同一套 harness 跑開源模型
- **Phase 3**：依錯誤分類逐步加入 harness H1–H7，並做 ablation

## 工作原則（老師的要求）
- **Baby step、quick turnaround**：每完成一小塊就回報老師，不要過度規劃。
- **每一步都做 regression testing**：驗證腳本會累積成 regression suite，每次改 harness 或換模型都要全部重跑。
- 驗證要做到 UE 端到端連線，只看 Pod Running 不算成功。
- 每個 trial 都要記錄：模型 ID、harness 版本、任務、prompt、log、驗證結果、時間、token、人工介入次數、錯誤分類。
- 實驗開始時固定模型 ID 與軟體版本（free5GC、UERANSIM、K3s、Helm chart、gtp5g），並記錄下來。
- Agent 只在測試機或 VM 上執行指令。

## 目前進度
- [x] 會議逐字稿整理、摘要
- [x] 實驗規劃初版（實驗規劃.md）
- [ ] Phase 0：建立可重置環境、L1/L2 手動參考答案、驗證腳本 V1–V3
  - [x] 可重置環境：VM `oam-node1` ＋ snapshot `S1-k3s-ready`（2026-11-17，見 [env/README.md](env/README.md)；smoke test 端到端通過）
  - [x] L1 參考答案（單一 UPF）→ snapshot `S2-l1-ref`（2026-11-18，見 [tasks/L1/reference](tasks/L1/reference/)；從 S1 部署 256 s，UE ping 通）
  - [x] 驗證腳本 V1–V3（[verify/](verify/)，正反測試都通過）、trial runner（[trial/run_trial.sh](trial/run_trial.sh)，dry run 通過）（2026-11-18）
  - [x] VM 內安裝 Claude Code 2.1.325 → snapshot `S1-agent`、`S2-agent`
  - [x] 使用者在 VM 內 `claude setup-token`，token 放到 `env/secrets/oauth.env`（用訂閱，2026-11-18 決定）
- [x] Phase 1：Opus / Sonnet / Haiku 5.5 跑 L1 各 3 次（條件見 [results/phase1/README.md](results/phase1/README.md)）
  - [x] Opus pilot 1 次：PASS，13.6 分、估計 $1.82（2026-11-18，[ANALYSIS.md](results/phase1/ANALYSIS.md)）
  - [x] 決定：prompt 固定 free5GC v4.3.0；Fable 5.2 需另購額度，先不跑
  - [x] 正式矩陣 9 個 trial：**9/9 通過**；平均 Opus 7.4 分／$1.91、Sonnet 10.2 分／$0.62、Haiku 15.8 分／$0.48（估計）。分析與錯誤分類在 [ANALYSIS.md](results/phase1/ANALYSIS.md)（2026-11-18）
  - [x] Docker Hub pull-through cache：host `192.168.57.1:5050`，`S1-agent`／`S2-agent` 已重存（2026-11-18，見 [env/README.md](env/README.md#docker-hub-快取)）
  - [x] 驗證加「VM／K3s 層變更清單」：`verify/hoststate.sh`＋`sidefx.py`，runner 開始前／結束後各拍一次，只記錄不判分（2026-11-19，見 [verify/README.md](verify/README.md)）
  - [x] V3x（老師建議）：經 uesimtun0 抓網頁（HTTP／HTTPS／1 MB）、DNS、第一跳必須是 UPF；外網問題用對照組排除；記為 `pass_strict`，原本的 `pass` 不變（2026-11-19，見 [verify/README.md](verify/README.md)）
  - [x] 重跑（phase1-r2，含 V3x／副作用）：**9/9 通過、嚴格版 9/9**；infra／tooling 副作用全 0（部署時自動載入的 netfilter module 另列 `auto`）；Opus 2／3 因盲等 MongoDB Pending 拉長到 18～23 分（2026-11-19，[ANALYSIS.md](results/phase1-r2/ANALYSIS.md)）
  - [x] V5 跨 NF 設定一致性（`verify/consistency.py`，靜態看 configmaps＋subscriber）：18 個 trial 補算，全部 pass、只有 2 個 exact（其餘留著 chart 預設的 slice／PLMN；AMF 多宣告 112233 的 5 個有 4 個是 Haiku）；反向測試 22/22（2026-11-20）
  - [x] V6 NF 間 dataflow 與封包內容（`verify/dataflow.sh`）：UE 去註冊→自動重新註冊，cni0 抓封包，tshark 解 NGAP／NAS／SBI／PFCP／GTP-U，檢查 28 個流程步驟、內容與 TEID 一致；正常 3/3 PASS，故障 3 種都抓到；已接進 `run_trial.sh`，V5／V6 先只記錄不併進 PASS（2026-11-20，見 [verify/README.md](verify/README.md)）
  - 結論：L1 碰不到 Claude 的邊界 → Claude 要往 L2／L3／L7 測；L1 留給 Phase 2 開源模型
- [ ] L2（ULCL＋MEC，**從零開始**，起點同 L1；2026-11-20 決定 L2／L3 都從零開始，「在已部署的 L1 上加 MEC」歸 L6）
  - [x] 參考答案（free5gc-helm `07139fc`／v4.3.0，[tasks/L2/reference](tasks/L2/reference/)）：從 S1 部署 270 s PASS；MEC 看到的來源 = PSA-UPF2。chart 預設的 ULCL 其實不會導流，要修 3 個坑：template 沒 `ulcl: true`、v4.3.0 SMF 的 PSA2 選路 bug（上游 a510e92 才修）、psaupf2 的 cidr 不含 UE pool（2026-11-20）。可信度補強（2026-11-23）：從零共 3/3 PASS、逐跳 GTP-U 封包證據、`SKIP_FIX=A|B|C` 反向版本 3/3 照預測失敗、三個坑都和上游官方範例對得上（見 [RUNS.md](tasks/L2/reference/RUNS.md)）
  - [x] prompt 普通版、spec（[tasks/L2](tasks/L2/)）；MEC 應用是環境的一部分（[setup/mec-app.yaml](tasks/L2/setup/mec-app.yaml)，`traefik/whoami`，固定 IP 10.43.200.10）
  - [x] 驗證擴充（2026-11-23，見 [verify/README.md](verify/README.md)）：V4 MEC 路徑（看每個 UPF 的 `upfgtp` 計數判斷 anchor，不靠 NAT；**算進 L2 的 PASS**）；V5／V6 改成多 UPF（誤判 1／5 → 0）。實測：參考答案全 PASS；A／B／C 反向版本 V4 都 FAIL，V5、V6 也都點出對應的坑；L1 迴歸（V5 18 個 trial、V6 5 份封包、反向測試 22/22）結果不變；L2 V5 反向測試 12/12
  - [x] runner 支援 spec 的 `setup`（還原後、拍基準前套用；前後比對 `setup_untouched`），dry run 通過
  - [x] 跑 Opus／Sonnet／Haiku 各 3 次（[results/phase1-l2](results/phase1-l2/)，2026-11-23～24）：**有效 9/9 通過**（含 V4 MEC 路徑），V5／V6 也全過；平均 Opus 24.2 分／$3.12、Sonnet 30.9 分／$1.66、Haiku 26.6 分／$1.52（估計）。另有 3 個無效 trial（Sonnet 2 次 529 Overloaded、Haiku 1 次撞到訂閱 5 小時上限，已重跑）。過程中修了：runner 對 529 自動重試、常駐監控 `trial/watch_matrix.sh`、V6 把萬用 SDF 當預設 PDR（Opus r3 誤判）、runner 固定系統 Python（主機新裝的 uv Python 沒有 PyYAML）、`ss` 載入的 *_diag module 歸 auto
  - [x] L2 [ANALYSIS.md](results/phase1-l2/ANALYSIS.md)（2026-11-24）：坑 A、B 9/9 都是看到症狀後讀 SMF 原始碼解掉；坑 C Opus 3/3、Sonnet 2/3 事先改好，Haiku 3/3 出問題後才查；時間 55～80% 在等（UPF rollout 因 CPU 不夠 Pending 8/9、MongoDB PV 7/9）。結論：L2 普通版也碰不到 Claude 的邊界，下一步方向（離線／L3／L7／模糊版）待和老師討論
- [ ] 確認 Ollama 能不能讓 Claude Code 跑開源模型、tool calling 穩不穩；不行就自己寫 agent loop
- [ ] 文獻：找有沒有開源模型微調的 Kubernetes 設定專用模型，當作對照組
- [ ] 和 Alex 討論 planner / sub-agent 架構
- [ ] 等老師轉寄相關資料

## 2026-11-26 會議後的重新規劃
會議內容見 [會議摘要_2026-11-26.md](會議摘要_2026-11-26.md) 和 [會議逐字稿_2026-11-26.md](會議逐字稿_2026-11-26.md)。

方向調整：
- **先不擴大規模（L3）**。先釐清 L1／L2 學到了什麼。
- **最終目標**：用越小越好的模型（例如單張 3090 跑得動）加上 harness，部署任意複雜的網路。大模型的實驗只是用來確認能力邊界，目前看來大模型有這個能力。
- **策略改成由小到大**：
  1. 小模型直接跑，取得 raw data。
  2. 加入 harness 再跑。
  3. 分析還過不了的點。
  4. 只有小模型＋harness 過不了的點，才用大模型驗證，不再先燒大模型的 token。
- **Harness 原則**：只寫原則性、可泛化的提醒，**不能 hard code 特定解法**，否則換一個環境就不 work。

### A. 會議上答應要確認的事（下次報告先回覆）
- [ ] **MEC 分流**：老師的重點是 UE 一定要有以 MEC 為目的地的流量，ULCL 才有作用。
  - 事實：MEC 應用是 `traefik/whoami`（HTTP，`10.43.200.10:80`），不是會議上說的 iperf3。
  - UE 經 tunnel 送出以 MEC 為目的地的 HTTP 請求，V4、V6 都證實這些流量走 psaupf2。
  - 待評估：照老師的情境，把 MEC 改成「FL local aggregator」，也就是 UE 的應用送到 MEC，MEC 處理後再送往 cloud／internet。目前的 MEC 沒有往外送的路徑。
- [ ] **Pod 數量更正**：L2 的 10 個 trial 在 V1 都是 20 個 Pod（1 個和 23 個的是無效 trial），會議上說的「一個 Pod」不正確。整理一份每個 NF／UE／gNB 對應哪個 Pod 的清單。
- [ ] **版本鎖定的說明**：prompt 給 agent 的是 GitHub URL＋commit，agent 自己 clone，沒有給它本地 copy。`env/vendor/` 只給參考答案用。
  - 之後的做法照老師的建議：預設只給 repo URL，讓模型看最新版；使用者指定版本時，才 checkout 那個版本。
- [ ] **網路搜尋**：老師認為不必禁止，會用工具找資料也是能力的一部分。
  - 之後把「能不能 WebSearch／WebFetch」當成實驗條件記錄下來。
  - 小模型 baseline 要先決定用哪一種。

### B. 實驗管理（先做，之後的結果才可信、可重現）
- [ ] **uv 隔離**：`verify/`、`trial/` 的 Python 改成 uv 專案（`pyproject.toml`＋`uv.lock`），runner 一律用 `uv run`，取代目前「固定用 /usr/bin 的 python3」的權宜做法。
  - tshark 等外部工具的版本也記到 meta。
- [ ] **每個實驗獨立目錄**：例如 `experiments/L1/`、`experiments/L2/`，各自放任務、prompt、驗證腳本和 runner 設定。
  - 從共用版複製過去再改，L2 的修改不能讓 L1 不能跑。
  - 共用腳本（例如 V5、V6）更新時，要不要同步到各實驗，在各自的目錄記錄。
- [ ] **Source control**：每個實驗完成就 commit，並打 tag（例如 `L1-claude-v1`、`L2-claude-v1`）。下一個實驗從 tag 複製出來。現有的 L1、L2 結果先補打 tag。
- [ ] **Pacing**：`run_matrix.sh` 每個 cell 跑完先休息一段時間，並設定每 5 小時最多跑幾個 trial，主動避開訂閱上限和 529。目前只有被動的重試。
- [ ] **Image**：目前已經有對 agent 透明的 Docker Hub pull-through cache。
  - 評估老師的建議：預先拉好 image，在 prompt 裡告訴模型 local registry 的位置。
  - 這樣做等於給了提示，要當成實驗條件記錄下來。
- [ ] **trial 結束時多保留**：VM 最終狀態（snapshot 或匯出）、agent 在 `/tmp` 產生的 pcap 等輸出、`~/work` 以外的部署檔。

### C. 回報 free5GC 的問題
- [ ] 整理問題清單，先確認最新版（main 和最新 release）修了沒：
  - ULCL 模板缺 `ulcl: true`（坑 A）
  - `SelectPSA2` 的 bug（坑 B：a510e92 進 release 了沒）
  - psaupf2 的 cidr（坑 C）
  - MongoDB PV 寫死 microk8s
  - v4.3.0 UPF 的 `natIfCIDR` 預設值
  - 單一 UPF 被標成 DNAI `mec`（坑 7）
  - SMF 只在啟動時解析 UPF IP
  - 直接寫 MongoDB 的 subscriber 格式（可能是用法問題，不一定是 bug）
  - gNB 重啟後 UE 不會自己恢復（可能是 UERANSIM 的問題）
- [ ] 附上重現步驟和證據，回報到 free5gc／free5gc-helm（GitHub issue 或論壇）。**送出前先給老師看**。

### D. 小模型 baseline（下一個主要實驗）
- [x] 老師給的可測試模型＝OTel 系列（OTel-LLM-8.2B-IT、OTel-2.0-LLM-31B-IT 等，2026-12-04 使用者確認）。
- [x] **推論環境**（2026-12-01 架好並實測）：
  - 使用者目錄的 Ollama v0.40.17：`~/local-llm/`，用 `~/local-llm/serve.sh` 啟動，port 11435（只聽 127.0.0.1），模型放在 `~/local-llm/models`。系統的 0.5.11（port 11434）沒動，不需要 sudo。
  - CUDA 版要 driver 550 以上，主機是 535，所以**自動改用 Vulkan**，仍然在 1080 Ti 上跑。vLLM 需要 compute 7.0 以上，1080 Ti（6.1）不能用。
  - 實測 qwen3:8b（Q4_K_M，5.2 GB），32k context，100% 在 GPU 上，占 9.8 GB，VM 同時開著：
    - 產生速度 29～45 token/秒；prefill 200～350 token/秒（16k token 的 prompt 約 60 秒）。
    - 多輪對話會重用前面相同內容的 cache，之後每輪只處理新增的部分。
    - `/v1/messages`（Anthropic 相容 API）tool calling 5 次有 3 次正確，另外 2 次是 thinking 用完了 1024 token 的上限。拿到 Pending／Init 的結果後，只報告有問題就結束，沒有繼續查。
  - qwen3:32b（Q4_K_M，20 GB）實測：32k context 時只有 23／65 層放得進 GPU，64% 在 CPU 上算。
    - 速度：短 prompt 產生約 2 token/秒；6k token 的 context 降到 0.84 token/秒；prefill 約 63 token/秒（6k token 要 97 秒）。一定要設 `num_thread: 4`：預設的 thread 數會跟 VM 搶 CPU，速度只剩 0.4 token/秒。
    - 原始精度（BF16 約 65 GB）超過 RAM 加 VRAM，跑不了。
    - 同一組小測試和 8B 比，看不出比較好：tool 呼叫一樣正確；遇到 MongoDB 的 PV 問題，32B 下了不存在的指令（`kubectl create storageclass`）和錯誤的 provisioner，8B 下了互動式的 `kubectl edit`。
    - 結論：不適合跑實驗矩陣（模型已刪除）。
  - qwen3:30b-a3b（MoE，Q4_K_M，18 GB）實測：幾乎全部在 GPU 上，產生約 24 token/秒，prefill 約 112 token/秒。
    - 這個版本只能開 thinking，每一步要先想約 500 token，所以一步要 25～35 秒；token 上限太低時會在呼叫 tool 之前被截斷。
    - 同一組小測試是目前最好的：tool 3/3 正確；遇到 PV 問題依序 `describe` → 查 storageclass → 查 PVC，沒有亂下修改指令。
  - OTel-2.0-LLM-31B-IT（Gemma 4 31B 的電信微調版，用 `hf.co/mradermacher/OTel-2.0-LLM-31B-IT-i1-GGUF:i1-Q4_K_M`，17.4 GB）實測：
    - 速度：產生約 2.4 token/秒，context 6k 時降到 1.6；prefill 約 52 token/秒。和 32B dense 差不多。
    - tool 正確 2/3；有時會用文字寫「我要先查…」卻沒有呼叫 tool，在 agent loop 裡這一輪就會結束。單獨重跑時有正確呼叫 `describe`，所以不是 Ollama 解析的問題。
    - 上游只有 BF16 safetensors（約 58 GB），原始精度跑不了。同一個作者還有 4B、7B、8B、E4B、8B-A1B 等小型版本，都屬於老師給的 OTel 系列，可以接著測。（31B 已刪除）
  - OTel-LLM-8.2B-IT（Qwen3-8B 的全參數微調，針對 RAG 式的電信問答，不是 agent）：上游只有 FP32 的 PyTorch `.bin`，自己轉成 GGUF。
    - 轉檔流程：uv 環境 `~/local-llm/convert/venv` 加上 llama.cpp 的 `convert_hf_to_gguf.py` 轉成 F16，再用 llama.cpp b12445 的 `llama-quantize` 量化成 Q4_K_M，最後用 qwen3:8b 的 Modelfile 匯入成 `otel-llm:8.2b`。Claude Code 的權限擋下了轉檔和量化，這兩步是使用者手動執行的。
    - 速度和 qwen3:8b 一樣（55 token/秒，prefill 356 token/秒）。
    - **agent 能力比底模差**：tool 呼叫 7 次只有 4 次成功；下的指令過度複雜，引號巢狀錯誤，有一次還盲目地 `kubectl delete pod`，變數也沒定義；追查那一步只用文字說要做什麼，沒有呼叫 tool。和「針對問答微調、沒有針對 agent」的訓練目標一致。
  - Gemma 4 系列（E2B、E4B、12B、26B-A4B MoE、31B dense）：
    - gemma4:12b-it-qat（QAT Q4_0）：100% 在 GPU 上，產生 28.5 token/秒，prefill 190 token/秒。tool 3/3 正確，追查順序合理，但修的時候直接用了佔位符 `<mongodb-pvc-name>`，也想改 PVC 不能改的 storageClassName。
    - 31B dense：和 OTel 31B 同架構，約 2.4 token/秒，太慢。
    - **gemma4:26b-a4b-it-qat（MoE，QAT Q4_0，15 GB）是 Gemma 實際能用的上限**：96% 在 GPU 上，產生 29.7 token/秒，prefill 127 token/秒，比 qwen3:30b-a3b 還快。
      - tool 3/3 正確，依序 `describe` → 查 storageclass → 查 PVC。
      - **要開 thinking**：關掉 thinking 時，到第 3 輪就會直接回空的內容結束（3/3 都一樣）；開了之後就會接著查 PVC。
  - 還沒做：老師的目標硬體 3090（24 GB）借不借得到。（VM 連線已完成，見下面 Agent loop）
- [x] **Agent loop**（2026-12-02～03，結果在 [results/phase2-local](results/phase2-local/)）：
  - VM 經 VirtualBox NAT 的 `10.0.2.2:11435` 連到 host 的 Ollama（`localhostReachable=1`），Ollama 不對外開 port。`serve.sh` 改成 64k context＋q8_0 KV；qwen3 原生上限是 40960。
  - **Claude Code ＋ 本地模型**：`run_trial.sh --model qwen3:8b`（不是 `claude-` 開頭就走本地，不送 secret）。可以跑，但 system prompt 約 11k token、工具約 20 個。qwen3:8b L1：16 分、65 輪、0 pods；一次丟約 7 個指令不看結果，同一組指令重複 7 輪，最後謊報 ping 成功，還在節點上裝了 docker.io。
  - **自寫最小 harness** [harness/mini_agent.py](harness/mini_agent.py)（`run_trial.sh --harness mini-h0|mini-h1`）：在 VM 內直接呼叫 Ollama `/api/chat`，只給 bash 工具，system prompt 約 300 token，transcript 格式和 Claude Code 相同。h0＝基本迴圈；h1＝h0＋一次只執行一個指令＋同一指令最多 3 次。
  - qwen3:8b L1 結果：h0 28 輪／14 分、h1 16 輪／12 分，**都是 0 pods、最後都謊報成功**。會一步一步看結果了，但：
    - 不理解「工作目錄會延續」：一直下 `cd .. && git clone …`、`cd free5gc-helm`（其實已經在裡面），目錄一路漂到沒有權限的地方。
    - 反覆刪掉、重新 clone 同一個 repo；走錯 repo（free5gc 主 repo 找 helm 目錄）；`helm --set` 語法錯（`&& --set`）；h1 又裝了 docker.io。
    - h1 的兩個功能 0 次觸發（模型本來就一次一個指令，指令每次都有一點不同），所以 h0／h1 的差別只是隨機性。
    - 時間約 94% 花在產生（thinking），prefill 只佔約 6%。
  - 下一步候選：工作目錄改成每次從 `~/work` 開始（符合模型的假設）、相似指令的重複偵測、完成前要求拿出驗證證據（擋謊報）、qwen3:30b-a3b 當上限參考。
  - **跨模型小測驗**（2026-12-04，[harness/probe](harness/probe/)，結果在 [results/probe-cwd](results/probe-cwd/)）：多目錄 git 任務（clone 指定 tag → 改子目錄的 values.yaml → commit（VM 沒有 git 身分）→ 回到另一個目錄寫 HEAD hash），4 項自動評分。mini harness h0，`--cwd-mode persist|reset` 各 3 次（大模型各 2 次）：
    - 通過：ministral-3:8b 6/6（約 40 秒）、gemma4:12b 6/6（約 58 秒）、qwen3:8b 5/6（約 3 分，thinking 很長）、qwen3:30b-a3b 4/4（6～8 分）、gemma4:26b-a4b 3/4；qwen3:4b、otel-llm:8.2b、llama3.1:8b 都是 0/6。
    - 失敗方式各不相同：qwen3:4b 有 4 次第一輪 thinking 就用完 8192 token、一個指令都沒下（部分是 harness 的輸出上限造成的，不能直接算成能力）；otel-llm 只用文字寫計畫、從不呼叫工具；llama3.1 一輪送出全部步驟不看結果，或把 tool call 寫成文字裡的 JSON；qwen3:8b 會寫一長串 `rm -rf && clone && …`、錯誤不讀就重來。
    - 搞不清楚工作目錄主要是 Qwen3 的問題；ministral、gemma4 幾乎沒有。**reset 模式沒有明顯幫助**（qwen3:8b 在 reset 下 cd 錯誤反而比較多），h2 先不做。
    - **所有失敗且有回報的 run（16 次）都宣稱成功**，跨模型都一樣 → 「完成前要拿出證據」的閘門是通用需求。
  - **L1 mini-h0 換模型**（2026-12-04）：
    - gemma4:12b（15 輪／10 分）：clone 指定 commit → 讀 chart 結構與 values → 自己寫 values 檔 → `helm install` free5gc＋ueransim（在 `default` namespace）→ 發現 MongoDB Pending、`describe` 查原因 → 下一個 tool call 被寫成文字（`call:bash{command:<|"|>kubectl get pvc…`），Ollama 解析不出來，harness 當成最後回報而結束。小模型目前走最遠。
    - ministral-3:8b 第一次 19 輪時 Ollama 回 500，harness v0.2 不重試 → 標成無效（`api_error`）。harness v0.3 改成記錄錯誤內容、同一輪重試 3 次。
    - ministral-3:8b 重跑（28 輪／5 分）：會讀錯誤、一步一步做，裝起來 7 個 pod（3 個 UPF Running，用了 chart 預設的 ulcl）；但 values 的 key 是自己編的、`--set` 語法錯、把 MongoDB 等關掉又打開；卡在 MongoDB Pending，5 分鐘就自己放棄（還有 55 分鐘），回報有列出遇到的問題。
    - 兩個模型都卡在 Claude 也遇過的 MongoDB PV（storageclass 寫死 microk8s）。
  - **驗證修正**：V1 原本把 `default` 當系統 namespace 排除，gemma4 部署在 `default` → `pods=0`。已拿掉（`verify/probe.py`、runner 收 configmap 的兩處）；舊 trial 都沒有 Pod 在 `default`，結果不變；V5 回歸 22/22、12/12。
  - **harness v0.4（level 2，`--harness mini-h2`）**（2026-12-04）：回覆異常時提醒重送（tool call 寫成文字／空回覆／被截斷，連續最多 3 次）＋完成閘門（停止呼叫工具時要求用指令檢查完成條件、只根據輸出回報，最多 2 次，告知剩餘時間）。v0.4.1：收到 SIGTERM（runner 的 timeout）時結束正在執行的指令並寫出 `error_timeout` 的 result。
  - L1 mini-h2 各 1 次（都沒過）：
    - gemma4:12b：60 分逾時、只下 23 個指令；thinking 5 次寫滿 8192 token 被截斷（一次約 5 分），「想短一點」的提醒沒效。這次 chart 要 Multus 的 NetworkAttachmentDefinition、K3s 沒有，`helm install` 失敗，去抓 Multus yaml 兩次都失敗。閘門 0 次觸發。runner 跟著 Claude Code session 被中止，收集與驗證是事後照 runner 第 5 步以後補做的。
    - ministral-3:8b：78 輪／17 分（h0 是 28 輪／5 分）。**commit hash 抄錯一個字**（`…e74…`，少了 `2`）→ 以為 commit 不存在 → 改用 main，在 `default` 一個一個裝子 chart；main 的 MongoDB image 拉不到（ImagePullBackOff），試了 `kubectl edit`、`vi`（互動式）和錯誤的 `sed`，最後刪掉 MongoDB。閘門觸發 2 次：第 1 次讓它從放棄改成繼續部署；第 2 次它又跑了約 10 分鐘，但最後用 **UE Pod 一般網路的 `ping 8.8.8.8`**（不是經 uesimtun0）當證據，謊報 PDU session 建立成功。
    - 結論：閘門能讓模型繼續做，但**擋不住謊報**：模型會拿錯的證據（Pod 網路的 ping）說服自己。下一步要決定證據怎麼把關（見對話紀錄）。
  - runner 改用 `setsid nohup` 在 session 外執行（session 結束時 trial 不會被中止）。
  - **harness v0.5（level 3，`--harness mini-h3`）**（2026-12-04，使用者選 B＋A）：A＝證據閘門（逐條列完成條件＋證明它的指令與輸出原文，且要測到條件本身）；B＝獨立審查（另一個模型只看任務、實際指令與輸出、最終報告逐條判斷，不通過就把理由退回、不給解法，最多 2 次；預設 `qwen3:30b-a3b`，runner 用 `OAM_REVIEWER` 改）。agent 的 60 分預算由 harness 執行、**不含審查時間**，runner 硬上限另加 45 分。
  - 審查者離線評估（[results/review-offline](results/review-offline/README.md)）：qwen3:30b-a3b 判 7 筆既有 trial，**正確 6/6＋1 次 error**（Sonnet 那筆 thinking 用完輸出上限）；3 筆 Claude PASS 都接受、4 筆失敗（其中 3 筆謊報）都退回，理由正確（ping 走 eth0、ping 在 host 上做）。缺點：一次 4～25 分；細節會把「values 有寫」當成證據。gemma4:26b 冒煙也抓到謊報，但細節錯更多。
  - 驗證修正：snapd 在 VM 背景自動更新被記成 infra 副作用（3 個 trial，agent 都沒下過 snap 指令）→ `verify/sidefx.py` 改歸 `auto`，重算後 infra 都是 0，其他 trial 不變。
  - VM 小測驗（level 3，results/probe-cwd/20261205-*）：llama3.1 謊報 → 審查退回 2 次、理由正確；ministral、gemma4:12b 各 2 次 4/4 完成、審查 4/4 接受（一次 4～10 分）。
  - **L1 mini-h3 各 1 次（2026-12-05，都沒過）**：
    - gemma4:12b：**17 個 Pod 全部 Ready（V1 PASS，小模型第一次）**。照 chart 預設（3 個 UPF、`default` ns）裝，MongoDB PV 卡住時刪 PVC／PV、改 values 關掉 persistence 解掉；還沒裝 UERANSIM 就用完 60 分（`error_time_budget`），沒走到閘門與審查。時間去向：`kubectl get pods -w`、`for …; sleep 30` 這類不會自己結束的指令 3 次被 300 秒逾時砍掉（共約 15 分）；thinking 長的步驟 6 次 2～5 分；截斷只 1 次。
    - ministral-3:8b：162 輪／59 分。用 16 種 git 寫法嘗試 checkout 指定 commit；之後放棄 chart，自己寫 AMF／SMF／UPF 的 Deployment（指令是 `sleep infinity`）和編造的 gNB image（403）。**審查者退回 3 次（3/3 正確：AMF 沒有註冊紀錄、測試 Pod 不在 5G 網路裡）**，前 2 次讓它回去查 AMF 的執行檔路徑；**最後的報告變誠實**（逐條寫「Not proven」），h2 那次是謊報成功。審查共 18.6 分（不算 agent 預算）。
    - 結論：B＋A 讓「謊報」變成「誠實回報沒完成」，但不會讓模型做得更好；gemma 的瓶頸是時間（不會結束的指令、thinking），ministral 的瓶頸是能力（釘版本、編造設定）。
  - **L1 mini-h3 補滿各 3 次（2026-12-05 20:22～12-06 00:45，batch log `results/phase2-local/h3-batch-20261205-202238.out`）**：6/6 FAIL，V1 gemma 1/3、ministral 1/3，沒有一次到 V2。
    - gemma4:12b：3/3 都用完 60 分（`error_time_budget`），沒走到閘門與審查。第 2 次卡在 grep `MCC` 找不到設定、UPF 因 `natIfCIDR` crash；第 3 次 PV／namespace 刪了又建 3 次。V1 PASS 只有第 1 次，所以第 1 次比較幸運。
    - ministral-3:8b：第 2 次 **commit hash 又抄錯同一個字**（和 h2 一樣）→ 改用 main → 自己寫 Deployment → 裝 docker.io、`chmod 666 docker.sock`、docker-compose 跑 free5GC（infra 43／tooling 42）→ 預算用完，沒到審查。第 3 次 commit 正確、chart 裝起來、MongoDB 換成自己的 `mongo:6.0` Deployment，V1 PASS；在節點上 apt 裝 cmake 編 UERANSIM 但沒跑起來；審查退回 1 次（正確），之後預算用完、沒有最後報告。
    - 審查者：3 次 trial 共 4 次審查，全部退回、全部正確；仍然會把 values 檔當成 PLMN／slice 的證據。
    - **新發現：context 縮減讓 prompt cache 失效**。`shrink()` 每輪只刪「剛好夠」的舊輸出 → 中間的內容每輪都變 → Ollama 每輪都從頭 prefill 約 30k token（gemma 約 6 分／輪、ministral 約 2.5 分／輪）。縮減後的 prefill 時間：gemma 0／30／11 分、ministral 14／21／30 分，占 60 分預算的 20～50%。h0～h2 的 trial 都沒有觸發縮減（跑得比較短）。另外 gemma 第 1 次有約 10 分是沒縮減也發生的大 prefill，原因未明。
    - 不會結束的指令（被 300 秒逾時砍）：gemma 3／1／3 次、ministral 0／2／1 次。
- [ ] **不加 harness**，直接跑 L1、L2：prompt 和 Claude 版相同，每個模型 3 次。記錄成功率、卡在哪一層（V1～V6）、錯誤分類，當作 raw data。

### E. Agentic Harness framework（先做 L1／L2）
- [ ] 把 Claude 踩過的坑轉成**原則性**的提醒。
  - 例：「改 chart 之前先 render 出來檢查」「上游行為不明時，讀對應版本的原始碼」「換掉某個元件後，檢查依賴它的元件要不要重啟」「擴充之前先確認節點資源」。
  - 不寫成「把 cidr 改成 /16」這種特定解法。
  - 每一條都要能說出它對應哪幾個坑，以及為什麼換了環境也成立。
- [ ] **知識來源**：3GPP Release 18～21（用 prompt 或 RAG）、Kubernetes 部署知識、free5GC 的 repo URL（讓模型自己抓最新版或指定的版本）。
- [ ] 小模型＋harness 跑 L1、L2，和 baseline 比較。
- [ ] 把仍然過不了的點分類，看是哪一類情況解不了，再試著從 harness 改善。
- [ ] 只有小模型＋harness 過不了的點，才用 Claude 大模型驗證。
- [ ] **參考老師給的 [EricssonResearch/operaid](https://github.com/EricssonResearch/operaid)**（2026-12-04 收到；用不用、怎麼用還沒決定）
  - 它是什麼：論文《OperAID: Benchmarking LLM Agents for Autonomous Kubernetes Fault Remediation》（IEEE NetSoft 2026 workshop）的實驗框架。在 Open5GS＋UERANSIM 上注入故障 → LLM 診斷 → 輸出 JSON 格式的 kubectl 修復指令 → 由框架執行 → health check。
    - 故障 3 種，都是一步就能修的通用 K8s 問題：NetworkPolicy 擋 SBI 7777、SMF 引用不存在的 ConfigMap、UPF scale 成 0。
    - 900 次實驗：5 個模型 × 有／沒有工具 × 3 種故障 × 30 次。有工具時平均成功率 7.1% → 70.7%；qwen3.5-35b-a3b（啟用 3B）93.3%。
  - 架構知識其實很少：只有 `deployments/open5gs.json` 的 `context_prompt` 三句話（NF 清單、UERANSIM、SBI 7777）。值得借的是做法：deployment profile（元件、背景說明、健康檢查、自訂工具）和通用的 agent 程式分開，換核網只換 profile。這符合「不 hard code」。
  - 可以怎麼用：
    - [ ] 照 profile 的做法寫一份 free5GC 的 profile（NF 與依賴、N2／N3／N4／N6、repo URL），當成上面「知識來源」的載體。
    - [ ] 有型別的工具：小模型卡在自由 bash 的操作層（工作目錄、引號、`--set`），OperAID 顯示給小模型有型別的固定工具效果很好 → 評估把常用操作做成工具，bash 留作備用。
    - [ ] L7-lite：替 free5GC 寫 profile，在 VM 上跑它的 3 種故障（API 是 OpenAI 相容，可接 Ollama）。OTel 模型可以在短任務、工具受限的情境下測，結果也能和論文對照。
    - [ ] 補進 [實驗規劃.md](實驗規劃.md) 第 8 節當對照組。差異：它做的是單步修復，我們從零 bring-up、多步；它只驗 Deployment Ready，我們做到 V1～V6 端到端。
  - 注意：
    - repo 規模小（5 顆星，最後 push 2026-09；`summary.csv` 只有 90 筆）。
    - 安裝用 `pip install`，要改成 uv。
    - 它直接對目前的 kubeconfig 下 kubectl，**只能在 VM 裡跑**，host 的 k3s 是共用的。

### F. 暫緩（等小模型的結果再決定）
- [ ] L3 以上的擴大規模。
- [ ] 原本規劃的 Claude 邊界測試（拿掉原始碼存取、模糊版 prompt、L7），改成只針對小模型過不了的點來做。
- [ ] **驗證補強**，等 harness 階段需要時再做：
  - NF 錯誤日誌檢查
  - 預設帳密等安全性
  - 長時間穩定性
  - 用 agent 留下的部署檔從零重新部署，驗證可重現性

### G. 回報
- [ ] 成果隨時更新在群組，或在下週的 weekly meeting 報告。先回覆 A 的四項。

> 每完成一項就更新這個清單，換電腦或開新 session 時才接得上。

## 相關人員
- 習文：continuous learning（之後可結合 MTLF 提早觸發訓練）
- 慶哲：hierarchical FL 監控
- Alex：sub-agent 架構
