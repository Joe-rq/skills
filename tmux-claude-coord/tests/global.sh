# 由 run.sh 的私有 tmux 夹具运行。
case_global() {
  export AIW_META_HOME="$SB/meta" AIW_WORKTREE_ROOT="$SB/trees" AIW_HEAVY_LOCK="$SB/no-heavy"
  local entry="$SKILL/scripts/init.sh" hub="$SB/meta/global" first second tree
  new_project "repo one"
  first="$PROJECT"
  git -C "$first" init -q
  git -C "$first" -c user.name=fixture -c user.email=test@example.invalid -c commit.gpgsign=false commit -qm base --allow-empty
  echo '未提交' > "$first/local.txt"
  new_project "two"
  second="$PROJECT"
  bash "$entry" > "$SB/empty" || bad '默认全局看板'
  check '查看不创建全局状态' test ! -e "$AIW_META_HOME"
  bash "$entry" plan "$first" > "$SB/plan" || bad '预览失败'
  check '预览未建工作树' test ! -e "$AIW_WORKTREE_ROOT"
  if ! bash "$entry" start --timeout 6 > "$SB/start" 2>&1; then cat "$SB/start"; bad '启动全局'; return; fi
  assert_contains "$SB/argv.log" 'ENV aiw-global-coord ROLE=global' '全局身份独立'
  check '全局不重复创建' bash "$entry" start --timeout 6
  if ! bash "$entry" onboard "$first" --priority 80 --timeout 6 > "$SB/first" 2>&1; then cat "$SB/first"; bad '接入 Git 仓'; return; fi
  tree="$(cd "$SB/trees/aiw-repo-one-coord/repo one" && pwd -P)"
  check '派生树含开工单' test -f "$tree/.aiw/onboard.md"
  check '主仓无 .aiw' test ! -e "$first/.aiw"
  assert_eq '主仓未提交内容不动' "$(git -C "$first" status --porcelain)" '?? local.txt'
  assert_eq '派生树没有版本变更' "$(git -C "$tree" status --porcelain)" ''
  check '第二项目接入' bash "$entry" onboard "$second" --timeout 6
  echo '用户约定' >> "$tree/.aiw/memory.md"
  check '重复接入复用原优先级' bash "$entry" onboard "$first" --timeout 6
  assert_contains "$tree/.aiw/memory.md" '用户约定' '保留项目记忆'
  assert_eq '只有一个总管和两个项目进程' "$(grep -c '^ENV ' "$SB/argv.log")" 3
  assert_eq '只有两个项目登记' "$(grep -c aiw- "$SB/meta/projects.tsv")" 2
  new_project other
  if bash "$entry" onboard "$PROJECT" --name two >"$SB/collision" 2>&1; then bad '同名应拒绝'; fi
  check '同名冲突不写目标' test ! -e "$PROJECT/.aiw"
  check '换班' bash "$SKILL/scripts/succeed.sh" --project "$second" --session aiw-two --timeout 6
  bash "$entry" status > "$SB/board"
  assert_contains "$SB/board" 'aiw-two-coord2 第2代' '看板跟随换班'
  check '全局逐项目巡检' bash "$entry" watchdog
  hub="$(cd "$hub" && pwd -P)"
  check '全局换班' bash "$SKILL/scripts/succeed.sh" --project "$hub" --session aiw-global --timeout 6
  assert_contains "$SB/argv.log" 'ENV aiw-global-coord2 ROLE=global GEN=2' '全局换班仍持有全局身份'
  if AIW_ROLE=global AIW_COORD_GENERATION=1 bash "$entry" onboard "$second" > "$SB/old" 2>&1; then bad '旧代应拒绝接入'; fi
  echo silent > "$SB/mode.aiw-other-coord"
  if bash "$entry" onboard "$PROJECT" --timeout 2 >"$SB/silent" 2>&1; then bad '未握手不通过'; fi
  if bash "$entry" onboard "$PROJECT" --timeout 2 >"$SB/retry" 2>&1; then bad '旧握手不复用'; fi
  assert_not_contains "$SB/meta/projects.tsv" 'aiw-other' '超时保留现场且不误登记'
  check '旧工作区仅登记' bash "$entry" onboard "$PROJECT" --adopt
  bash "$entry" status > "$SB/adopt"
  assert_contains "$SB/adopt" 'aiw-other · 待核查' '仅登记不冒充就绪'
  printf '%s\taiw-missing\t90\ttest\n' "$SB/missing" >> "$SB/meta/projects.tsv"
  if bash "$entry" watchdog > "$SB/watch" 2>&1; then bad '失联应标记'; fi
  assert_contains "$SB/watch" 'AIW_DOCTOR_COORD session=aiw-two' '单项目目录失联不影响后续巡检'
}
run_case 16 case_global
