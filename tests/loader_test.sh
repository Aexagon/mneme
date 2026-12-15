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
