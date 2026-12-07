#!/bin/zsh
set -u

export PATH="/opt/homebrew/bin:/usr/local/bin:$HOME/fvm/default/bin:$PATH"

INPUT="$(cat)"

eval "$(/opt/homebrew/bin/python3 -c '
import json, shlex, sys
try:
    data = json.loads(sys.stdin.read())
except Exception:
    print("ERR=1; FILE_PATH=\"\"")
    sys.exit(0)
err = data.get("error") or ""
args = (data.get("toolCall") or {}).get("args") or {}
path = args.get("Path") or args.get("path") or ""
print(f"ERR={shlex.quote(str(err))}; FILE_PATH={shlex.quote(str(path))}")
' <<< "$INPUT")"

if [[ -n "$ERR" || -z "$FILE_PATH" || "$FILE_PATH" != *.dart || ! -f "$FILE_PATH" ]]; then
  print -r -- '{}'
  exit 0
fi

DIR="${FILE_PATH:h}"
PROJECT_ROOT=""
while [[ "$DIR" != "/" && -n "$DIR" ]]; do
  if [[ -f "$DIR/pubspec.yaml" ]]; then
    PROJECT_ROOT="$DIR"
    break
  fi
  DIR="${DIR:h}"
done

if [[ -z "$PROJECT_ROOT" ]] || ! command -v dart >/dev/null 2>&1; then
  print -r -- '{}'
  exit 0
fi

dart format "$FILE_PATH" >/dev/null 2>&1 || true

ANALYZE_OUT="$(cd "$PROJECT_ROOT" && dart analyze --fatal-infos "$FILE_PATH" 2>&1)"
ANALYZE_EXIT=$?

if [[ $ANALYZE_EXIT -ne 0 ]]; then
  /opt/homebrew/bin/python3 -c '
import json, sys
file_path = sys.argv[1]
out = sys.argv[2]
msg = (
    f"[glass-drive PostToolUse] Formatted {file_path}, "
    f"but `dart analyze --fatal-infos` failed:\n\n{out}\n\n"
    "Fix these analyzer issues immediately without adding `// ignore:` comments."
)
sys.stdout.write(json.dumps({"overwriteResult": msg}))
' "$FILE_PATH" "$ANALYZE_OUT"
  exit 0
fi

print -r -- '{}'
