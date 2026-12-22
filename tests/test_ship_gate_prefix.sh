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
  no_ship; local out; out=$(run_hook "$2")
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

echo ""; echo "── B. 不是 commit 的指令 → 不得誤擋 ──"
must_allow "賦值前綴 + git status"       'X=1 git status'
must_allow "git -C d log"                'git -C /tmp/x log --oneline'
must_allow "echo 的引數裡有 git commit"  'echo git commit'
must_allow "rebase --continue"           'GIT_EDITOR=true git rebase --continue'
must_allow "commit-tree 不是 commit"     'git commit-tree abc123'
must_allow "commit-graph 不是 commit"    'git commit-graph write'
must_allow "字串內的 git commit"         'git log --grep="git commit"'
must_allow "名字像 git 的別的指令"       'mygit commit -m x'
must_allow "設定別名"                    'git config alias.c commit'
must_allow "sudo 跑別的東西"             'sudo apt-get install git'
must_allow "env 只印環境"                'env'
must_allow "純賦值"                      'X=1'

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

must_deny "ASP_SHIP_OK=0 不是逃生口"               'ASP_SHIP_OK=0 git commit -m x'
must_deny "ASP_SHIP_OK=1 掛在別的指令上不算"       'ASP_SHIP_OK=1 git status; git commit -m x'
must_deny "ASP_SHIP_OK=1 只寫在訊息裡不算"         'git commit -m "ASP_SHIP_OK=1"'
must_deny "兩段 commit 只有一段帶逃生口 → 仍擋"    'ASP_SHIP_OK=1 git commit -m a && git commit -m b'

echo ""; echo "── D. 前綴形態 + 新鮮測試痕跡 → 放行並記 pass(閘有跑,不是漏接) ──"
fresh_ship; OUT=$(run_hook 'X=1 git commit -m x')
denied "$OUT" && fail "前綴 + 新鮮痕跡被誤擋" || pass "前綴 + 新鮮痕跡放行"
metric_has pass && pass "前綴 + 新鮮痕跡記 pass(修前:不留任何紀錄)" || fail "前綴形態沒有記 pass——閘沒跑"

echo ""; echo "── E. 已知沒有攔的形態(釘住現況;補上時這幾條會紅,提醒改紀錄) ──"
must_allow "sh -c 包起來(已知缺口)"     'sh -c "git commit -m x"'
must_allow "bash -c 包起來(已知缺口)"   "bash -c 'git commit -m x'"
must_allow "xargs(已知缺口)"            'echo -m x | xargs git commit'
must_allow "eval(已知缺口)"             'eval "git commit -m x"'
must_allow "指令替換 \$(…)(已知缺口)"     'echo "$(git commit -m x)"'

echo ""
echo "════════════════════════════════"
echo "Results: ${PASS}/${TOTAL} passed, ${FAIL} failed"
echo "════════════════════════════════"
[ "$FAIL" -eq 0 ] && exit 0 || exit 1
