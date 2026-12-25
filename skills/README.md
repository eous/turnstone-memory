# Skills

Claude Code skills used in Turnstone development. They are not memories: the index generator and
the disclosure scanner read only `collections/`, so review changes here by hand and propose them
on an ordinary maintenance branch rather than a `memory/` one.

## review

`/review` runs a multi-stage code review. Six finders work in parallel, one per dimension: bugs,
security, performance, quality, regressions against the base, and simplification of the design.
A verify stage re-reads the source behind every claim, an optional sweep looks for variants and
gaps on high-stakes changes, and a single sanity stage merges the findings, checks each fix and
writes the report.

- `review/commands/review.md`: the slash command that orchestrates the pipeline from the top level.
- `review/agents/`: the six finders and the verify, sweep and sanity agents it launches.
- `review/agents/code-reviewer.md`: a single-pass reviewer for another agent to launch when the
  pipeline is more than a change needs. It is not one of the pipeline's stages.

Install them for every project, or copy them into one project's `.claude/` directory instead:

```sh
cp skills/review/commands/review.md ~/.claude/commands/
cp skills/review/agents/*.md ~/.claude/agents/
```

The security and performance finders each describe Turnstone's own surfaces in a
project-specific section; replace it when reviewing another codebase.

## format-on-edit

A hook that runs after the edit tools and formats a Python file with ruff, but only when the
file's own project would. A hook that runs a formatter on every edited file reflows unrelated
code wherever a repository is not kept in that formatter's style, and a one-line edit becomes a
whole-file diff.

A file is formatted when all of these hold, and is otherwise left alone:

- It is a regular `.py` file inside a repository.
- The settings file ruff would use for it has a `[format]` or `[tool.ruff.format]` section, so
  the project formats with ruff and does not merely lint with it.
- `ruff check --show-files .`, run from the repository root, lists it. The project's include
  and exclude settings and its `.gitignore` are ruff's to interpret, not the hook's.

Other languages are not handled, and the hook always exits 0.

- `format-on-edit/format-on-edit.sh`: the hook.
- `format-on-edit/format-on-edit.test.sh`: its checks. The first part uses a stub ruff. The
  second runs the real one on throwaway projects, when ruff is on `PATH` or `REAL_RUFF` names it.

To try the hook before installing it:

```sh
bash skills/format-on-edit/format-on-edit.test.sh bash skills/format-on-edit/format-on-edit.sh
```

To install it, copy both files and point the post-tool hook for `Write|Edit` in
`~/.claude/settings.json` at the script:

```sh
mkdir -p ~/.claude/hooks
cp skills/format-on-edit/format-on-edit.sh ~/.claude/hooks/
cp skills/format-on-edit/format-on-edit.test.sh ~/.claude/hooks/
```

```json
"hooks": {
  "PostToolUse": [
    {
      "matcher": "Write|Edit",
      "hooks": [
        { "type": "command", "command": "bash \"$HOME/.claude/hooks/format-on-edit.sh\"" }
      ]
    }
  ]
}
```

Then run `bash ~/.claude/hooks/format-on-edit.test.sh`, which drives the hook through that
settings entry.
