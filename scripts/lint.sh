#!/usr/bin/env bash
# Fails on lint warnings that are not in scripts/lint-baseline.txt. Advice never fails.
# Usage: scripts/lint.sh [save]
# `save` rewrites the baseline with the current warnings.
set -euo pipefail
cd "$(dirname "$0")/.."
export LC_ALL=C
baseline=scripts/lint-baseline.txt
report="$(mktemp)"
trap 'rm -f "$report"' EXIT

blood lint --json . >"$report" || [ $? -eq 1 ]
# Code that does not compile also exits with 1, but reports no findings.
if ! jq -e '.findings | type == "array"' "$report" >/dev/null; then
    blood lint . || true
    echo "the linter could not check the code" >&2
    exit 1
fi

warnings() { jq -r '.findings[] | select(.severity != "advice") | "\(.rule) \(.def_name)"' "$report" | sort; }

case "${1:-}" in
    save) warnings >"$baseline"; exit ;;
    "") ;;
    *) echo "usage: scripts/lint.sh [save]" >&2; exit 1 ;;
esac

new="$(comm -13 "$baseline" <(warnings))"
fixed="$(comm -23 "$baseline" <(warnings))"
[ -z "$fixed" ] || printf 'no longer reported, remove from %s:\n%s\n\n' "$baseline" "$fixed"
if [ -n "$new" ]; then
    echo "new warnings:" >&2
    jq -r --arg new "$new" '
        ($new | split("\n")) as $new
        | .findings[]
        | select(.severity != "advice" and ("\(.rule) \(.def_name)" | IN($new[])))
        | "\(if .span then "\(.span.file):\(.span.line): " else "" end)\(.rule) (\(.def_name)): \(.message)\n    fix: \(.suggestion)"
    ' "$report" >&2
    exit 1
fi
echo "no new warnings"
