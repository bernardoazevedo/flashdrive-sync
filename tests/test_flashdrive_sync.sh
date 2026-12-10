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
if len(args) < 2 or args[0] not in ("sync", "download"):
    raise SystemExit(2)

op = args[0]
save_file = None
if "--save-file" in args:
    idx = args.index("--save-file")
    save_file = args[idx + 1]

if op == "download":
    if save_file:
        queries = []
        i = 1
        while i < len(args):
            if args[i] in ("--output", "--save-file"):
                i += 2
            elif args[i].startswith("--"):
                i += 1
            else:
                queries.append(args[i])
                i += 1
        songs = []
        for u in queries:
            tid = u.rsplit("/", 1)[-1]
            songs.append({
                "name": f"Track {tid}",
                "artist": "Mock Artist",
                "artists": ["Mock Artist"],
                "url": u,
                "song_id": tid,
            })
        os.makedirs(os.path.dirname(save_file), exist_ok=True)
        with open(save_file, "w", encoding="utf-8") as fh:
            json.dump(songs, fh)
    raise SystemExit(0)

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

echo "14. Incremental sync: up-to-date playlist skips spotdl..."
MOCK_PY="$TMP_ROOT/mock-py"
mkdir -p "$MOCK_PY/spotdl/types" "$MOCK_PY/spotdl/utils"
touch "$MOCK_PY/spotdl/__init__.py" "$MOCK_PY/spotdl/types/__init__.py" "$MOCK_PY/spotdl/utils/__init__.py"

cat >"$MOCK_PY/spotdl/types/song.py" <<'EOF'
class Song:
    def __init__(self, **kwargs):
        self.__dict__.update(kwargs)
        self.url = kwargs.get("url", "")

    @classmethod
    def from_dict(cls, data):
        return cls(**data)
EOF

cat >"$MOCK_PY/spotdl/types/playlist.py" <<'EOF'
import json, os
from spotdl.types.song import Song

class Playlist:
    @staticmethod
    def get_metadata(url):
        items = json.loads(os.environ["MOCK_PLAYLIST_JSON"])
        return {"name": "Mock"}, [Song(**item) for item in items]
EOF

cat >"$MOCK_PY/spotdl/utils/arguments.py" <<'EOF'
import sys

def parse_arguments():
    args = sys.argv[1:]
    out = ""
    if "--output" in args:
        out = args[args.index("--output") + 1]
    return {
        "output": out,
        "sync_without_deleting": "--sync-without-deleting" in args,
        "sync_remove_lrc": "--sync-remove-lrc" in args,
    }
EOF

cat >"$MOCK_PY/spotdl/utils/config.py" <<'EOF'
def generate_initial_config():
    return None

def create_settings(arguments):
    spotify_settings = {"use_official_api": False}
    downloader_settings = {
        "output": arguments["output"],
        "format": "mp3",
        "restrict": None,
        "sync_without_deleting": arguments["sync_without_deleting"],
        "sync_remove_lrc": arguments["sync_remove_lrc"],
        "m3u": None,
        "playlist_numbering": False,
        "ytm_data": False,
        "save_file": None,
    }
    return spotify_settings, downloader_settings, {}
EOF

cat >"$MOCK_PY/spotdl/utils/formatter.py" <<'EOF'
from pathlib import Path

def create_file_name(song, template, file_extension, restrict=None):
    rendered = (
        template.replace("{artist}", getattr(song, "artist", "Artist"))
        .replace("{title}", getattr(song, "name", "Title"))
        .replace("{output-ext}", file_extension)
    )
    return Path(rendered)
EOF

cat >"$MOCK_PY/spotdl/utils/spotify.py" <<'EOF'
class SpotifyClient:
    @classmethod
    def init(cls, **kwargs):
        return cls()
EOF

INC_SLUG="inc-test"
INC_SYNC="$DEST_DIR/.spotdl-sync/${INC_SLUG}.sync.spotdl"
INC_DIR="$DEST_DIR/$INC_SLUG"
mkdir -p "$INC_DIR"
cat >"$INC_SYNC" <<'EOF'
{
  "type": "sync",
  "query": ["https://open.spotify.com/playlist/inc123"],
  "songs": [
    {
      "name": "Track t1",
      "artist": "Mock Artist",
      "artists": ["Mock Artist"],
      "url": "https://open.spotify.com/track/t1",
      "song_id": "t1"
    },
    {
      "name": "Track t2",
      "artist": "Mock Artist",
      "artists": ["Mock Artist"],
      "url": "https://open.spotify.com/track/t2",
      "song_id": "t2"
    }
  ]
}
EOF
touch "$INC_DIR/Mock Artist - Track t1.mp3" "$INC_DIR/Mock Artist - Track t2.mp3"

export MOCK_PLAYLIST_JSON='[{"url":"https://open.spotify.com/track/t1"},{"url":"https://open.spotify.com/track/t2"}]'
: >"$MOCK_LOG"
PYTHONPATH="$MOCK_PY" "$TARGET" -d "$DEST_DIR" --venv "$MOCK_VENV" "$INC_SLUG" >/dev/null
assert_eq "0" "$(wc -l <"$MOCK_LOG")" "up-to-date playlist must not invoke spotdl"

echo "15. Incremental sync: missing local file downloads only missing track..."
rm -f "$INC_DIR/Mock Artist - Track t2.mp3"
: >"$MOCK_LOG"
PYTHONPATH="$MOCK_PY" "$TARGET" -d "$DEST_DIR" --venv "$MOCK_VENV" "$INC_SLUG" >/dev/null
assert_eq "1" "$(wc -l <"$MOCK_LOG")" "missing local file must invoke spotdl download once"
dl_call="$(cat "$MOCK_LOG")"
assert_contains "$dl_call" '"download"' "must call spotdl download"
assert_contains "$dl_call" '"https://open.spotify.com/track/t2"' "must download missing track t2"
if [[ "$dl_call" == *"track/t1"* ]]; then
  echo "FAIL: must not re-download existing track t1 ($dl_call)" >&2
  exit 1
fi
touch "$INC_DIR/Mock Artist - Track t2.mp3"

echo "16. Incremental sync: added and removed tracks..."
export MOCK_PLAYLIST_JSON='[{"url":"https://open.spotify.com/track/t2"},{"url":"https://open.spotify.com/track/t3"}]'
: >"$MOCK_LOG"
PYTHONPATH="$MOCK_PY" "$TARGET" -d "$DEST_DIR" --venv "$MOCK_VENV" "$INC_SLUG" >/dev/null
assert_eq "1" "$(wc -l <"$MOCK_LOG")" "added track must invoke spotdl download once"
dl_call="$(cat "$MOCK_LOG")"
assert_contains "$dl_call" '"download"' "must call spotdl download for added track"
assert_contains "$dl_call" '"https://open.spotify.com/track/t3"' "must download new track t3"
assert_contains "$dl_call" '"--save-file"' "must pass --save-file to capture new track metadata"
[ ! -f "$INC_DIR/Mock Artist - Track t1.mp3" ] || { echo "FAIL: removed track t1 should be deleted" >&2; exit 1; }
[ -f "$INC_DIR/Mock Artist - Track t2.mp3" ] || { echo "FAIL: kept track t2 should remain" >&2; exit 1; }
saved_urls="$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(",".join(s["url"] for s in d["songs"]))' "$INC_SYNC")"
assert_eq "https://open.spotify.com/track/t2,https://open.spotify.com/track/t3" "$saved_urls" "sync file must contain kept + added tracks"

echo "17. Incremental sync: --sync-without-deleting keeps removed local file..."
touch "$INC_DIR/Mock Artist - Track t3.mp3"
export MOCK_PLAYLIST_JSON='[{"url":"https://open.spotify.com/track/t3"}]'
: >"$MOCK_LOG"
PYTHONPATH="$MOCK_PY" "$TARGET" -d "$DEST_DIR" --venv "$MOCK_VENV" "$INC_SLUG" -- --sync-without-deleting >/dev/null
assert_eq "0" "$(wc -l <"$MOCK_LOG")" "removal-only update must not invoke spotdl"
[ -f "$INC_DIR/Mock Artist - Track t2.mp3" ] || { echo "FAIL: --sync-without-deleting must keep t2 audio file" >&2; exit 1; }

echo "18. --full-sync and {list-position} template fall back to spotdl sync..."
: >"$MOCK_LOG"
PYTHONPATH="$MOCK_PY" "$TARGET" -d "$DEST_DIR" --venv "$MOCK_VENV" --full-sync "$INC_SLUG" >/dev/null
full_call="$(cat "$MOCK_LOG")"
assert_contains "$full_call" '"sync"' "--full-sync must invoke spotdl sync"

: >"$MOCK_LOG"
PYTHONPATH="$MOCK_PY" "$TARGET" -d "$DEST_DIR" --venv "$MOCK_VENV" --template "{list-position} - {title}.{output-ext}" "$INC_SLUG" >/dev/null
tmpl_call="$(cat "$MOCK_LOG")"
assert_contains "$tmpl_call" '"sync"' "{list-position} template must fall back to spotdl sync"

echo "All tests passed!"
