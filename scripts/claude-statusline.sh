#!/bin/sh
# Agent Island: saves the status-line info Claude Code passes in (incl. plan
# limits) so the notch app can show it. Runs locally; uses no tokens.
DIR="$HOME/.claude/island"
mkdir -p "$DIR"
cat > "$DIR/status.tmp" && mv "$DIR/status.tmp" "$DIR/status.json"
/usr/bin/python3 - "$DIR/status.json" <<'PY' 2>/dev/null
import json, sys
d = json.load(open(sys.argv[1]))
rl = d.get("rate_limits") or {}
parts = []
for row in rl.get("limits") or []:
    k = row.get("kind", "")
    if k in ("session", "weekly_all"):
        parts.append(("5h" if k == "session" else "week") + f" {round(row.get('percent', 0))}%")
for key, name in (("five_hour", "5h"), ("seven_day", "week")):
    w = rl.get(key)
    if isinstance(w, dict) and not parts or (isinstance(w, dict) and name not in " ".join(parts)):
        pct = w.get("used_percentage", w.get("utilization"))
        if pct is not None: parts.append(f"{name} {round(pct)}%")
print(" · ".join(parts))
PY
