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
  new_project "spec repo"
  spec_src="$PROJECT"
  git -C "$spec_src" init -q
  git -C "$spec_src" -c user.name=fixture -c user.email=test@example.invalid -c commit.gpgsign=false commit -qm base --allow-empty
  printf '规约正文\n' > "$spec_src/CLAUDE.md"
  mkdir -p "$spec_src/.42cog"
  printf '收敛方向\n' > "$spec_src/.42cog/intent.md"
  if ! bash "$entry" onboard "$spec_src" --name spec --timeout 6 > "$SB/spec.out" 2>&1; then cat "$SB/spec.out"; bad '规约项目接入'; return; fi
  stree="$(cd "$SB/trees/aiw-spec-coord/spec repo" && pwd -P)"
  check '规约软链入树' test -L "$stree/CLAUDE.md"
  check '规约目录软链入树' test -L "$stree/.42cog"
  assert_eq '软链读到主仓规约' "$(cat "$stree/CLAUDE.md")" '规约正文'
  check 'manifest 已生成' test -s "$stree/.aiw/manifest.sha256"
  assert_contains "$stree/.aiw/manifest.sha256" 'CLAUDE.md' 'manifest 含规约条目'
  assert_eq '软链已排除不污染状态' "$(git -C "$stree" status --porcelain)" ''
  check 'manifest 接入时校验通过' bash "$SKILL/scripts/manifest.sh" check --project "$stree"
  printf '被改过\n' >> "$spec_src/CLAUDE.md"
  if bash "$SKILL/scripts/manifest.sh" check --project "$stree" > "$SB/drift.out" 2>&1; then bad '规约漂移应检出'; fi
  assert_contains "$SB/drift.out" 'FAILED' '漂移输出可见'
  assert_contains "$stree/.aiw/board.md" 'state/board.md' 'aias 项目看板为指针'
  assert_contains "$stree/.aiw/board.md" '## Worker 登记' '指针看板保留 worker 登记'
  new_project "dev repo"
  git -C "$PROJECT" init -q
  git -C "$PROJECT" -c user.name=fixture -c user.email=test@example.invalid -c commit.gpgsign=false commit -qm base --allow-empty
  if ! bash "$entry" onboard "$PROJECT" --name dev --dev --timeout 6 > "$SB/dev.out" 2>&1; then cat "$SB/dev.out"; bad 'dev 项目接入'; return; fi
  dtree="$(cd "$SB/trees/aiw-dev-coord/dev repo" && pwd -P)"
  check 'dev 层生成 coord 私有条款' test -f "$dtree/.aiw/coord.local.md"
  check 'dev 层生成 worker 私有条款' test -f "$dtree/.aiw/worker.local.md"
  check 'dev 层生成评审配置' test -f "$dtree/.aiw/review.md"
  assert_contains "$dtree/.aiw/coord.local.md" '三层验证' 'coord 私有条款含三层验证'
  assert_contains "$dtree/.aiw/review.md" '双谱系' '评审配置就位'
  printf '用户自改\n' >> "$dtree/.aiw/review.md"
  check '重复接入 dev 不覆盖评审配置' bash "$entry" onboard "$PROJECT" --name dev --dev --timeout 6
  assert_contains "$dtree/.aiw/review.md" '用户自改' '评审配置保留用户修改'
}
run_case 16 case_global
