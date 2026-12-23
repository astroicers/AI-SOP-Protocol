#!/usr/bin/env bash
# pretooluse-ship-gate.sh — PreToolUse commit 閘（SPEC-013 / ADR-020）
#
# 攔截「指令位置的 git commit」（含帶前綴與包裝字的形態，見下方 #127 段）；若無新鮮測試痕跡（.asp-test-result.json passed
# 且 mtime ≥ .git/index）且未走 escape hatch → 輸出 permissionDecision:deny（FC-002
# 方式 A）擋下 commit，提示先跑 /asp-ship。把「commit 前跑測試」（asp-ship Step 1，
# 最高後果步驟）從散文升硬強制（ADR-020 遺忘威脅）。
#
# 誠實邊界：擋的是「連 make test 都沒跑」，非完整 10 步 ship（Steps 2-9 仍自律）。
# 死鎖防護：escape hatch（ASP_SHIP_OK=1）+ fail-open（jq 缺/異常 → 放行）。
# 本腳本受 Iron Rule A 保護（改它即繞過 → session-audit 偵測）。

set -uo pipefail

# ── 字串處理固定在 C locale(#133 複審第 2 輪)──
# bash 在 UTF-8 locale 下對「含多位元組字元的長字串」做全域取代(`${x//…/…}`)是平方級:
# `git commit -m x;` 加 262000 個分號、結尾一個中文字,UTF-8 下 524 秒才判完,C 下不到 2 秒
# (複審實測)。hook 逾時不擋(見下方 _MAX_STEPS 的註解),所以這是繞過面。固定 C locale 之後
# 字串一律逐位元組處理,長度以位元組計。**有一類判定會因此改變**:UTF-8 locale 下
# `[[:space:]]` 認得 Unicode 空白(全形空白 U+3000 等),C locale 下只認 ASCII 的六個——
# `git<全形空白>commit` 在 main 上(hook 行程是 UTF-8 時)會擋,固定 C 之後不擋(#133 複審第 3 輪)。
# 所以同一道指令照三種「什麼算空白」的讀法各判一次、任一種判成 commit 就算,見下方
# _UNI_SPACES_GLIBC / _UNI_SPACES_EXTRA 那一段。
# 原本的 locale 存起來,交給 gate 時還它(gate 與它的檢查不該因此換 locale)。
_LC_ALL_WAS_SET="${LC_ALL+x}"; _LC_ALL_ORIG="${LC_ALL-}"
export LC_ALL=C

# ── fail-open：jq 缺 → 放行（defer），強制力讓位於可用性 ──
command -v jq >/dev/null 2>&1 || { echo "[ASP] pretooluse-ship-gate: jq 缺，fail-open 放行" >&2; exit 0; }

INPUT=$(cat 2>/dev/null) || exit 0
COMMAND=$(printf '%s' "$INPUT" | jq -r '.tool_input.command // ""' 2>/dev/null) || exit 0
[ -n "$COMMAND" ] || exit 0

# ── 只攔「指令位置」的 git commit，避免字串內誤判 ──
# 指令以 ; & | 與換行切段（不解析引號——與修前的 regex 同一個粗細，寧可多攔）。每一段先剝掉
# 「指令位置上、git 之前」的東西，再看剩下的是不是 `git [全域選項…] commit`（issue #127）：
#   - 群組起頭 `(`、`{`、`!`
#   - 環境變數賦值 `NAME=value`（值可帶單/雙引號）
#   - 包裝字：env（含 -i、-u NAME、-C DIR 等選項）、sudo（含選項）、rtk、command、nohup、time、exec、builtin
#   - git 可寫成路徑（/usr/bin/git）；git 與子命令之間的全域選項（-C <dir>、-c <k=v>、--no-pager…）跳過
# 修前只有一條 regex，要求 git 在行首或 ;&| 之後：`X=1 git commit`、`sudo git commit`、
# `git -C d commit` 一律不攔，commit 閘根本沒跑。做法參考 asp-ng 上游 git-guard 的包裝前綴剝離。
# 仍然不攔的（已知缺口，**非窮舉**；tests/test_ship_gate_prefix.sh E 段釘住現況）：
#   - 指令藏在另一層字串或由別的程式組出來：`sh -c "…"`、`bash -c '…'`、`eval "…"`、`xargs git commit`、`$(…)`
#   - shell 關鍵字開頭的段：`if …; then git commit …; fi`、`for … do`、`while … do`（then/do/else 沒有剝）
#   - 沒列在上面的包裝字：`nice`、`timeout`、`stdbuf`、`ionice`、`rtk proxy` / `rtk run` 等
#   - 別名當子命令（`git -c alias.x=commit x`）、賦值的值含空白的指令替換（`X=$(echo a b) git commit`）
#   - `git` 與子命令被反斜線接換行拆成兩行
# 會**多攔**的（切段不解析引號與 heredoc）：多行字串或 heredoc 裡，某一行（含有縮排的行）以
# `git commit` 開頭時會被當成一段 commit——寫文件、`gh pr create --body`、多行 commit 訊息都可能碰到；
# 只在沒有新鮮測試痕跡時發作。訊息內文有這種行時，前綴的逃生口也會因「不是每一段都帶」而不成立，
# 出路：先跑測試留痕；或把多行內文移出指令字串（`gh pr create --body-file <檔>`、`git commit -F <檔>`）。
# 在 hook 行程的環境設 ASP_SHIP_OK=1 也可以，但那要由啟動 session 的人設，agent 自己做不到。
#
# 逃生口寫在指令前綴（`ASP_SHIP_OK=1 git commit …`）時，那個賦值在指令字串裡、不在本 hook 的環境裡。
# 修前它是靠上面那條 regex 漏接而放行的，不留 bypass 紀錄；現在由這裡認出來，交給下方的逃生口段留痕。
# 一道指令裡有多段 commit 時，每一段都要帶 ASP_SHIP_OK=1 才算逃生口。
# 前綴或選項多到用完取字預算的段(見 _MAX_STEPS)一律當成不帶逃生口的 commit——那種段前綴的
# ASP_SHIP_OK=1 無效,出路是先跑測試留痕或把指令縮短。
# regex 裡的引號用變數帶進去:GNU 的 ERE 把 \' 當成「字串結尾」,不能用反斜線跳脫引號。
_SQ="'"; _DQ='"'
_QWORD="(${_SQ}[^${_SQ}]*${_SQ}|${_DQ}[^${_DQ}]*${_DQ}|[^[:space:]${_SQ}${_DQ}])"
_WORD_RE="^(${_QWORD}+)([[:space:]]+(.*))?\$"
_ASSIGN_RE="^([A-Za-z_][A-Za-z0-9_]*)\\+?=(${_QWORD}*)([[:space:]]+(.*))?\$"
_COMMIT_RE="^commit"     # 純前綴,與修前的 regex 相同;regex 一律經變數(bash 3.2 對行內 regex 字面值的引號規則不同)
_W=""; _REST=""
_pop_word(){ # $1=字串 → _W=第一個 shell 字（保留引號）、_REST=其餘；空字串回 1
  local s="$1"
  s="${s#"${s%%[![:space:]]*}"}"
  if [[ "$s" =~ $_WORD_RE ]]; then _W="${BASH_REMATCH[1]}"; _REST="${BASH_REMATCH[4]}"; return 0; fi
  # 引號在這一段裡不成對（被分隔符切開、或含反斜線跳脫的引號）→ 上面的 regex 取不出字。
  # 不能因此當成「沒有字」：`git commit>"a;b"` 切段後是 `git commit>"a`，取字失敗就把整段判成
  # 不是 commit，而修前的 regex 會擋（#128 複審第 2 輪 F1）。退回以空白切字，引號當普通字元。
  if [ -n "$s" ]; then
    _W="${s%%[[:space:]]*}"; _REST="${s#"$_W"}"; _REST="${_REST#"${_REST%%[![:space:]]*}"}"
    return 0
  fi
  _W=""; _REST=""; return 1
}
# 一段指令的**取字預算**:主迴圈每一圈、四個內層迴圈(env / sudo / 其他包裝字的選項、git 的
# 全域選項)每取一個字,都從同一個計數扣。每取一個字都要對剩下的整串跑一次 regex,所以一段的
# 耗時是「取字次數 × 取一次的成本」;次數有硬上限。取一次的成本對一般的段隨長度成長,但對
# **單一個巨字**(沒有空白也沒有分隔符)是平方級。平方級**不在 regex**(6.5 萬位元組的巨字上
# 兩條 regex 成功或失配都在 0.01 秒內),在 bash 的樣式型參數展開:`_pop_word` 退回切字時的
# `${s#"$_W"}`(6.5 萬位元組約 3 秒)、`_git_sub` 的 `${w##*/}`(約 1.4 秒)、以及開頭剝空白的
# `${s#"${s%%[![:space:]]*}"}`(對一長串空白,約 3 秒)。引號不成對的巨字比成對的慢,是因為
# 它每種讀法多走幾次退回切字。把它封住的是下面的長度上限,不是這個預算。數字見那裡
# (#137 複審第 2 輪 N2 更正:先前這裡把平方級歸給 regex,是錯的)。
# 沒有上限時是平方級(`sudo` 接 16000 個選項字要一分鐘上下);各迴圈各自設上限也不夠——
# 主迴圈可剝 64 個包裝字、每個再各帶 63 個選項,相乘後一段仍可取約 8000 次字(#133 複審第 1 輪 F1)。
# 這件事要緊是因為 Claude Code 的 PreToolUse command hook 逾時後**不擋**工具呼叫(預設時限
# 600 秒;.asp-fact-check.md FC-016)。
# 預算用完就不再剝,這一段當成 commit 處理(fail-closed),而且**不算帶逃生口**:前綴的
# `ASP_SHIP_OK=1` 對這種段無效(沒剝完就不知道它後面是什麼)。正常指令離這個數很遠。
_MAX_STEPS=64
_SEG_OK=0
_SEG_OVER=0   # 這一段是因為預算用完才被當成 commit(deny 訊息據此不建議無效的逃生口前綴)
_segment_is_commit(){ # $1=一段指令；是 git commit → 回 0，並設 _SEG_OK（這一段前綴帶 ASP_SHIP_OK=1 與否）
  local s="$1" v w steps=0
  _SEG_OK=0; _SEG_OVER=0
  while :; do
    # 預算用完還沒剝完——不猜，當成 commit 處理（fail-closed；正常指令到不了這裡）
    steps=$((steps+1)); if [ "$steps" -gt "$_MAX_STEPS" ]; then _SEG_OK=0; _SEG_OVER=1; return 0; fi
    s="${s#"${s%%[![:space:]]*}"}"
    case "$s" in '('*|'{'*|'!'*) s="${s:1}"; continue ;; esac
    if [[ "$s" =~ $_ASSIGN_RE ]]; then
      if [ "${BASH_REMATCH[1]}" = "ASP_SHIP_OK" ]; then
        v="${BASH_REMATCH[2]}"; v="${v//\"/}"; v="${v//\'/}"
        if [ "$v" = "1" ]; then _SEG_OK=1; else _SEG_OK=0; fi
      fi
      s="${BASH_REMATCH[5]}"; continue
    fi
    _pop_word "$s" || return 1
    case "$_W" in
      env)
        s="$_REST"
        while _pop_word "$s"; do
          steps=$((steps+1)); if [ "$steps" -gt "$_MAX_STEPS" ]; then _SEG_OK=0; _SEG_OVER=1; return 0; fi
          case "$_W" in
            -u|-C|-S|--unset|--chdir|--split-string) s="$_REST"; _pop_word "$s" && s="$_REST" ;;
            -*) s="$_REST" ;;
            *) break ;;
          esac
        done
        continue ;;
      sudo)
        s="$_REST"
        while _pop_word "$s"; do
          steps=$((steps+1)); if [ "$steps" -gt "$_MAX_STEPS" ]; then _SEG_OK=0; _SEG_OVER=1; return 0; fi
          case "$_W" in
            -u|-g|-h|-p|-C|-D|-R|-T|-U|--user|--group|--host|--prompt|--chdir) s="$_REST"; _pop_word "$s" && s="$_REST" ;;
            -*) s="$_REST" ;;
            *) break ;;
          esac
        done
        continue ;;
      rtk|command|nohup|time|exec|builtin)
        w="$_W"; s="$_REST"
        while _pop_word "$s"; do
          steps=$((steps+1)); if [ "$steps" -gt "$_MAX_STEPS" ]; then _SEG_OK=0; _SEG_OVER=1; return 0; fi
          case "$_W" in
            -v|-V) [ "$w" = "command" ] && return 1; s="$_REST" ;;   # `command -v git …` 是查詢，不執行
            -*) s="$_REST" ;;
            *) break ;;
          esac
        done
        continue ;;
    esac
    break
  done
  _pop_word "$s" || return 1
  # 比對前把引號與反斜線拿掉：`"git" commit`、`g\it commit` 在 shell 眼裡都是 git commit
  w="${_W//[\"\'\\]/}"
  [ "${w##*/}" = "git" ] || return 1
  s="$_REST"
  while _pop_word "$s"; do
    steps=$((steps+1)); if [ "$steps" -gt "$_MAX_STEPS" ]; then _SEG_OK=0; _SEG_OVER=1; return 0; fi
    case "$_W" in
      -C|-c|--git-dir|--work-tree|--namespace|--exec-path|--super-prefix|--config-env) s="$_REST"; _pop_word "$s" && s="$_REST" ;;
      -*) s="$_REST" ;;
      *) break ;;
    esac
  done
  # 子命令以**純前綴**判定：去掉引號與反斜線後，只要以 `commit` 開頭就算——與修前的 regex
  # （`git[[:space:]]+commit`）完全同一個判準，所以這一處對修前沒有任何放寬。
  #   - `commit>log`、`commit</dev/null`、`commit""`、`commit$X`、`commit)`、`commit\`：黏著字元的 commit。
  #   - `commit-tree`：會建立 commit 物件，配 `update-ref` 即可不經 pre-commit hook 推進分支。
  #   - 名字以 commit 開頭的自訂別名（`alias.commit-all = commit -a`）：在真的 git 上就是 commit。
  #   - `commit-graph`、`committed`、`commit_x`：不會產生 commit，擋它們是多攔——修前就擋，維持不變。
  # 前兩版在這裡各放寬過一次（第 1 版全等比對、第 2 版排除英數與 `-`、`_`），都是複審找到的。
  # 取不出字的情形（引號在本段內不成對）由 _pop_word 退回以空白切字，不會走到空字串。
  w="${_W//[\"\'\\]/}"
  [[ "$w" =~ $_COMMIT_RE ]]
}
# 分段用 bash 自己的字串取代，不經 sed：`sed 's/…/\n/'` 把替換字串裡的 \n 當換行是 GNU 的行為，
# BSD sed（macOS）不保證；那裡若不換行，`git add . && git commit` 會被當成一段而放行。
_NL=$'\n'
_COMMIT_SEGS=0
# Unicode 空白:hook 固定在 C locale,`[[:space:]]` 只認 ASCII;而 main 的 hook 跟著行程的 locale 走,
# UTF-8 下把一部分 Unicode 空白也當空白。「什麼算空白」因此沒有唯一答案,而每一種答案都可能讓某
# 道指令變成 commit(`git<全形空白>commit`),也可能讓它變成不是(`ls<空白>/usr/bin/git commit`
# 把那個空白當字的一部分時,整個字的路徑尾段是 git)。做法:**同一道指令照三種讀法各判一次,任何
# 一種判成 commit 就算 commit**——只會比其中任何一種更嚴,不會更鬆:
#   1. 原樣(Unicode 空白都不是空白)= main 在 C locale 下的讀法
#   2. glibc 的 C.UTF-8 當成空白的 15 個碼位換成 ASCII 空白 = main 在 UTF-8(glibc)下的讀法
#      (2026-12-23 以 glibc 2.35 逐碼位量過 U+0080–U+2FFFF)
#   3. Unicode 標準空白類(White_Space)裡 ASCII 以外的 19 個碼位全換
#      U+0085、U+00A0、U+1680、U+2000–U+200A、U+2028、U+2029、U+202F、U+205F、U+3000
# 換的只是判讀用的副本;交給 gate 的與量長度的仍是原字串。別的 libc 或 locale(macOS、musl、
# en_US.UTF-8…)認的集合可能介於其間,沒有量。零寬字元(U+200B、U+FEFF)不是空白,不換。
# 指令裡沒有這些位元組時(絕大多數)只判第一種,不多付成本。
_UNI_SPACES_GLIBC=($'\xe1\x9a\x80' $'\xe2\x80\x80' $'\xe2\x80\x81' $'\xe2\x80\x82' $'\xe2\x80\x83' $'\xe2\x80\x84'
                   $'\xe2\x80\x85' $'\xe2\x80\x86' $'\xe2\x80\x88' $'\xe2\x80\x89' $'\xe2\x80\x8a' $'\xe2\x80\xa8'
                   $'\xe2\x80\xa9' $'\xe2\x81\x9f' $'\xe3\x80\x80')
_UNI_SPACES_EXTRA=($'\xc2\x85' $'\xc2\xa0' $'\xe2\x80\x87' $'\xe2\x80\xaf')
# 整道指令的長度上限,**以位元組計**(本 hook 固定在 C locale,`${#COMMAND}` 數的是位元組;
# 一個中日韓字佔 3 個位元組)。超過就不分段、不判讀,整道當成一段不帶逃生口的 commit(fail-closed)。
#
# 為什麼是 65536(#136;原本 262144):取字預算管的是一段之內的次數,但取一次字的成本對
# 單一個巨字是平方級(在參數展開,不在 regex;見取字預算那段註解)。量到最慢的形是「引號不成對的巨字」加兩種 Unicode 空白
# (三種讀法各跑一次):
#   - 26 萬位元組(舊上限以內):`env '<26 萬個 x><全形空白><NBSP>` 三種讀法 CPU 724 秒、牆鐘
#     859 秒(#137 第 1 輪複審實測)——超過 hook 的 600 秒時限,而逾時不擋(FC-016)。
#   - 6.5 萬位元組(新上限邊上):同一個形 43 秒;一種讀法 11 秒。
#   量測機器:Intel i7-14700K(24 執行緒)、WSL2 上的 Ubuntu 22.04、bash 5.1.16,當時 load
#   average 30 到 50(同機有別的工作在跑),各量一次;閒置的機器會快、慢的機器會慢。
# 平方級沒有消掉,只是上限降到四分之一、最壞耗時降到約十六分之一。沒有窮舉更慢的形。
# 把那幾道參數展開換成線性寫法另記 #138。
# 對誤擋的影響:2026-12-23 一台開發機約 20 萬道 Bash 指令的紀錄裡,沒有一道超過 65536 位元組。
#
# **超過上限的實際效果**:沒有新鮮測試痕跡就擋。65536 到約 128 KB 之間 gate 起得來,有
# 新鮮痕跡時會放行;再長的話有痕跡也擋——下面把整道指令放進環境變數交給 gate,Linux 上單一環境變數超過
# 約 128 KB 時 gate 起不來(argument list too long),那被當成沒過(別的平台的限制不同,沒有
# 實測)。會碰到的是把大檔內容直接寫在指令字串裡(heredoc)的情形,出路是把內容移到檔案。
# 前綴的 ASP_SHIP_OK=1 對這種指令無效;唯一的例外是 hook 行程自己的環境設了 ASP_SHIP_OK=1
# (由啟動 session 的人設),那照舊放行並留 bypass 紀錄。
_MAX_CMD_LEN=65536
_OVER_LEN=0; _OVER_SEGS=0; _RAW_COMMITS=0
_ALL_OK=1     # 每一種讀法裡,每一段 commit 都帶 ASP_SHIP_OK=1 → 才算逃生口
_judge_pass(){ # $1=判讀用的字串;累加 _COMMIT_SEGS / _OVER_SEGS,有任何一段 commit 不帶逃生口就把 _ALL_OK 歸零
  local _seg
  while IFS= read -r _seg; do
    [ -n "$_seg" ] || continue            # 空段(連續的分隔符)不必進判讀
    if _segment_is_commit "$_seg"; then
      _COMMIT_SEGS=$((_COMMIT_SEGS+1))
      [ "$_SEG_OK" = "1" ] || _ALL_OK=0
      [ "$_SEG_OVER" = "1" ] && _OVER_SEGS=$((_OVER_SEGS+1))
    fi
  done <<<"${1//[;&|]/$_NL}"
}
if [ "${#COMMAND}" -gt "$_MAX_CMD_LEN" ]; then
  _COMMIT_SEGS=1; _OVER_LEN=1; _ALL_OK=0; _RAW_COMMITS=1
else
  _judge_pass "$COMMAND"
  _RAW_COMMITS="$_COMMIT_SEGS"      # 原樣讀(第一種讀法)判出的 commit 段數
  case "$COMMAND" in
    *$'\xc2'*|*$'\xe1'*|*$'\xe2'*|*$'\xe3'*)      # 有這幾個起始位元組才可能含 Unicode 空白
      _JUDGE="$COMMAND"
      for _u in "${_UNI_SPACES_GLIBC[@]}"; do _JUDGE="${_JUDGE//"$_u"/ }"; done
      if [ "$_JUDGE" != "$COMMAND" ]; then _judge_pass "$_JUDGE"; fi
      _JUDGE2="$_JUDGE"
      for _u in "${_UNI_SPACES_EXTRA[@]}"; do _JUDGE2="${_JUDGE2//"$_u"/ }"; done
      if [ "$_JUDGE2" != "$_JUDGE" ]; then _judge_pass "$_JUDGE2"; fi ;;
  esac
fi
[ "$_COMMIT_SEGS" -gt 0 ] || exit 0
# 只因第二、三種讀法(把 Unicode 空白當空白)才判成 commit 的指令:原樣讀時它不是 commit,shell
# 也不會真的執行 git commit(`git<全形空白>commit` 在 shell 眼裡是一個字)。這一類照擋(不比 main
# 鬆),但**前綴的 ASP_SHIP_OK=1 不算逃生口、不記 bypass**(#136):那筆 bypass 記的會是一道
# 根本沒有發生的 commit。訊息另給(見檔尾)。hook 行程環境的 ASP_SHIP_OK=1 不受影響。
_ALT_ONLY=0
[ "$_RAW_COMMITS" -eq 0 ] && _ALT_ONLY=1
_PREFIX_SHIP_OK=0
[ "$_ALL_OK" = "1" ] && [ "$_ALT_ONLY" = "0" ] && _PREFIX_SHIP_OK=1

# ── 解析 commit 實際所在的 git worktree 頂層（#72）──
# worktree session 下 CLAUDE_PROJECT_DIR 常指向主工作樹 → 檢查錯 repo 的 trace/index
# （誤擋或恆放行）。修法：CLAUDE_PROJECT_DIR 仍是強信任錨；**僅當** cwd 是「與其同一
# superproject」的 worktree（絕對 git-common-dir 相等）才改用 cwd 的 worktree 頂層——
# 這杜絕 cd 進無關 repo 放 planted-trace 的無聲繞過（安全審查 #1）。未設 CLAUDE_PROJECT_DIR
# （非標準環境）才退回 cwd 的 git 頂層再退回 cwd。
# 信任假設：本 hook 進程的環境未被 ambient 設 GIT_DIR/GIT_COMMON_DIR/GIT_WORK_TREE——
# 若被設，rev-parse 解析會被導向，可繞過 superproject 血緣比對。Claude Code 的 Bash 工具
# 每次呼叫的 env 不跨呼叫留存（指令字串只被本 hook 當字串讀、不執行）→ 單次 commit 無法注入；
# 屬既有威脅類別（等同能改 hook 本身，已由 Iron Rule A 另行涵蓋）。
# ── worktree 解析共用 lib（SPEC-017 DP1=b：_abs_common_dir 單一真相在 lib，與 session-audit 共用）──
# lib 缺（舊 checkout / 部分安裝）→ stub 印空 → 下方血緣比對不成立 → PROJ 守 CLAUDE_PROJECT_DIR
# （graceful degrade 回 pre-#72 行為：不 crash、不信 planted）。lib 受 Iron Rule A hash 保護。
# lib 與本 hook 同 repo ship → 先以 hook 自身位置解析，再退 CLAUDE_PROJECT_DIR / HOME 安裝點。
for _WT_LIB in "$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd)/../scripts/lib/worktree.sh" \
               "${CLAUDE_PROJECT_DIR:-.}/.asp/scripts/lib/worktree.sh" \
               "${HOME}/.claude/asp/scripts/lib/worktree.sh"; do
    # shellcheck source=/dev/null
    [ -f "$_WT_LIB" ] && . "$_WT_LIB" && break
done
command -v _abs_common_dir >/dev/null 2>&1 || _abs_common_dir(){ :; }
_CWD="$(printf '%s' "$INPUT" | jq -r '.cwd // "."' 2>/dev/null)"
_CPD="${CLAUDE_PROJECT_DIR:-}"
if [ -n "$_CPD" ]; then
  PROJ="$_CPD"
  _CWD_TOP="$(git -C "$_CWD" rev-parse --show-toplevel 2>/dev/null)"
  if [ -n "$_CWD_TOP" ] && [ "$_CWD_TOP" != "$_CPD" ]; then
    _cwd_common="$(_abs_common_dir "$_CWD")"
    if [ -n "$_cwd_common" ] && [ "$_cwd_common" = "$(_abs_common_dir "$_CPD")" ]; then
      PROJ="$_CWD_TOP"              # cwd 確為同 superproject 的 worktree → 用它
    fi
  fi
else
  PROJ="$(git -C "$_CWD" rev-parse --show-toplevel 2>/dev/null)"
  [ -n "$PROJ" ] || PROJ="$_CWD"
fi
METRICS_FILE="${ASP_METRICS_FILE:-$HOME/.claude/asp/metrics/rule-hits.jsonl}"

write_metric(){ # $1=action(pass|block|bypass)
  local line
  line=$(jq -cn --arg ts "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --arg p "$(basename "$PROJ")" \
    --arg r "SHIP-GATE" --arg a "$1" '{ts:$ts,project:$p,rule_id:$r,action:$a}' 2>/dev/null) || return 0
  { mkdir -p "${METRICS_FILE%/*}" && printf '%s\n' "$line" >>"$METRICS_FILE"; } 2>/dev/null || true
}

# ── escape hatch：誠實留痕（非無聲跳過） ──
# 兩個來源都認：本 hook 行程的環境變數，或指令字串前綴的 `ASP_SHIP_OK=1`（見上方，#127）。
if [ "${ASP_SHIP_OK:-}" = "1" ] || [ "$_PREFIX_SHIP_OK" = "1" ]; then
  write_metric bypass
  exit 0
fi

# ── 檢查本體：單一事實源（P0-5 薄包裝；asp-ng ADR-000 §7）──
# 新鮮度邏輯已抽至 asp-gate.yaml → 渲染物 .asp/gate.sh（.asp/checks/test-fresh.sh，逐行保留）。
# 本 hook 只留攔截/worktree 解析/escape hatch/metrics 骨架；擴充檢查＝改 asp-gate.yaml
# 後以 asp-ng 的 `asp render gate` 重渲染，不改本檔。
ASP_HOME="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." 2>/dev/null && pwd)"   # repo 頂層（.asp/hooks/ 上兩層）
GATE="$ASP_HOME/.asp/gate.sh"
if [ ! -f "$GATE" ]; then
  # 渲染物缺（部分安裝/舊 checkout）→ fail-open，與 jq 缺同哲學：強制力讓位於可用性
  echo "[ASP] pretooluse-ship-gate: gate 渲染物缺（$GATE），fail-open 放行" >&2
  exit 0
fi
_run_gate(){ # 以呼叫端原本的 locale 跑 gate(本 hook 自己固定在 C,見檔頭)
  if [ -n "$_LC_ALL_WAS_SET" ]; then
    LC_ALL="$_LC_ALL_ORIG" ASP_GATE_HOME="$ASP_HOME" ASP_GATE_PROJ="$PROJ" ASP_GATE_COMMAND="$COMMAND" bash "$GATE"
  else
    env -u LC_ALL ASP_GATE_HOME="$ASP_HOME" ASP_GATE_PROJ="$PROJ" ASP_GATE_COMMAND="$COMMAND" bash "$GATE"
  fi
}
if _run_gate >/dev/null 2>&1; then
  write_metric pass
  exit 0
fi

# ── 無/stale 測試痕跡 → deny ──
write_metric block
# 訊息照實給出路:超限的指令與段,前綴的 ASP_SHIP_OK=1 無效(見上方 _MAX_CMD_LEN、_MAX_STEPS),不建議它。
if [ "$_OVER_LEN" = "1" ]; then
  _REASON="ASP commit 閘：指令超過 ${_MAX_CMD_LEN} 位元組（一個中文字算 3 個），不判讀內容、一律當成 commit 處理：沒有新鮮測試痕跡就擋（超過約 128 KB 時有痕跡也擋）。請把內容寫到檔案再執行（例如 git commit -F <檔>、gh pr create --body-file <檔>、把 heredoc 的內容先寫成檔）。指令前綴的 ASP_SHIP_OK=1 對超長指令無效。"
# 預算用完的那一句排在 Unicode 空白那一句之前:一段在某一種讀法下預算用完時,它不是因為「讀成
# git commit」才被擋,叫人把空白換掉也沒有用(#137 複審 F5)。
elif [ "$_OVER_SEGS" -gt 0 ]; then
  _REASON="ASP commit 閘：指令裡有一段的前綴或選項太多（包裝字、賦值、選項合計約 60 個字以上），剝不完就當成 commit，而 commit 前未見新鮮測試痕跡（.asp-test-result.json）。請先跑 /asp-ship 或 make test，或把那一段縮短。指令前綴的 ASP_SHIP_OK=1 對這種段無效。"
elif [ "$_ALT_ONLY" = "1" ]; then
  _REASON="ASP commit 閘：這道指令裡 git 與子命令之間（或指令開頭）有 Unicode 空白字元（例如全形空白、不換行空白）。把它當成空白來讀時這是一道 git commit，而 commit 前未見新鮮測試痕跡（.asp-test-result.json）；shell 實際上不會把它當成 git commit 執行。請把那個字元換成一般的空白再下指令，或先跑 /asp-ship 或 make test。指令前綴的 ASP_SHIP_OK=1 對這一類無效。"
else
  _REASON="ASP commit 閘：commit 前未見新鮮測試痕跡（.asp-test-result.json）。請先跑 /asp-ship 或 make test 再 commit；若確認要跳過，用 ASP_SHIP_OK=1 git commit ...（會留 bypass 遙測）。"
fi
jq -cn --arg r "$_REASON" '{hookSpecificOutput:{hookEventName:"PreToolUse",permissionDecision:"deny",permissionDecisionReason:$r}}'
exit 0
