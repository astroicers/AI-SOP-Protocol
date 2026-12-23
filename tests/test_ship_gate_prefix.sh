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

echo ""; echo "── F. 取字預算與長度上限:剝不完或太長就當成 commit(fail-closed),最壞耗時有上界 ──"
# Claude Code 的 PreToolUse command hook 逾時後**不擋**工具呼叫(預設時限 600 秒;.asp-fact-check.md FC-016)。
# 主迴圈與四個內層迴圈(env / sudo / 其他包裝字的選項、git 的全域選項)共用一段 64 次的取字預算;
# 整道指令另有 65536 位元組的長度上限(#136 由 262144 降下來,理由見 hook 的註解)。下面的秒數斷言量的是這台機器,門檻抓得很寬(實際見各行)。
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

# 預算的邊界(釘住數值;改 _MAX_STEPS 或計數方式時這幾格會紅)
must_allow "預算邊界:sudo 接 60 個選項字 + 不是 commit 的指令 → 放行"    "sudo $(_rep -x 60)git status"
must_deny  "預算邊界:sudo 接 61 個選項字 + 不是 commit 的指令 → 擋"      "sudo $(_rep -x 61)git status"
must_allow "預算邊界:git 接 62 個全域選項 + 不是 commit 的子命令 → 放行" "git $(_rep --no-pager 62)status"
must_deny  "預算邊界:git 接 63 個全域選項 + 不是 commit 的子命令 → 擋"   "git $(_rep --no-pager 63)status"
must_allow "預算邊界:63 個賦值 + 不是 commit 的指令 → 放行"              "$(_rep A=1 63)ls"
must_deny  "預算邊界:64 個賦值 + 不是 commit 的指令 → 擋"                "$(_rep A=1 64)ls"

# 各迴圈的上限**相乘**(#133 複審第 1 輪 F1):63 個 env 各帶 63 組 `-u V`,每個迴圈單看都沒超過 64。
# 各自設上限時這一段要取約 8000 次字——120 KB 要一百多秒、約 550 KB 就到 600 秒。共用預算後第一個
# env 的選項還沒剝完就用完了。
_pad(){ head -c "$1" /dev/zero | tr '\0' 'a'; }
_MUL="$(_rep "env $(_rep '-u V' 63)" 63)"
no_ship; _t0=$(date +%s); OUT=$(run_hook "${_MUL}git commit -m '$(_pad 40000)'"); _t1=$(date +%s)
denied "$OUT" && pass "63 個 env 各帶 63 組選項 + commit(62 KB,上限以內)→ 擋" || fail "63×63 + commit 漏擋"
[ $((_t1-_t0)) -le 20 ] && pass "…而且在 20 秒內判完(實際 $((_t1-_t0)) 秒;各迴圈各自設上限時約 108 秒)" || fail "63×63 + commit(62 KB)花了 $((_t1-_t0)) 秒(上限 20)"
no_ship; _t0=$(date +%s); OUT=$(run_hook "${_MUL}ls $(_pad 40000)"); _t1=$(date +%s)
denied "$OUT" && pass "63 個 env 各帶 63 組選項 + 不是 commit 的指令(62 KB)→ 預算用完即擋" || fail "63×63 + ls 沒有擋"
[ $((_t1-_t0)) -le 20 ] && pass "…而且在 20 秒內判完(實際 $((_t1-_t0)) 秒)" || fail "63×63 + ls(62 KB)花了 $((_t1-_t0)) 秒(上限 20)"

# 長度上限:超過 65536 位元組不分段、不判讀,整道當成不帶逃生口的 commit
no_ship; _t0=$(date +%s); OUT=$(run_hook "${_MUL}git commit -m '$(_pad 480000)'"); _t1=$(date +%s)
denied "$OUT" && pass "63×63 + commit(500 KB,超過長度上限)→ 擋" || fail "500 KB 的 63×63 + commit 漏擋"
[ $((_t1-_t0)) -le 10 ] && pass "…而且在 10 秒內判完(實際 $((_t1-_t0)) 秒;各迴圈各自設上限時 480 秒未結束)" || fail "500 KB 花了 $((_t1-_t0)) 秒(上限 10)"
must_deny  "超過長度上限、不是 commit 的指令(300 KB 的 ls)→ 擋"          "ls $(_pad 300000)"
must_allow "長度上限以內的長指令(60 KB 的 ls)→ 放行"                     "ls $(_pad 60000)"
must_allow "剛好在長度上限上(65536 位元組)→ 放行"                       "ls $(_pad 65533)"
must_deny  "超過長度上限一個位元組(65537)→ 擋"                          "ls $(_pad 65534)"
# 釘住現況:超過長度上限的指令一律當成 commit 交給 gate。**超過約 128 KB 時有新鮮測試痕跡也擋**:
# hook 把整道指令放進環境變數交給 gate,Linux 上單一環境變數超過約 128 KB 時 gate 起不來
# (argument list too long),hook 把那當成沒過。對 commit 而言這在 main 上本來就如此。
# 上限(65536)到約 128 KB 之間 gate 起得來:有新鮮痕跡就放行。
fresh_ship; OUT=$(run_hook "ls $(_pad 300000)")
denied "$OUT" && pass "超過約 128 KB → 有新鮮測試痕跡也擋(釘住現況,見上)" || fail "超過長度上限而有新鮮痕跡時放行了——現況變了,改這一格與 hook 的註解"
fresh_ship; OUT=$(run_hook "ls $(_pad 70000)"); _rc=$?
{ [ "$_rc" -eq 0 ] && ! denied "$OUT"; } && pass "超過長度上限但在 128 KB 以內(70 KB)+ 有新鮮測試痕跡 → 放行" || fail "70 KB 的 ls 有新鮮痕跡卻被擋或非零退出($_rc)"
no_ship; OUT=$(run_hook "ls $(_pad 70000)")
denied "$OUT" && pass "同一道 70 KB 的 ls 沒有測試痕跡 → 擋" || fail "70 KB 的 ls 沒有痕跡卻放行"
# 上限以內最慢的形(全是分隔符,二十幾萬個空段)也要判得完
no_ship; _t0=$(date +%s); OUT=$(run_hook "$(head -c 65000 /dev/zero | tr '\0' ';')"); _rc=$?; _t1=$(date +%s)
{ [ "$_rc" -eq 0 ] && ! denied "$OUT"; } && pass "65000 個分隔符(上限以內)→ 放行" || fail "65000 個分隔符:rc=$_rc 或被擋"
[ $((_t1-_t0)) -le 120 ] && pass "…而且在 120 秒內判完(實際 $((_t1-_t0)) 秒)" || fail "65000 個分隔符花了 $((_t1-_t0)) 秒(上限 120)"

# 逃生口前綴對「預算用完」與「超過長度上限」的段無效:擋,而且不記 bypass(#133 複審第 1 輪 F2)
_no_hatch(){ # $1=label $2=command
  no_ship; local out; out=$(run_hook "$2")
  denied "$out" && pass "逃生口前綴無效 → 擋:$1" || fail "逃生口前綴竟然放行:$1"
  metric_has bypass && fail "不該留 bypass 紀錄:$1" || pass "…而且沒有留 bypass 紀錄:$1"
}
_no_hatch "sudo 接 100 個選項字"          "ASP_SHIP_OK=1 sudo $(_rep -E 100)git commit -m x"
_no_hatch "env 接 100 個選項字"           "ASP_SHIP_OK=1 env $(_rep -i 100)git commit -m x"
_no_hatch "command 接 100 個選項字"       "ASP_SHIP_OK=1 command $(_rep -p 100)git commit -m x"
_no_hatch "git 接 100 個全域選項"         "ASP_SHIP_OK=1 git $(_rep --no-pager 100)commit -m x"
_no_hatch "100 個賦值(主迴圈)"            "ASP_SHIP_OK=1 $(_rep A=1 100)git commit -m x"
_no_hatch "超過長度上限的 commit"         "ASP_SHIP_OK=1 git commit -m '$(_pad 300000)'"

# 非 ASCII:bash 在 UTF-8 locale 下對含多位元組字元的長字串做全域取代是平方級(#133 複審第 2 輪)。
# `git commit -m x;` 加 N 個分號、結尾一個中文字:hook 沒有固定 locale 時 N=65000 要 34 秒、
# N=262000 要 524 秒(複審實測,離 600 秒的時限只剩一成多)。hook 開頭固定 LC_ALL=C 之後與 locale 無關。
# 這裡明確把 hook 行程的 locale 設成 UTF-8 再量——測試環境自己的 locale 不一定是。
run_hook_utf8(){ # $1=command;hook 行程在 UTF-8 locale 下
  printf '{"tool_name":"Bash","tool_input":{"command":%s},"cwd":"%s"}' \
    "$(printf '%s' "$1" | jq -Rs .)" "$PROJ" \
    | env -u ASP_SHIP_OK LC_ALL=C.UTF-8 LANG=C.UTF-8 CLAUDE_PROJECT_DIR="$PROJ" ASP_METRICS_FILE="$METRICS" bash "$HOOK"
}
_semis(){ head -c "$1" /dev/zero | tr '\0' ';'; }
if [ "$(LC_ALL=C.UTF-8 bash -c 'x=中; echo ${#x}' 2>/dev/null)" = "1" ]; then
  no_ship; _t0=$(date +%s); OUT=$(run_hook_utf8 "git commit -m x;$(_semis 65000)中"); _t1=$(date +%s)
  denied "$OUT" && pass "UTF-8 locale:commit + 65000 個分號 + 結尾一個中文字 → 擋" || fail "UTF-8 locale:commit + 65000 個分號 + 中文字 漏擋"
  [ $((_t1-_t0)) -le 10 ] && pass "…而且在 10 秒內判完(實際 $((_t1-_t0)) 秒;沒有固定 locale 時約 34 秒)" || fail "UTF-8 locale、65000 個分號花了 $((_t1-_t0)) 秒(上限 10)"
  no_ship; _t0=$(date +%s); OUT=$(run_hook_utf8 "git commit -m x;$(_semis 65500)中"); _t1=$(date +%s)
  denied "$OUT" && pass "UTF-8 locale:commit + 65500 個分號 + 結尾一個中文字(上限邊上)→ 擋" || fail "UTF-8 locale:commit + 65500 個分號 + 中文字 漏擋"
  [ $((_t1-_t0)) -le 60 ] && pass "…而且在 60 秒內判完(實際 $((_t1-_t0)) 秒;沒有固定 locale、26 萬個分號時 524 秒)" || fail "UTF-8 locale、65500 個分號花了 $((_t1-_t0)) 秒(上限 60)"
  # 判定不因固定 C locale 而變:中日韓字出現在各個位置
  no_ship; OUT=$(run_hook_utf8 "X=中文 git commit -m '修正:中文訊息'")
  denied "$OUT" && pass "UTF-8 locale:賦值與訊息含中文的 commit → 擋" || fail "UTF-8 locale:含中文的 commit 漏擋"
  no_ship; OUT=$(run_hook_utf8 "echo '中文;不是指令' && ls 目錄"); _rc=$?
  { [ "$_rc" -eq 0 ] && ! denied "$OUT"; } && pass "UTF-8 locale:含中文、不是 commit 的指令 → 放行" || fail "UTF-8 locale:含中文的非 commit 指令被擋或非零退出($_rc)"
  # 長度上限以位元組計:22000 個中文字只有 2.2 萬字,但是 66000 位元組 → 超過上限
  no_ship; R=$(jq -r '.hookSpecificOutput.permissionDecisionReason // ""' <<<"$(run_hook_utf8 "ls $(head -c 22000 /dev/zero | tr '\0' 'x' | sed 's/x/中/g')")")
  [[ "$R" == *"超過 65536 位元組"* ]] && pass "長度上限以位元組計:2.2 萬個中文字(66000 位元組)→ 擋,訊息寫位元組" || fail "2.2 萬個中文字沒有照位元組上限擋:$R"
else
  # CI 上不准靜默略過:這一組是「耗時不隨 locale 變」唯一的守
  if [ -n "${CI:-}" ]; then fail "CI 環境沒有 C.UTF-8 locale,非 ASCII 的耗時斷言跑不了"
  else echo "  ⏭  沒有 C.UTF-8 locale,略過非 ASCII 的耗時與位元組上限那七格"; fi
fi

# Unicode 空白:hook 固定在 C locale 之後 [[:space:]] 只認 ASCII,所以同一道指令照三種讀法各判一次(原樣、把 glibc 認的 15 個碼位換成
# ASCII 空白、把全部 19 個換成 ASCII 空白;#133 複審第 3 輪 F1)。沒有後兩種讀法時,下面多數格在 main 上(hook 行程 UTF-8)擋、
# 固定 C 之後放行——例外是 glibc 不認作空白的 4 個碼位(U+0085、U+00A0、U+2007、U+202F)那幾格與
# 「ls U+2006 /usr/bin/git commit」那一格:main 在 UTF-8 下是放行的,這裡照 Unicode 的定義從嚴。兩種 hook 行程的 locale 都跑:判定不該隨它變。位元組寫成 $'\xHH',測試檔保持 ASCII 可辨。
run_hook_c(){ # $1=command;hook 行程在 C locale 下
  printf '{"tool_name":"Bash","tool_input":{"command":%s},"cwd":"%s"}' \
    "$(printf '%s' "$1" | jq -Rs .)" "$PROJ" \
    | env -u ASP_SHIP_OK LC_ALL=C LANG=C CLAUDE_PROJECT_DIR="$PROJ" ASP_METRICS_FILE="$METRICS" bash "$HOOK"
}
_deny_both(){ # $1=label $2=command:兩種 locale 下都要擋
  local out
  no_ship; out=$(run_hook_c "$2");    denied "$out" && pass "擋(C locale):$1"     || fail "漏擋(C locale):$1"
  if [ "$_HAVE_UTF8" = "1" ]; then
    no_ship; out=$(run_hook_utf8 "$2"); denied "$out" && pass "擋(UTF-8 locale):$1" || fail "漏擋(UTF-8 locale):$1"
  fi
}
_allow_both(){ # $1=label $2=command:兩種 locale 下都放行
  local out rc
  no_ship; out=$(run_hook_c "$2"); rc=$?
  { [ "$rc" -eq 0 ] && ! denied "$out"; } && pass "放行(C locale):$1" || fail "誤擋或非零退出(C locale,$rc):$1"
  if [ "$_HAVE_UTF8" = "1" ]; then
    no_ship; out=$(run_hook_utf8 "$2"); rc=$?
    { [ "$rc" -eq 0 ] && ! denied "$out"; } && pass "放行(UTF-8 locale):$1" || fail "誤擋或非零退出(UTF-8 locale,$rc):$1"
  fi
}
_HAVE_UTF8=0; [ "$(LC_ALL=C.UTF-8 bash -c 'x=$(printf "\xe4\xb8\xad"); echo ${#x}' 2>/dev/null)" = "1" ] && _HAVE_UTF8=1
_IDSP=$'\xe3\x80\x80'    # U+3000 全形空白
_EMSP=$'\xe2\x80\x83'    # U+2003
# Unicode 空白類(White_Space)裡 ASCII 以外的 19 個碼位,逐個放在 git 與 commit 之間。
# 清單不再手抄一份位元組(#136):這裡只寫**碼位的數值**,UTF-8 位元組由 _utf8 算出;hook 的兩個
# 陣列從 hook 檔裡取出來對帳——兩邊的表示法不同(數值對位元組),抄錯同一處不會一起錯。
_utf8(){ # $1=碼位(十進位或 0x…)→ 印出 UTF-8 位元組(只處理到 U+FFFF,夠用)
  local c=$(($1)) o
  if   [ "$c" -lt 128 ];  then printf -v o '\\x%02x' "$c"
  elif [ "$c" -lt 2048 ]; then printf -v o '\\x%02x\\x%02x' $((192 | c >> 6)) $((128 | c & 63))
  else printf -v o '\\x%02x\\x%02x\\x%02x' $((224 | c >> 12)) $((128 | (c >> 6) & 63)) $((128 | c & 63)); fi
  printf "$o"
}
_hex(){ printf '%s' "$1" | od -An -tx1 | tr -d ' \n'; }
# glibc 的 C.UTF-8 認作空白的 15 個,與 Unicode 另外多的 4 個(見 hook 的註解)
_CP_GLIBC="0x1680 0x2000 0x2001 0x2002 0x2003 0x2004 0x2005 0x2006 0x2008 0x2009 0x200A 0x2028 0x2029 0x205F 0x3000"
_CP_EXTRA="0x0085 0x00A0 0x2007 0x202F"
[ "$(_hex "$(_utf8 0x3000)")" = "e38080" ] && [ "$(_hex "$(_utf8 0xA0)")" = "c2a0" ] && [ "$(_hex "$(_utf8 0x41)")" = "41" ] \
  && pass "_utf8 自己算得對(U+3000、U+00A0、U+0041 三個已知答案)" || fail "_utf8 算錯:$(_hex "$(_utf8 0x3000)") $(_hex "$(_utf8 0xA0)") $(_hex "$(_utf8 0x41)")"
# 從 hook 檔取出兩個陣列的定義(只取那兩段賦值,不執行 hook 的其他部分)
eval "$(sed -n '/^_UNI_SPACES_GLIBC=(/,/)$/p; /^_UNI_SPACES_EXTRA=(/,/)$/p' "$HOOK")"
_want_g="$(for c in $_CP_GLIBC; do _hex "$(_utf8 "$c")"; echo; done | sort | tr '\n' ' ')"
_got_g="$(for b in "${_UNI_SPACES_GLIBC[@]}"; do _hex "$b"; echo; done | sort | tr '\n' ' ')"
_want_e="$(for c in $_CP_EXTRA; do _hex "$(_utf8 "$c")"; echo; done | sort | tr '\n' ' ')"
_got_e="$(for b in "${_UNI_SPACES_EXTRA[@]}"; do _hex "$b"; echo; done | sort | tr '\n' ' ')"
[ "${#_UNI_SPACES_GLIBC[@]}" -eq 15 ] && [ "$_got_g" = "$_want_g" ] && pass "hook 的 _UNI_SPACES_GLIBC 與 15 個碼位算出的位元組逐項相同" || fail "hook 的 _UNI_SPACES_GLIBC 對不上:要「$_want_g」,得「$_got_g」"
[ "${#_UNI_SPACES_EXTRA[@]}" -eq 4 ] && [ "$_got_e" = "$_want_e" ] && pass "hook 的 _UNI_SPACES_EXTRA 與 4 個碼位算出的位元組逐項相同" || fail "hook 的 _UNI_SPACES_EXTRA 對不上:要「$_want_e」,得「$_got_e」"
_i=0
for _cp in $_CP_GLIBC $_CP_EXTRA; do
  _i=$((_i+1)); _sp="$(_utf8 "$_cp")"
  _deny_both "git 與 commit 之間是 Unicode 空白(U+$(printf '%04X' "$((_cp))"),位元組 $(_hex "$_sp"))" "git${_sp}commit -m x"
done
[ "$_i" -eq 19 ] && pass "Unicode 空白那一組跑滿 19 個碼位" || fail "Unicode 空白那一組只跑了 $_i 個碼位(應為 19)"
_deny_both "git 空白 全形空白 commit"              "git ${_IDSP}commit -m x"
_deny_both "git 全形空白 空白 commit"              "git${_IDSP} commit -m x"
_deny_both "分號之後以全形空白開頭的 git commit"   "echo a;${_IDSP}git commit -m x"
_deny_both "整道以全形空白開頭的 git commit"       "${_IDSP}git commit -m x"
_deny_both "sudo 全形空白 git commit"              "sudo${_IDSP}git commit -m x"
_deny_both "賦值 全形空白 git commit"              "X=1${_IDSP}git commit -m x"
_deny_both "git U+2003 commit 接全形空白再接選項"  "git${_EMSP}commit${_IDSP}-m x"
# 把 Unicode 空白換掉也可能讓 main 會擋的寫法變成放行:前一個字黏著路徑時,整個字的尾段是 git。
# 所以是三種讀法各判一次、任一種判成 commit 就算(見 hook 的註解)。這兩格各只有一種讀法會擋:
_deny_both "ls U+2006 /usr/bin/git commit(原樣讀:整個字的尾段是 git;main 在 C locale 下擋)" "ls"$'\xe2\x80\x86'"/usr/bin/git commit -m x"
_deny_both "ls NBSP /usr/bin/git 全形空白 commit(只換 glibc 認的那幾個才擋;main 在 UTF-8 下擋)" "ls"$'\xc2\xa0'"/usr/bin/git${_IDSP}commit -m x"
_allow_both "全形空白隔開、不是 commit 的指令"      "ls${_IDSP}dir"
_allow_both "echo 全形空白 git commit(git 不在指令位置)" "echo${_IDSP}git commit"
_allow_both "零寬字元不是空白:git U+200B commit 不算 commit(main 相同)" "git"$'\xe2\x80\x8b'"commit -m x"

# 三種讀法各判一次,最壞耗時是一種讀法的三倍。量到最慢的形是**引號不成對的巨字**加一個全形空白與
# 一個 NBSP:取一個字的成本對單一個巨字是平方級(在參數展開,不在 regex;見 hook 取字預算那段註解),引號不成對時每種讀法又多走幾次退回切字;
# 前面的 `env` 讓它在取 env 的選項時就碰上。長度上限 65536 把它封在本機約 43 秒(舊上限 262144
# 時同一個形是 CPU 724 秒,超過 hook 的時限;#137 第 1 輪複審實測)。門檻照舊抓寬(240 秒,實際約 30 到 50 秒),要守的是不靠近 600 秒的時限;守住長度上限本身的是上面
# 65536 / 65537 那幾格,不是這兩格(受測字串固定 65000 位元組)。沒有窮舉更慢的形。
no_ship; _t0=$(date +%s); OUT=$(run_hook_c "env '$(head -c 65000 /dev/zero | tr '\0' 'x')${_IDSP}"$'\xc2\xa0'); _rc=$?; _t1=$(date +%s)
[ "$_rc" -eq 0 ] && pass "env 加引號不成對的 6.5 萬位元組巨字加兩種 Unicode 空白(三種讀法)→ 正常結束" || fail "引號不成對的巨字:hook 非零退出($_rc)"
[ $((_t1-_t0)) -le 240 ] && pass "…而且在 240 秒內判完(實際 $((_t1-_t0)) 秒)" || fail "三種讀法的最壞形花了 $((_t1-_t0)) 秒(上限 240)"
no_ship; _t0=$(date +%s); OUT=$(run_hook_c "git commit -m x;env '$(head -c 65000 /dev/zero | tr '\0' 'x')${_IDSP}"$'\xc2\xa0'";'"); _t1=$(date +%s)
denied "$OUT" && pass "同一個最壞形前面有真的 git commit → 擋(沒有被拖過時限)" || fail "最壞形前面的 git commit 漏擋"
[ $((_t1-_t0)) -le 240 ] && pass "…而且在 240 秒內判完(實際 $((_t1-_t0)) 秒)" || fail "最壞形加 commit 花了 $((_t1-_t0)) 秒(上限 240)"

# 預算用完的段在某一種讀法下才出現時,訊息是「前綴或選項太多」那一句,不是 Unicode 空白那一句(#137 複審 F5)
_reason_c(){ jq -r '.hookSpecificOutput.permissionDecisionReason // ""' <<<"$(run_hook_c "$1")"; }
# 選項之間**只有**全形空白、沒有 ASCII 空白(不用 _rep,它會在每個單位後面補一個 ASCII 空白,那樣
# 原樣讀就已經預算用完,走不到要守的分支——#137 複審第 2 輪 N1)。原樣讀時整串是一個字、不是 commit。
_ONLY_ALT="sudo "; for ((_i=0;_i<100;_i++)); do _ONLY_ALT+="-a${_IDSP}"; done; _ONLY_ALT+="x"
no_ship; R=$(_reason_c "$_ONLY_ALT")
[[ "$R" == *"前綴或選項太多"* && "$R" != *"把它當成空白來讀"* ]] && pass "只在 Unicode 空白讀法下預算用完:訊息說選項太多,不叫人換空白" || fail "預算用完加 Unicode 空白的訊息不對:$R"

# 只因第二、三種讀法才被判成 commit 的指令(#136):訊息照實,不建議對它無效的逃生口前綴;
# 帶了前綴也不算逃生口、不記 bypass(原樣讀時它不是 commit,shell 也不會真的執行 git commit)。
no_ship; R=$(_reason_c "git${_IDSP}commit -m x")
# 成因(把它當成空白來讀時是 git commit)與兩條出路(換成一般的空白、先跑測試)各釘一個片段(#137 複審第 3 輪 P1)
[[ "$R" == *"Unicode 空白"* && "$R" == *"把它當成空白來讀時這是一道 git commit"* && "$R" == *"換成一般的空白"* && "$R" == *"make test"* && "$R" != *"用 ASP_SHIP_OK=1 git commit"* && "$R" == *"前綴"*"無效"* ]] && pass "只因 Unicode 空白的讀法被擋:訊息說明原因與出路,不建議逃生口前綴" || fail "Unicode 空白那一類的訊息不對:$R"
no_ship; OUT=$(run_hook_c "ASP_SHIP_OK=1 git${_IDSP}commit -m x")
denied "$OUT" && pass "ASP_SHIP_OK=1 前綴加 git<全形空白>commit → 擋(前綴對這一類無效)" || fail "ASP_SHIP_OK=1 git<全形空白>commit 被放行"
metric_has bypass && fail "ASP_SHIP_OK=1 git<全形空白>commit 多記了一筆 bypass" || pass "…而且沒有記 bypass"
no_ship; OUT=$(run_hook_c "ASP_SHIP_OK=1 git"$'\xc2\xa0'"commit -m x")
denied "$OUT" && pass "ASP_SHIP_OK=1 前綴加 git<NBSP>commit → 擋" || fail "ASP_SHIP_OK=1 git<NBSP>commit 被放行"
metric_has bypass && fail "ASP_SHIP_OK=1 git<NBSP>commit 多記了一筆 bypass" || pass "…而且沒有記 bypass"
# 對照:原樣讀就是 commit 的,訊息裡有 Unicode 空白也照常認前綴逃生口、照常記 bypass
no_ship; OUT=$(run_hook_c "ASP_SHIP_OK=1 git commit -m 'a${_IDSP}b'")
denied "$OUT" && fail "訊息含全形空白的 ASP_SHIP_OK=1 git commit 被擋" || pass "訊息含全形空白的 ASP_SHIP_OK=1 git commit → 照常放行"
metric_has bypass && pass "…而且照常記 bypass" || fail "訊息含全形空白的前綴逃生口沒有記 bypass"
no_ship; R=$(_reason_c "git commit -m 'a${_IDSP}b'")
[[ "$R" == *"用 ASP_SHIP_OK=1 git commit"* && "$R" != *"Unicode 空白"* ]] && pass "原樣讀就是 commit 的:訊息照舊(建議逃生口前綴)" || fail "一般 commit(訊息含全形空白)的訊息變了:$R"

# 呼叫 gate 時還它原本的 locale(#133 複審第 3 輪 F2):以印環境的替身 gate 釘住三種情形
_FAKE="$TEST_DIR/fakeasp"; mkdir -p "$_FAKE/.asp/hooks" "$_FAKE/.asp/scripts/lib" "$_FAKE/proj/.git"
cp "$HOOK" "$_FAKE/.asp/hooks/pretooluse-ship-gate.sh"
cp "$ASP_ROOT/.asp/scripts/lib/worktree.sh" "$_FAKE/.asp/scripts/lib/" 2>/dev/null || true
printf '%s\n' '#!/usr/bin/env bash' 'echo "LC_ALL=${LC_ALL-<unset>}|set=${LC_ALL+yes}|LANG=${LANG-<unset>}" > "$ASP_GATE_HOME/seen"' 'exit 1' > "$_FAKE/.asp/gate.sh"
_gate_sees(){ # $1=label $2=預期 $3...=給 env 的參數
  local label="$1" want="$2"; shift 2
  rm -f "$_FAKE/seen"
  printf '{"tool_name":"Bash","tool_input":{"command":"git commit -m x"},"cwd":"%s"}' "$_FAKE/proj" \
    | env -u ASP_SHIP_OK "$@" CLAUDE_PROJECT_DIR="$_FAKE/proj" ASP_METRICS_FILE="$METRICS" bash "$_FAKE/.asp/hooks/pretooluse-ship-gate.sh" >/dev/null 2>&1
  local got; got=$(cat "$_FAKE/seen" 2>/dev/null)
  [ "$got" = "$want" ] && pass "gate 收到原本的 locale:$label" || fail "gate 收到的 locale 不對($label):要「$want」,得「$got」"
}
_gate_sees "LC_ALL 有設(en_US.UTF-8 字樣,不必真的裝)" "LC_ALL=xx_YY.UTF-8|set=yes|LANG=C.UTF-8" LC_ALL=xx_YY.UTF-8 LANG=C.UTF-8
_gate_sees "LC_ALL 是空字串"                         "LC_ALL=|set=yes|LANG=C.UTF-8"             LC_ALL= LANG=C.UTF-8
_gate_sees "LC_ALL 沒有設"                           "LC_ALL=<unset>|set=|LANG=C.UTF-8"         -u LC_ALL LANG=C.UTF-8
# 交給 gate 的是**原字串**,不是換過空白的判讀副本(#136)
printf '%s\n' '#!/usr/bin/env bash' 'printf "%s" "$ASP_GATE_COMMAND" > "$ASP_GATE_HOME/cmd"' 'exit 1' > "$_FAKE/.asp/gate.sh"
_orig="X=1${_IDSP}git"$'\xc2\xa0'"commit -m 'a${_EMSP}b'"
# hook 交給 gate 有兩條路(LC_ALL 有設 / 沒有設),兩條都要是原字串(#137 複審 F2)
_gate_cmd_is_original(){ # $1=label;$2...=給 env 的參數
  local label="$1"; shift
  rm -f "$_FAKE/cmd"
  printf '{"tool_name":"Bash","tool_input":{"command":%s},"cwd":"%s"}' "$(printf '%s' "$_orig" | jq -Rs .)" "$_FAKE/proj" \
    | env -u ASP_SHIP_OK "$@" CLAUDE_PROJECT_DIR="$_FAKE/proj" ASP_METRICS_FILE="$METRICS" bash "$_FAKE/.asp/hooks/pretooluse-ship-gate.sh" >/dev/null 2>&1
  [ "$(_hex "$(cat "$_FAKE/cmd" 2>/dev/null)")" = "$(_hex "$_orig")" ] && pass "gate 收到的指令是原字串(Unicode 空白沒有被換掉):$label" || fail "gate 收到的指令不是原字串($label):$(_hex "$(cat "$_FAKE/cmd" 2>/dev/null)" | cut -c1-80)"
}
_gate_cmd_is_original "LC_ALL 有設"   LC_ALL=C.UTF-8 LANG=C.UTF-8
_gate_cmd_is_original "LC_ALL 沒有設" -u LC_ALL LANG=C.UTF-8

# deny 訊息照實給出路:超限時不建議對它無效的逃生口前綴;一般的 commit 照舊建議
_reason(){ jq -r '.hookSpecificOutput.permissionDecisionReason // ""' <<<"$1"; }
no_ship; R=$(_reason "$(run_hook "ls $(_pad 300000)")")
[[ "$R" == *"指令超過 65536 位元組"* && "$R" == *"寫到檔案再執行"* && "$R" == *"沒有新鮮測試痕跡就擋"* && "$R" == *"超過約 128 KB 時有痕跡也擋"* ]] && pass "超過長度上限的訊息說明長度與出路(寫到檔案)" || fail "超過長度上限的訊息不對:$R"
[[ "$R" != *"用 ASP_SHIP_OK=1 git commit"* && "$R" == *"ASP_SHIP_OK=1 對超長指令無效"* ]] && pass "…而且不建議逃生口前綴,並說明它無效" || fail "超過長度上限的訊息仍建議逃生口前綴:$R"
no_ship; R=$(_reason "$(run_hook "sudo $(_rep -x 100)git status")")
[[ "$R" == *"前綴或選項太多"* && "$R" == *"縮短"* && "$R" != *"用 ASP_SHIP_OK=1 git commit"* && "$R" == *"對這種段無效"* ]] && pass "預算用完的訊息說明原因與出路,不建議逃生口前綴" || fail "預算用完的訊息不對:$R"
no_ship; R=$(_reason "$(run_hook "git commit -m x")")
[[ "$R" == *"用 ASP_SHIP_OK=1 git commit"* && "$R" != *"無效"* ]] && pass "一般 commit 的訊息照舊(仍建議逃生口前綴)" || fail "一般 commit 的訊息變了:$R"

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
