#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
TARGET="$SCRIPT_DIR/flashdrive-sync.sh"

TMP_ROOT="$(mktemp -d)"
trap 'rm -rf "$TMP_ROOT"' EXIT

MOCK_VENV="$TMP_ROOT/mock-venv"
MOCK_BIN="$MOCK_VENV/bin"
MOCK_LOG="$TMP_ROOT/spotdl.log"
DEST_DIR="$TMP_ROOT/usb drive"
mkdir -p "$MOCK_BIN" "$DEST_DIR"

ln -s "$(command -v python3)" "$MOCK_BIN/python3"

cat >"$MOCK_BIN/ffmpeg" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
chmod +x "$MOCK_BIN/ffmpeg"

cat >"$MOCK_BIN/spotdl" <<'EOF'
#!/usr/bin/env python3
import json
import os
import sys

log_path = os.environ["MOCK_SPOTDL_LOG"]
with open(log_path, "a", encoding="utf-8") as log:
    log.write(json.dumps(sys.argv[1:]) + "\n")

args = sys.argv[1:]
if len(args) < 2 or args[0] != "sync":
    raise SystemExit(2)

query = args[1]
save_file = None
if "--save-file" in args:
    idx = args.index("--save-file")
    save_file = args[idx + 1]

if query.endswith(".spotdl") and save_file is not None:
    raise SystemExit("ValueError: Cannot create a sync file with a .spotdl file in the query.")

if os.environ.get("MOCK_FAIL_ON") and os.environ["MOCK_FAIL_ON"] in query:
    raise SystemExit(1)

if save_file:
    os.makedirs(os.path.dirname(save_file), exist_ok=True)
    with open(save_file, "w", encoding="utf-8") as fh:
        json.dump({"type": "sync", "query": [query], "songs": []}, fh)
elif query.endswith(".spotdl"):
    with open(query, "r", encoding="utf-8") as fh:
        data = json.load(fh)
    with open(query, "w", encoding="utf-8") as fh:
        json.dump(data, fh)
EOF
chmod +x "$MOCK_BIN/spotdl"

export MOCK_SPOTDL_LOG="$MOCK_LOG"

assert_eq() {
  local expected="$1"
  local actual="$2"
  local msg="$3"
  if [ "$expected" != "$actual" ]; then
    echo "FAIL: $msg (expected '$expected', got '$actual')" >&2
    exit 1
  fi
}

assert_contains() {
  local haystack="$1"
  local needle="$2"
  local msg="$3"
  if [[ "$haystack" != *"$needle"* ]]; then
    echo "FAIL: $msg (missing '$needle' in '$haystack')" >&2
    exit 1
  fi
}

echo "1. Syntax checks..."
bash -n "$TARGET"
bash -n "$SCRIPT_DIR/install.sh"

echo "2. --help works without -d..."
"$TARGET" --help >/dev/null 2>&1

echo "3. Missing -d fails..."
if "$TARGET" --list >/dev/null 2>&1; then
  echo "FAIL: expected missing -d to fail" >&2
  exit 1
fi

echo "4. Non-existent -d fails..."
if "$TARGET" -d "$TMP_ROOT/missing" --list >/dev/null 2>&1; then
  echo "FAIL: expected non-existent -d to fail" >&2
  exit 1
fi

echo "5. Invalid slugs fail..."
for bad in "bad/slug" "-leading" ".." "has space"; do
  if "$TARGET" -d "$DEST_DIR" --venv "$MOCK_VENV" "$bad" "https://open.spotify.com/playlist/abc" >/dev/null 2>&1; then
    echo "FAIL: expected slug '$bad' to fail" >&2
    exit 1
  fi
done

echo "6. Initial register & sync passes --save-file..."
: >"$MOCK_LOG"
"$TARGET" -d "$DEST_DIR" --venv "$MOCK_VENV" rock "https://open.spotify.com/playlist/rock123" -- --threads 8 >/dev/null
first_call="$(tail -n 1 "$MOCK_LOG")"
assert_contains "$first_call" '"--save-file"' "initial sync must include --save-file"
assert_contains "$first_call" "$DEST_DIR/rock/{artist} - {title}.{output-ext}" "output template must target slug folder"
if [[ "$first_call" == *"--sync-without-deleting"* ]]; then
  echo "FAIL: must not pass --sync-without-deleting by default ($first_call)" >&2
  exit 1
fi
assert_contains "$first_call" '"--threads", "8"' "must forward extra spotdl args"
[ -f "$DEST_DIR/.spotdl-sync/rock.sync.spotdl" ] || { echo "FAIL: rock.sync.spotdl not created" >&2; exit 1; }

echo "7. Re-sync omits --save-file..."
: >"$MOCK_LOG"
"$TARGET" -d "$DEST_DIR" --venv "$MOCK_VENV" rock >/dev/null
second_call="$(tail -n 1 "$MOCK_LOG")"
if [[ "$second_call" == *"--save-file"* ]]; then
  echo "FAIL: re-sync must NOT pass --save-file ($second_call)" >&2
  exit 1
fi

echo "8. Conflicting URL fails..."
if "$TARGET" -d "$DEST_DIR" --venv "$MOCK_VENV" rock "https://open.spotify.com/playlist/other" >/dev/null 2>&1; then
  echo "FAIL: expected conflicting URL to fail" >&2
  exit 1
fi

echo "9. --list shows registered playlists..."
list_out="$("$TARGET" -d "$DEST_DIR" --venv "$MOCK_VENV" --list)"
assert_eq $'rock\thttps://open.spotify.com/playlist/rock123' "$list_out" "--list output"

echo "10. --set-url updates URL..."
"$TARGET" -d "$DEST_DIR" --venv "$MOCK_VENV" --set-url rock "https://open.spotify.com/playlist/rock999" >/dev/null
list_out="$("$TARGET" -d "$DEST_DIR" --venv "$MOCK_VENV" --list)"
assert_eq $'rock\thttps://open.spotify.com/playlist/rock999' "$list_out" "--set-url update"

echo "11. --all syncs all playlists sequentially and continues after one failure..."
"$TARGET" -d "$DEST_DIR" --venv "$MOCK_VENV" jazz "https://open.spotify.com/playlist/jazz123" >/dev/null
: >"$MOCK_LOG"
"$TARGET" -d "$DEST_DIR" --venv "$MOCK_VENV" --all >/dev/null
call_count="$(wc -l <"$MOCK_LOG")"
assert_eq "2" "$call_count" "--all must sync every registered playlist"

: >"$MOCK_LOG"
"$TARGET" -d "$DEST_DIR" --venv "$MOCK_VENV" >/dev/null
call_count="$(wc -l <"$MOCK_LOG")"
assert_eq "2" "$call_count" "default 0-arg sync must still sync every registered playlist"

: >"$MOCK_LOG"
if MOCK_FAIL_ON="jazz.sync.spotdl" "$TARGET" -d "$DEST_DIR" --venv "$MOCK_VENV" -a >/dev/null 2>&1; then
  echo "FAIL: expected -a batch sync to exit non-zero when one playlist fails" >&2
  exit 1
fi
call_count="$(wc -l <"$MOCK_LOG")"
assert_eq "2" "$call_count" "-a batch sync must still attempt all playlists"

if "$TARGET" -d "$DEST_DIR" --venv "$MOCK_VENV" --all rock >/dev/null 2>&1; then
  echo "FAIL: expected --all with extra positional arg to fail" >&2
  exit 1
fi

if "$TARGET" -d "$DEST_DIR" --venv "$MOCK_VENV" --all --list >/dev/null 2>&1; then
  echo "FAIL: expected conflicting --all and --list flags to fail" >&2
  exit 1
fi

echo "12. --remove removes registration while keeping audio files..."
mkdir -p "$DEST_DIR/jazz"
touch "$DEST_DIR/jazz/Artist - Song.mp3"
"$TARGET" -d "$DEST_DIR" --venv "$MOCK_VENV" --remove jazz >/dev/null
[ ! -f "$DEST_DIR/.spotdl-sync/jazz.sync.spotdl" ] || { echo "FAIL: jazz.sync.spotdl should be removed" >&2; exit 1; }
[ -f "$DEST_DIR/jazz/Artist - Song.mp3" ] || { echo "FAIL: audio file should be kept" >&2; exit 1; }

echo "13. --rename moves folder and .sync.spotdl cleanly..."
mkdir -p "$DEST_DIR/rock"
touch "$DEST_DIR/rock/Artist - Anthem.mp3"
"$TARGET" -d "$DEST_DIR" --venv "$MOCK_VENV" --rename rock classic-rock >/dev/null
[ ! -d "$DEST_DIR/rock" ] || { echo "FAIL: old rock folder should be moved" >&2; exit 1; }
[ ! -f "$DEST_DIR/.spotdl-sync/rock.sync.spotdl" ] || { echo "FAIL: old rock.sync.spotdl should be moved" >&2; exit 1; }
[ -f "$DEST_DIR/classic-rock/Artist - Anthem.mp3" ] || { echo "FAIL: audio file should be in classic-rock" >&2; exit 1; }
[ -f "$DEST_DIR/.spotdl-sync/classic-rock.sync.spotdl" ] || { echo "FAIL: classic-rock.sync.spotdl should exist" >&2; exit 1; }

if "$TARGET" -d "$DEST_DIR" --venv "$MOCK_VENV" --rename classic-rock jazz >/dev/null 2>&1; then
  echo "FAIL: expected --rename into existing target folder to fail" >&2
  exit 1
fi
if "$TARGET" -d "$DEST_DIR" --venv "$MOCK_VENV" --rename classic-rock classic-rock >/dev/null 2>&1; then
  echo "FAIL: expected --rename with identical slugs to fail" >&2
  exit 1
fi
if "$TARGET" -d "$DEST_DIR" --venv "$MOCK_VENV" --rename missing other >/dev/null 2>&1; then
  echo "FAIL: expected --rename of missing slug to fail" >&2
  exit 1
fi

echo "All tests passed!"
