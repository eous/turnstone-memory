#!/usr/bin/env bash
# Checks format-on-edit.sh and the settings.json entry that runs it.
#
#   bash ~/.claude/hooks/format-on-edit.test.sh              the hook as settings.json runs it
#   bash ~/.claude/hooks/format-on-edit.test.sh <command...>  any other command, for comparison
#
# Part 1 uses a stub ruff and compares the calls the hook makes. Part 2 runs the real ruff on
# small throwaway projects and compares the files. It needs ruff on PATH, or REAL_RUFF set to
# its path, and is skipped without one. Nothing outside a temporary directory is touched. Exits
# non-zero if any case fails.
set -u
HERE=$(cd "$(dirname "$0")" && pwd -P)
SETTINGS=${SETTINGS:-$HOME/.claude/settings.json}
REAL_RUFF=${REAL_RUFF:-$(command -v ruff 2>/dev/null)}
entry() {
    jq -r '.hooks.PostToolUse[] | select(.matcher == "Write|Edit") | .hooks[0].command' \
        "$SETTINGS"
}
if [ $# -gt 0 ]; then
    # The hook is run from other directories, so a relative path to a file is made absolute.
    HOOK=()
    for arg in "$@"; do
        case "$arg" in
            /*) ;;
            *) [ -e "$arg" ] && arg=$PWD/$arg ;;
        esac
        HOOK+=("$arg")
    done
else
    HOOK=(sh -c "$(entry)")
fi

T=$(mktemp -d "${TMPDIR:-/tmp}/format-hook-test.XXXXXX") && T=$(cd "$T" && pwd -P) || exit 1
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/bin-none"
LOG=$T/log
export LOG
# The stub ruff lists every .py file below the directory it is asked from, except under a
# directory called skipme (standing in for whatever the project excludes), and records the
# format calls it receives.
cat > "$T/bin/ruff" <<'EOF'
#!/bin/sh
if [ "$1" = check ] && [ "$2" = --show-files ]; then
    pwd -P > "$LOG.listed-from"
    find "$(pwd -P)" -name '*.py' -type f -not -path '*/skipme/*'
    exit 0
fi
{ printf 'ruff'; for a in "$@"; do printf '|%s' "$a"; done; echo; } >> "$LOG"
exit ${STUB_EXIT:-0}
EOF
for name in black npx gofmt rustfmt; do
    printf '#!/bin/sh\necho "%s $*" >> "$LOG"\n' "$name" > "$T/bin/$name"
done
chmod +x "$T/bin"/*
# The hook runs with nothing on PATH but the stub tools and the few commands it needs, so no
# formatter that happens to be installed on this machine can take part.
BASE=$T/base
mkdir -p "$BASE"
for tool in sh bash jq grep dirname basename find; do
    found=$(command -v "$tool") || {
        echo "cannot run: $tool is not installed"
        exit 1
    }
    ln -s "$found" "$BASE/$tool"
done
pass=0
fail=0
ok() {
    pass=$((pass + 1))
    printf 'ok    %s\n' "$1"
}
bad() {
    fail=$((fail + 1))
    printf 'FAIL  %s\n      %s\n' "$1" "$2"
}
call() { jq -n --arg p "$1" --arg k "${KEY:-file_path}" '{tool_input: {($k): $p}}'; }
# Runs the hook on the tool call from stdin, with the stub tools first on PATH.
hook() {
    (cd "${RUN_IN:-$T}" && PATH="${BIN:-$T/bin}:$BASE" "${HOOK[@]}") \
        > "$T/stdout" 2> "$T/stderr"
}

# check <description> <file> <expected formatter calls>
# Options, set as variables in front of the call:
#   BIN       directory of stub tools (default: all of them installed)
#   KEY       JSON key that carries the path (default file_path)
#   RUN_IN    directory to run the hook from (default: the temporary directory)
#   ASKED_IN  directory ruff must have been asked for the project's files from
check() {
    local desc=$1 file=$2 want=$3 got rc from problem=
    : > "$LOG"
    rm -f "$LOG.listed-from"
    call "$file" | hook
    rc=$?
    got=$(cat "$LOG")
    [ "$got" = "$want" ] || problem="want: $want | got: $got"
    [ $rc -eq 0 ] || problem="$problem | exit $rc"
    [ ! -s "$T/stderr" ] || problem="$problem | stderr: $(head -c 200 "$T/stderr")"
    if [ -n "${ASKED_IN:-}" ]; then
        from=$(cat "$LOG.listed-from" 2>/dev/null)
        [ "$from" = "$ASKED_IN" ] || problem="$problem | files listed from ${from:-nowhere}"
    fi
    if [ -z "$problem" ]; then ok "$desc"; else bad "$desc" "$problem"; fi
}
RUFF="ruff|format|--force-exclude"
# formats <description> <file> [path the formatter must be given, if not <file>]
formats() { check "$1" "$2" "$RUFF|${3:-$2}"; }
# leaves <description> <file>: no formatter may be called.
leaves() { check "$1" "$2" ""; }

# raw <description> <stdin text>: the hook must exit 0, print no error and call nothing.
raw() {
    local rc
    : > "$LOG"
    printf '%s' "$2" | hook
    rc=$?
    if [ ! -s "$LOG" ] && [ $rc -eq 0 ] && [ ! -s "$T/stderr" ]; then
        ok "$1"
    else
        bad "$1" "exit $rc | calls: $(cat "$LOG") | stderr: $(head -c 200 "$T/stderr")"
    fi
}

mk() { mkdir -p "$(dirname "$1")" && : > "$1"; }
repo() { mkdir -p "$1/.git"; }
lines() { printf '%s\n' "$@"; }
R=$T/fx
A=$R/ruffrepo/pkg/a.py

echo "Part 1: decisions, with a stub ruff"

# --- the settings file ruff would use must declare its formatter
repo "$R/ruffrepo"
lines '[project]' 'name = "x"' 'dependencies = [' '    "ruff>=0.5",' ']' '' \
    '[tool.ruff]' 'line-length = 100' '' '[tool.ruff.format]' 'quote-style = "double"' \
    > "$R/ruffrepo/pyproject.toml"
mk "$A"
mk "$R/ruffrepo/b.py"
ASKED_IN=$R/ruffrepo formats "[tool.ruff.format] in pyproject -> ruff format, asked at the root" \
    "$A"

repo "$R/rufftoml"
lines '[format]' 'quote-style = "double"' > "$R/rufftoml/ruff.toml"
mk "$R/rufftoml/a.py"
formats "[format] in ruff.toml -> ruff format" "$R/rufftoml/a.py"

repo "$R/dotrufftoml"
lines '[format]' > "$R/dotrufftoml/.ruff.toml"
mk "$R/dotrufftoml/a.py"
formats "[format] in .ruff.toml -> ruff format" "$R/dotrufftoml/a.py"

repo "$R/shadowed"
lines '[tool.ruff.format]' > "$R/shadowed/pyproject.toml"
lines '[lint]' 'select = ["E"]' > "$R/shadowed/ruff.toml"
mk "$R/shadowed/a.py"
leaves "ruff.toml without [format] outranks the pyproject beside it -> untouched" \
    "$R/shadowed/a.py"

repo "$R/dotshadowed"
lines '[format]' > "$R/dotshadowed/ruff.toml"
lines '[lint]' > "$R/dotshadowed/.ruff.toml"
mk "$R/dotshadowed/a.py"
leaves ".ruff.toml without [format] outranks ruff.toml -> untouched" "$R/dotshadowed/a.py"

repo "$R/lintonly"
lines '[tool.ruff]' 'line-length = 100' '' '[tool.ruff.lint]' 'select = ["E"]' \
    > "$R/lintonly/pyproject.toml"
mk "$R/lintonly/a.py"
leaves "ruff set up for linting only -> untouched" "$R/lintonly/a.py"

repo "$R/blackrepo"
lines '[tool.black]' 'line-length = 88' > "$R/blackrepo/pyproject.toml"
mk "$R/blackrepo/a.py"
leaves "a black project -> untouched" "$R/blackrepo/a.py"

repo "$R/noformatter"
lines '[project]' 'name = "x"' '' '[tool.pytest.ini_options]' > "$R/noformatter/pyproject.toml"
mk "$R/noformatter/prep/build.py"
mk "$R/noformatter/b.py"
leaves "pyproject that does not mention ruff -> untouched" "$R/noformatter/prep/build.py"

repo "$R/bare"
mk "$R/bare/a.py"
leaves "repository with no project files -> untouched" "$R/bare/a.py"

mkdir -p "$R/loose"
lines '[tool.ruff.format]' > "$R/loose/pyproject.toml"
mk "$R/loose/a.py"
leaves "declared, but the file is in no repository -> untouched" "$R/loose/a.py"

mkdir -p "$R/outerpy/inner/.git"
lines '[tool.ruff.format]' > "$R/outerpy/pyproject.toml"
mk "$R/outerpy/inner/a.py"
leaves "declared only above the repository root -> untouched" "$R/outerpy/inner/a.py"

# --- a nearer settings file decides, as it does for ruff itself
N=$R/nested
repo "$N"
lines '[tool.ruff.format]' 'quote-style = "single"' > "$N/pyproject.toml"
for p in plainpkg lintpkg dottedpkg spacedpkg deppkg; do mk "$N/$p/a.py"; done
lines '[project]' 'name = "plainpkg"' > "$N/plainpkg/pyproject.toml"
lines '[tool.ruff]' '' '[tool.ruff.lint]' 'select = ["E"]' > "$N/lintpkg/pyproject.toml"
lines '[tool]' 'ruff.line-length = 100' > "$N/dottedpkg/pyproject.toml"
lines '[ tool . ruff ]' 'line-length = 100' > "$N/spacedpkg/pyproject.toml"
lines '[project]' 'name = "deppkg"' 'dependencies = [' '    "ruff>=0.5",' ']' \
    > "$N/deppkg/pyproject.toml"
formats "nearer pyproject does not mention ruff, the root declares -> ruff format" \
    "$N/plainpkg/a.py"
leaves "nearer pyproject sets up ruff without a format section -> untouched" "$N/lintpkg/a.py"
leaves "nearer pyproject sets up ruff with dotted keys -> untouched" "$N/dottedpkg/a.py"
leaves "nearer pyproject sets up ruff under an oddly spaced header -> untouched" \
    "$N/spacedpkg/a.py"
leaves "nearer pyproject only names ruff as a dependency -> untouched, to be safe" \
    "$N/deppkg/a.py"

# --- a settings file that is not a regular file must not stall the hook
repo "$R/fifo"
lines '[tool.ruff.format]' > "$R/fifo/pyproject.toml"
mk "$R/fifo/pkg/a.py"
mkfifo "$R/fifo/pkg/pyproject.toml"
desc="a named pipe called pyproject.toml does not stall the hook"
: > "$LOG"
call "$R/fifo/pkg/a.py" | hook &
pid=$!
n=0
while kill -0 "$pid" 2>/dev/null && [ $n -lt 25 ]; do
    sleep 0.2
    n=$((n + 1))
done
if kill -0 "$pid" 2>/dev/null; then
    kill "$pid" 2>/dev/null
    wait "$pid" 2>/dev/null
    bad "$desc" "still running after 5 seconds"
else
    wait "$pid"
    rc=$?
    if [ $rc -eq 0 ] && [ "$(cat "$LOG")" = "$RUFF|$R/fifo/pkg/a.py" ]; then
        ok "$desc"
    else
        bad "$desc" "exit $rc | calls: $(cat "$LOG")"
    fi
fi

# --- ruff decides which files belong to the project
mk "$R/ruffrepo/skipme/gen.py"
leaves "declared, but ruff does not list the file among the project's files -> untouched" \
    "$R/ruffrepo/skipme/gen.py"
BIN=$T/bin-none leaves "ruff not installed -> nothing" "$A"
STUB_EXIT=1 formats "ruff format fails -> exit 0, nothing else runs" "$A"

# --- awkward paths: everything is decided, and formatted, by the path as it is on disk
mk "$R/ruffrepo/dir with space/b c.py"
formats "a path with spaces arrives as one argument" "$R/ruffrepo/dir with space/b c.py"
KEY=filePath formats "the filePath key is read as well" "$A"
RUN_IN=$R/ruffrepo/pkg formats "a relative path is resolved against the working directory" \
    "a.py" "$A"
mk "$R/ruffrepo/pkg/-x.py"
RUN_IN=$R/ruffrepo/pkg formats "a relative path that starts with a dash is not an option" \
    "-x.py" "$R/ruffrepo/pkg/-x.py"
leaves "a path that ends in a newline does not select the file without it" "$A
"
ln -s "$R/noformatter/prep" "$R/ruffrepo/vendored"
leaves "through a directory link into a project with no formatter -> untouched" \
    "$R/ruffrepo/vendored/build.py"
leaves "link/.. into a project with no formatter -> untouched" "$R/ruffrepo/vendored/../b.py"
ln -s "$R/ruffrepo/pkg" "$R/noformatter/linked"
formats "through a directory link into a ruff project -> formatted under its real path" \
    "$R/noformatter/linked/a.py" "$A"
formats "link/.. into a ruff project -> the file on disk, never its namesake by the link" \
    "$R/noformatter/linked/../b.py" "$R/ruffrepo/b.py"
ln -s "$R/noformatter/prep/build.py" "$R/ruffrepo/pkg/link.py"
leaves "a file that is a symbolic link -> untouched" "$R/ruffrepo/pkg/link.py"
leaves "a file that does not exist -> untouched" "$R/ruffrepo/pkg/missing.py"
leaves "a file in a directory that does not exist -> untouched" "$R/ruffrepo/nowhere/a.py"
mkdir -p "$R/ruffrepo/dir.py"
leaves "a directory named like a python file -> untouched" "$R/ruffrepo/dir.py"

# --- other languages are never formatted, whatever the project says
repo "$R/other"
lines '{"devDependencies": {"prettier": "^3.0.0"}, "prettier": {}}' > "$R/other/package.json"
: > "$R/other/.prettierrc"
: > "$R/other/rustfmt.toml"
lines '[tool.ruff.format]' '[tool.black]' > "$R/other/pyproject.toml"
for n in app.js app.ts view.tsx data.json main.go lib.rs README.md notes.pyi; do
    mk "$R/other/$n"
    leaves "$n -> untouched" "$R/other/$n"
done

# --- bad input
raw "empty stdin -> nothing, exit 0" ""
raw "stdin that is not JSON -> nothing, exit 0" "not json at all"
raw "JSON without a file path -> nothing, exit 0" '{"tool_input": {"command": "ls"}}'
raw "a file path that is not a string -> nothing, exit 0" '{"tool_input": {"file_path": 42}}'

# --- the settings.json entry itself (skipped when another command was given)
if [ $# -eq 0 ]; then
    cmd=$(entry)
    mkdir -p "$T/home/.claude/hooks" "$T/emptyhome"
    cp "$HERE/format-on-edit.sh" "$T/home/.claude/hooks/format-on-edit.sh"
    chmod 644 "$T/home/.claude/hooks/format-on-edit.sh"
    desc="settings entry: works when the copied script has lost its execute bit"
    : > "$LOG"
    call "$A" | HOME=$T/home PATH="$T/bin:$BASE" sh -c "$cmd" > "$T/stdout" 2> "$T/stderr"
    rc=$?
    if [ $rc -eq 0 ] && [ "$(cat "$LOG")" = "$RUFF|$A" ]; then
        ok "$desc"
    else
        bad "$desc" "exit $rc | calls: $(cat "$LOG")"
    fi
    desc="settings entry: a missing script is reported, without blocking the tool call"
    call "$A" | HOME=$T/emptyhome PATH="$T/bin:$BASE" sh -c "$cmd" > "$T/stdout" 2> "$T/stderr"
    rc=$?
    if [ $rc -ne 0 ] && [ $rc -ne 2 ] && [ -s "$T/stderr" ]; then
        ok "$desc"
    else
        bad "$desc" "exit $rc | stderr: $(head -c 200 "$T/stderr")"
    fi
fi

echo
if [ -z "$REAL_RUFF" ] || [ ! -x "$REAL_RUFF" ]; then
    echo "Part 2: skipped, no real ruff found (put ruff on PATH or set REAL_RUFF=/path/to/ruff)"
else
    echo "Part 2: outcomes, with $("$REAL_RUFF" --version)"
    P=$T/real
    D=$P/declared
    U=$P/undeclared
    REALPATH=$(dirname "$REAL_RUFF"):$BASE
    UGLY="x = {  'a':1 }"
    # real <description> <path handed to the hook> <formatted|untouched> [file to inspect]
    real() {
        local desc=$1 given=$2 want=$3 look=${4:-$2} before got
        before=$(cat "$look")
        call "$given" | (cd "$T" && PATH="$REALPATH" "${HOOK[@]}") > /dev/null 2>&1
        if [ "$(cat "$look")" = "$before" ]; then got=untouched; else got=formatted; fi
        if [ "$got" = "$want" ]; then
            ok "$desc"
        else
            bad "$desc" "wanted $want, got $got: $(cat "$look")"
        fi
    }
    # same <description> <file> <expected content>
    same() { if [ "$(cat "$2")" = "$3" ]; then ok "$1"; else bad "$1" "$(cat "$2")"; fi; }
    ugly() { mkdir -p "$(dirname "$1")" && printf '%s\n' "$UGLY" > "$1"; }

    repo "$D"
    lines '[tool.ruff]' 'line-length = 100' 'extend-exclude = ["gen"]' '' \
        '[tool.ruff.format]' 'quote-style = "double"' > "$D/pyproject.toml"
    for n in a.py b.py gen/g.py pkg/p.py; do ugly "$D/$n"; done
    real "a file of a project that declares ruff's formatter" "$D/a.py" formatted
    same "  and it is formatted to the project's style" "$D/a.py" 'x = {"a": 1}'
    real "a file the project excludes" "$D/gen/g.py" untouched

    repo "$P/inc"
    lines '[tool.ruff]' 'include = ["src/**/*.py"]' '' '[tool.ruff.format]' \
        > "$P/inc/pyproject.toml"
    ugly "$P/inc/src/a.py"
    ugly "$P/inc/sub/a.py"
    real "a file inside the project's include" "$P/inc/src/a.py" formatted
    real "a file outside the project's include" "$P/inc/sub/a.py" untouched

    repo "$P/ign"
    lines '[tool.ruff.format]' > "$P/ign/pyproject.toml"
    lines 'sub/' > "$P/ign/.gitignore"
    ugly "$P/ign/sub/a.py"
    real "a file under a directory in .gitignore" "$P/ign/sub/a.py" untouched

    repo "$P/par"
    lines '[tool.ruff]' 'extend-exclude = ["sub"]' '' '[tool.ruff.format]' \
        > "$P/par/pyproject.toml"
    ugly "$P/par/sub/a.py"
    lines '[tool.ruff.format]' > "$P/par/sub/pyproject.toml"
    real "a directory the root excludes, though it has a format section of its own" \
        "$P/par/sub/a.py" untouched

    repo "$P/nested"
    lines '[tool.ruff.format]' 'quote-style = "single"' > "$P/nested/pyproject.toml"
    ugly "$P/nested/top.py"
    ugly "$P/nested/pkg/a.py"
    lines '[tool.ruff]' '' '[tool.ruff.lint]' 'select = ["E"]' > "$P/nested/pkg/pyproject.toml"
    real "the root's own file, in a project with a nested lint-only package" \
        "$P/nested/top.py" formatted
    real "a file of that nested package, whose settings declare no formatter" \
        "$P/nested/pkg/a.py" untouched

    repo "$U"
    lines '[project]' 'name = "y"' '' '[tool.pytest.ini_options]' > "$U/pyproject.toml"
    ugly "$U/prep/build.py"
    ugly "$U/b.py"
    real "a file of a project that declares no formatter" "$U/prep/build.py" untouched

    repo "$P/lintonly"
    lines '[tool.ruff.lint]' 'select = ["E"]' > "$P/lintonly/pyproject.toml"
    ugly "$P/lintonly/a.py"
    real "a file of a project that only lints with ruff" "$P/lintonly/a.py" untouched

    ln -s "$D/gen" "$U/genlink"
    ln -s "$D/pkg" "$U/pkglink"
    real "an excluded file, reached through a link from another project" \
        "$U/genlink/g.py" untouched "$D/gen/g.py"
    real "a project file, reached through a link from another project" \
        "$U/pkglink/p.py" formatted "$D/pkg/p.py"
    real "link/..: the file on disk is formatted" "$U/pkglink/../b.py" formatted "$D/b.py"
    same "  and its namesake beside the link is not" "$U/b.py" "$UGLY"
fi

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
