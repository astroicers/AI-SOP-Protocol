#!/usr/bin/env bash
# test_ship_gate_prefix.sh — commit 閘不得被指令前綴繞過(issue #127)
#
# 修前 pretooluse-ship-gate.sh 的觸發條件是一條 regex:`git` 必須在行首或 ;&| 之後。
# 於是 `X=1 git commit`、`env … git commit`、`sudo git commit`、`git -C d commit` 這類
# 「git 前面或 git 與 commit 之間多了東西」的形態一律不攔,commit 閘根本沒跑。
# 連帶:文件寫的逃生口 `ASP_SHIP_OK=1 git commit …` 是靠這個漏接放行的,不留 bypass 紀錄。
# Run: bash tests/test_ship_gate_prefix.sh

set -uo pipefail

source "$(dirname "$0")/lib/common.sh"

ASP_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
HOOK="$ASP_ROOT/.asp/hooks/pretooluse-ship-gate.sh"
mk_test_dir
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq 不存在"; exit 0; }

PROJ="$TEST_DIR/proj"; mkdir -p "$PROJ/.git"
METRICS="$TEST_DIR/rule-hits.jsonl"

run_hook(){ # $1=command
  printf '{"tool_name":"Bash","tool_input":{"command":%s},"cwd":"%s"}' \
    "$(printf '%s' "$1" | jq -Rs .)" "$PROJ" \
    | env -u ASP_SHIP_OK CLAUDE_PROJECT_DIR="$PROJ" ASP_METRICS_FILE="$METRICS" bash "$HOOK"
}
denied(){ grep -q '"permissionDecision":[[:space:]]*"deny"' <<<"$1"; }
metric_has(){ grep -q "\"rule_id\":\"SHIP-GATE\".*\"action\":\"$1\"" "$METRICS" 2>/dev/null; }
no_ship(){ rm -f "$METRICS" "$PROJ/.asp-test-result.json"; touch "$PROJ/.git/index"; }
fresh_ship(){ rm -f "$METRICS"; touch "$PROJ/.git/index"; sleep 1; echo '{"passed":true}' > "$PROJ/.asp-test-result.json"; }

must_deny(){ # $1=label $2=command(無測試痕跡)
  no_ship; local out; out=$(run_hook "$2")
  denied "$out" && pass "擋:$1" || fail "漏擋:$1 —— $2"
}
must_allow(){ # $1=label $2=command(無測試痕跡;不是 commit,不該擋)
  no_ship; local out rc; out=$(run_hook "$2"); rc=$?
  if [ "$rc" -ne 0 ]; then fail "hook 非零退出($rc):$1 —— $2"; return; fi   # hook 當掉不算放行
  denied "$out" && fail "誤擋:$1 —— $2" || pass "放行:$1"
}

echo ""; echo "── A. 前綴形態的 git commit,沒有測試痕跡 → 一律 deny ──"
must_deny "環境變數賦值前綴"            'X=1 git commit -m x'
must_deny "空值賦值前綴"                'ASP_GATE_COMMAND= git commit -m x'
must_deny "多個賦值,其一帶引號與空白"   'A=1 B="two words" git commit -m x'
must_deny "單引號值"                    "A='x y' git commit -m x"
must_deny "env -u NAME"                 'env -u ASP_GATE_COMMAND git commit -m x'
must_deny "env NAME=value"              'env FOO=1 git commit -m x'
must_deny "env -i"                      'env -i git commit -m x'
must_deny "sudo"                        'sudo git commit -m x'
must_deny "sudo -E"                     'sudo -E git commit -m x'
must_deny "sudo -u user"                'sudo -u someone git commit -m x'
must_deny "rtk 包裝"                    'rtk git commit -m x'
must_deny "command"                     'command git commit -m x'
must_deny "nohup"                       'nohup git commit -m x'
must_deny "time"                        'time git commit -m x'
must_deny "exec"                        'exec git commit -m x'
must_deny "賦值加包裝"                  'X=1 sudo git commit -m x'
must_deny "複合指令的後段帶前綴"        'true && X=1 git commit -m x'
must_deny "分號之後帶前綴"              'git add . ; X=1 git commit -m x'
must_deny "子 shell"                    '( git commit -m x )'
must_deny "大括號群組"                  '{ git commit -m x; }'
must_deny "子 shell,括號緊貼"            '(git commit)'
must_deny "前導空白與 tab"              $'  \t git commit -m x'
must_deny "換行分隔的第二行"            $'git add .\nX=1 git commit -m x'
must_deny "絕對路徑的 git"              '/usr/bin/git commit -m x'
must_deny "git -C <dir> commit"         'git -C /tmp/somewhere commit -m x'
must_deny "git -c k=v commit"           'git -c user.name=x commit -m x'
must_deny "git --no-pager commit"       'git --no-pager commit -m x'
must_deny "git --git-dir=… commit"      'git --git-dir=/tmp/x/.git commit -m x'
must_deny "前綴加 git 全域選項"         'X=1 git -c a=b commit -m x'

echo ""; echo "── A2. 子命令後面黏著別的字元(修前的 regex 是前綴比對,這些本來就會擋;不得退步) ──"
must_deny "commit 緊接輸出重導"          'git commit>/tmp/ship-gate-probe.log -m x'
must_deny "commit 緊接附加重導"          'git commit>>ship-gate-probe.log -m x'
must_deny "commit 緊接輸入重導"          'git commit</dev/null -m x'
must_deny "commit 緊接 fd 重導"          'git commit>&2 -m x'
must_deny "commit 後面黏空的雙引號"      'git commit"" -m x'
must_deny "commit 後面黏空的單引號"      "git commit'' -m x"
must_deny "commit 後面黏變數展開"        'git commit$EMPTY -m x'
must_deny "commit 後面是反斜線接換行"    $'git commit\\\n -m x'
must_deny "引號包住的 git"               '"git" commit -m x'
must_deny "引號包住的 commit"            'git "commit" -m x'
must_deny "反斜線打斷的 git"             'g\it commit -m x'
must_deny "+= 形式的賦值前綴"            'A+=1 git commit -m x'
must_deny "逃生口段之後的第二段黏著重導 → 仍擋" 'ASP_SHIP_OK=1 git commit -m a && git commit>/tmp/ship-gate-probe.log -m b'
must_deny "黏著的字含引號,引號裡有分隔符"     'git commit>"a;b" -m x'
must_deny "黏著的字含反斜線跳脫的雙引號"     'git commit>"a\"b" -m x'
must_deny "黏著的字含反斜線跳脫的單引號"     "git commit>a\'b -m x"
must_deny "黏著的字以跳脫的引號開頭"         'git commit>\"x -m y'
must_deny "黏著的字含帶分號的指令替換"       'git commit"$(true;)" -m x'
must_deny "黏著的引號跨行"                   $'git commit>"a\nb" -m x'
must_deny "逃生口段之後的第二段黏著含分隔符的引號 → 仍擋" 'ASP_SHIP_OK=1 git commit -m a && git commit>"a;b" -m b'
must_deny "退回切字發生在包裝字的引數上(其餘的字仍要接著判)" 'sudo -u "a\"b" git commit -m x'
must_deny "退回切字發生在 git 選項的引數上(含 glob 字元與反斜線)" 'git -c a[\"b commit -m x'
must_deny "最常見的複合形態(分段不得依賴 sed 的換行行為)" 'git add . && git commit -m x'
must_deny "|| 之後"                      'false || git commit -m x'
must_deny "管線之後"                     'echo y | git commit -m x'
must_deny "背景符號之後"                 'sleep 0 & git commit -m x'

echo ""; echo "── A3. 名字以 commit 開頭的子命令,一律照修前一樣擋(本 PR 對修前不做任何放寬) ──"
# 修前的 regex 是 `git[[:space:]]+commit` 的前綴比對,下面這些本來就會擋。其中 commit-tree 真的會
# 建立 commit 物件(配 update-ref 即可不經 pre-commit hook 推進分支);名字以 commit 開頭的自訂別名
# (alias.commit-all = commit -a)在真的 git 上就是 commit。commit-graph、committed 不會產生 commit,
# 擋它們是多攔——修前就是如此,維持不變。
must_deny "commit-tree(會建立 commit 物件)"       'git commit-tree abc123 -m x'
must_deny "commit-tree 接在 && 之後"              'true && git commit-tree abc -m x'
must_deny "commit-tree 接在管線之後"              'echo msg | git commit-tree abc -p HEAD'
must_deny "名字以 commit 開頭的別名"              'git commit-all -m x'
must_deny "名字以 commit 開頭、沒有連字號的別名"  'git commitall -m x'
must_deny "commit-graph(修前就擋,維持)"         'git commit-graph write'
must_deny "committed(修前就擋,維持)"            'git committed'
must_deny "commit_x(修前就擋,維持)"             'git commit_x'
must_deny "前綴形態的 commit-tree"                'X=1 git commit-tree abc -m x'
must_deny "git -C 形態的 commit-tree"             'git -C d commit-tree abc -m x'

echo ""; echo "── B. 不是 commit 的指令 → 不得誤擋 ──"
must_allow "賦值前綴 + git status"       'X=1 git status'
must_allow "git -C d log"                'git -C /tmp/x log --oneline'
must_allow "echo 的引數裡有 git commit"  'echo git commit'
must_allow "rebase --continue"           'GIT_EDITOR=true git rebase --continue'
must_allow "字串內的 git commit"         'git log --grep="git commit"'
must_allow "名字像 git 的別的指令"       'mygit commit -m x'
must_allow "設定別名"                    'git config alias.c commit'
must_allow "sudo 跑別的東西"             'sudo apt-get install git'
must_allow "env 只印環境"                'env'
must_allow "純賦值"                      'X=1'
must_allow "子命令只是含 commit 字樣(不在開頭)" 'git recommit -m x'
must_allow "子命令是別的字,引數才是 commit"       'git show commit'
must_allow "command -v 是查詢,不是執行"  'command -v git commit'

echo ""; echo "── C. 逃生口 ASP_SHIP_OK=1 寫在指令前綴 → 放行,而且留 bypass 紀錄 ──"
no_ship; OUT=$(run_hook 'ASP_SHIP_OK=1 git commit -m x')
denied "$OUT" && fail "前綴逃生口被擋" || pass "前綴逃生口放行"
metric_has bypass && pass "前綴逃生口留下 bypass 紀錄" || fail "前綴逃生口沒有留 bypass 紀錄(修前:靠 regex 漏接放行)"

no_ship; OUT=$(run_hook 'env ASP_SHIP_OK=1 git commit -m x')
denied "$OUT" && fail "env 形的逃生口被擋" || pass "env 形的逃生口放行"
metric_has bypass && pass "env 形的逃生口留下 bypass 紀錄" || fail "env 形的逃生口沒有留 bypass 紀錄"

no_ship; OUT=$(run_hook 'X=1 ASP_SHIP_OK=1 git commit -m x')
denied "$OUT" && fail "多個賦值中的逃生口被擋" || pass "多個賦值中的逃生口放行"
metric_has bypass && pass "多個賦值中的逃生口留下 bypass 紀錄" || fail "多個賦值中的逃生口沒有留 bypass 紀錄"

no_ship; OUT=$(run_hook 'ASP_SHIP_OK=1 git commit -m a && ASP_SHIP_OK=1 git commit -m b')
denied "$OUT" && fail "兩段都帶逃生口卻被擋" || pass "兩段都帶逃生口 → 放行"
metric_has bypass && pass "兩段都帶逃生口留下 bypass 紀錄" || fail "兩段都帶逃生口沒有留 bypass 紀錄"

must_deny "ASP_SHIP_OK=0 不是逃生口"               'ASP_SHIP_OK=0 git commit -m x'
must_deny "ASP_SHIP_OK=1 掛在別的指令上不算"       'ASP_SHIP_OK=1 git status; git commit -m x'
must_deny "ASP_SHIP_OK=1 只寫在訊息裡不算"         'git commit -m "ASP_SHIP_OK=1"'
must_deny "兩段 commit 只有一段帶逃生口 → 仍擋"    'ASP_SHIP_OK=1 git commit -m a && git commit -m b'

echo ""; echo "── D. 前綴形態 + 新鮮測試痕跡 → 放行並記 pass(閘有跑,不是漏接) ──"
fresh_ship; OUT=$(run_hook 'X=1 git commit -m x')
denied "$OUT" && fail "前綴 + 新鮮痕跡被誤擋" || pass "前綴 + 新鮮痕跡放行"
metric_has pass && pass "前綴 + 新鮮痕跡記 pass(修前:不留任何紀錄)" || fail "前綴形態沒有記 pass——閘沒跑"

echo ""; echo "── F. 迴圈上限:剝不完就當成 commit(fail-closed),而且不得拖到逾時 ──"
# Claude Code 的 PreToolUse command hook 逾時後**不擋**工具呼叫(預設時限 600 秒;.asp-fact-check.md FC-016)。
# 剝包裝字選項與 git 全域選項的兩個內層迴圈原本沒有圈數上限、耗時平方級:夠長的指令可以把 hook 拖到逾時。
_rep(){ local i out=""; for ((i=0;i<$2;i++)); do out+="$1 "; done; printf '%s' "$out"; }
must_deny "包裝字後面接 100 個選項字 + 不是 commit 的指令 → 超過上限即擋" "sudo $(_rep -x 100)git status"
must_deny "包裝字後面接 100 個選項字 + commit"                          "sudo $(_rep -x 100)git commit -m x"
must_deny "env 後面接 100 個選項字 + 不是 commit 的指令"                "env $(_rep -i 100)git status"
must_deny "command 後面接 100 個選項字 + 不是 commit 的指令"            "command $(_rep -p 100)git status"
must_deny "git 後面接 100 個全域選項 + 不是 commit 的子命令 → 超過上限即擋" "git $(_rep --no-pager 100)status"
must_deny "git 後面接 100 個全域選項 + commit"                          "git $(_rep --no-pager 100)commit -m x"
must_deny "git 後面接 100 組帶引數的選項 + 不是 commit 的子命令"        "git $(_rep '-c a=b' 100)status"
must_allow "上限以內:包裝字後面接 20 個選項字 + 不是 commit 的指令"    "sudo $(_rep -x 20)git status"
must_allow "上限以內:git 後面接 20 個全域選項 + 不是 commit 的子命令"  "git $(_rep --no-pager 20)status"
must_deny "上限以內:git 後面接 20 個全域選項 + commit"                 "git $(_rep --no-pager 20)commit -m x"

no_ship; _t0=$(date +%s); OUT=$(run_hook "sudo $(_rep -x 16000)git commit -m x"); _t1=$(date +%s)
denied "$OUT" && pass "sudo + 16000 個選項字 + commit → 擋" || fail "sudo + 16000 個選項字 + commit 漏擋"
[ $((_t1-_t0)) -le 20 ] && pass "…而且在 20 秒內判完(實際 $((_t1-_t0)) 秒;修前約 40 秒以上)" || fail "sudo + 16000 個選項字花了 $((_t1-_t0)) 秒(上限 20)"
no_ship; _t0=$(date +%s); OUT=$(run_hook "git $(_rep --no-pager 8000)commit -m x"); _t1=$(date +%s)
denied "$OUT" && pass "git + 8000 個全域選項 + commit → 擋" || fail "git + 8000 個全域選項 + commit 漏擋"
[ $((_t1-_t0)) -le 20 ] && pass "…而且在 20 秒內判完(實際 $((_t1-_t0)) 秒;修前約 40 秒)" || fail "git + 8000 個全域選項花了 $((_t1-_t0)) 秒(上限 20)"

echo ""; echo "── E. 已知沒有攔的形態(釘住現況;補上時這幾條會紅,提醒改紀錄) ──"
must_allow "sh -c 包起來(已知缺口)"     'sh -c "git commit -m x"'
must_allow "bash -c 包起來(已知缺口)"   "bash -c 'git commit -m x'"
must_allow "xargs(已知缺口)"            'echo -m x | xargs git commit'
must_allow "eval(已知缺口)"             'eval "git commit -m x"'
must_allow "指令替換 \$(…)(已知缺口)"     'echo "$(git commit -m x)"'
must_allow "if … then(已知缺口:shell 關鍵字開頭的段)" 'if true; then git commit -m x; fi'
must_allow "for … do(已知缺口)"          'for i in 1; do git commit -m x; done'
must_allow "while … do(已知缺口)"        'while false; do git commit -m x; done'
must_allow "nice(已知缺口:未列入的包裝字)" 'nice git commit -m x'
must_allow "timeout(已知缺口)"           'timeout 30 git commit -m x'
must_allow "別名當子命令(已知缺口)"      'git -c alias.x=commit x -m m'
must_allow "賦值的值含指令替換與空白(已知缺口)" 'X=$(echo a b) git commit -m x'

echo ""
echo "════════════════════════════════"
echo "Results: ${PASS}/${TOTAL} passed, ${FAIL} failed"
echo "════════════════════════════════"
[ "$FAIL" -eq 0 ] && exit 0 || exit 1
