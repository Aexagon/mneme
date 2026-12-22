#!/usr/bin/env bash
# Mneme — SessionStart cache loader.
# Injects the global cache index (+ project overlay, if present) and the loop
# protocol into every chat as additionalContext (Claude Code SessionStart format).
#
# Usage: load-cache.sh [PART]
# Claude Code replaces any one hook's text over about 10,000 characters with a 2 KB preview, so
# a grown index never reached the chat. The limit is per hook command, so hooks.json runs this
# script twice, with PART 1 and PART 2, and each prints its share. No PART prints everything.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GLOBAL_CACHE="${MNEME_GLOBAL_DIR:-$HOME/.claude/mneme/cache}"
PROJECT_ROOT="${CLAUDE_PROJECT_DIR:-$PWD}"
PROJECT_CACHE="$PROJECT_ROOT/.mneme/cache"
PROTOCOL_FILE="$SCRIPT_DIR/../../assets/protocol-snippet.md"
WIKI_HOME="${MNEME_WIKI_DIR:-$(dirname "$GLOBAL_CACHE")/wiki}"
PROJECT_WIKI="$PROJECT_ROOT/.mneme/wiki"
PART="${1:-}"

if command -v python3 >/dev/null 2>&1; then
  python3 - "$GLOBAL_CACHE" "$PROJECT_CACHE" "$PROTOCOL_FILE" "$WIKI_HOME" "$PROJECT_WIKI" "$PART" <<'PY' || exit 0
import json, os, re, sys

global_cache, project_cache, protocol_file = sys.argv[1], sys.argv[2], sys.argv[3]

# Lean-index guard: never flood the context window. Default 18000 (two parts), overridable per
# machine or per invocation via MNEME_MAX_CHARS. Read from the environment (this
# heredoc is single-quoted, so shell vars do NOT interpolate here); any invalid or
# non-positive value falls back to the default.
try:
    MAX_CHARS = int(os.environ.get("MNEME_MAX_CHARS", "18000"))
    if MAX_CHARS <= 0:
        raise ValueError
except ValueError:
    MAX_CHARS = 18000

# Room in one part, with a margin under the ~10,000-character hook limit, and how many parts exist.
PART_CHARS, PARTS = 9000, 2
part = int(sys.argv[6]) if sys.argv[6].isdigit() else 0

def read(path):
    try:
        with open(path, "r", encoding="utf-8") as f:
            return f.read().strip()
    except OSError:
        return ""

def strip_h1(text):
    # Drop a leading markdown H1 so the loader supplies the only section header.
    lines = text.split("\n")
    if lines and lines[0].lstrip().startswith("# "):
        lines = lines[1:]
        while lines and lines[0].strip() == "":
            lines = lines[1:]
    return "\n".join(lines).strip()

parts = []

protocol = read(protocol_file)
if protocol:
    parts.append(protocol)

# Capture health: if the most recent background captures failed on sign-in, say so
# up front (before the index, so the size cap never cuts it). Reads only the tail of
# the diagnostics log and only its status fields, never note bodies. Lines written
# before the auth_error status existed are recognised by their logged reply head.
def capture_auth_failures():
    try:
        with open(os.path.join(os.path.dirname(global_cache), "_distill.log"), "rb") as f:
            f.seek(0, 2)
            f.seek(max(0, f.tell() - 16384))
            lines = f.read().decode("utf-8", "replace").splitlines()
    except OSError:
        return 0
    n = 0
    for line in reversed(lines):
        if "status=" not in line:
            continue
        old_style = "status=parse_error" in line and any(
            t in line for t in ("Failed to authenticate", "Not logged in", "Please run /login", "Invalid API key"))
        if "status=auth_error" in line or old_style:
            n += 1
        else:
            break
    return n

auth_fails = capture_auth_failures()
if auth_fails:
    parts.append("# Mneme capture is failing\n\nThe last %d background capture(s) could not sign in "
                 "to Claude, so nothing new is being remembered. Tell the user once, in plain words: "
                 "open a terminal, run `claude`, type /login, then carry on. Do not try to fix it "
                 "yourself." % auth_fails)

# Tier 2 notice only: name the corpora, never read their bodies/indexes.
def wiki_names(home):
    out = []
    try:
        for n in sorted(os.listdir(home)):
            if os.path.isfile(os.path.join(home, n, "index.md")):
                out.append(n)
    except OSError:
        pass
    return out
wiki_home, project_wiki = sys.argv[4], sys.argv[5]
corpora = wiki_names(wiki_home) + wiki_names(project_wiki)
if corpora:
    parts.append("# Mneme wikis\n\nWikis: " + ", ".join(corpora) + " — query with /recall --wiki <name>")

# Inbox signal: count auto-captured notes waiting to be folded in (never their bodies).
# This is the cue the protocol uses to OFFER a conversational review — so a
# non-technical user never has to learn /mneme:review. Mirrors review.md's filter
# (*.md, excluding _-prefixed). Bodies are NEVER read here — count only.
try:
    inbox = os.path.join(os.path.dirname(global_cache), "inbox")
    pending = len([f for f in os.listdir(inbox)
                   if f.endswith(".md") and not f.startswith("_")])
except OSError:
    pending = 0
if pending:
    parts.append("# Mneme inbox\n\n%d auto-captured note(s) pending. At a natural "
                 "moment, offer in plain words to fold the useful ones into memory, "
                 "then promote the ones the user approves. Don't make them learn "
                 "\"inbox\" or any command." % pending)

gi = strip_h1(read(os.path.join(global_cache, "INDEX.md")))
if gi:
    parts.append("# Mneme cache (global)\n\n" + gi)
else:
    parts.append("# Mneme cache (global)\n\n(empty - nothing saved yet. Save durable, reusable learnings with /mneme:remember.)")

pi = strip_h1(read(os.path.join(project_cache, "INDEX.md")))
if pi:
    parts.append("# Mneme cache (this project)\n\n" + pi)

SEP, CUT = "\n\n---\n\n", "\n\n[...Mneme index truncated - run /mneme:status to prune.]"
context = SEP.join(parts)

if part and len(context) > PART_CHARS:
    # Too big for one hook: drop the link targets (every title and description stays), then share
    # whole lines out over the parts.
    lean = re.sub(r"(?m)^- \[([^\]]+)\]\([^)]+\) \u2014 ", r"- \1: ", context)
    for title, folder in (("# Mneme cache (global)", global_cache), ("# Mneme cache (this project)", project_cache)):
        lean = lean.replace(title + "\n\n", title + "\n\nEach line is a note's title and summary. To open one, "
                            "grep its title in %s for the file name.\n\n" % os.path.join(folder, "INDEX.md"), 1)
    head = "# Mneme cache, continued\n\n"
    room, chunks = min(MAX_CHARS, PART_CHARS * PARTS), [""]
    for line in lean.splitlines(keepends=True):
        if chunks[-1] and len(chunks[-1]) + len(line) > PART_CHARS - len(CUT):
            if len(chunks) == PARTS:
                chunks[-1] += CUT
                break
            chunks.append(head)
        if sum(map(len, chunks)) + len(line) > room:
            chunks[-1] += CUT
            break
        chunks[-1] += line
    context = chunks[part - 1] if part <= len(chunks) else ""
elif part > 1:
    context = ""
elif len(context) > MAX_CHARS:
    context = context[:MAX_CHARS] + CUT

if context.strip():
    out = json.dumps({
        "hookSpecificOutput": {
            "hookEventName": "SessionStart",
            "additionalContext": context.rstrip("\n"),
        }
    }, ensure_ascii=False)
    sys.stdout.buffer.write(out.encode("utf-8", "replace") + b"\n")
PY
elif [ "${PART:-1}" = 1 ]; then
  # Fallback when python3 is unavailable: plain-text stdout (Claude Code injects it).
  [ -f "$PROTOCOL_FILE" ] && cat "$PROTOCOL_FILE" && echo
  if [ -f "$GLOBAL_CACHE/INDEX.md" ]; then
    cat "$GLOBAL_CACHE/INDEX.md"; echo
  fi
  if [ -f "$PROJECT_CACHE/INDEX.md" ]; then
    echo "## Project overlay"; cat "$PROJECT_CACHE/INDEX.md"; echo
  fi
fi
