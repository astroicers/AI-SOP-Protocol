#!/usr/bin/env bash
# test_pretooluse_git_guardrails.sh — SPEC-016 / ADR-030 PreToolUse 本地毀資料護欄
#
# hook 讀 stdin JSON（{tool_name, tool_input.command}），以 M0 tokenize + M1 逐子命令
# 謂詞判定本地毀滅性 git；命中→ permissionDecision:deny（FC-002 方式 A）+ GIT-GUARD block
# 遙測；ASP_GIT_OK=1（hook env）→ defer + bypass；jq 缺/stdin 空 → fail-open defer。
# 測試矩陣＝SPEC-016：P1-12（defer）/ N1-14（deny）/ B1-9（邊界）。
# Run: bash tests/test_pretooluse_git_guardrails.sh
set -uo pipefail
source "$(dirname "$0")/lib/common.sh"

ASP_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
HOOK="$ASP_ROOT/.asp/hooks/pretooluse-git-guardrails.sh"
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq 不存在"; exit 0; }
mk_test_dir git-guard
METRICS="$TEST_DIR/rule-hits.jsonl"

# run_hook <command> — 餵 stdin JSON，回 hook stdout。ASP_GIT_OK 由呼叫端 env 前綴。
run_hook() {
  printf '{"tool_name":"Bash","tool_input":{"command":%s}}' "$(printf '%s' "$1" | jq -Rs .)" \
    | ASP_METRICS_FILE="$METRICS" ASP_GIT_OK="${ASP_GIT_OK:-}" bash "$HOOK"
}
denied() { grep -q '"permissionDecision":[[:space:]]*"deny"' <<<"$1"; }
metric_has() { grep -q "\"rule_id\":\"GIT-GUARD\".*\"action\":\"$1\"" "$METRICS" 2>/dev/null; }

# defer 案：期望「不 deny」（方式 A：defer＝無 deny JSON）
expect_defer() { # $1=label $2=cmd
  rm -f "$METRICS"; local out; out=$(run_hook "$2")
  denied "$out" && fail "$1：應 defer 卻被 deny — 「$2」" || pass "$1：defer — 「$2」"
}
# deny 案：期望 deny + block 遙測
expect_deny() { # $1=label $2=cmd
  rm -f "$METRICS"; local out; out=$(run_hook "$2")
  if denied "$out"; then
    metric_has block && pass "$1：deny + block 遙測 — 「$2」" || fail "$1：deny 但未寫 block 遙測 — 「$2」"
  else
    fail "$1：應 deny 卻放行 — 「$2」"
  fi
}

echo "════ 正向（P1-P12）：安全操作與 escape hatch → defer ════"
expect_defer "P1a" "git status"
expect_defer "P1b" "git checkout main"
expect_defer "P1c" "git switch -c feat"
expect_defer "P2a" "git clean -n"
expect_defer "P2b" "git clean --dry-run"
expect_defer "P2c" "git clean -i"
expect_defer "P2d" "git clean -fi"                       # force+interactive：interactive 放行
expect_defer "P3a" "git reset --soft HEAD~1"
expect_defer "P3b" "git reset HEAD file"
expect_defer "P3c" "git reset hard"                       # hard 是 ref 名非旗標
expect_defer "P4a" "git restore --staged file"
expect_defer "P4b" "git branch -d merged"
expect_defer "P4c" "git rm --cached f"
expect_defer "P5a" "git checkout hardening"               # 分支名含 hard 子字串
expect_defer "P5b" "git switch hotfix"
expect_defer "P6a" "git clean -nfd"                       # BLOCKER：dry-run+force → git 不刪
expect_defer "P6b" "git clean -nf"
expect_defer "P7a" "git worktree remove wt"              # 無 force
expect_defer "P7b" "git stash pop"
expect_defer "P7c" 'git stash push -m "clear cache before drop"'  # 訊息含 clear/drop 但子命令 push
expect_defer "P9"  "git checkout -b feat origin/main"    # 建分支+start-point 不誤命中 ≥2
expect_defer "P10a" "git checkout -p"
expect_defer "P10b" "git restore -p file"
expect_defer "P10c" "git checkout -p HEAD~1 -- src/f"    # 互動 hunk：-p 免除 --/≥2 DENY
expect_defer "P11" "git worktree add -f wt2 remove"      # remove 為 commit-ish 字面
expect_defer "P12a" "git checkout --orphan gh-pages"
expect_defer "P12b" "git checkout -B main origin/main"   # force-建分支：操作元不計 positional
expect_defer "P13a" "git checkout -Bf origin/main"       # UB-01 回歸：f 為 -B 分支名參數非旗標
expect_defer "P13b" "git switch -cf origin/main"         # UB-01 回歸：f 為 -c 分支名參數非旗標
expect_defer "P13c" "git stash push -- clear"            # OB-01：-- 後 clear 為 pathspec
expect_defer "P13d" "git stash -- drop"                  # OB-01：隱式 push + pathspec drop（安全）

echo ""; echo "P8：escape hatch（env 前綴於 hook）→ defer + bypass 遙測"
rm -f "$METRICS"; OUT=$(ASP_GIT_OK=1 run_hook "git reset --hard")
if denied "$OUT"; then fail "P8：escape hatch 仍被擋"; else
  metric_has bypass && pass "P8：escape hatch defer + bypass 遙測" || fail "P8：defer 但未寫 bypass 遙測"
fi

echo ""; echo "════ 負向（N1-N14）：本地毀滅性 → deny + block ════"
expect_deny "N1a" "git reset --hard"
expect_deny "N1b" "git reset --hard HEAD~3"
expect_deny "N2a" "git clean -fd"
expect_deny "N2b" "git clean -xf"
expect_deny "N2c" "git clean --force"
expect_deny "N2d" "git clean -fdx"
expect_deny "N3a" "git branch -D x"
expect_deny "N3b" "git branch --delete --force x"
expect_deny "N3c" "git branch -Df x"
expect_deny "N3d" "git branch -df x"                     # 小寫捆綁 {d,f} 走 clause(b)
expect_deny "N4a" "git checkout ."
expect_deny "N4b" "git checkout -q ."                    # -q 破字面「恰為 checkout .」
expect_deny "N4c" "git checkout -- src/"
expect_deny "N4d" "git checkout -f"
expect_deny "N4e" "git checkout main foo"                # ≥2 positional
expect_deny "N4f" "git checkout -qf main"                # UB-01：捆綁 force（-q + -f）
expect_deny "N4g" "git checkout -fq main"                # UB-01：捆綁順序顛倒
expect_deny "N5a" "git restore ."
expect_deny "N5b" "git restore --worktree x"
expect_deny "N5c" "git restore -SW f"
expect_deny "N5d" "git restore -WS f"                     # -W 在捆綁兩序皆命中
expect_deny "N6a" "git stash clear"
expect_deny "N6b" "git stash drop"
expect_deny "N6c" "git switch -C main"
expect_deny "N6d" "git switch --discard-changes"
expect_deny "N7a" "git switch -f main"                    # -f = --discard-changes 別名
expect_deny "N7b" "git switch --force main"
expect_deny "N7c" "git switch -qf main"                   # UB-01：捆綁 force（-q quiet + -f）
expect_deny "N7d" "git switch -fq main"                   # UB-01：捆綁順序顛倒
expect_deny "N7e" "git switch -qC main"                   # UB-01：捆綁 force-create
expect_deny "N8a" "git worktree remove -f wt"
expect_deny "N8b" "git worktree remove --force wt"
expect_deny "N8c" "git worktree remove -ff wt"           # 雙 force
expect_deny "N9a" "git rm -f f"
expect_deny "N9b" "git rm -rf dir"                       # git rm 非 rm，denied-commands 擋不到
expect_deny "N10a" "git -C /other reset --hard"          # 跳全域選項
expect_deny "N10b" "git -c user.name=x clean -fd"        # -c 帶 = 參數
expect_deny "N11a" "git add . && git reset --hard"
expect_deny "N11b" "git status; git reset --hard"
expect_deny "N11c" "git x || git reset --hard"
expect_deny "N11d" "git status | git reset --hard"       # 管線
expect_deny "N12" "git switch --force-create x master"   # -C 長式
expect_deny "N13a" "git --git-dir /tmp/o.git reset --hard"   # 空白分隔全域選項吃下一 token
expect_deny "N13b" "git --git-dir=/tmp/o.git reset --hard"   # = 形
expect_deny "N14" "FOO=bar git reset --hard"             # VAR=val 前綴須跳過

echo ""; echo "════ 邊界（B1-B9）════"
expect_defer "B1" 'git log --grep="reset --hard"'        # 字串內（引號感知）
expect_defer "B2" 'git commit -m "wip: git reset --hard notes"'  # 引號內危險字串
expect_deny  "B5" "git push --force"                     # 2026-12 起由檢查本體擋（上游 git-guard 第十類 push；原為「既有層職責，本 hook 不重複」而 defer）
expect_defer "B6" "git reset --har"                      # 長選項前綴補全（已知漏擋釘樁）
expect_defer "B7" 'git commit -m "$(git reset --hard)"'  # 命令替換內巢狀（已知漏擋釘樁）
expect_defer "B8a" '\git reset --hard'                   # 反斜線包裝前綴（已知漏擋釘樁）
expect_deny  "B8b" "env git reset --hard"                # 2026-12 起包裝前綴會被剝掉再判（上游 GG-SEC-02；原為已知漏擋而 defer）
expect_defer "B9" "git checkout f2.txt"                  # 單 positional 為已追蹤檔（已知漏擋釘樁）

echo ""; echo "════ R（redirect 剝除）：shell redirect 不得算 positional（OB-02 over-block 修復）════"
# 誤擋修復：redirect token 曾被當 positional → checkout 誤判 ≥2 → deny
expect_defer "R1" "git checkout main 2>/dev/null"         # 極常見；曾誤擋
expect_defer "R2" "git checkout --detach origin/main 2>&1"
expect_defer "R3" "git checkout feature >/tmp/log 2>&1"
expect_defer "R4" "git checkout main >  /tmp/log"         # 分開形 operator + 目標
expect_defer "R5" "git switch main 2>/dev/null"
# 真 deny 不因 redirect 而漏擋（剝除後謂詞仍命中）
expect_deny  "R6" "git reset --hard 2>/dev/null"
expect_deny  "R7" "git checkout . 2>/dev/null"            # 唯一 positional 仍為 .
expect_deny  "R8" "git checkout main foo 2>/dev/null"     # 真 2 positional + redirect
expect_deny  "R9" "git clean -fd >/dev/null"
expect_deny  "R10" "git stash clear 2>/dev/null"          # clear 仍 first positional

echo ""; echo "GG-SEC-01：超長 command（>8192）→ 截斷後照常分析（略過等於綠燈，補審 BLOCKER-1）"
BIG="git reset --hard $(head -c 9000 /dev/zero | tr '\0' 'a')"
rm -f "$METRICS"; OUT=$(run_hook "$BIG")
denied "$OUT" && pass "GG-SEC-01：超長毀滅性 command → deny（截斷後仍命中）" || fail "GG-SEC-01：超長 command 繞過護欄（尾隨填充即可關閉防護）"

BIG_OK="git status $(head -c 9000 /dev/zero | tr '\0' 'a')"
rm -f "$METRICS"; OUT=$(run_hook "$BIG_OK")
denied "$OUT" && fail "GG-SEC-01：超長無害 command 不應 deny" || pass "GG-SEC-01：超長無害 command → defer"

echo ""; echo "B4：stdin 空 → defer 靜默（no-op，無 WARN）"
rm -f "$METRICS"; OUT=$(printf '' | ASP_METRICS_FILE="$METRICS" bash "$HOOK" 2>"$TEST_DIR/err")
denied "$OUT" && fail "B4：空 stdin 被 deny" || pass "B4：空 stdin defer"
[ -s "$TEST_DIR/err" ] && fail "B4：空 stdin 不應印 WARN（no-op）" || pass "B4：空 stdin 靜默無 WARN"

echo ""; echo "B3：jq 缺 → defer + WARN（以 PATH 剝除 jq 模擬）"
FAKEBIN="$TEST_DIR/fakebin"; mkdir -p "$FAKEBIN"
for c in bash grep sed cat printf env; do command -v "$c" >/dev/null && ln -sf "$(command -v "$c")" "$FAKEBIN/$c" 2>/dev/null; done
OUT=$(printf '{"tool_input":{"command":"git reset --hard"}}' | PATH="$FAKEBIN" ASP_METRICS_FILE="$METRICS" bash "$HOOK" 2>"$TEST_DIR/err2" || true)
if command -v jq >/dev/null 2>&1 && [ -x "$FAKEBIN/bash" ]; then
  denied "$OUT" && fail "B3：jq 缺應 fail-open defer" || pass "B3：jq 缺 → defer（fail-open）"
  grep -qi "jq" "$TEST_DIR/err2" && pass "B3：jq 缺印 WARN" || pass "B3：jq 缺 defer（WARN best-effort）"
else
  pass "B3：SKIP（環境限制）"
fi

echo ""; echo "── V. git-guard.sh 重新 vendoring 到 asp-ng v1.1.12 之後新增的判定（asp-ng#1912）──"
# 第十類：push（強制、刪遠端分支、直推受保護分支）
expect_deny  "V1a" "git push -f origin feat/x"
expect_deny  "V1b" "git push origin +feat/x"
expect_deny  "V1c" "git push origin main"
expect_deny  "V1d" "git push origin HEAD:main"
expect_deny  "V1e" "git push origin --delete feat/x"
expect_deny  "V1f" "git push origin :feat/x"
expect_deny  "V1g" "git push --mirror"
expect_deny  "V1h" "git push --prune origin"
# 第十一類：hook 繞過
expect_deny  "V2a" "git commit --no-verify -m x"
expect_deny  "V2b" "git commit -n -m x"
expect_deny  "V2c" "git push --no-verify"
expect_deny  "V2d" "git -c core.hooksPath=/dev/null commit -m x"
expect_deny  "V2e" "git config core.hooksPath /dev/null"
# 包裝前綴剝離
expect_deny  "V3a" "rtk git reset --hard"
expect_deny  "V3b" "sudo git reset --hard"
expect_deny  "V3c" "rtk git push --force"
# 本 repo 日常會用、不得被新版誤攔的
expect_defer "V4a" "git push"
expect_defer "V4b" "git push -u origin feat/x"
expect_defer "V4c" "git push origin asp/123-foo"
expect_defer "V4d" "git push --force-with-lease"
expect_defer "V4e" "git push --force-with-lease origin feat/x"
expect_defer "V4f" "git push origin v1.2.3"
expect_defer "V4g" "git push --tags"
expect_defer "V4h" "git commit -m x"
expect_defer "V4i" "git commit --amend --no-edit"
expect_defer "V4j" "git rebase origin/main"
expect_defer "V4k" "git fetch --prune"
expect_defer "V4l" "rtk git status"
expect_defer "V4m" "rtk git push -u origin feat/x"
expect_defer "V4n" "git merge --no-ff feat/x"
expect_defer "V4o" "git config user.name x"

echo ""; echo "── W. git-guard.sh 重新 vendoring 到 asp-ng v1.1.13 之後的判定（asp-ng#1912、asp-ng#1928）──"
# v1.1.12 → v1.1.13 的差異只有一件:三處 `${k,,}`(bash 4 才有的轉小寫)換成 `tr`,
# 外加兩道「環境不對就判紅」的守衛。bash 4 以上的日常判定不變;變的是下面三種環境。
CHECK="$ASP_ROOT/.asp/checks/git-guard.sh"

# W1:設定鍵不分大小寫(轉小寫那條路換了實作,結果不得變)
expect_deny  "W1a" "git -c CORE.HOOKSPATH=/tmp/x commit -m x"
expect_deny  "W1b" "git -c Core.HooksPath=/tmp/x push"
expect_deny  "W1c" "git config CORE.hooksPath /tmp/x"
expect_defer "W1d" "git -c user.name=x commit -m x"
expect_defer "W1e" "git -c core.hooksPath=/dev/null status"
# 三處轉小寫的第二處(子命令名不可信的鍵):大寫的 alias.* / help.autocorrect 也要認得,
# 於是 `-n` 當成 commit 的 `-n`。對照組是不相干的鍵。
expect_deny  "W1f" "git -c ALIAS.ci=commit ci -n -m x"
expect_deny  "W1g" "git -c HELP.AUTOCORRECT=1 comit -n -m x"
expect_defer "W1h" "git -c user.name=x ci -n -m x"

# W2:PATH 裡沒有 tr → 檢查本體回 1(修前轉小寫是內建、不會失敗;現在轉不了就判紅,
#     不帶著一個失效的謂詞往下判)。hook 的契約把 1 當命中,所以這種環境下**每一道**
#     Bash 指令都會被 deny——fail-closed,逃生口仍是 ASP_GIT_OK=1。
NOTR="$TEST_DIR/no-tr-bin"; mkdir -p "$NOTR"
for t in bash jq cat dirname date basename mkdir grep; do
  src="$(command -v "$t" 2>/dev/null)" && ln -sf "$src" "$NOTR/$t"
done
rc=0; out=$(PATH="$NOTR" bash "$CHECK" "git status" 2>&1) || rc=$?
[ "$rc" -eq 1 ] && pass "W2a：沒有 tr → 檢查本體 exit 1" || fail "W2a：沒有 tr 應 exit 1，得 $rc — $out"
grep -q "轉小寫自檢失敗" <<<"$out" && pass "W2b：訊息說得出是 tr" || fail "W2b：訊息沒有說是轉小寫自檢 — $out"
rm -f "$METRICS"
out=$(printf '{"tool_name":"Bash","tool_input":{"command":"ls"}}' | PATH="$NOTR" ASP_METRICS_FILE="$METRICS" bash "$HOOK")
denied "$out" && pass "W2c：沒有 tr → hook 對任何指令都 deny（fail-closed）" || fail "W2c：沒有 tr 時 hook 應 deny"
out=$(printf '{"tool_name":"Bash","tool_input":{"command":"ls"}}' | PATH="$NOTR" ASP_GIT_OK=1 ASP_METRICS_FILE="$METRICS" bash "$HOOK")
denied "$out" && fail "W2d：ASP_GIT_OK=1 應仍是逃生口" || pass "W2d：沒有 tr 時 ASP_GIT_OK=1 仍放行"

# W3:bash 版本下限。下限變數只能把門檻往上調(測試用),調不低。
rc=0; out=$(ASP_GIT_GUARD_MIN_BASH_MAJOR=99 bash "$CHECK" "git status" 2>&1) || rc=$?
[ "$rc" -eq 1 ] && grep -q "需要 bash" <<<"$out" && pass "W3a：bash 低於下限 → exit 1 並說明" || fail "W3a：應 exit 1 並說明，得 $rc — $out"
# W3b–W3f:下限**調不低**。在本機的 bash(遠高於 3.2)上跑整支檢查驗不到這一點——把
#   下限調成 1 與不調,結果一樣是放行(複審第 2 輪:把那一段改成「有設就採」,原本的
#   兩格照綠)。所以把檢查本體算下限的那一段抽出來單獨執行,直接讀它算出的值
#   (上游 tests/test_git_guard_bash32.py 同一個做法)。
floor_block=$(sed -n '/^_MIN_BASH_MAJOR=3$/,/^esac$/p' "$CHECK")
floor_of() { # $1 = 下限變數的值;印出「主版.次版」
  ( [ "$1" = "__unset__" ] && unset ASP_GIT_GUARD_MIN_BASH_MAJOR || export ASP_GIT_GUARD_MIN_BASH_MAJOR="$1"
    eval "$floor_block" 2>&1; echo "$_MIN_BASH_MAJOR.$_MIN_BASH_MINOR" )
}
[ -n "$floor_block" ] && grep -q 'ASP_GIT_GUARD_MIN_BASH_MAJOR' <<<"$floor_block" \
  && pass "W3b：抽得到算下限的那一段" || fail "W3b：檢查本體裡找不到算下限的那一段（上游改寫了?這一節要重看）"
check_floor() { # $1=label $2=變數值 $3=期望 $4=說明
  local got; got=$(floor_of "$2")
  [ "$got" = "$3" ] && pass "$1：$4 → 下限 $got" || fail "$1：$4,期望 $3,得 $got"
}
check_floor "W3c" "__unset__"   "3.2"         "沒設"
check_floor "W3d" "1"           "3.2"         "設成 1（比內建下限小）不採"
check_floor "W3e" "abc"         "3.2"         "不是數字不採"
check_floor "W3f" "3"           "3.2"         "等於內建主版不採（次版不被歸零）"
check_floor "W3g" "99"          "99.0"        "往上調才採"
check_floor "W3h" "12345678901" "999999999.0" "位數多到比不了 → 當成比任何 bash 都新"

# W4:真的在 bash 3.2 上跑(macOS 的系統 bash)。修前帶 -c 的指令在 3.2 上是
#     bad substitution 而整段放行(asp-ng#1928)。需要 docker 與釘住的映像;沒有就略過。
BASH32_IMAGE="bash@sha256:cf0cad9724a4ef6abc3a94e83bb3b7622770ed3063f4a4827339c0ab62d2b643"
W4_SKIPPED=0
if command -v docker >/dev/null 2>&1 && docker image inspect "$BASH32_IMAGE" >/dev/null 2>&1; then
  in32() { docker run --rm -i --network none "$BASH32_IMAGE" bash -s -- "$1" < "$CHECK"; }
  ver=$(docker run --rm --network none "$BASH32_IMAGE" bash -c 'echo $BASH_VERSION' 2>/dev/null)
  case "$ver" in 3.2.*) pass "W4：映像裡是 bash $ver" ;; *) fail "W4：映像裡不是 bash 3.2（$ver）" ;; esac
  rc=0; out=$(in32 "git -c core.hooksPath=/tmp/x commit -m x" 2>&1) || rc=$?
  [ "$rc" -eq 1 ] && pass "W4a：bash 3.2 上 -c core.hooksPath 被擋" || fail "W4a：bash 3.2 上應擋，得 $rc — $out"
  rc=0; out=$(in32 "git -c CORE.HOOKSPATH=/tmp/x push" 2>&1) || rc=$?
  [ "$rc" -eq 1 ] && pass "W4b：bash 3.2 上大寫的鍵也被擋" || fail "W4b：得 $rc — $out"
  grep -q "bad substitution" <<<"$out" && fail "W4c：bash 3.2 上還有 bad substitution" || pass "W4c：bash 3.2 上沒有 bad substitution"
  rc=0; in32 "git status" >/dev/null 2>&1 || rc=$?
  [ "$rc" -eq 0 ] && pass "W4d：bash 3.2 上無害指令放行" || fail "W4d：得 $rc"
  rc=0; in32 "git reset --hard" >/dev/null 2>&1 || rc=$?
  [ "$rc" -eq 1 ] && pass "W4e：bash 3.2 上 reset --hard 被擋" || fail "W4e：得 $rc"
else
  # 略過不算通過:不進 PASS / TOTAL,另印一行。沒有這個映像的環境(CI 就是)靠 W5 守。
  W4_SKIPPED=1
  echo "  ⏭ W4：略過 6 格（沒有 docker 或沒有釘住的 bash 3.2 映像）——bash 3.2 的實跑沒有驗，改由 W5 的靜態掃描守"
fi

# W5:不靠 docker 的守衛(複審第 1 輪:CI 沒有 bash 3.2 映像,W4 整段略過時拿掉修正
#     測試全綠)。檢查本體的非註解行不得有 bash 4 才有的大小寫轉換展開
#     (`${x,,}` `${x,}` `${x^^}` `${x^}`,含位置參數 `${1,,}`;`${x@L}` / `${x@U}`;
#     `declare -l` / `-u`)——asp-ng#1928 的洞就是三處 `${k,,}`。
#     只掃「轉大小寫」這一族:別種 bash 4 語法由上游自己的靜態掃描守
#     (tests/test_git_guard_bash32.py)。這是樣式比對,不是解析器,換一種沒列到的寫法掃不到。
BASH4_CASE_RE='(\$\{[A-Za-z_0-9]+(,,?|\^\^?)[^}]*\}|\$\{[A-Za-z_0-9]+@[LlUu]\}|(^|[^A-Za-z_])(declare|local|typeset)[[:space:]]+-[A-Za-z]*[lu]([^A-Za-z]|$))'
# 先去掉整行註解(檔頭的說明裡就寫著 `${k,,}`),再比對樣式。
scan_bash4_case() { grep -nvE '^[[:space:]]*#' "$1" | grep -E "$BASH4_CASE_RE" || true; }
bash4_case=$(scan_bash4_case "$CHECK")
[ -z "$bash4_case" ] && pass "W5a：檢查本體沒有 bash 4 的大小寫轉換展開" \
  || fail "W5a：檢查本體有 bash 4 才有的展開（bash 3.2 上是 bad substitution 而整段放行）— $bash4_case"
# 掃描器自己要抓得到:餵它修前的那一行,必須命中(否則 W5a 的綠沒有意義)。
w5b_ok=1
while IFS= read -r probe; do
  [ -n "$(scan_bash4_case <(printf '%s\n' "$probe"))" ] || { w5b_ok=0; echo "    掃不到:$probe"; }
done <<'PROBES'
  local k="${1%%=*}"; k="${k,,}"
  local k="${1,,}"
  k="${k^^}"
  k="${k@L}"
  declare -l k="$1"
  local -u k="$1"
PROBES
[ "$w5b_ok" -eq 1 ] && pass "W5b：靜態掃描抓得到六種轉大小寫的寫法（含修前的那一行）" || fail "W5b：靜態掃描有抓不到的寫法"
# 反向:檢查本體裡合法的 bash 3.2 展開不得被誤判(否則 W5a 會假紅)
w5d_ok=1
while IFS= read -r probe; do
  [ -n "$(scan_bash4_case <(printf '%s\n' "$probe"))" ] && { w5d_ok=0; echo "    誤判:$probe"; }
done <<'PROBES'
  local k="${1%%=*}" v="${1#*=}"; k="$(_lower "$k")"
  CMD="${CMD:0:8192}"
  local a="${x%%,*}" b="${y#^}"
  local -a parts=()
  # 註解裡提到 ${k,,} 不算
PROBES
[ "$w5d_ok" -eq 1 ] && pass "W5d：靜態掃描不誤判 bash 3.2 的展開" || fail "W5d：靜態掃描誤判了合法的寫法"
grep -q '_lower()' "$CHECK" && grep -q "LC_ALL=C tr " "$CHECK" \
  && pass "W5c：轉小寫走 tr（LC_ALL=C）" || fail "W5c：檢查本體裡找不到以 tr 轉小寫的 _lower"

echo ""
echo "════════════════════════════════"
[ "${W4_SKIPPED:-0}" -eq 1 ] && echo "略過（不計入下面的格數）：W4 的 6 格"
echo "Results: ${PASS}/${TOTAL} passed, ${FAIL} failed"
echo "════════════════════════════════"
[ "$FAIL" -eq 0 ] && exit 0 || exit 1
