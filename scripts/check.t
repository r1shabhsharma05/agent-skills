#!/usr/bin/env bash
# Tests for check.sh step 1 (private paths): a .gitignore name with no slash in it
# matches at any depth, so a private file nested in a folder must be refused the
# same way the root one is, and a lookalike name must still pass.
set -Eeuo pipefail

script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf -- "$tmp"' EXIT

failures=0
test_no=0
pass() { test_no=$((test_no + 1)); printf 'ok %d - %s\n' "$test_no" "$1"; }
fail() {
    test_no=$((test_no + 1)); failures=$((failures + 1))
    printf 'not ok %d - %s\n' "$test_no" "$1"
    [[ -z "${2:-}" ]] || printf '#   %s\n' "$2"
}

# A throwaway repo holding the real check.sh; gitleaks and the generated-files
# step are stubbed out, since only the private-path step is under test.
mkdir -p "$tmp/bin" "$tmp/repo/scripts"
printf '#!/bin/sh\nexit 0\n' > "$tmp/bin/gitleaks"
chmod +x "$tmp/bin/gitleaks"
cp -- "$script_dir/check.sh" "$tmp/repo/scripts/check.sh"
printf '#!/usr/bin/env bash\nexit 0\n' > "$tmp/repo/scripts/build.sh"
printf 'units: [pl]\n' > "$tmp/repo/registry.yaml"
cd "$tmp/repo"
git init -q
git config user.email test@example.invalid
git config user.name test
git add -A
git commit -qm base
base="$(git rev-parse HEAD)"

run_check() { # echoes the exit code; stderr lands in $tmp/err
    local rc=0
    PATH="$tmp/bin:$PATH" bash scripts/check.sh "$base" >"$tmp/out" 2>"$tmp/err" || rc=$?
    printf '%s' "$rc"
}

# Every unanchored private name, nested one folder down, in one commit.
mkdir -p notes/ai-doc notes/openspec notes/staging notes/dev-scripts notes/.claude notes/.codex
for f in notes/CLAUDE.md notes/TODO.md.bak notes/ai-doc/secret.md notes/openspec/secret.md \
         notes/staging/secret.md notes/dev-scripts/secret.sh notes/.claude/settings.json \
         notes/.codex/config.toml; do
    printf 'private\n' > "$f"
done
mkdir -p other
printf 'private\n' > other/ai-doc
printf 'private\n' > other/.claude
git add -A -f
git commit -qm nested-private
rc="$(run_check)"
if [[ "$rc" == 1 ]] && grep -q 'private path: notes/CLAUDE.md' "$tmp/err" &&
   grep -q 'private path: notes/ai-doc/secret.md' "$tmp/err" &&
   grep -q 'private path: notes/.claude/settings.json' "$tmp/err" &&
   grep -q 'private path: other/ai-doc' "$tmp/err" &&
   grep -q 'private path: other/.claude' "$tmp/err"; then
    pass 'nested private paths are refused'
else
    fail 'nested private paths are refused' "exit $rc; stderr: $(cat "$tmp/err")"
fi

# Lookalike names are not private: only the exact component names are.
git reset -q --hard "$base"
mkdir -p notes/ai-doc-notes
printf 'public\n' > notes/my-CLAUDE.md
printf 'public\n' > notes/CLAUDE.md.bak
printf 'public\n' > notes/ai-doc-notes/readme.md
printf 'public\n' > notes/.clauderc
git add -A
git commit -qm lookalikes
rc="$(run_check)"
if [[ "$rc" == 0 ]]; then
    pass 'lookalike names still pass'
else
    fail 'lookalike names still pass' "exit $rc; stderr: $(cat "$tmp/err")"
fi

printf '%d tests, %d failures\n' "$test_no" "$failures"
[[ "$failures" -eq 0 ]]
