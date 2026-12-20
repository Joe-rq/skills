# Skills

个人在用的 [Agent Skills](https://support.claude.com/en/articles/12512176-what-are-skills) 集合。技能正文是中文，下面的安装命令可以直接复制。

Eight personal skills for coding agents. They cover software design review, product-opportunity research, Git collaboration, content-first presentations, the [beautiful-mermaid](https://github.com/lukilabs/beautiful-mermaid) ASCII renderer, and a local tmux coordinator for several Claude Code projects.

Repository: [Joe-rq/skills](https://github.com/Joe-rq/skills)

## Who they are for

- People who already use Claude Code, Cursor, Codex, or another agent the [skills CLI](https://github.com/vercel-labs/skills) can install into.
- Reviewers and product folks who want a fixed multi-agent workflow (facts, then challenge, then a decision) instead of one long prompt.
- Anyone handing work through fork, feature branch, and pull request, or planning a deck before touching visuals.
- Someone running more than one local project who wants a single tmux entry point, a board, and an evidence trail.

`tmux-claude-coord`, `coord-ops`, and `coord-meta` are local Claude Code skills. They shell out to `~/.claude/skills/<name>/scripts/` and expect tmux on the machine. The other five are instruction skills: the agent reads `SKILL.md` and follows it.

## Install

Requires Node.js >= 22.20 and `npx`. The installer is the open-source [`skills` CLI](https://github.com/vercel-labs/skills). This is the 30-second path for Claude Code:

```bash
# See the eight skills without installing
npx skills add Joe-rq/skills --list

# Install all of them for Claude Code, into ~/.claude/skills/
npx skills add Joe-rq/skills --skill '*' -g -a claude-code -y
```

`-g` is user-wide. `-a claude-code` selects Claude Code. `-y` skips the confirmation prompt. The coord scripts look up that exact directory, so this is the command to copy.

One skill:

```bash
npx skills add Joe-rq/skills --skill product-opportunity-research -g -a claude-code -y
```

The same names work for any skill in the table below. For another agent, change the `-a` value (`cursor`, `codex`, and the rest are listed in the [supported agents](https://github.com/vercel-labs/skills/blob/main/docs/agents.md) doc). Drop `-g` to install into the current project instead of your home directory. A project install does not put the coord scripts on `~/.claude/skills/`; copy those three directories there if you use them.

### 42plugin

[活水插件](https://42plugin.com/docs/cli-git-install) can install this git repository directly. Log in first with `42plugin auth`. Installs are project-local unless you pass `--global`; use the global form for the coordinator skills because their scripts read from `~/.claude/skills/`.

```bash
# User-wide install, required for the coordinator scripts
42plugin install github.com/Joe-rq/skills --global

# Or install one instruction skill into the current project
42plugin install github.com/Joe-rq/skills/product-opportunity-research
```

### Copy a directory

From the root of a cloned `Joe-rq/skills` checkout:

```bash
mkdir -p ~/.claude/skills
cp -R tmux-claude-coord coord-ops coord-meta ~/.claude/skills/
```

The coordinator skills require bash and tmux. On Windows, run the copy command in WSL/MSYS2 with both installed; native `cmd.exe` or PowerShell is not a supported coordinator runtime.

## What's included

| Skill | Version | Use it when you want |
| --- | --- | --- |
| [adaptive-team-research](adaptive-team-research/SKILL.md) | 1.5.0 | A design or architecture review. It picks centralized, domain-lead, or peer mode, then runs facts, debate, and consensus. Peer mode closes with a vote matrix. A Critic challenges the other roles and can escalate a finding. It stops for your confirmation before round 1. |
| [product-opportunity-research](product-opportunity-research/SKILL.md) | 1.0.1 | A product-opportunity study. Six agents (user JTBD, workflow, tech feasibility, system integration, compliance, business) analyze independently, cross-examine, then score on 11 dimensions. Output is an opportunity map, a keep/watch/drop list, a 0–36 month roadmap, and packaging. |
| [git-collaboration](git-collaboration/SKILL.md) | 1.0.0 | Fork, feature branch, and pull request. Includes the 7-step flow, commit types, branch rules, and 7 situations: behind upstream, a rejected push, conflicts, a committed secret, reading ahead/behind, undoing uncommitted or recent commits, and commits made on the wrong branch. |
| [ppt-methodology-coach](ppt-methodology-coach/SKILL.md) | 1.0.0 | A deck planned content-first: purpose (understand vs persuade), a locked page outline, visual style, content / visual / experience review checklists, asset limits, then output format. Each phase waits for you. |
| [mermaid-ascii-renderer](mermaid-ascii-renderer/SKILL.md) | 1.1.0 | An implementation guide for the beautiful-mermaid ASCII and Unicode renderer (flowchart, state, sequence, class, and ER): layout, routing, theming, and failure cases. |
| [tmux-claude-coord](tmux-claude-coord/SKILL.md) | 2.0.0 | One global coordinator for several local projects: onboard, priority board, ready handshake, handoff, watchdog, and a daily report. Each project keeps its own coord, worktree, and board. |
| [coord-ops](coord-ops/SKILL.md) | 0.1.0 | Optional recovery layer for the coordinator. Records 429 backoff, runs a read-only watchdog, and keeps a ready queue tied to a decision and attempt. It does not restart sessions, switch models, or install a daemon. |
| [coord-meta](coord-meta/SKILL.md) | 0.1.0 | Optional cross-project layer. Versioned priority decisions, an evidence ledger (SHA-256, idempotent replay), a daily report, and a webhook you run yourself against that report's SHA. It counts delivery, intervention, recovery, and cost. |

Versions are the `metadata.version` (or top-level `version`) in each `SKILL.md`.

Install `tmux-claude-coord` together with `coord-ops` and `coord-meta` when you want the global coordinator. The core skill points at the other two for priority changes, the evidence ledger, and the ready queue. `coord-meta` calls into `coord-ops` when it picks the next task. Either add-on can be skipped if you only want onboarding and the board.

## Use

Start a new Claude Code session so it reads the skills you just installed.

`ppt-methodology-coach`, `tmux-claude-coord`, `coord-ops`, and `coord-meta` set `user-invocable`, so you can call them as slash commands. The three coordinator skills also set `disable-model-invocation`, so a matching sentence does not start them on its own:

```text
/ppt-methodology-coach 帮我做一个关于 AI 编程助手的内部培训 PPT
/tmux-claude-coord status
/coord-ops --project /absolute/path/to/project --once
/coord-meta report
```

The other four trigger from the conversation when the request matches the skill description. Examples:

```text
帮我多角度分析一下这个设计方案
帮我做一个深度研究，主题是智能家居安全产品的市场机会
帮我创建一个功能分支并提交代码
怎么用 beautiful-mermaid 生成 ASCII 图表？
```

`tmux-claude-coord` entry points, from its `SKILL.md`, are `status`, `start`, `plan`, `onboard`, `watchdog`, `next`, and `report`. Run `status` first.

## Repository layout

```text
.
├── adaptive-team-research/     SKILL.md, references/, assets/
├── product-opportunity-research/
├── git-collaboration/          also has README.md and references/
├── mermaid-ascii-renderer/     SKILL.md plus a reference set
├── ppt-methodology-coach/
├── tmux-claude-coord/          scripts/, templates/, tests/
├── coord-ops/                  scripts/, tests/
├── coord-meta/                 scripts/, tests/
├── LICENSE
└── README.md
```

Each skill is a directory with a `SKILL.md` entry file. `references/` holds the long-form material the skill tells the agent to open when needed. The coordinator skills keep their shell scripts next to `SKILL.md`.

### Conventions for a new skill

- Directory name in kebab-case, matching the frontmatter `name`.
- `SKILL.md` is the entry. Keep the everyday path there, and put long reference material under `references/`.
- Put the version in frontmatter as a semver string (`metadata.version`, or a top-level `version` as in `git-collaboration`).

## Recent updates

| Date | Skill | What changed |
| --- | --- | --- |
| 2026-12-18 | tmux-claude-coord | Convention symlinks and manifest drift checks, an aias board pointer (`state/board.md` is the source of truth on those projects), spawn fences (`--allow-test` / `--allow-cmd`), inbox as a first-class channel with stall detection, `deliver.py` two-phase delivery, and an `onboard --dev` acceptance layer. |
| 2026-11-22 | tmux-claude-coord, coord-ops, coord-meta | Machine-readable handoff, generation fencing, short startup, policy, and migration / reconcile / lock support. Added the optional recovery layer and the cross-project operating layer. |
| 2026-11-09 | tmux-claude-coord | v1.0.2. `upgrade` / `succeed`, private `coord.local` clauses, `spawn --timeout` / `--recheck`, tmux exact match, and an `&` rendering fix. |
| 2026-11-05 | tmux-claude-coord | v1.0.1. Unattended discipline for coord and worker sessions, plus idle subscription and deadlock detection on the entry session. |
| 2026-11-02 | tmux-claude-coord | v1.0.0. tmux workspace and coord init, ready handshake, multi-session rules. |
| 2026-09-29 | ppt-methodology-coach | v1.0.0. Content-first presentation workflow. |
| 2026-07-07 | git-collaboration | v1.0.0. Fork, feature branch, and pull request workflow. |
| 2026-03-18 | repository | Renamed `my-claude-skills` to `skills`. Install from `Joe-rq/skills`. |
| 2026-03-18 | product-opportunity-research | v1.0.1. Six-agent cross-examination, 11-dimension scores, opportunity map, 0–36 month roadmap. |
| 2026-03-13 | adaptive-team-research | v1.3.1. Required canvas file, required owner on each action, and a hard stop until the user confirms the mode. Current version in `SKILL.md` is 1.5.0. |
| 2026-02-27 | product-opportunity-research | First version of the six-agent study. |
| 2026-02-18 | repository | Standardized on `SKILL.md` and frontmatter. |
| 2026-02-18 | adaptive-team-research | Folded multi-perspective review into the three collaboration modes. |
| 2026-01-30 | mermaid-ascii-renderer | Scope, API detail, examples, a failure decision tree, and an extension guide. |

## Contributing

1. Fork [Joe-rq/skills](https://github.com/Joe-rq/skills).
2. Create a feature branch.
3. Commit in the existing style: `docs:`, `feat:`, `fix:`, or `chore:`, then a short description.
4. Open a pull request.

## License

[MIT](LICENSE). Copyright (c) 2024–2026 Joe.

Maintainer: Joe. Collection started 2024-12. This README was updated 2026-12-20.

- [What are skills?](https://support.claude.com/en/articles/12512176-what-are-skills)
- [skills CLI](https://github.com/vercel-labs/skills)
- [beautiful-mermaid](https://github.com/lukilabs/beautiful-mermaid), the project `mermaid-ascii-renderer` documents
