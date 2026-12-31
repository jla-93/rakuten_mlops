#!/usr/bin/env bash
# Claude Code PostToolUse hook: fix and check the Python file Claude just edited.
# Exit code 2 sends the remaining problems back to Claude; the edit itself is kept.

file=$(jq -r '.tool_input.file_path // empty')

case "$file" in
  "$CLAUDE_PROJECT_DIR"/*.py) ;;
  *) exit 0 ;;
esac
[ -f "$file" ] || exit 0

cd "$CLAUDE_PROJECT_DIR" || exit 0
ruff() { uv run --no-sync ruff "$@"; }

if ! ruff --version >/dev/null 2>&1; then
  echo "Ruff hook skipped: run 'uv sync --all-packages --all-groups' first." >&2
  exit 1
fi

# --force-exclude: respect the streamlit/ and notebooks/ excludes for explicit paths.
# --unfixable F401: report unused imports instead of deleting them, because an import
# is often added one edit before the code that uses it.
problems=$(ruff check --quiet --fix --unfixable F401 --force-exclude "$file" 2>&1)
check_status=$?
format_output=$(ruff format --quiet --force-exclude "$file" 2>&1)
format_status=$?

if [ $check_status -ne 0 ] || [ $format_status -ne 0 ]; then
  printf '%s\n' "$problems" "$format_output" >&2
  exit 2
fi
