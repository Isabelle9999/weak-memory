#!/usr/bin/env bash
# every light gate, or the ones named: bash check.sh [gate ...]
set -uo pipefail
cd "$(dirname "$0")" || exit 1
export PATH="$HOME/.elan/bin:$HOME/.local/bin:$PATH"
gates=(build lint axioms tests agree mutation docs evidence audit workflows policy)
skip=77

tool() { sed -n "/^\[tools\]/,/^\[/s/^$1 = \"\(.*\)\"/\1/p" deps.toml; }
files() { git ls-files -co --exclude-standard; }
have() { compgen -G "$1" > /dev/null; }

build() {
  local log; log=$(mktemp)
  lake clean weak-memory && lake build 2>&1 | tee "$log" && ! grep "warning:" "$log"
}
lint() {
  lake build Wm && lake env lean tests/Source.lean && lake exe runLinter Wm
}
axioms() {
  lake build Wm && lake env lean tests/Axioms.lean
}
tests() {
  lake test
}
agree() {
  have "Wm/Litmus/*.lean" || return $skip
  lake exe wm agree --corpus kernel && lake exe wm agree --corpus own
}
mutation() {
  [ -f tests/mutants.toml ] || return $skip
  lake exe wm mutate
}
docs() {
  have "Wm/*/Ast.lean" || have "docs/*.md" || return $skip
  local old; old=$(mktemp -d)
  if have "Wm/*/Ast.lean"; then lake exe wm gen --check || return 1; fi
  if [ -d docs/agreement ]; then cp -r docs "$old/" && lake exe wm docs && diff -r "$old/docs" docs || return 1; fi
  if grep -qs '^| .* | .*:[0-9].* | `' docs/*.md; then lake exe wm lines --check || return 1; fi
}
evidence() {
  have "evidence/*.json" || return $skip
  lake exe wm evidence --check
}
audit() {
  local bad=0
  grep '"rev":' lake-manifest.json | grep -vE '"[0-9a-f]{40}"' && bad=1
  grep -E '^commit = ' deps.toml | grep -vE '^commit = "[0-9a-f]{40}"$' && bad=1
  grep -E '^sha256 = ' deps.toml | grep -vE '^sha256 = "[0-9a-f]{64}"$' && bad=1
  grep -E '^base = ' deps.toml | grep -vE '@sha256:[0-9a-f]{64}"$' && bad=1
  grep -qxF "toolchain = \"$(cat lean-toolchain)\"" deps.toml || { echo "lean-toolchain differs from deps.toml"; bad=1; }
  grep -qF "\"rev\": $(sed -n '/^\[lean\]/,/^$/s/^commit = //p' deps.toml)" lake-manifest.json || { echo "mathlib in lake-manifest.json differs from deps.toml"; bad=1; }
  local base from
  while read -r base; do grep -qsF "FROM $base" docker/* || { echo "$base is not what docker/ builds from"; bad=1; }; done < <(sed -n 's/^base = "\(.*\)"/\1/p' deps.toml)
  while read -r from; do grep -qF "\"$from\"" deps.toml || { echo "$from is not pinned in deps.toml"; bad=1; }; done < <(cat docker/* 2>/dev/null | sed -n 's/^FROM \([^ ]*\).*/\1/p; s/[ \\]/\n/gp' | grep -E '^[a-z0-9.+-]+=[^ ]+$|@sha256:' | sort -u)
  grep -hiE '^[[:space:]]*FROM[[:space:]]' docker/* 2>/dev/null | grep -viE '^FROM [^ ]+@sha256:[0-9a-f]{64}( AS [^ ]+)?$' && bad=1
  cat docker/* 2>/dev/null | sed -e ':a' -e '/\\$/N; s/\\\n//; ta' | grep -oE 'apt-get install [^&|;]*' | tr -s ' ' '\n' |
    grep -vE '^(apt-get|install|-.*|[a-z0-9.+-]+=[^ ]+|)$' && bad=1
  return $bad
}
workflows() {
  uvx --from "actionlint-py==$(tool actionlint)" actionlint && uvx "zizmor==$(tool zizmor)" --offline --persona auditor .github
}
policy() {
  local bad=0 base
  git ls-files | grep -E '^(private|vendor|runs)/' && bad=1
  files | grep -vxF -e check.sh -e CLAUDE.md | xargs -d '\n' grep -nE '\b(TODO|FIXME)\b' -- && bad=1
  files | grep -E '\.(lean|md|toml|yml|sh|litmus)$|^docker/' | grep -vE '^CLAUDE\.md$|/Ast\.lean$' |
    xargs -d '\n' grep -nE '(^|[^A-Za-z0-9_`-])(M(1[0-9]|[0-9])|[DRO](1[0-9]|[0-9]))([^A-Za-z0-9_]|$)' -- && bad=1
  files | grep -E '\.(lean|md|toml|yml|sh|json|litmus)$' | xargs -d '\n' grep -nE '[[:blank:]]+$' -- && bad=1
  uvx "typos==$(tool typos)" || bad=1
  if base=$(git merge-base origin/main HEAD 2>/dev/null); then
    git log --no-merges --format=%s "$base..HEAD" | grep -vE '^[a-z][a-z0-9-]*: .*[^.]$' && bad=1
  fi
  return $bad
}

[ $# -gt 0 ] || set -- "${gates[@]}"
code=0 summary=()
for g in "$@"; do
  [[ " ${gates[*]} " == *" $g "* ]] || { echo "no gate named $g"; exit 2; }
  log=$(mktemp) start=$SECONDS
  ( "$g" ) > "$log" 2>&1
  case $? in
    0) s=pass ;;
    "$skip") s=skip ;;
    *) s=fail code=1 ;;
  esac
  echo "$g: $s ($((SECONDS - start))s)"
  [ $s = fail ] && cat "$log"
  summary+=("$g $s")
done
(IFS=,; echo "check: $([ $code = 0 ] && echo pass || echo fail) (${summary[*]})")
exit $code
