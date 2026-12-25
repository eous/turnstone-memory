#!/usr/bin/env bash
# Formats a Python file with ruff after the Write or Edit tool has changed it, if and only if
# the file's own project would format it. The tool call arrives as JSON on stdin. Wired up as
# the PostToolUse hook in ~/.claude/settings.json; the two travel together, and
# format-on-edit.test.sh beside this file checks both.
#
# An edit must never reflow code that its repository does not keep in ruff's style. So all of
# these have to hold, and otherwise the file is left alone:
#
#   - It is a regular .py file, not a symbolic link, inside a repository.
#   - The settings file ruff would use for it has a [format] or [tool.ruff.format] section: the
#     project formats with ruff, and does not merely lint with it. That file is the nearest
#     .ruff.toml, ruff.toml, or pyproject.toml that mentions ruff, from the file's directory up
#     to the repository root.
#   - ruff, asked from the repository root, counts the file among the project's files. Its
#     include and exclude settings and .gitignore are ruff's to interpret, not this script's.
#
# Only Python is handled: for ruff, "would the project format this file" can be asked of the
# tool itself. Formatter errors are discarded and the hook always exits 0, so it can never fail
# a tool call.

exec 2>/dev/null

f=$(jq -r '.tool_input.file_path // .tool_input.filePath // empty | select(contains("\n") | not)')
case "$f" in
    *.py) ;;
    *) exit 0 ;;
esac
case "$f" in
    /*) ;;
    *) f=$PWD/$f ;;
esac

# Work on the path as it is on disk, so the project that is checked is the one the file is in.
dir=$(cd -P "$(dirname "$f")" && pwd -P) || exit 0
f=$dir/$(basename "$f")
[ -f "$f" ] && [ ! -L "$f" ] || exit 0

# The repository root: the nearest directory, from the file's own upward, that holds .git.
root=$dir
until [ -e "$root/.git" ]; do
    [ "$root" = / ] && exit 0
    root=$(dirname "$root")
done

# The settings file ruff would use. In one directory ruff prefers .ruff.toml, then ruff.toml,
# then a pyproject.toml with ruff settings. Any pyproject.toml that mentions ruff is taken to
# be one, which errs toward leaving the file alone.
cfg=
d=$dir
while :; do
    if [ -f "$d/.ruff.toml" ]; then
        cfg=$d/.ruff.toml
    elif [ -f "$d/ruff.toml" ]; then
        cfg=$d/ruff.toml
    elif [ -f "$d/pyproject.toml" ] && grep -qw ruff "$d/pyproject.toml"; then
        cfg=$d/pyproject.toml
    fi
    [ -n "$cfg" ] && break
    [ "$d" = "$root" ] && exit 0
    d=$(dirname "$d")
done
case "$cfg" in
    */pyproject.toml) section='^[[:space:]]*\[tool\.ruff\.format\]' ;;
    *) section='^[[:space:]]*\[format\]' ;;
esac
grep -q "$section" "$cfg" || exit 0

cd "$root" || exit 0
ruff check --show-files . | grep -Fxq -e "$f" || exit 0
ruff format --force-exclude "$f"
exit 0
