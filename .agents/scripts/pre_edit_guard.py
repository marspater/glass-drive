#!/usr/bin/env python3
import json
import os
import re
import sys

IGNORE_RE = re.compile(r"//\s*ignore(?:_for_file)?:")
EMPTY_CATCH_RE = re.compile(r"\bcatch\s*\([^)]*\)\s*\{\s*\}")


def allow() -> None:
    sys.stdout.write(json.dumps({"decision": "allow"}))
    sys.exit(0)


def deny(reason: str) -> None:
    sys.stdout.write(json.dumps({"decision": "deny", "reason": reason}))
    sys.exit(0)


def main() -> None:
    try:
        payload = json.load(sys.stdin)
    except Exception:
        allow()

    tool_call = payload.get("toolCall") or {}
    args = tool_call.get("args") or {}
    path = args.get("Path") or args.get("path") or ""
    if not path:
        allow()

    if os.path.basename(path) == "analysis_options.yaml":
        deny(
            "Blocked by glass-drive-dart-guard: modifying analysis_options.yaml "
            "is disallowed so analyzer rules cannot be weakened."
        )

    if path.endswith(".dart"):
        snippets = []
        if isinstance(args.get("Content"), str):
            snippets.append(args["Content"])
        if isinstance(args.get("Replacement"), str):
            snippets.append(args["Replacement"])
        edits = args.get("Edits")
        if isinstance(edits, list):
            for edit in edits:
                if isinstance(edit, dict) and isinstance(edit.get("Replacement"), str):
                    snippets.append(edit["Replacement"])

        for text in snippets:
            if IGNORE_RE.search(text):
                deny(
                    "Blocked by glass-drive-dart-guard: do not add `// ignore:` "
                    "or `// ignore_for_file:` comments in Dart files. Fix the "
                    "underlying analyzer issue instead."
                )
            if EMPTY_CATCH_RE.search(text):
                deny(
                    "Blocked by glass-drive-dart-guard: empty `catch (...) {}` "
                    "blocks are forbidden in Dart files. Log or surface failures cleanly."
                )

    allow()


if __name__ == "__main__":
    main()
