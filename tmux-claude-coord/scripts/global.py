"""全局入口。projects.tsv 沿用 coord-meta 的格式，实时读取换班后的窗口。"""
import argparse
import datetime
import fcntl
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys

CORE = Path(__file__).resolve().parent.parent
META = CORE.parent / "coord-meta/scripts"
OPS = CORE.parent / "coord-ops/scripts"
HOME = Path(os.environ.get("AIW_META_HOME", "~/.claude/aiw/meta")).expanduser().resolve()
HUB = HOME / "global"
TREES = Path(os.environ.get("AIW_WORKTREE_ROOT", "~/.codex/worktrees")).expanduser().resolve()
GLOBAL = "aiw-global"


def require(ok, reason):
    if not ok:
        raise ValueError(reason)


def run(*args):
    return subprocess.run(args, check=True, text=True, stdout=subprocess.PIPE).stdout.rstrip("\n")


def git(root, *args):
    return run("git", "-C", root, *args)


def rows():
    registry = HOME / "projects.tsv"
    result = []
    if registry.exists():
        for line in registry.read_text().splitlines():
            if line and not line.startswith("#"):
                path, session, priority, _ = line.split("\t")
                result.append((Path(path), session, int(priority)))
    return sorted(result, key=lambda row: (-row[2], str(row[0])))


def field(file, prefix):
    hits = [s[len(prefix):] for s in file.read_text().splitlines() if s.startswith(prefix)]
    require(len(hits) == 1 and hits[0], f"{file} 缺失或重复字段 {prefix}")
    return hits[0]


def identity(root):
    meta = root / ".aiw/workspace.md"
    require(field(meta, "- 项目根目录：") == str(root), f"目录身份不符 {root}")
    session = field(meta, "- tmux 工作区：")
    require(re.fullmatch("[a-z0-9][a-z0-9-]{0,31}", session), "工作区名无效")
    return session


def live(root, session):
    """窗口名、代际和本次启动 nonce 同时匹配才承认握手。"""
    state = root / ".aiw"
    meta = state / "workspace.md"
    require(identity(root) == session, "登记与工作区身份不符")
    window = field(meta, "- coord 窗口：")
    name = field(meta, "- coord 会话名：")
    gen = field(meta, "- coord 代数：")
    fmt = "\t".join("#{"+key+"}" for key in (
        "window_name", "pane_id", "pane_dead", "pane_current_path", "pane_start_command"))
    panes = run("tmux", "list-panes", "-s", "-t", "="+session, "-F", fmt)
    found = [line.split("\t", 4) for line in panes.splitlines() if line.startswith(window+"\t")]
    require(len(found) == 1, f"{window} 窗格缺失或不唯一")
    _, pane, dead, cwd, start = found[0]
    require(dead == "0" and cwd == str(root), f"{pane} 已退出或目录不符")
    handoff = state / "handoffs/coord.md"
    ready = field(handoff, "AIW_READY: ")
    require(re.fullmatch(r"[0-9]+-[0-9]+", ready) and
            f"AIW_COORD_GENERATION={gen} claude --name {name} " in start and
            f"/launch/coord-{ready}-boot.md" in start and
            field(handoff, "AIW_COORD_GENERATION: ") == gen and
            field(handoff, "AIW_ATTEMPT_ID: ") == ready, f"{pane} 本代握手未核实")
    status = field(handoff, "AIW_STATUS: ")
    require(status != "booting", "正在启动")
    return f"{window} {pane} {name} 第{gen}代 {status}"


def board(watch=False):
    projects = rows()
    print(f"全局看板 · {len(projects)} 个项目 · {HOME}", flush=True)
    entries = ([(HUB, GLOBAL, "总控")] if HUB.exists() else []) + projects
    failures = 0
    for root, session, priority in entries:
        try:
            detail = live(root, session)
        except (ValueError, OSError, subprocess.CalledProcessError) as exc:
            detail = "待核查 " + ("会话不可达" if isinstance(exc, subprocess.CalledProcessError) else str(exc))
            failures += 1
        print(f"[{priority}] {session} · {detail} · {root}", flush=True)
        if watch and root != HUB:
            try:
                check_paths(root)
                require(identity(root) == session, "登记身份不符")
            except (OSError, ValueError) as exc:
                print("跳过巡检", exc)
                failures += 1
                continue
            failures += int(subprocess.call(["bash", OPS/"watchdog.sh", "--project", root, "--once"]) != 0)
    return int(watch and failures > 0)


def write_new(file, text):
    if not file.exists():
        with file.open("x") as stream:
            stream.write(text)


def check_paths(root):
    require(not any(c in str(root) for c in '\r\n\t\\'), "路径包含不支持的控制符或反斜杠")
    require(root == root.resolve(), f"路径含软链接 {root}")
    state = root / ".aiw"
    require(not (root/".gitignore").is_symlink() and not state.is_symlink(), "拒绝通过链接修改项目")
    if state.exists():
        require(state.is_dir() and not any(p.is_symlink() for p in state.rglob("*")), ".aiw 需为无软链接的目录")


def check_session(root, session):
    exists = subprocess.call(["tmux", "has-session", "-t", "="+session],
                             stderr=subprocess.DEVNULL) == 0
    if exists:
        print("复用前核对", live(root, session))


def launch(root, session, timeout):
    subprocess.run(["bash", CORE/"scripts/project-init.sh", "--timeout", str(timeout),
                    root, session], check=True)
    print("核验通过", live(root, session))


SPEC_RELS = ("CLAUDE.md", "AGENTS.md", ".42cog", "specs")


def link_specs(root, source, exclude):
    """把主仓未跟踪的规约软链进隔离工作树：真相源在主仓，工作树只借道读取。"""
    linked = []
    for rel in SPEC_RELS:
        origin = source / rel
        target = root / rel
        if not origin.exists() and not origin.is_symlink():
            continue
        if target.exists() or target.is_symlink():
            continue
        if git(source, "ls-tree", "--name-only", "HEAD", "--", rel):
            continue  # 已跟踪文件应已检出；缺失是删除现场，不用软链掩盖
        target.symlink_to(origin)
        linked.append(rel)
        pattern = "/" + rel + "\n"
        if pattern.strip() not in exclude.read_text():
            with exclude.open("a") as out:
                out.write(pattern)
    if linked:
        print("规约软链", " ".join(linked), "（真相源在主仓，勿改工作树副本）")


DEV_TEMPLATES = (("coord-dev.md", "coord.local.md"),
                 ("worker-dev.md", "worker.local.md"),
                 ("review.md", "review.md"))


def render_dev(state, root, session):
    subs = {"{{PROJECT}}": str(root), "{{SESSION}}": session,
            "{{COORD_NAME}}": session + "-coord", "{{SKILL_DIR}}": str(CORE),
            "{{DATE}}": datetime.date.today().isoformat()}
    for tpl_name, out_name in DEV_TEMPLATES:
        tpl = CORE / "templates" / tpl_name
        require(tpl.is_file(), "技能模板缺失：" + str(tpl))
        text = tpl.read_text(encoding="utf-8")
        for key, value in subs.items():
            text = text.replace(key, value)
        out = state / out_name
        if out.exists():
            print("沿用已有", out)
        else:
            write_new(out, text)
            print("建", out)


def onboard(args):
    source = args.project.expanduser().resolve(strict=True)
    require(source.is_dir() and source != HUB, "请指定有效项目目录")
    check_paths(source)
    require(source not in (Path("/"), Path.home(), HOME), "不能把根目录、用户主目录或全局状态当作项目")
    existing = (source/".aiw/workspace.md").is_file()
    require(not args.adopt or existing, "--adopt 要求已有 .aiw/workspace.md")
    require(existing or not (source/".aiw").exists(), "已有未标识的 .aiw，请先核对归属")
    slug = args.name or re.sub("[^a-z0-9]+", "-", source.name.lower()).strip("-")[:28]
    if existing:
        session = identity(source)
        require(not args.name or session == "aiw-"+slug, "旧项目沿用原工作区名")
    else:
        require(re.fullmatch("[a-z0-9][a-z0-9-]{0,27}", slug), "请用 --name 指定 1 至 28 位小写英文短名")
        session = "aiw-"+slug
    require(session != GLOBAL, "aiw-global 为全局保留名")
    isolated = not existing and (source/".git").exists()
    if not existing and not isolated and shutil.which("git"):
        require(subprocess.call(["git", "-C", source, "rev-parse", "--git-dir"],
                                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL) != 0,
                "请指定 Git 项目根目录")
    root = TREES / (session+"-coord") / source.name if isolated else source
    check_paths(root)
    require(root != HUB and (not isolated or source not in root.parents), "工作树必须在主仓之外")
    if isolated:
        require(not git(source, "ls-files", "--", ".aiw"), "仓库已跟踪 .aiw，请先核对")
        revision = git(source, "rev-parse", "--verify", "HEAD^{commit}")
        if root.exists():
            require((root/".git").is_file() and git(root, "rev-parse", "--show-toplevel") == str(root)
                    and git(root, "rev-parse", "--path-format=absolute", "--git-common-dir") ==
                    git(source, "rev-parse", "--path-format=absolute", "--git-common-dir")
                    and (root/".aiw/source.txt").read_text().strip("\n") == str(source),
                    f"工作树路径已占用 {root}")
        else:
            require(not git(source, "ls-tree", "--name-only", "HEAD", "--", ".aiw"),
                    "HEAD 中已有受版本控制的 .aiw")
        print("隔离工作树", "沿用已有基线" if root.exists() else revision, "· 不同步未提交更改")
    priority = args.priority if args.priority is not None else 50
    for path, session_id, rank in rows():
        if path == root or session_id == session or path == source:
            require(path == root and session_id == session, f"项目或会话已登记 {path} {session_id}")
            require(args.priority in (None, rank), "改优先级请用 priority 并记录决策")
            priority = rank
        elif (path/".aiw/source.txt").is_file():
            require((path/".aiw/source.txt").read_text().rstrip("\n") != str(source),
                    f"主仓已接入 {session_id}")
    probe = root if root.exists() else next((p for p in root.parents if p.exists()), source)
    try:
        usage = shutil.disk_usage(probe)
        disk_pct = usage.used * 100 // usage.total if usage.total else 0
    except OSError:
        disk_pct = 0
    if disk_pct > 80:
        print(f"注意：磁盘使用率 {disk_pct}%（>80%），接入前建议先清理大户，本次不阻断。")
    print("仅登记" if args.adopt else "接入", source, "→", root, session, "优先级", priority, flush=True)
    if getattr(args, "dev", False):
        print("dev 层：将生成 .aiw/coord.local.md、.aiw/worker.local.md、.aiw/review.md（已存在则保留）")
    if args.command == "plan":
        return
    if not args.adopt:
        handoff = root/".aiw/handoffs/coord.md"
        if handoff.exists():
            require("AIW_ATTEMPT_ID: " in handoff.read_text() and
                    "AIW_COORD_GENERATION: " in handoff.read_text(),
                    "旧版交接页需先迁移，或使用 --adopt 仅登记")
        check_session(root, session)
        if isolated and not root.exists():
            root.parent.mkdir(parents=True, exist_ok=True)
            subprocess.run(["git", "-C", source, "worktree", "add", "--detach", root, revision], check=True)
            check_paths(root)
            (root/".aiw").mkdir()
            write_new(root/".aiw/source.txt", str(source)+"\n")
        state = root/".aiw"
        state.mkdir(exist_ok=True)
        if isolated:
            exclude = Path(git(root, "rev-parse", "--path-format=absolute", "--git-path", "info/exclude"))
            require(not exclude.is_symlink(), "拒绝通过链接修改 Git 本地排除文件")
            if subprocess.call(["git", "-C", root, "check-ignore", "-q", ".aiw/"]) == 1:
                exclude.parent.mkdir(parents=True, exist_ok=True)
                with exclude.open("a") as out:
                    out.write("\n/.aiw/\n")
            link_specs(root, source, exclude)
        subprocess.run(["bash", CORE/"scripts/manifest.sh", "write",
                        "--project", str(root), "--source", str(source)], check=True)
        if getattr(args, "dev", False):
            render_dev(state, root, session)
        write_new(state/"onboard.md", f"""# 项目开工单 · {session}

主目录 {source}
协调目录 {root}

你只管理本项目，向全局大总管汇报目标、证据、阻塞和下一步。
先读项目的 AGENTS.md、CLAUDE.md（如有）及 .aiw 工作合同，核对 workspace.md。
本单只授权就绪握手。收到具体工单后再派工，写任务各用独立工作树。
不改主仓分支，不代替用户授权。关键信息写回看板和交接页，稳定约定写入 memory.md。
""")
        write_new(state/"memory.md", "# 项目记忆 · "+session+"\n\n## 已确认约定\n\n## 验收方法\n\n## 已知风险\n")
        launch(root, session, args.timeout)
    subprocess.run(["bash", META/"registry.sh", "register", "--project", root,
                    "--priority", str(priority)], check=True)
    if args.adopt:
        print("已登记，未启动或更改原工作区。")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    actions = parser.add_subparsers(dest="command", required=True)
    for name in ("status", "watchdog", "next", "report"):
        actions.add_parser(name)
    for name in ("start", "plan", "onboard"):
        sub = actions.add_parser(name)
        sub.add_argument("--timeout", type=int, default=90)
        if name != "start":
            sub.add_argument("project", type=Path)
            sub.add_argument("--name")
            sub.add_argument("--priority", type=int)
            sub.add_argument("--adopt", action="store_true")
            sub.add_argument("--dev", action="store_true")
    args = parser.parse_args()
    os.environ.update(AIW_META_HOME=str(HOME), AIW_COORD_HOME=str(CORE), AIW_OPS_HOME=str(OPS.parent))
    os.umask(0o077)
    if args.command in ("status", "watchdog"):
        return board(args.command == "watchdog")
    if args.command == "next":
        return subprocess.call(["bash", META/"registry.sh", "next"])
    if args.command == "report":
        return subprocess.call(["bash", META/"report.sh"])
    require(args.timeout > 0 and (getattr(args, "priority", None) or 0) >= 0, "超时须为正，优先级须非负")
    if args.command == "plan":
        return onboard(args)
    require(os.getenv("AIW_ROLE") not in ("coord", "worker"),
            "请由全局入口接入项目")
    if os.getenv("AIW_ROLE") == "global":
        require(field(HUB/".aiw/workspace.md", "- coord 代数：") == os.getenv("AIW_COORD_GENERATION"),
                "旧代全局大总管不能变更登记")
    if not getattr(args, "adopt", False):
        for cmd in ("tmux", "claude"):
            require(shutil.which(cmd), "缺少依赖 "+cmd)
    require((META/"registry.sh").is_file() and (OPS/"watchdog.sh").is_file(), "缺少 coord-meta 或 coord-ops")
    HOME.mkdir(parents=True, exist_ok=True)
    with (HOME/"onboard.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        if args.command == "start":
            check_paths(HUB)
            check_session(HUB, GLOBAL)
            HUB.mkdir(exist_ok=True)
            launch(HUB, GLOBAL, args.timeout)
        else:
            onboard(args)
    return board()


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (ValueError, OSError, subprocess.CalledProcessError) as exc:
        sys.exit(f"全局大总管 · {exc}")
