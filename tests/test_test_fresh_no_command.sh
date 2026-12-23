#!/usr/bin/env bash
# test_test_fresh_no_command.sh — test-fresh 在沒有受檢指令時略過(exit 200),有指令時照舊判定.
# Run: bash tests/test_test_fresh_no_command.sh
#
# test-fresh 判的是「commit 當下的測試痕跡」(.asp-test-result.json,本機產物、不入版控)。
# commit hook(pretooluse-ship-gate.sh)一律帶 ASP_GATE_COMMAND 呼叫 .asp/gate.sh;
# CI 沒有那個指令,也不會有那份痕跡。**沒有指令而且沒有痕跡檔**時回 200(gate 的 skip
# 契約),讓排在後面的 vendor-verify 在 CI 上跑得到。只要痕跡檔在(手動跑 gate、
# /asp:merge 的前置閘),不論有沒有指令都照舊判:passed=false 與過期的痕跡仍是紅。
set -uo pipefail
source "$(dirname "$0")/lib/common.sh"

ASP_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CHECK="$ASP_ROOT/.asp/checks/test-fresh.sh"
command -v jq  >/dev/null 2>&1 || { echo "jq 缺，跳過";  exit 0; }
command -v git >/dev/null 2>&1 || { echo "git 缺，跳過"; exit 0; }

mk_test_dir test-fresh-no-command
R="$TEST_DIR/r"
mkdir -p "$R"
git -C "$R" init -q
git -C "$R" config user.email t@t; git -C "$R" config user.name t
echo a > "$R/a"; git -C "$R" add a
git -C "$R" -c commit.gpgsign=false commit -qm init

echo "T1: 沒有 ASP_GATE_COMMAND、沒有測試痕跡 → 略過(200)並說明"
out="$(env -u ASP_GATE_COMMAND ASP_GATE_PROJ="$R" bash "$CHECK" 2>&1)"; rc=$?
[ "$rc" -eq 200 ] && pass "exit 200" || fail "應回 200,實際 $rc"
grep -q 'test-fresh' <<<"$out" && grep -q '略過' <<<"$out" \
  && pass "輸出點名 test-fresh 並寫明略過" || fail "略過時沒有說明:$out"

echo "T2: ASP_GATE_COMMAND 為空字串 → 同樣略過"
ASP_GATE_COMMAND="" ASP_GATE_PROJ="$R" bash "$CHECK" >/dev/null 2>&1; rc=$?
[ "$rc" -eq 200 ] && pass "exit 200" || fail "應回 200,實際 $rc"

echo "T3: 有受檢指令、沒有測試痕跡 → 仍判紅(commit 閘不變)"
ASP_GATE_COMMAND='git commit -m x' ASP_GATE_PROJ="$R" bash "$CHECK" >/dev/null 2>&1; rc=$?
[ "$rc" -eq 1 ] && pass "exit 1" || fail "應回 1,實際 $rc"

echo "T4: 有受檢指令、痕跡 passed 且不舊於 index → 放行"
echo '{"passed": true}' > "$R/.asp-test-result.json"
ASP_GATE_COMMAND='git commit -m x' ASP_GATE_PROJ="$R" bash "$CHECK" >/dev/null 2>&1; rc=$?
[ "$rc" -eq 0 ] && pass "exit 0" || fail "應回 0,實際 $rc"

echo "T5: 有受檢指令、痕跡 passed=false → 判紅"
echo '{"passed": false}' > "$R/.asp-test-result.json"
ASP_GATE_COMMAND='git commit -m x' ASP_GATE_PROJ="$R" bash "$CHECK" >/dev/null 2>&1; rc=$?
[ "$rc" -eq 1 ] && pass "exit 1" || fail "應回 1,實際 $rc"

echo "T6: 沒有受檢指令,但有痕跡且 passed=false → 照舊判紅(有痕跡就有判定對象)"
echo '{"passed": false}' > "$R/.asp-test-result.json"
env -u ASP_GATE_COMMAND ASP_GATE_PROJ="$R" bash "$CHECK" >/dev/null 2>&1; rc=$?
[ "$rc" -eq 1 ] && pass "exit 1" || fail "應回 1,實際 $rc"

echo "T7: 沒有受檢指令,痕跡 passed 但舊於 index(stale)→ 照舊判紅"
echo '{"passed": true}' > "$R/.asp-test-result.json"
touch -d '2001-01-01 00:00:00' "$R/.asp-test-result.json"
env -u ASP_GATE_COMMAND ASP_GATE_PROJ="$R" bash "$CHECK" >/dev/null 2>&1; rc=$?
[ "$rc" -eq 1 ] && pass "exit 1" || fail "應回 1,實際 $rc"

echo "T8: 沒有受檢指令,痕跡 passed 且不舊於 index → 放行(0,不是略過)"
echo '{"passed": true}' > "$R/.asp-test-result.json"
env -u ASP_GATE_COMMAND ASP_GATE_PROJ="$R" bash "$CHECK" >/dev/null 2>&1; rc=$?
[ "$rc" -eq 0 ] && pass "exit 0" || fail "應回 0,實際 $rc"

echo "T9: 渲染物 .asp/gate.sh 在沒有受檢指令、沒有痕跡時不因 test-fresh 中止,vendor-verify 跑得到且通過"
G="$TEST_DIR/g"
git clone -q "$ASP_ROOT" "$G" 2>/dev/null
cp "$CHECK" "$G/.asp/checks/test-fresh.sh"          # 受測的是工作樹上的這一份
rm -f "$G/.asp-test-result.json"
out="$(cd "$G" && env -u ASP_GATE_COMMAND -u ASP_GATE_PROJ -u ASP_GATE_HOME bash .asp/gate.sh 2>&1)"; rc=$?
[ "$rc" -eq 0 ] && pass "gate rc=0" || fail "gate 應回 0,實際 $rc:$out"
grep -q '^⏭  test-fresh' <<<"$out" && pass "test-fresh 印略過行" || fail "沒有 test-fresh 的略過行:$out"
grep -q '^✅ vendor-verify' <<<"$out" && pass "vendor-verify 通過(✅)" || fail "vendor-verify 沒有通過:$out"

echo "T10: 同一份 gate,沒有受檢指令但有 passed=false 的痕跡 → test-fresh 判 BLOCKER"
echo '{"passed": false}' > "$G/.asp-test-result.json"
out="$(cd "$G" && env -u ASP_GATE_COMMAND -u ASP_GATE_PROJ -u ASP_GATE_HOME bash .asp/gate.sh 2>&1)"; rc=$?
[ "$rc" -ne 0 ] && pass "gate 非零" || fail "gate 應判紅:$out"
grep -q 'BLOCKER test-fresh' <<<"$out" && pass "BLOCKER test-fresh" || fail "沒有判 BLOCKER:$out"

echo ""
echo "════════════════════════════════"
echo "Results: ${PASS}/${TOTAL} passed, ${FAIL} failed"
echo "════════════════════════════════"
[ "$FAIL" -eq 0 ] && exit 0 || exit 1
