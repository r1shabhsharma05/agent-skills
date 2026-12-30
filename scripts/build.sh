#!/usr/bin/env bash
# build.sh — generated files and the release archive of this repository.
#
#   scripts/build.sh --sync            rewrite the generated files in this checkout: the skill lists in
#                                      .claude-plugin/marketplace.json and .codex-plugin/plugin.json, the
#                                      real copies under plugins/sno-agent-skills-standalone/, and
#                                      scripts/sno-tools.sh between the `sno-tools` marks of a skill's script
#   scripts/build.sh --check           fail when --sync would change anything (the pull request check)
#   scripts/build.sh --archive <dir>   check every unit and write <dir>/final-skills.tar.gz, the archive
#                                      `sno setup` installs; needs a clean checkout, and takes committed files only
#
# Plugin versions are not touched here; scripts/release.sh bump sets them.
# Exit: 0 done · 1 a step failed · 2 bad usage. Needs git, jq, python3 (PyYAML), tar.
set -Eeuo pipefail

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
log() { printf 'build: %s\n' "$*" >&2; }
die() { log "$*"; exit 1; }
usage() { sed -n '2,13p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//' >&2; exit 2; }

for program in git jq python3 tar; do command -v "$program" >/dev/null || die "$program is not installed"; done

# sno_tools <tree> — write scripts/sno-tools.sh between the marks of every script that has them; print what changed.
# npx installs the scripts straight from this repository, so the lines have to be in the committed files.
sno_tools() {
  python3 - "$1" <<'PY'
import pathlib, re, sys
tree = pathlib.Path(sys.argv[1])
lines = (tree / "scripts/sno-tools.sh").read_text()
marks = re.compile(r"^(# >>> sno-tools[^\n]*\n).*?^(# <<< sno-tools\n)", re.M | re.S)
for path in sorted((tree / "skills").rglob("*")):
    if path.is_symlink() or not path.is_file() or b"\n# >>> sno-tools" not in (data := path.read_bytes()):
        continue
    new = marks.sub(lambda m: m[1] + lines + m[2], data.decode())
    if new != data.decode():
        path.write_text(new)
        print(path.relative_to(tree))
PY
}

# skill_name <SKILL.md> — the frontmatter name, read as YAML: a quoted value, a trailing comment or
# CRLF line endings are the same name, and a name: line in the body is not the skill's name.
skill_name() {
  python3 - "$1" <<'PY'
import pathlib, sys, yaml
lines = pathlib.Path(sys.argv[1]).read_text(encoding="utf-8").splitlines()
name = ""
if lines and lines[0] == "---" and "---" in lines[1:]:
    data = yaml.safe_load("\n".join(lines[1:lines.index("---", 1)]))
    if isinstance(data, dict) and isinstance(data.get("name"), str):
        name = data["name"]
print(name)
PY
}

# sync <tree> — regenerate the generated files inside <tree> from the skills it holds.
sync() {
  local tree="$1" marketplace skill_dirs claude_dirs codex_dirs codex_manifest standalone wanted dir name copied missing
  sno_tools "$tree" >/dev/null
  marketplace="$tree/.claude-plugin/marketplace.json"
  [[ -f "$marketplace" ]] || die "$marketplace is missing"
  # The full plugin lists every skill folder, so a nested skill cannot go missing from it. A unit that ships one
  # copy per agent (overlay/<agent>/) is listed with Claude's copy here and Codex's copy in the Codex manifest.
  skill_dirs="$(cd "$tree" && find ./skills -name SKILL.md | sed 's|/SKILL\.md$||' | LC_ALL=C sort)"
  claude_dirs="$(awk '!/\/overlay\// || /\/overlay\/claude$/' <<<"$skill_dirs")"
  jq --arg dirs "$claude_dirs" '(.plugins[] | select(.name == "sno-agent-skills")).skills = ($dirs | split("\n"))' \
    "$marketplace" >"$marketplace.tmp"
  mv -f -- "$marketplace.tmp" "$marketplace"
  codex_manifest="$tree/.codex-plugin/plugin.json"
  if [[ -f "$codex_manifest" ]]; then
    codex_dirs="$(awk '!/\/overlay\// || /\/overlay\/codex$/' <<<"$skill_dirs")"
    jq --arg dirs "$codex_dirs" '.skills = ($dirs | split("\n"))' "$codex_manifest" >"$codex_manifest.tmp"
    mv -f -- "$codex_manifest.tmp" "$codex_manifest"
  fi
  # A directory submission ships only its plugin folder, so the standalone folder holds real copies of its skills.
  standalone="$tree/plugins/sno-agent-skills-standalone"
  if [[ -d "$standalone" ]]; then
    rm -rf -- "$standalone/skills"
    mkdir -p -- "$standalone/skills"
    wanted="$(jq -r '.plugins[] | select(.name == "sno-agent-skills-standalone") | .skills[] | sub("^\\./skills/"; "")' "$marketplace")"
    copied=""
    while IFS= read -r dir; do
      name="$(skill_name "$tree/$dir/SKILL.md")" || die "cannot read the frontmatter of $dir/SKILL.md"
      if grep -qxF -- "$name" <<<"$wanted"; then
        grep -qxF -- "$name" <<<"$copied" && die "standalone: two skills are named '$name'"
        cp -a -- "$tree/$dir" "$standalone/skills/$name"
        copied+="$name"$'\n'
      fi
    done <<<"$skill_dirs"
    # Every skill the marketplace promises the standalone plugin must be in the copy: a name the
    # loop above could not read would otherwise drop the skill with no word anywhere. comm collates
    # in LC_ALL=C too: its inputs are C-sorted, and under a locale collation comm calls them out of
    # order and can report a copied skill as missing.
    missing="$(LC_ALL=C comm -23 <(LC_ALL=C sort <<<"$wanted") <(LC_ALL=C sort <<<"$copied"))"
    [[ -z "$missing" ]] || die "standalone: no SKILL.md provides these marketplace skills: $missing"
    cp -a -- "$tree/LICENSE" "$standalone/LICENSE"
    cp -a -- "$tree/SECURITY.md" "$standalone/SECURITY.md"
  fi
}

# export_tree <dir> — the committed files of HEAD, never untracked or ignored ones.
export_tree() {
  git -C "$repo" archive --format=tar HEAD | tar -x -C "$1"
}

case "${1:-}" in
  --sync)
    [[ $# -eq 1 ]] || usage
    sync "$repo"
    log "generated files rewritten; review and commit them"
    ;;
  --check)
    [[ $# -eq 1 ]] || usage
    work="$(mktemp -d)"; trap 'rm -rf -- "$work"' EXIT
    export_tree "$work"
    stale="$(sno_tools "$work")"
    [[ -z "$stale" ]] || die "scripts/sno-tools.sh changed but these do not have it yet; run scripts/build.sh --sync: $stale"
    sync "$work"
    if ! diff -r -q "$repo/.claude-plugin" "$work/.claude-plugin" >/dev/null ||
       ! diff -r -q "$repo/.codex-plugin" "$work/.codex-plugin" >/dev/null ||
       ! diff -r -q "$repo/plugins" "$work/plugins" >/dev/null; then
      diff -r -q "$repo/.claude-plugin" "$work/.claude-plugin" >&2 || true
      diff -r -q "$repo/.codex-plugin" "$work/.codex-plugin" >&2 || true
      diff -r -q "$repo/plugins" "$work/plugins" >&2 || true
      die "generated files are stale; run scripts/build.sh --sync and commit the result"
    fi
    log "generated files are current"
    ;;
  --archive)
    [[ $# -eq 2 && -n "$2" ]] || usage
    out="$(realpath -m -- "$2")"
    [[ -d "$out" ]] || die "output directory does not exist: $out"
    [[ -z "$(git -C "$repo" status --porcelain)" ]] ||
      die "the checkout has uncommitted changes; the archive is built from a clean checkout only"
    work="$(mktemp -d)"; trap 'rm -rf -- "$work"' EXIT
    stage="$work/stage"; mkdir -p "$stage"
    tree="$work/tree"; mkdir -p "$tree"
    export_tree "$tree"
    # The same shape the archive had when it was built from the private repository.
    for path in registry.yaml skills/README.md scripts/requirements-contract.json LICENSE NOTICE README.md \
                AGENTS.md SECURITY.md .gitignore .claude-plugin .codex-plugin plugins; do
      [[ -e "$tree/$path" ]] || die "$path is missing from HEAD"
      mkdir -p -- "$stage/$(dirname -- "$path")"
      cp -a -- "$tree/$path" "$stage/$path"
    done
    unit_list="$(python3 -c 'import sys, yaml; print(*yaml.safe_load(open(sys.argv[1]))["units"], sep="\n")' "$tree/registry.yaml")" ||
      die "registry.yaml cannot be read; no archive written"
    mapfile -t units <<<"$unit_list"
    [[ -n "${units[0]:-}" ]] || die "registry.yaml lists no units; no archive written"
    total=${#units[@]}; started=$(date +%s)
    for index in "${!units[@]}"; do
      unit="${units[index]}"
      source="$(find "$tree/skills" -mindepth 2 -maxdepth 2 -type d -name "$unit" -print -quit)"
      [[ -n "$source" ]] || die "$unit is in registry.yaml but has no skills/<category>/$unit directory"
      target="$stage/skills/${source#"$tree/skills/"}"
      mkdir -p -- "$target"
      for part in skill skills overlay public-bin .roots; do
        if [[ -e "$source/$part" || -L "$source/$part" ]]; then cp -a -- "$source/$part" "$target/$part"; fi
      done
      gate_json="$(bash "$repo/scripts/check-unit.sh" --json "$unit")" || die "check-unit refused $unit; no archive written"
      jq -e '.result | select(type == "object")' <<<"$gate_json" >"$target/PUBLISHED.json" ||
        die "check-unit returned no stamp for $unit; no archive written"
      completed=$((index + 1)); elapsed=$(($(date +%s) - started))
      log "$unit $completed/$total checked; ETA $(((total - completed) * elapsed / completed))s"
    done
    tar -czf "$out/final-skills.tar.gz.tmp" -C "$stage" .
    mv -f -- "$out/final-skills.tar.gz.tmp" "$out/final-skills.tar.gz"
    log "wrote $out/final-skills.tar.gz ($total units)"
    ;;
  -h|--help) usage ;;
  *) usage ;;
esac
