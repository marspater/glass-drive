#!/bin/zsh
set -u

export PATH="/opt/homebrew/bin:/usr/local/bin:$HOME/fvm/default/bin:$PATH"

INPUT="$(cat)"

eval "$(/opt/homebrew/bin/python3 -c '
import json, shlex, sys
try:
    data = json.loads(sys.stdin.read())
except Exception:
    print("REASON=\"\"; CONT=\"true\"; TARGET_DIR=\"\"")
    sys.exit(0)
reason = data.get("terminationReason") or ""
cont = "true" if data.get("continuationActive") else "false"
workspaces = data.get("workspacePaths") or []
target = workspaces[0] if workspaces else (data.get("cwd") or "")
print(
    f"REASON={shlex.quote(str(reason))}; "
    f"CONT={shlex.quote(cont)}; "
    f"TARGET_DIR={shlex.quote(str(target))}"
)
' <<< "$INPUT")"

# Only gate normal turn completions and never loop when continuation is already active
if [[ "$REASON" != "NO_TOOL_CALL" || "$CONT" == "true" ]]; then
  print -r -- '{}'
  exit 0
fi

if [[ -z "$TARGET_DIR" || ! -f "$TARGET_DIR/pubspec.yaml" ]] || ! command -v dart >/dev/null 2>&1; then
  print -r -- '{}'
  exit 0
fi

# Scope Stop check strictly to modified/untracked .dart files so parallel workers stay fast
typeset -a MODIFIED_DART
MODIFIED_DART=()
# rev-parse, not a `.git` directory test: in a linked worktree `.git` is a file.
REPO_ROOT="$(git -C "$TARGET_DIR" rev-parse --show-toplevel 2>/dev/null)"
if [[ -n "$REPO_ROOT" ]]; then
  while IFS= read -r line; do
    [[ -z "$line" ]] && continue
    rel="${line[4,-1]}"
    # Handle renames ("old -> new")
    if [[ "$rel" == *" -> "* ]]; then
      rel="${rel##* -> }"
    fi
    # Status paths are relative to the repository root.
    if [[ "$rel" == *.dart && -f "$REPO_ROOT/$rel" ]]; then
      MODIFIED_DART+=("$REPO_ROOT/$rel")
    fi
  done < <(git -C "$TARGET_DIR" status --porcelain 2>/dev/null)
fi

if (( ${#MODIFIED_DART[@]} == 0 )); then
  print -r -- '{}'
  exit 0
fi

ANALYZE_OUT="$(cd "$TARGET_DIR" && dart analyze --fatal-infos "${MODIFIED_DART[@]}" 2>&1)"
ANALYZE_EXIT=$?

if [[ $ANALYZE_EXIT -ne 0 ]]; then
  /opt/homebrew/bin/python3 -c '
import json, sys
out = sys.argv[1]
if len(out) > 3500:
    out = out[:3500] + "\n... (truncated)"
reason = (
    "[glass-drive Stop Gate] Cannot finish while `dart analyze --fatal-infos` "
    f"is failing on modified Dart files:\n\n{out}\n\nFix all errors before stopping."
)
sys.stdout.write(json.dumps({"decision": "continue", "reason": reason}))
' "$ANALYZE_OUT"
  exit 0
fi

print -r -- '{}'
