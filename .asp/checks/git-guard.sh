#!/usr/bin/env bash
# .asp/checks/git-guard.sh — 本地毀資料護欄檢查本體(asp-gate.yaml id: git-guard)
#
# 血緣:v4 pretooluse-git-guardrails.sh(SPEC-016 / ADR-030)M0/M1 謂詞逐行遷出
# (asp-ng issue #32 G1 裁定:檢查本體入單一事實源,hook 留薄觸發器)。
#
# 用法:git-guard.sh [受檢指令]
#   受檢指令取位置參數,次取 env ASP_GATE_COMMAND;兩者皆缺 → exit 200(skip 契約:
#   gate 在 commit 情境以 ASP_GATE_COMMAND 傳入;無指令可驗即自跳過)。
#
# 判定(正向表列,命中下列十類毀滅性 git 即 exit 1 並印命中謂詞):
#   〔本地〕reset --hard|clean(force 且非 dry-run/interactive)|branch 強制刪除|
#   checkout 丟工作區(-f/--/<ref> <pathspec>/.)|restore 丟工作區|
#   switch 強制(-C/-f/--discard-changes)|stash clear/drop|
#   worktree remove --force|rm --force
#   〔遠端〕push 強制(--force/-f/refspec 前綴 +)/刪除遠端分支(--delete/-d/:branch/
#           --mirror/--prune)/直推預設分支(第十類,2026-09-05 新增;+/--mirror/--prune
#           三形態 2026-09-08 補;見 _pred_push)
#   〔hook 繞過〕`--no-verify`(任何子命令;commit 另認 `-n`)/全域 `-c core.hooksPath=`
#           與 `include.path=` / `includeIf.*.path=`(含 `--config-env=`)/
#           `git config … core.hooksPath <值>`(第十一類,2026-10-18,#1017;見 _pred_no_verify)。
#           同段 `alias.*` 或 `help.autocorrect` 本身**不**擋:它們只讓子命令名不可信,於是
#           (a)`-c core.hooksPath=/dev/null` 的讀取豁免不成立、(b)`-n` 一律當 commit 的 `-n` 認
#           (#1050、#1059 複審)。`git -c alias.ci=commit ci -m x` 這種不帶 hook 繞過的形照舊放行
#   通過 → exit 0。超長(>8192)→ **截斷至上限後照常分析**,並印一行警示(GG-SEC-01:
#   純 bash tokenizer O(n²),上限防 DoS。不是略過——略過在 gate 語境等於綠燈,尾隨長註解
#   即可繞過)。**只分析前 8192 字,截斷點之後的分段不受檢**:毀滅性那一段整個落在
#   截斷點之後時放行、只印截斷警示(已知漏擋,tests/test_git_guard_bash32.py 釘樁)。
#   沒有 `tr`、或轉小寫的結果不對 → exit 1(設定鍵認不出來時不靜默放行)。
#   bash 版本低於下限(3.2)→ exit 1(#1928;不在沒驗過的直譯器上靜默放行)。
#   判定純由指令語法/argv 決定(無狀態);能力邊界見 SPEC-016 與 FC-013
#   (前綴補全/命令替換/checkout 檔路徑屬已知漏擋釘樁)。
#
# GG-SEC-02(2026-09-05):**包裝前綴**自本版起剝離,不再是已知漏擋。
#   原判定要求分段的第一個 token 是 `git`,故任何包裝都能整條穿過。當初評為可接受,
#   前提是「沒有東西會例行地包裝指令」——而 rtk 的 PreToolUse hook 正是把每一條
#   Bash 改寫成 `rtk <cmd>`,前提已不成立。實測(修補前):
#     `git reset --hard HEAD~3`       → 擋
#     `rtk git reset --hard HEAD~3`   → 放行   ← 洞
#     `rtk proxy git reset --hard …`  → 放行   ← 洞(proxy 的定義就是不過濾)
#   同日 `Bash(rtk proxy *)` 由 permissions.ask 移除(使用者裁定),那是這條路徑
#   先前唯一的補償控制——故本剝離不是錦上添花,是接手那個被撤掉的位置。
set -u

# ── bash 版本下限(#1928)─────────────────────────────────────────────
# 本檔只用 bash 3.2 就有的語法——macOS 的系統內建 bash 是 3.2,而這支檢查由開發機上的
# hook 直接呼叫。修前有三處 `${k,,}`(轉小寫,bash 4 才有):在 3.2 上那一行是
# `bad substitution`,而腳本照樣走完並回 0,於是任何帶 `-c` 的指令整段放行、沒有任何訊息。
# 語法由 tests/test_git_guard_bash32.py 守(靜態掃描,加 bash:3.2 映像裡的整表差分)。
# 比下限更舊的 bash 一律**判紅**:在一個沒驗過的直譯器上靜默放行,正是上面那個洞的形狀。
# `ASP_GIT_GUARD_MIN_BASH_MAJOR` 只給測試用來把下限**往上調**(模擬「這個 bash 太舊」);
# 它不能把下限調低——比內建下限小、或不是純數字的值一律不採。位數多到 `[ -gt ]` 比不了的
# 純數字(10 位以上)當成「比任何 bash 都新」:同樣只會加嚴,也不讓 `[` 往 stderr 報錯。
_MIN_BASH_MAJOR=3
_MIN_BASH_MINOR=2
case "${ASP_GIT_GUARD_MIN_BASH_MAJOR:-}" in
  ''|*[!0-9]*) ;;
  *) if [ "${#ASP_GIT_GUARD_MIN_BASH_MAJOR}" -gt 9 ]; then
       _MIN_BASH_MAJOR=999999999; _MIN_BASH_MINOR=0
     elif [ "${ASP_GIT_GUARD_MIN_BASH_MAJOR}" -gt "$_MIN_BASH_MAJOR" ]; then
       _MIN_BASH_MAJOR="${ASP_GIT_GUARD_MIN_BASH_MAJOR}"; _MIN_BASH_MINOR=0
     fi ;;
esac
if [ -z "${BASH_VERSINFO:-}" ] \
   || [ "${BASH_VERSINFO[0]}" -lt "$_MIN_BASH_MAJOR" ] \
   || { [ "${BASH_VERSINFO[0]}" -eq "$_MIN_BASH_MAJOR" ] && [ "${BASH_VERSINFO[1]}" -lt "$_MIN_BASH_MINOR" ]; }; then
  echo "❌ git-guard: 需要 bash ≥ ${_MIN_BASH_MAJOR}.${_MIN_BASH_MINOR},這裡是 ${BASH_VERSION:-(不是 bash)}——不在沒驗過的直譯器上判定,視同命中"
  exit 1
fi

# 轉小寫。不用 `${x,,}`(bash 4 才有);`tr` 是 POSIX 基線,設定鍵只會是 ASCII。
# `LC_ALL=C`:逐位元組對照,不受呼叫端 locale 影響。
_lower() { printf '%s' "$1" | LC_ALL=C tr 'ABCDEFGHIJKLMNOPQRSTUVWXYZ' 'abcdefghijklmnopqrstuvwxyz'; }
# 自檢:`tr` 是外部程式,修前的 `${k,,}` 是內建、不會失敗。PATH 裡沒有 `tr`(或它壞了)時
# `_lower` 回空字串,`-c core.hooksPath=…` 這一類要轉小寫才認得出的鍵就整個認不出來而放行
# ——所以轉不了小寫一律**判紅**,不帶著一個失效的謂詞往下判。
if [ "$(_lower 'A.bC' 2>/dev/null)" != "a.bc" ]; then
  echo "❌ git-guard: 轉小寫自檢失敗(PATH 裡沒有可用的 tr?)——設定鍵認不出來,不在這種環境判定,視同命中"
  exit 1
fi

# 呼叫端未加引號時只會傳進第一個 token(`git`)而靜默通過——視為誤用直接紅,
# 不讓「引號寫錯」變成無聲關閉護欄(補審 HIGH-6)。
if [ "$#" -gt 1 ]; then
  echo "❌ git-guard: 收到 $# 個參數;受檢指令須為單一字串(呼叫端請加引號)"
  exit 1
fi

CMD="${1:-${ASP_GATE_COMMAND:-}}"
if [ -z "$CMD" ]; then
  echo "⏭  git-guard: 無受檢指令(ASP_GATE_COMMAND 未設),略過"
  exit 200
fi
# GG-SEC-01:純 bash tokenizer 為 O(n²),上限防超長指令 DoS。但**截斷後照常分析**
# 而非略過——略過在 gate 語境等於綠燈,尾隨長註解即可繞過護欄(補審 BLOCKER-1);
# 截斷的計算成本與原上限相同。只分析前 8192 字:截斷點之後的分段不受檢(已知漏擋,
# 見檔頭與 tests/test_git_guard_bash32.py 的釘樁)。
if [ "${#CMD}" -gt 8192 ]; then
  echo "⚠️  git-guard: 指令超長(>8192),截斷至上限後分析(GG-SEC-01 DoS 防護)"
  CMD="${CMD:0:8192}"
fi

# ══════════════════════════════════════════════════════════════
# M0:分段與 tokenize(引號感知 best-effort)——v4 逐行遷移
# ══════════════════════════════════════════════════════════════

# _split_segments <command> — 引號外的 ; & | 換行 為分段點;保留引號原字元供 tokenize。
_split_segments() {
  local s="$1"; local i=0 n=${#s} c q='' seg=''
  while [ "$i" -lt "$n" ]; do
    c=${s:$i:1}
    if [ -n "$q" ]; then
      seg+=$c; [ "$c" = "$q" ] && q=''
    elif [ "$c" = "'" ] || [ "$c" = '"' ]; then
      q=$c; seg+=$c
    elif [ "$c" = ';' ] || [ "$c" = '&' ] || [ "$c" = '|' ] || [ "$c" = $'\n' ]; then
      printf '%s\n' "$seg"; seg=''
    else
      seg+=$c
    fi
    i=$((i+1))
  done
  printf '%s\n' "$seg"
}

# _load_argv <segment> — 引號感知空白切 token 進全域 ARGV[](去引號)。
_load_argv() {
  local s="$1"; local i=0 n=${#s} c q='' tok='' have=0
  ARGV=()
  while [ "$i" -lt "$n" ]; do
    c=${s:$i:1}
    if [ -n "$q" ]; then
      if [ "$c" = "$q" ]; then q=''; else tok+=$c; fi
    elif [ "$c" = "'" ] || [ "$c" = '"' ]; then
      q=$c; have=1
    elif [[ "$c" =~ [[:space:]] ]]; then
      [ "$have" = 1 ] && { printf -v _ '%s' "$tok"; ARGV+=("$tok"); tok=''; have=0; }
    else
      tok+=$c; have=1
    fi
    i=$((i+1))
  done
  [ "$have" = 1 ] && ARGV+=("$tok")
}

# ══════════════════════════════════════════════════════════════
# M1:謂詞 helper(操作全域 SUBARGS[])——v4 逐行遷移
# ══════════════════════════════════════════════════════════════

_arg_has() {                         # 精確 token 比對(case-sensitive)
  local a
  for a in ${SUBARGS[@]+"${SUBARGS[@]}"}; do [ "$a" = "$1" ] && return 0; done
  return 1
}
_bundle_has() {                      # 短旗標捆綁(-xyz,非 --)含字母 $1
  local a rest
  for a in ${SUBARGS[@]+"${SUBARGS[@]}"}; do
    case "$a" in
      --*) : ;;
      -?*) rest="${a#-}"; case "$rest" in *"$1"*) return 0 ;; esac ;;
    esac
  done
  return 1
}
# _bundle_has_flag <char> <argchars> — 捆綁含「獨立旗標」char;掃到「需參數短旗標」
# (argchars 之一)即停:其後字元是該旗標的參數、非旗標(如 checkout -Bf 的 f=-B 的分支名,
# switch -cf 的 f=-c 的分支名)。用於 -f/-C 這類與「需參數建分支旗標」可能同 token 者。
_bundle_has_flag() {
  local char="$1" argchars="$2" a rest i c
  for a in ${SUBARGS[@]+"${SUBARGS[@]}"}; do
    case "$a" in --*) continue ;; -?*) rest="${a#-}" ;; *) continue ;; esac
    i=0
    while [ "$i" -lt "${#rest}" ]; do
      c="${rest:$i:1}"
      [ "$c" = "$char" ] && return 0
      case "$argchars" in *"$c"*) break ;; esac
      i=$((i+1))
    done
  done
  return 1
}
# _PROTECTED_DST — 受保護分支的**唯一**清單(第十類第 3 條;2026-09-21 併入 develop,#655)。
# 空白分隔而非陣列:本檔的其餘部分不需要它可索引,而一行字串讓「再抄一份」這件事
# 無處可藏——要改守備範圍只有這一個位置。
_PROTECTED_DST='main master develop'

# _is_protected_dst <refspec 的目的地> — 裸名與 refs/heads/ 全名皆算,判準同一支。
_is_protected_dst() {
  local b
  for b in $_PROTECTED_DST; do
    if [ "$1" = "$b" ] || [ "$1" = "refs/heads/$b" ]; then return 0; fi
  done
  return 1
}

_positionals() {                     # 子命令後非 - 開頭 token → 全域 POS[]
  local a
  POS=()
  for a in ${SUBARGS[@]+"${SUBARGS[@]}"}; do
    case "$a" in -*) : ;; *) POS+=("$a") ;; esac
  done
}

_pred_reset()  { _arg_has "--hard" && { MATCHED="reset --hard"; return 0; }; return 1; }
_pred_rm()     { { _arg_has "--force" || _bundle_has f; } && { MATCHED="rm --force"; return 0; }; return 1; }

# _pred_push — 第十類(遠端)。**只擋三種不可逆形態,不擋一般推送**:護欄要能長住,
# 擋掉每天要做幾十次的事只會逼人整條關掉。
#
#   1. 強制推送:覆寫遠端歷史,別人已取走的 commit 就此對不上。
#      **`--force-with-lease` 刻意不擋**——它在遠端被人動過時會失敗,正是
#      「別蓋掉別人」的安全變體;擋它只會逼人改用真正的 `--force`。
#      機制上不必特判:`_arg_has` 是精確 token 比對(`--force` ≠ `--force-with-lease`),
#      而 `_bundle_has` 跳過 `--` 開頭者。
#      **refspec 的 `+` 前綴同屬本類**(2026-09-08 補):`git push origin +main` 與
#      `git push --force origin main` 等效,且**無 lease**。它先前整條穿過——
#      `+main` 不以 `-` 開頭,`_arg_has`/`_bundle_has` 都看不到;而 dst 取
#      `${a##*:}` 後為 `+main`,與字面 `main` 不等。不對稱的反證:帶冒號的
#      `+HEAD:main` 反而擋得住(dst 解析後＝`main`)。
#   2. 刪除遠端分支(`--delete` / `-d` / 舊寫法 `origin :branch` / `--mirror` / `--prune`):
#      租約還活著時刪掉 worker 的 ref,下一 tick 的 QA 前置就抓不到分支而誤貼
#      needs-human(#400/#429 兩次實錄)。
#      `--mirror` 把遠端多餘的 ref 一併刪除、`--prune` 刪掉遠端已無本地對應者——
#      兩者都是**成批**刪 ref,損害面比單支 `--delete` 更大卻先前不受檢(2026-09-08 補)。
#   3. 直推**受保護分支**(`main`/`master`/`develop`):ADR-000 決策 96:合 main 一律走 PR(直推會跳過 CI 與 AI 審查兩層),
#      §19 B 級「develop 經 PR 進」。2026-08-26 實查 GitHub **free** 方案無分支保護/
#      rulesets(私有 repo 拿不到),故這是該規則**唯一的**機械承接——在此之前它只有散文層。
#      `develop` 於 2026-09-21 併入本條(#655):它是曝險最大的那一條——AI 開 PR、AI 併
#      (決策 94)、伺服器端零牆、本機 hook 先前放行;四道全開時「直推」沒有任何東西擋。
#      清單只有一份(`_PROTECTED_DST`),`main` 與 `develop` 走同一支判準、同一組例外:
#      `--dry-run` 什麼都不做故先行放行;`--force-with-lease` 不被第 1 條當成 force,
#      但推向受保護分支時仍由本條擋下——與現行 `--force-with-lease origin main` 的
#      判定逐字相同(收束方向一致,不為 develop 另開一格例外)。
#      收回方式(一行):把 `_PROTECTED_DST` 的 `develop` 拿掉即回到 2026-09-21 前的守備。
#
# 已知上限(誠實記):本檢查無狀態、不讀 repo,故推不出「現在在哪個分支」。
# 裸 `git push` / `git push origin`(依 push.default 推當前分支)若人正站在 main 上,
# **擋不到**。要擋那個形態得執行 git 去問當前分支,那會讓本檢查從純文字分析變成
# 有狀態、且多出「git 讀失敗時怎麼判」的新失效面——不划算。第 3 條買的是
# 「明確寫出 main 當目的地」這個高訊號形態。
_pred_push() {
  local a dst
  # `--dry-run`/`-n` 什麼都不做,擋它純屬過度攔截(對齊 `_pred_clean` 的既有處理)。
  # 它也是人用來「先看看會推什麼」的手段——擋掉等於逼人直接來真的。
  { _arg_has "--dry-run" || _bundle_has n; } && return 1
  { _arg_has "--force" || _bundle_has f; } && { MATCHED="push --force(覆寫遠端歷史;安全變體請用 --force-with-lease)"; return 0; }
  { _arg_has "--delete" || _bundle_has d; } && { MATCHED="push --delete(刪除遠端分支)"; return 0; }
  _arg_has "--mirror" && { MATCHED="push --mirror(遠端多餘 ref 一併刪除)"; return 0; }
  _arg_has "--prune"  && { MATCHED="push --prune(刪除遠端已無本地對應的分支)"; return 0; }
  _positionals
  for a in ${POS[@]+"${POS[@]}"}; do
    case "$a" in
      # refspec 的 `+` 前綴 = 強制更新該 ref(git 文法),與 `--force` 等效且無 lease。
      # 放在 `:*` 之前:`+:branch` 這種同時帶兩者的寫法,force 是更強的訊號。
      +*) MATCHED="push +<refspec>(前綴 + 即強制更新該 ref,等效 --force;安全變體請用 --force-with-lease)"; return 0 ;;
      :*) MATCHED="push <remote> :<branch>(刪除遠端分支的舊寫法)"; return 0 ;;
    esac
    # refspec 為 `src:dst`,危險的是**目的地**;`main:feature` 不危險,`HEAD:main` 危險。
    case "$a" in *:*) dst="${a##*:}" ;; *) dst="$a" ;; esac
    if _is_protected_dst "$dst"; then
      MATCHED="push 直推受保護分支($a)——合併一律走 PR:直推會跳過 CI 與 AI 審查兩層(ADR-000 決策 96;develop 同,#655)"
      return 0
    fi
  done
  return 1
}

_pred_clean() {
  local force=0 dry=0 inter=0
  { _arg_has "--force" || _bundle_has f; } && force=1
  { _arg_has "--dry-run" || _bundle_has n; } && dry=1
  { _arg_has "--interactive" || _bundle_has i; } && inter=1
  [ "$force" = 1 ] && [ "$dry" = 0 ] && [ "$inter" = 0 ] && { MATCHED="clean --force"; return 0; }
  return 1
}

_pred_branch() {
  { _arg_has "-D" || _bundle_has D; } && { MATCHED="branch -D"; return 0; }
  local del=0 frc=0
  { _arg_has "-d" || _arg_has "--delete" || _bundle_has d; } && del=1
  { _arg_has "-f" || _arg_has "--force" || _bundle_has f; } && frc=1
  [ "$del" = 1 ] && [ "$frc" = 1 ] && { MATCHED="branch --delete --force"; return 0; }
  return 1
}

_pred_checkout() {
  # -f/--force/捆綁含 f(獨立旗標;-b/-B 為需參數建分支旗標,其後字母是分支名非旗標)
  { _arg_has "-f" || _arg_has "--force" || _bundle_has_flag f "bB"; } && { MATCHED="checkout --force"; return 0; }
  { _arg_has "-p" || _arg_has "--patch"; } && return 1                       # 先決:互動
  { _arg_has "-b" || _arg_has "-B" || _arg_has "--orphan"; } && return 1     # 先決:建分支
  _arg_has "--" && { MATCHED="checkout -- (pathspec 丟棄)"; return 0; }
  _positionals
  [ "${#POS[@]}" -ge 2 ] && { MATCHED="checkout <ref> <pathspec>"; return 0; }
  [ "${#POS[@]}" = 1 ] && [ "${POS[0]}" = "." ] && { MATCHED="checkout ."; return 0; }
  return 1
}

_pred_restore() {
  { _arg_has "-p" || _arg_has "--patch"; } && return 1                       # 先決:互動
  local hasW=0 hasS=0
  { _arg_has "-W" || _arg_has "--worktree" || _bundle_has W; } && hasW=1
  { _arg_has "-S" || _arg_has "--staged" || _bundle_has S; } && hasS=1
  [ "$hasW" = 1 ] && { MATCHED="restore --worktree"; return 0; }
  [ "$hasS" = 0 ] && [ "$hasW" = 0 ] && { MATCHED="restore (預設工作區)"; return 0; }
  return 1
}

_pred_switch() {
  # -C/捆綁含 C(force-create;-c 為需參數安全建分支,其後字母是分支名)
  { _arg_has "-C" || _bundle_has_flag C "c"; } && { MATCHED="switch --force-create"; return 0; }
  # -f/--force/--discard-changes/--force-create/捆綁含 f(-c/-C 需參數,其後非旗標)
  { _arg_has "--force-create" || _arg_has "--discard-changes" \
    || _arg_has "-f" || _arg_has "--force" || _bundle_has_flag f "cC"; } && { MATCHED="switch (force/discard)"; return 0; }
  return 1
}

_pred_stash() {                      # 第一個 positional 為 clear/drop(-- 後皆 pathspec)
  local a
  for a in ${SUBARGS[@]+"${SUBARGS[@]}"}; do
    case "$a" in
      --) return 1 ;;                # 選項終止符:其後為 pathspec,非子命令(OB-01)
      -*) continue ;;
      clear|drop) MATCHED="stash $a"; return 0 ;;
      *) return 1 ;;
    esac
  done
  return 1
}

_pred_worktree() {                   # 第一個非選項參數 = remove 且有 force
  local a first=""
  for a in ${SUBARGS[@]+"${SUBARGS[@]}"}; do
    case "$a" in -*) continue ;; *) first="$a"; break ;; esac
  done
  [ "$first" = "remove" ] || return 1
  { _arg_has "-f" || _arg_has "--force" || _bundle_has f; } && { MATCHED="worktree remove --force"; return 0; }
  return 1
}

# ══════════════════════════════════════════════════════════════
# 第十一類:hook 繞過(2026-10-18,#1017;判準借 ECC `scripts/hooks/block-no-verify.js`,
# 模式落地、不引依賴——`docs/ecc-borrow-eval.md` A1)
# ══════════════════════════════════════════════════════════════
# 擋的是「讓 pre-commit / commit-msg / pre-push hook 不跑」的三條路:
#   1. `--no-verify`(任何子命令:commit/push/merge/rebase/am/revert/cherry-pick;
#      commit 另有短旗標 `-n`,且會藏在捆綁 `-qn` 裡)
#   2. 全域 `-c core.hooksPath=<別處>`(hook 目錄改指向;`include.path` /
#      `includeIf.<cond>.path` 同效——引入別份設定即可夾帶 hooksPath);`--config-env=` 同
#   3. `git config [--local|--global|…] core.hooksPath <值>`(持久化版的 2)
# 不擋:讀取(`git config --get core.hooksPath`、`git config core.hooksPath` 無值、
# `git config get …`)與還原(`--unset`)。鍵名比對**不分大小寫**——git 的 section
# 與 variable 名不分大小寫(subsection 分,而這三個鍵沒有 subsection)。
# 為什麼進 git-guard 而不另開一支:它與第十類的「直推受保護分支」同屬「跳過一層
# 檢查」,而消費端 vendoring 的正是這一支——另開一支就是多一份要散佈的檔。
# **已知不擋(誠實記)**:`GIT_CONFIG_PARAMETERS` / `GIT_CONFIG_COUNT` 環境變數注入,
# 以及直接編輯 `.git/config`——前者在 `VAR=val` 前綴剝離那一步就被當成無關前綴跳過,
# 後者不是 git 指令;兩條都由 #758 的 repo-local 設定允許清單承接。
# **`core.hooksPath=/dev/null` 的豁免——人裁 C(2026-10-19;#1026 N2 的後續)**:
#   對**不可信工作卷**(`~/.asp/workspaces/*/repo`)跑 git 時的防禦前綴
#   `-c core.hooksPath=/dev/null -c core.fsmonitor=false`(本 repo 自己的 `forge_client._HOOKS_OFF`
#   形)鍵與繞過形相同,謂詞分不出「關掉」與「換成別人的」。三條路人裁取 C:
#     A 維持全擋、日常前綴 ASP_GIT_OK=1 —— 前綴會變肌肉記憶,該停的那次也被順手跳過;
#     B 值為 /dev/null 一律放行 —— 與 `commit --no-verify` 同效卻兩種待遇;
#     C(採)值為 /dev/null **且子命令不會跑寫入類 hook** 才放行:讀工作卷(status/log/
#       diff/fetch/ls-files…)是防禦,零摩擦;commit/push/merge/rebase/am/cherry-pick/revert
#       仍擋——寫入時關 hook 就是 `--no-verify`。asp-ng 的強制層在 CI 與 broker,本機 hook
#       只買回饋距離,故豁免的風險面是「本機 pre-commit 不跑」,不是「gate 不跑」。
#   **只豁免 `-c` 形**:`git config core.hooksPath /dev/null`(持久化)與 `--config-env`
#   (值取自環境變數,看不見)照擋;`include.path` 無防禦形,照擋。
#   **已知邊界(誠實記)**:checkout/switch/clone/worktree 的 post-checkout、`gc --auto` 的
#   pre-auto-gc 不在寫入集合——它們在 asp-ng 不承擔任何檢查,漏放的代價是零;要補時改
#   `_HOOK_WRITE_SUBS` 一行。寫入集合依 git-scm.com/docs/githooks(`.asp-fact-check.md` 2026-10-19 列)。
#   複審 #1034 補的三格:同段多個繞過鍵記**最壞的一個**(/dev/null 不得遮蔽其後的
#   `include.path` 或第二個 hooksPath);同段有 `-c alias.*` 即不豁免(子命令名不可信);
#   無子命令時非 /dev/null 形照擋。
#   **複審 #1050 實測(2026-10-19;git 2.47.3、拋棄式 repo、會 exit 1 的 pre-commit/pre-rebase
#   hook 當觀測器;逐條指令與觀察見 `.asp/pr/1050.md`、`.asp-fact-check.md` 同日三列)**:
#   #1034 之後還有五條路被**推測**可繞,實跑的結果是一條早已關、三條真的繞到寫入、一條兩形皆成立:
#     ① 同段 `-c core.hooksPath=/dev/null -c alias.ci=commit ci` → **已關**(guard exit 1),
#        本版只補回歸測試釘住;
#     ② `git config alias.ci commit` 之後 `git -c core.hooksPath=/dev/null ci -m x`
#        → **繞過成立**(guard exit 0、commit 真的進去、pre-commit 沒跑);無狀態判定看不見
#        config,而能關它的兩條路都通往人裁,**本版不修**——見下方「已知仍未關」;
#     ③ `git -c core.hooksPath=/dev/null --config-env=alias.ci=XV ci -m x`(XV=commit)
#        → **繞過成立**;本版關掉(`--config-env` 兩個分支的鍵也認 `alias.*`);
#     ④ `git -c core.hooksPath=/dev/null -c help.autocorrect=immediate comit -m x`
#        → **繞過成立**(git 自己印 WARNING 後補成 commit;數值形 `=1` 同);本版關掉;
#     ⑤ `git -c core.hooksPath=/dev/null submodule update --rebase` → **繞過成立**:`-c` 真的
#        傳進子 git,子模組的 pre-rebase 沒跑(對照組不帶 `-c` 時該 hook 擋下 rebase);
#        `submodule foreach "git commit …"` 同樣成立。本版把 `submodule` 收進 `_HOOK_WRITE_SUBS`
#        ——正是上一段自己邀的那一行,兩形一併關。
#   三條修補**只加嚴**:豁免的邊界(值恰為 `/dev/null` 且子命令不跑寫入類 hook)一格未動,
#   既有斷言零修改。代價是 `-c core.hooksPath=/dev/null submodule status` 這類讀取形一併被擋
#   ——要再分 `submodule` 的二級讀寫就得多一張表,而本 repo 對工作卷從不跑 `git submodule`
#   (`forge_client._HOOKS_OFF` 的呼叫點是 status/log/diff/fetch/push/merge/config),故取一行那個做法。
#   **已知仍未關(誠實記;每條各有一支「會過的測試」釘住現況,測試名含成因碼)**:
#     下面前兩格的狀態自 2026-10-22 起是**已人裁、裁的結果是不關**,不是「待裁」(#1075;
#     使用者授權主管層)。逐格四件事齊備:現況、承接票、日期、可觀察的重訪觸發。格式刻意
#     只落在本檔頭這一處——`docs/support-scope.md` 的 K 表不另開一列,免得同一份裁定兩本帳。
#     `GG-GAP-ALIAS-PERSIST`——持久化 alias(②;`git ci -n` 形同此,#1059 複審 F1)。不可信旗標只由**同段**的
#       `-c`/`--config-env` 設起,而本檢查無狀態(檔頭 `判定純由指令語法/argv 決定`),
#       看不見 `.git/config` 裡的 `alias.ci=commit`。
#       **人裁不關(2026-10-22,使用者授權主管層)**——現況:這一格仍開著,維持現狀不關;
#       承接票:#1075(母票 #1050);**重訪觸發**(照抄 #1075 票上裁定那一行):同形狀的繞過在
#       真語料出現一次,或 git-guard 改為有狀態判定。兩條能關的路**都已裁定不走**:
#         (a) 讓判定去讀 `git config --get-regexp alias` —— 破壞「hook 與 gate 共用同一份判定、
#             消費端 vendoring 得來」的無狀態前提;**不走**(2026-10-22)。
#         (b) 把豁免由「黑名單」翻成「讀取類白名單」(子命令不在白名單即不豁免,於是 `ci`、
#             `comit` 這種名字一律擋)—— 機械上仍是純加嚴,語意上也仍符合人裁 C 的第二個條件
#             (只是更保守),但它會**改變人裁 C 的摩擦取捨**:白名單外的讀取形(`cat-file`、
#             `for-each-ref`、`worktree list`…)一律被擋,而零摩擦正是人裁 C 取 C 的理由;
#             **不走**(2026-10-22)。
#             〈#1059 複審 F4〉#1050 那一版對 `submodule status` 也造成同一類摩擦,卻直接做了
#             ——那是範圍只有一個子命令、本 repo 對工作卷從不跑 `git submodule` 的小例外,自行
#             承擔;整份讀取白名單則牽動所有讀取形,故當時交人裁,而人裁的結果就是上面這兩行。
#       故這一格今天不是「要不要關、用哪一條」的開放設計問題——問過了,答案是不關;要重開
#       這個問題得先有上面那條重訪觸發成立。
#     `GG-GAP-AUTOCORRECT-PERSIST`——持久化 `help.autocorrect`(`git config help.autocorrect
#       immediate` 之後 `git -c core.hooksPath=/dev/null comit`)。成因同上(無狀態判定看不見
#       `.git/config` 裡的持久設定)。
#       **人裁不關(2026-10-22,使用者授權主管層)**——現況:這一格仍開著,維持現狀不關;
#       承接票:#1075(母票 #1050);**重訪觸發**(與上一格同一條,照抄票上那一行):同形狀的
#       繞過在真語料出現一次,或 git-guard 改為有狀態判定。裁定對兩格**一起下**:(a)(b) 皆不走
#       ——白名單形本會連這一格一起關(`comit` 也不在白名單內),而 (b) 不走。
#     `GG-GAP-QUOTED-SUBSHELL`——`git submodule foreach "git commit --no-verify …"` 的**引號內**
#       子段:`_split_segments` 引號感知,子段裡的 `git commit` 看不見(指不帶 `-c` 的形;
#       帶 `-c core.hooksPath=/dev/null` 的那形已由 ⑤ 的修補擋下)。屬檔頭既有的
#       釘樁一族(FC-013;檔頭能力邊界那一行的「命令替換」同屬引號感知分段看不見的面,
#       本條是它在引號內子段上的形態——#1059 複審 F5 訂正用字)。
_is_hook_bypass_key() {   # $1 = 設定鍵(可帶 =value);不分大小寫
  local k="${1%%=*}"; k="$(_lower "$k")"
  case "$k" in
    core.hookspath|include.path) return 0 ;;
    includeif.*.path) return 0 ;;
  esac
  return 1
}

# 會跑「寫入類 hook」的子命令(人裁 C 的寫入集合;空白包邊供 case 比對):
#   commit → pre-commit/prepare-commit-msg/commit-msg/post-commit;push → pre-push;
#   merge → pre-merge-commit/post-merge;rebase → pre-rebase/post-rewrite;
#   am → applypatch-msg/pre-applypatch;cherry-pick/revert → 造 commit 時走 commit 的 hook。
#   pull → 走 merge(post-merge)或 rebase(pre-rebase/post-rewrite),同入(複審 #1034)。
#   submodule → `-c` 會傳進子 git:`update --rebase` 在子模組裡跑 rebase(pre-rebase/post-rewrite)、
#   `foreach "git commit …"` 在子模組裡造 commit(走 commit 的 hook);兩形 2026-10-19 實測成立
#   (複審 #1050)。入集合的粒度是一級子命令,故 `submodule status` 這類讀取形一併不豁免——
#   加嚴的方向,理由見檔頭 #1050 段。
_HOOK_WRITE_SUBS=' commit push merge pull rebase am cherry-pick revert submodule '

# _is_subname_untrust_key <鍵[=值]> — 回 0 = 這個設定鍵讓**子命令名不可信**(不分大小寫):
#   `alias.*`:`-c alias.ci=commit ci` 的 argv 寫著 `ci`,git 實跑 commit(複審 #1034)。
#   `help.autocorrect`:`-c help.autocorrect=immediate comit` 的 argv 寫著 `comit`,
#     git 補成 commit 後實跑(複審 #1050 實測,git 2.47.3)。
# **只認鍵、不看值**(與 `--config-env` 分支既有的哲學同):autocorrect 的可繞值有
# `immediate`、`-1`、任何正整數 deciseconds 三族,而 `0`/`never` 這種不自動補的值被一併
# 認作不可信只是多擋一點(加嚴方向),不值得為它多一張值表。
_is_subname_untrust_key() {
  local k="${1%%=*}"; k="$(_lower "$k")"
  case "$k" in
    alias.*|help.autocorrect) return 0 ;;
  esac
  return 1
}

_hook_kv_is_devnull() {   # $1 = 鍵=值。回 0 = 恰為 core.hookspath=/dev/null(不分大小寫)
  local k="${1%%=*}" v="${1#*=}"; k="$(_lower "$k")"
  [ "$k" = "core.hookspath" ] && [ "$v" = "/dev/null" ]
}

# $1 = 鍵=值;$2 = 子命令;$3 = 同段讓子命令名不可信的鍵(空 = 沒有;呼叫端傳
# `_is_subname_untrust_key` 命中的那個 `鍵=值`,非空即不豁免)。回 0 = 防禦性讀取形,放行。
# **alias 與 help.autocorrect 不豁免**(複審 #1034、#1050):`-c alias.ci=commit ci` 與
# `-c help.autocorrect=immediate comit` 都讓子命令改名穿過寫入集合,而 git 實跑的是 commit
# ——同段一旦有這兩種鍵,argv 上的子命令名就不可信。
_hook_kv_exempt() {
  _hook_kv_is_devnull "$1" || return 1
  [ -n "${3:-}" ] && return 1
  case "$_HOOK_WRITE_SUBS" in *" $2 "*) return 1 ;; esac
  return 0
}

_pred_no_verify() {       # $1 = 子命令。任何子命令的 --no-verify;commit 另認 -n 與捆綁內的 n
  local a i=0 n=${#SUBARGS[@]} rest c
  while [ "$i" -lt "$n" ]; do
    a="${SUBARGS[$i]}"; i=$((i+1))
    case "$a" in
      --) return 1 ;;      # 選項終止符:其後皆 pathspec
      # git parse-options 吃唯一前綴縮寫:`--no-veri` / `--no-verif` 等同 `--no-verify`
      # (git 2.34.1 實測,2026-10-18:帶失敗 pre-commit 的 repo 以 `--no-veri` commit 成立)。
      # `--no-ver` 以下與 `--no-verbose` 歧義,git 自己拒跑,不必列;`--no-verify-signatures`
      # 是 merge/pull 的另一個合法旗標,精確比對不會誤擋它。
      --no-veri|--no-verif|--no-verify) MATCHED="$1 $a(跳過 pre-commit / commit-msg / pre-push hook)"; return 0 ;;
    esac
    # 子命令名不可信(同段有 `alias.*` / `help.autocorrect`,`subuntrust` 由呼叫端設)時,
    # argv 上的名字可能是 commit 的別名或錯字——`-n` 一律當 commit 的 `-n` 認(#1059 複審 F1;
    # 純加嚴,代價是 `git -c alias.l=log l -n 5` 這種罕見形也會被擋)。
    [ "$1" = "commit" ] || [ -n "${subuntrust:-}" ] || continue
    # **只有名字真的是 commit 時才吃值**(#1059 複審第二輪 F7):不可信名字下若照 commit 的
    # 選項表吃值,`rebase -m --no-verify` 的 `--no-verify` 會被當成 `-m` 的值跳過——修補前擋、
    # 修補後放,是放寬。非 commit 子命令的 `-m`/`-t`/`-c`/`--squash` 各有自己的語意
    # (rebase -m = --merge、pull -t = --tags、am -c = --scissors),都不吃值;不吃值的代價是
    # `ci -m "--no-verify 的說明"` 這種訊息內文也會被擋——誤擋,加嚴方向。
    case "$a" in
      # 吃下一 token 的選項:值可以是任何字串(訊息內文寫著 `--no-verify` 不算),跳過不看
      -m|--message|-F|--file|-C|--reuse-message|-c|--reedit-message|--author|--date|-t|--template|--fixup|--squash|--pathspec-from-file) [ "$1" = "commit" ] && i=$((i+1)) ;;
      --*) : ;;
      -?*)
        rest="${a#-}"
        while [ -n "$rest" ]; do
          c="${rest:0:1}"; rest="${rest:1}"
          case "$c" in
            n) MATCHED="commit -n(= --no-verify,跳過 pre-commit / commit-msg hook)${subuntrust:+ ← 同段 $subuntrust 使子命令名「$1」不可信}"; return 0 ;;
            # 吃值的短旗標:黏著(-mfoo)則其餘字元是值;不黏著(-m foo)則下一 token 是值
            m|F|C|c|t) if [ "$1" = "commit" ]; then [ -z "$rest" ] && i=$((i+1)); break; fi ;;
            # 可選值且必黏著(-uno = --untracked-files=no、-S<keyid>):其餘字元不是旗標
            u|S) break ;;
          esac
        done ;;
    esac
  done
  return 1
}

_pred_config() {          # git config 寫入 hook 繞過鍵(讀取與還原不擋)
  local a i=0 n=${#SUBARGS[@]}; local -a pos=()
  while [ "$i" -lt "$n" ]; do
    a="${SUBARGS[$i]}"; i=$((i+1))
    case "$a" in
      --get|--get-all|--get-regexp|--get-urlmatch|--list|-l|--unset|--unset-all|--remove-section|--rename-section|-e|--edit|--show-origin|--show-scope) return 1 ;;
      -f|--file|--blob|--type|--default) i=$((i+1)) ;;   # 吃值,值不是鍵
      -*) : ;;
      *) pos+=("$a") ;;
    esac
  done
  [ "${#pos[@]}" -ge 2 ] || return 1              # 只有鍵沒有值 = 讀取
  case "${pos[0]}" in get|list|unset|unset-all|rename-section|remove-section|edit) return 1 ;; esac  # git ≥2.46 子命令形
  local j=0 m=${#pos[@]}
  while [ "$j" -lt "$m" ]; do
    # 第二參數(鍵的值)**刻意不參與判定**:人裁 C 只豁免 `-c` 形的 /dev/null,持久化
    # 形(寫進 .git/config,之後每一次 commit 都關 hook)照擋——見檔頭「人裁 C」段。
    _is_hook_bypass_key "${pos[$j]}" "${pos[$((j+1))]:-}" \
      && { MATCHED="config ${pos[$j]}(把 hook 目錄或設定來源改到別處並持久化,等效關掉 hook)"; return 0; }
    j=$((j+1))
  done
  return 1
}

# _strip_redirects — 從 ARGV[] 移除 shell redirect 序列(redirect 是 shell 語法、非
# 命令參數,不得算 positional)。OB-02:修 `git checkout main 2>/dev/null` 的
# `2>/dev/null` 被 _positionals 誤當第二個 positional → checkout 誤判 ≥2 → over-block。
_strip_redirects() {
  local out=() i=0 n=${#ARGV[@]} t
  local pure='^([0-9]*(>>?|<)|&>>?)$' selfc='^([0-9]*>|[0-9]*<|&>)'
  while [ "$i" -lt "$n" ]; do
    t="${ARGV[$i]}"
    if [[ "$t" =~ $pure ]]; then i=$((i+2)); continue; fi   # 純 operator(>, 2>, >>, <, &>)→ 連目標跳
    if [[ "$t" =~ $selfc ]]; then i=$((i+1)); continue; fi  # 自含(2>&1, 2>/dev/null, >file)→ 只跳自己
    out+=("$t"); i=$((i+1))
  done
  if [ "${#out[@]}" -gt 0 ]; then ARGV=("${out[@]}"); else ARGV=(); fi
}

# _analyze_segment <segment> — 命中本地毀滅性 git → return 0(設 MATCHED)
_analyze_segment() {
  _load_argv "$1"
  _strip_redirects
  local n=${#ARGV[@]} i=0 t kv sub
  [ "$n" -gt 0 ] || return 1
  # M0.3:跳 VAR=val 前綴,並剝離指令包裝器(GG-SEC-02;理由見檔頭)。
  # 兩者同一個迴圈:`sudo FOO=1 git …`、`rtk proxy env X=1 git …` 這類交錯形態
  # 若拆成兩段各跑一次,只會剝掉其中一種排列。
  # **已知上限(誠實記)**:只認**無參數**的簡單前綴形。`sudo -u x git …`、
  # `xargs git …`、`sh -c "git …"`、`eval …` 皆仍可繞——本剝離買的是
  # 「防低努力/半無意」,不是防蓄意規避(同 test-mutex 的裁定記帳)。
  # 剝不出 `git` 的照樣 return 1,故不擴大攔截面。
  while [ "$i" -lt "$n" ]; do
    case "${ARGV[$i]}" in
      [A-Za-z_]*=*) i=$((i+1)) ;;
      rtk)
        i=$((i+1))
        # rtk 的兩個「執行任意指令」子命令:proxy(明示不過濾)與 run
        case "${ARGV[$i]:-}" in proxy|run) i=$((i+1)) ;; esac
        ;;
      sudo|doas|env|command|nice|nohup|stdbuf|time) i=$((i+1)) ;;
      *) break ;;
    esac
  done
  [ "$i" -lt "$n" ] && [ "${ARGV[$i]}" = "git" ] || return 1
  i=$((i+1))
  local hookkv="" subuntrust=""              # 第十一類:記下的 -c hook 繞過鍵、同段讓子命令名不可信的鍵(每段重置)
  while [ "$i" -lt "$n" ]; do                # M0.4:跳全域選項
    t="${ARGV[$i]}"
    case "$t" in
      --exec-path) i=$((i+1)) ;;                                             # 不吃下一 token
      # 第十一類:`-c <鍵>=<值>` 的鍵若是 hook 繞過鍵即**記下**,等看到子命令再判
      # (人裁 C:`/dev/null` 對讀取類子命令放行);其餘 `-c` 照舊只是全域選項
      # **記最壞的一個**(複審 #1034 high):已記的是 /dev/null 形而後面又來一個繞過鍵
      # (`include.path=…`、第二個 `core.hooksPath=/tmp/evil`——git 以最後一個 -c 為準)
      # 就覆寫;只記第一個會讓 /dev/null 形遮蔽其後所有繞過鍵。
      -c) t="${ARGV[$((i+1))]:-}"
          if _is_hook_bypass_key "$t"; then
            if [ -z "$hookkv" ] || ! _hook_kv_is_devnull "$t"; then hookkv="$t"; fi
          fi
          if [ -z "$subuntrust" ] && _is_subname_untrust_key "$t"; then subuntrust="$t"; fi
          i=$((i+2)) ;;
      # `--config-env` 的鍵也可能是 `alias.*` / `help.autocorrect`:#1050 實測
      # `git -c core.hooksPath=/dev/null --config-env=alias.ci=XV ci -m x`(XV=commit)整條穿過,
      # 因為不可信旗標先前只在 `-c` 分支設。值取自環境變數、本分支看不見,故只認鍵。
      --config-env) t="${ARGV[$((i+1))]:-}"
          _is_hook_bypass_key "$t" && { MATCHED="--config-env $t(同 -c,值取自環境變數)"; return 0; }
          if [ -z "$subuntrust" ] && _is_subname_untrust_key "$t"; then subuntrust="$t"; fi
          i=$((i+2)) ;;
      --config-env=*) kv="${t#--config-env=}"
          _is_hook_bypass_key "$kv" && { MATCHED="$t(同 -c,值取自環境變數)"; return 0; }
          if [ -z "$subuntrust" ] && _is_subname_untrust_key "$kv"; then subuntrust="$kv"; fi
          i=$((i+1)) ;;
      -C|--git-dir|--work-tree|--namespace|--super-prefix) i=$((i+2)) ;;     # 吃參數
      --*=*) i=$((i+1)) ;;
      -*) i=$((i+1)) ;;
      *) break ;;
    esac
  done
  if [ "$i" -ge "$n" ]; then                 # 無子命令:git 只印 usage——但繞過鍵仍照裁定判
    if [ -n "$hookkv" ] && ! _hook_kv_is_devnull "$hookkv"; then
      MATCHED="-c $hookkv(把 hook 目錄或設定來源改到別處;無子命令亦不放行)"; return 0
    fi
    return 1
  fi
  sub="${ARGV[$i]}"
  SUBARGS=("${ARGV[@]:$((i+1))}")
  if [ -n "$hookkv" ] && ! _hook_kv_exempt "$hookkv" "$sub" "$subuntrust"; then   # 第十一類:-c 形,子命令已知
    MATCHED="-c $hookkv(把 hook 目錄或設定來源改到別處,等效關掉 hook;/dev/null 只對不跑寫入類 hook 的子命令放行,且同段不得有 alias / help.autocorrect)${subuntrust:+ ← 同段 $subuntrust 使子命令名「$sub」不可信}"
    return 0
  fi
  _pred_no_verify "$sub" && return 0       # 第十一類:子命令不限
  case "$sub" in
    config)   _pred_config ;;
    reset)    _pred_reset ;;
    clean)    _pred_clean ;;
    branch)   _pred_branch ;;
    checkout) _pred_checkout ;;
    restore)  _pred_restore ;;
    switch)   _pred_switch ;;
    stash)    _pred_stash ;;
    worktree) _pred_worktree ;;
    rm)       _pred_rm ;;
    push)     _pred_push ;;
    *) return 1 ;;
  esac
}

# ══════════════════════════════════════════════════════════════
# 主流程:命中 → exit 1 + 描述(ASCII 冒號錨點供薄 hook 抽取);通過 → exit 0
# ══════════════════════════════════════════════════════════════
MATCHED=""
while IFS= read -r _seg; do
  [ -n "$_seg" ] || continue
  if _analyze_segment "$_seg"; then
    printf '❌ git-guard: 毀滅性 git 操作: %s\n' "$MATCHED"
    exit 1
  fi
done < <(_split_segments "$CMD")
exit 0
