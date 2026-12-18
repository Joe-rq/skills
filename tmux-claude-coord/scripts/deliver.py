#!/usr/bin/env python3
"""摘要绑定的两阶段交付：commit 与 push 只接受证据目录与工作树完全一致的候选。

证据目录（默认 .aiw/evidence/<TAG>/）里放三份文件：
  commit.txt     提交信息明文，将按字节算 SHA-256
  approved.json  {"msg": <commit.txt 的 sha256>, "tree": <批准时的 git write-tree>}
  candidate.txt  允许进入提交的文件清单（相对路径，一行一个，仅 commit 阶段用）
push 阶段另需 validated-sha（已验收提交的完整 SHA）。

任一指纹不符（树被改、提交信息被改、暂存集与清单不符、基线已漂移、目标分支已存在）
立即停止，不做任何写入。用法：

  deliver.py --repo DIR --branch BR --base SHA --evidence DIR [--remote URL] commit|push
"""
import argparse
import hashlib
import json
import subprocess
import sys
from pathlib import Path


def git(repo, *args):
    return subprocess.check_output(
        ["git", *args], cwd=repo, text=True).strip()


def remote_sha(repo, ref):
    out = git(repo, "ls-remote", "--heads", "origin", ref)
    return out.split()[0] if out else ""


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repo", required=True, type=Path)
    parser.add_argument("--branch", required=True)
    parser.add_argument("--base", required=True, help="基线提交（origin/main 当次核对值）")
    parser.add_argument("--evidence", required=True, type=Path)
    parser.add_argument("--remote", help="可选：期望的 origin push URL（精确匹配）")
    parser.add_argument("action", choices=("commit", "push"))
    args = parser.parse_args()

    repo = args.repo.resolve()
    ref = "refs/heads/" + args.branch

    def require(cond, detail):
        if not cond:
            raise SystemExit("交付已停止：" + detail)

    try:
        require(Path.cwd().resolve() == repo, "必须在目标工作树目录内运行")
        require(git(repo, "symbolic-ref", "HEAD") == ref, "当前分支与目标分支不符")
        if args.remote:
            require(git(repo, "remote", "get-url", "--push", "--all", "origin") == args.remote,
                    "origin 地址与批准值不符")
        approve = json.loads((args.evidence / "approved.json").read_text(encoding="utf-8"))
        msg_bytes = (args.evidence / "commit.txt").read_bytes()
        require(hashlib.sha256(msg_bytes).hexdigest() == approve["msg"], "提交信息指纹不符")
        require(git(repo, "write-tree") == approve["tree"], "暂存树与批准指纹不符")
        require(not git(repo, "diff", "--name-only"), "存在未暂存改动")
        require(remote_sha(repo, "main") == args.base, "origin/main 基线已漂移")

        if args.action == "commit":
            require(git(repo, "rev-parse", "HEAD") == args.base, "HEAD 不在基线提交上")
            require(not remote_sha(repo, args.branch), "远端目标分支已存在")
            staged = set(git(repo, "diff", "--cached", "--name-only").splitlines())
            candidate = {line.strip() for line in
                         (args.evidence / "candidate.txt").read_text(encoding="utf-8").splitlines()
                         if line.strip()}
            require(staged == candidate, "暂存文件集与候选清单不符")
            git(repo, "diff", "--cached", "--check")
            email = git(repo, "show", "-s", "--format=%ae", args.base)
            require(email.endswith("@users.noreply.github.com")
                    and git(repo, "show", "-s", "--format=%an", args.base)
                    == git(repo, "config", "user.name"), "提交者身份与基线不一致")
            print(git(repo, "-c", "user.email=" + email, "commit", "-F",
                      str(args.evidence / "commit.txt")))
            print(git(repo, "rev-parse", "HEAD"))
        else:
            sha = git(repo, "rev-parse", "HEAD")
            require(sha == (args.evidence / "validated-sha").read_text(encoding="utf-8").strip(),
                    "HEAD 与已验收提交不符")
            require(git(repo, "rev-parse", "HEAD^") == args.base, "提交父级不在基线上")
            require(git(repo, "rev-parse", "HEAD^{tree}") == approve["tree"],
                    "提交树与批准指纹不符")
            require(not git(repo, "status", "--porcelain"), "工作区不干净")
            print(git(repo, "-c", "push.followTags=false", "push", "--set-upstream",
                      "origin", ref + ":" + ref))
            require(remote_sha(repo, args.branch) == sha, "推送后远端核对不符")
            print("origin", args.branch, sha)
    except subprocess.CalledProcessError as exc:
        raise SystemExit(f"交付已停止：命令失败 git {' '.join(exc.cmd[1:5])}…")
    return 0


if __name__ == "__main__":
    sys.exit(main())
