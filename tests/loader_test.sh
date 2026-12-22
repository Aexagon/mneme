#!/usr/bin/env bash
# Smoke test: load-cache.sh injects the protocol + the index, never log.md, and honors the cap.
test_loader_injects_protocol_and_index() {
  local root tmp out
  root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
  tmp="$(mktemp -d)"; mkdir -p "$tmp/cache"
  printf '# Mneme cache\n\n- [Demo](fact-demo.md) — a throwaway line\n' > "$tmp/cache/INDEX.md"
  printf 'this log line must not be injected\n' > "$tmp/cache/log.md"
  out="$(MNEME_GLOBAL_DIR="$tmp/cache" bash "$root/plugins/mneme/hooks/scripts/load-cache.sh" \
        | python3 -c 'import json,sys;print(json.load(sys.stdin)["hookSpecificOutput"]["additionalContext"])')"
  rm -rf "$tmp"
  assert_contains "$out" "Mneme is active." "loader injects the protocol" || return 1
  assert_contains "$out" "[Demo](fact-demo.md)" "loader injects the index bullet" || return 1
  assert_not_contains "$out" "this log line must not be injected" "loader never injects log.md" || return 1
}

test_loader_honors_max_chars() {
  local root tmp out
  root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
  tmp="$(mktemp -d)"; mkdir -p "$tmp/cache"
  printf '# Mneme cache\n\n- [Demo](fact-demo.md) — a throwaway line that is fairly long\n' > "$tmp/cache/INDEX.md"
  out="$(MNEME_GLOBAL_DIR="$tmp/cache" MNEME_MAX_CHARS=120 bash "$root/plugins/mneme/hooks/scripts/load-cache.sh" \
        | python3 -c 'import json,sys;print(json.load(sys.stdin)["hookSpecificOutput"]["additionalContext"])')"
  rm -rf "$tmp"
  assert_contains "$out" "Mneme index truncated" "loader truncates past MNEME_MAX_CHARS" || return 1
}

test_loader_signals_pending_inbox_but_not_when_empty() {
  local root tmp out
  root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
  tmp="$(mktemp -d)"; mkdir -p "$tmp/cache" "$tmp/inbox"
  printf '# Mneme cache\n\n- [Demo](fact-demo.md) — x\n' > "$tmp/cache/INDEX.md"
  # Empty inbox (only an ignored _-prefixed file): loader must stay silent — no nagging.
  printf 'diagnostic\n' > "$tmp/inbox/_distill.log"
  out="$(MNEME_GLOBAL_DIR="$tmp/cache" bash "$root/plugins/mneme/hooks/scripts/load-cache.sh" \
        | python3 -c 'import json,sys;print(json.load(sys.stdin)["hookSpecificOutput"]["additionalContext"])')"
  assert_not_contains "$out" "Mneme inbox" "loader stays silent when no notes are pending" || { rm -rf "$tmp"; return 1; }
  # Two pending notes: loader surfaces a count so Claude can offer to fold them in.
  printf 'a\n' > "$tmp/inbox/fact-a.md"; printf 'b\n' > "$tmp/inbox/preference-b.md"
  out="$(MNEME_GLOBAL_DIR="$tmp/cache" bash "$root/plugins/mneme/hooks/scripts/load-cache.sh" \
        | python3 -c 'import json,sys;print(json.load(sys.stdin)["hookSpecificOutput"]["additionalContext"])')"
  rm -rf "$tmp"
  assert_contains "$out" "2 auto-captured note(s) pending" "loader counts pending inbox notes" || return 1
}

test_loader_announces_wiki_but_never_its_body() {
  local root tmp out
  root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
  tmp="$(mktemp -d)"; mkdir -p "$tmp/cache" "$tmp/wiki/handbook"
  printf '# Mneme cache\n\n- [Demo](fact-demo.md) — x\n' > "$tmp/cache/INDEX.md"
  printf '# Handbook\n\nWIKI_BODY_MUST_NOT_LOAD\n' > "$tmp/wiki/handbook/index.md"
  out="$(MNEME_GLOBAL_DIR="$tmp/cache" bash "$root/plugins/mneme/hooks/scripts/load-cache.sh" \
        | python3 -c 'import json,sys;print(json.load(sys.stdin)["hookSpecificOutput"]["additionalContext"])')"
  rm -rf "$tmp"
  assert_contains "$out" "Wikis: handbook" "loader announces the corpus name" || return 1
  assert_not_contains "$out" "WIKI_BODY_MUST_NOT_LOAD" "loader never injects wiki bodies" || return 1
}

test_loader_warns_when_capture_cannot_sign_in() {
  local root tmp out
  root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
  tmp="$(mktemp -d)"; mkdir -p "$tmp/cache"
  printf '# Mneme cache\n\n- [Demo](fact-demo.md) — x\n' > "$tmp/cache/INDEX.md"
  _ld() { MNEME_GLOBAL_DIR="$tmp/cache" bash "$root/plugins/mneme/hooks/scripts/load-cache.sh" \
        | python3 -c 'import json,sys;print(json.load(sys.stdin)["hookSpecificOutput"]["additionalContext"])'; }
  # Healthy log: no warning.
  printf '2026-12-15 02:02:14  resp_len=2  status=wrote=0  inbox_now=1  head=[]\n' > "$tmp/_distill.log"
  out="$(_ld)"
  assert_not_contains "$out" "Mneme capture is failing" "no warning while capture works" || { rm -rf "$tmp"; return 1; }
  # Two sign-in failures at the end (one new-style, one old-style): warning with the count.
  printf '2026-12-16 02:00:00  resp_len=99  status=parse_error  inbox_now=1  head=Failed to authenticate. API Error: 401\n' >> "$tmp/_distill.log"
  printf '2026-12-17 02:00:00  resp_len=99  status=auth_error  inbox_now=1  head=Not logged in\n' >> "$tmp/_distill.log"
  out="$(_ld)"
  assert_contains "$out" "Mneme capture is failing" "warning appears after sign-in failures" || { rm -rf "$tmp"; return 1; }
  assert_contains "$out" "last 2 background capture" "warning counts the consecutive failures" || { rm -rf "$tmp"; return 1; }
  # A later success clears it.
  printf '2026-12-18 02:00:00  resp_len=2  status=wrote=0  inbox_now=1  head=[]\n' >> "$tmp/_distill.log"
  out="$(_ld)"
  rm -rf "$tmp"
  assert_not_contains "$out" "Mneme capture is failing" "warning clears after a good run" || return 1
}

# Claude Code swaps hook text over ~10,000 characters for a 2 KB preview, so a big index must
# arrive as two whole parts with every note in one of them.
test_loader_splits_big_index_without_losing_notes() {
  local root tmp p1 p2 all i
  root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
  tmp="$(mktemp -d)"; mkdir -p "$tmp/cache" "$tmp/inbox"
  printf 'a\n' > "$tmp/inbox/fact-a.md"
  { printf '# Mneme cache\n\n'; for i in $(seq 100 250); do
      printf -- '- [Note number %s](pattern-a-long-file-name-for-note-%s.md) — what note %s says in a short line\n' "$i" "$i" "$i"
    done; } > "$tmp/cache/INDEX.md"
  _part() { MNEME_GLOBAL_DIR="$tmp/cache" bash "$root/plugins/mneme/hooks/scripts/load-cache.sh" "$1"; }
  p1="$(_part 1)"; p2="$(_part 2)"
  rm -rf "$tmp"
  [ "${#p1}" -lt 10000 ] && [ "${#p2}" -lt 10000 ] || { echo "a part is over the hook limit: ${#p1} ${#p2}"; return 1; }
  all="$p1$p2"
  for i in $(seq 100 250); do
    case "$all" in *"Note number $i: what note $i says"*) ;; *) echo "note $i missing"; return 1;; esac
  done
  assert_contains "$p1" "1 auto-captured note(s) pending" "the inbox notice survives a big index" || return 1
  assert_not_contains "$all" "Mneme index truncated" "nothing is left out" || return 1
}

test_loader_small_index_uses_one_part() {
  local root tmp p1 p2
  root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
  tmp="$(mktemp -d)"; mkdir -p "$tmp/cache"
  printf '# Mneme cache\n\n- [Demo](fact-demo.md) — x\n' > "$tmp/cache/INDEX.md"
  p1="$(MNEME_GLOBAL_DIR="$tmp/cache" bash "$root/plugins/mneme/hooks/scripts/load-cache.sh" 1)"
  p2="$(MNEME_GLOBAL_DIR="$tmp/cache" bash "$root/plugins/mneme/hooks/scripts/load-cache.sh" 2)"
  rm -rf "$tmp"
  assert_contains "$p1" "[Demo](fact-demo.md)" "a small index keeps its links" || return 1
  [ -z "$p2" ] || { echo "part 2 should be silent"; return 1; }
}

test_loader_marks_an_index_too_big_for_two_parts() {
  local root tmp p1 p2 i
  root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
  tmp="$(mktemp -d)"; mkdir -p "$tmp/cache"
  { printf '# Mneme cache\n\n'; for i in $(seq 1 500); do printf -- '- [Note %s](fact-n-%s.md) — a line of text about note %s that takes up room\n' "$i" "$i" "$i"; done; } > "$tmp/cache/INDEX.md"
  p1="$(MNEME_GLOBAL_DIR="$tmp/cache" MNEME_MAX_CHARS=99999 bash "$root/plugins/mneme/hooks/scripts/load-cache.sh" 1)"
  p2="$(MNEME_GLOBAL_DIR="$tmp/cache" MNEME_MAX_CHARS=99999 bash "$root/plugins/mneme/hooks/scripts/load-cache.sh" 2)"
  rm -rf "$tmp"
  [ "${#p1}" -lt 10000 ] && [ "${#p2}" -lt 10000 ] || { echo "a part is over the hook limit: ${#p1} ${#p2}"; return 1; }
  assert_contains "$p2" "Mneme index truncated" "the cut is announced" || return 1
}

test_loader_big_index_says_where_project_notes_live() {
  local root tmp out i
  root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
  tmp="$(mktemp -d)"; mkdir -p "$tmp/cache" "$tmp/proj/.mneme/cache"
  { printf '# Mneme cache\n\n'; for i in $(seq 1 110); do printf -- '- [Note %s](pattern-long-name-for-note-%s.md) — a line of text about note %s that takes up some room\n' "$i" "$i" "$i"; done; } > "$tmp/cache/INDEX.md"
  printf '# Mneme cache\n\n- [Local](fact-local.md) — only here\n' > "$tmp/proj/.mneme/cache/INDEX.md"
  out="$(for i in 1 2; do CLAUDE_PROJECT_DIR="$tmp/proj" MNEME_GLOBAL_DIR="$tmp/cache" bash "$root/plugins/mneme/hooks/scripts/load-cache.sh" "$i"; done)"
  rm -rf "$tmp"
  assert_contains "$out" "Local: only here" "the project note arrives" || return 1
  assert_contains "$out" "$tmp/proj/.mneme/cache/INDEX.md" "the hint names the project index" || return 1
}
