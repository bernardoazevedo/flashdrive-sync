#!/usr/bin/env bash
set -euo pipefail

DEFAULT_TEMPLATE="{artist} - {title}.{output-ext}"
DEFAULT_LOCAL_VENV="$HOME/.local/share/flashdrive-sync/venv"
LEGACY_VENV="$HOME/venvs/spotdl-env"

DEST_DIR=""
VENV_DIR=""
FILENAME_TEMPLATE="$DEFAULT_TEMPLATE"
REQUIRE_MOUNT=0
MODE="sync"
MODE_EXPLICIT=0
SET_URL_FLAG=0
FULL_SYNC=0
REMOVE_SLUG=""
PYTHON_BIN=""
EXTRA_SPOTDL_ARGS=()
POSITIONAL_ARGS=()

usage() {
  local exit_code="${1:-1}"
  cat >&2 <<EOF
Usage:
  flashdrive-sync -d <dest_dir> [options] <slug> <spotify_playlist_url> [-- <spotdl_args>...]
  flashdrive-sync -d <dest_dir> [options] <slug> [-- <spotdl_args>...]
  flashdrive-sync -d <dest_dir> [options] --all [-- <spotdl_args>...]
  flashdrive-sync -d <dest_dir> [options] [-- <spotdl_args>...]
  flashdrive-sync -d <dest_dir> [options] --list
  flashdrive-sync -d <dest_dir> [options] --rename <old_slug> <new_slug>
  flashdrive-sync -d <dest_dir> [options] --set-url <slug> <spotify_playlist_url>
  flashdrive-sync -d <dest_dir> [options] --remove <slug>
  flashdrive-sync --help

Options:
  -d, --dest <dir>      Target destination directory (required)
      --venv <dir>      Python virtualenv containing spotdl (optional)
      --template <fmt>  Filename template inside <dest_dir>/<slug>/
                        (default: "$DEFAULT_TEMPLATE")
      --require-mount   Require <dest_dir> to reside on a non-root mounted filesystem
      --full-sync       Force full 'spotdl sync' instead of incremental diff check
  -a, --all             Sync all registered playlists one by one
  -l, --list            List registered playlists
      --rename          Rename a playlist slug and its subfolder (<old_slug> <new_slug>)
      --set-url         Update the Spotify URL for an existing <slug>
      --remove <slug>   Remove playlist registration (.sync.spotdl; keeps audio files)
  -h, --help            Show this help message
EOF
  exit "$exit_code"
}

die() {
  echo "Error: $*" >&2
  exit 1
}

set_mode() {
  local new_mode="$1"
  if [ "$MODE_EXPLICIT" -eq 1 ] && [ "$MODE" != "$new_mode" ]; then
    die "Conflicting mode flags: cannot combine '--$MODE' with '--$new_mode'."
  fi
  MODE="$new_mode"
  MODE_EXPLICIT=1
}

parse_args() {
  while [ "$#" -gt 0 ]; do
    case "$1" in
      -h|--help)
        usage 0
        ;;
      -d|--dest)
        [ "$#" -ge 2 ] || die "Missing value for $1."
        DEST_DIR="$2"
        shift 2
        ;;
      --dest=*)
        DEST_DIR="${1#*=}"
        shift
        ;;
      --venv)
        [ "$#" -ge 2 ] || die "Missing value for --venv."
        VENV_DIR="$2"
        shift 2
        ;;
      --venv=*)
        VENV_DIR="${1#*=}"
        shift
        ;;
      --template)
        [ "$#" -ge 2 ] || die "Missing value for --template."
        FILENAME_TEMPLATE="$2"
        shift 2
        ;;
      --template=*)
        FILENAME_TEMPLATE="${1#*=}"
        shift
        ;;
      --require-mount)
        REQUIRE_MOUNT=1
        shift
        ;;
      --full-sync)
        FULL_SYNC=1
        shift
        ;;
      -a|--all)
        set_mode "all"
        shift
        ;;
      -l|--list)
        set_mode "list"
        shift
        ;;
      --rename)
        set_mode "rename"
        shift
        ;;
      --set-url)
        set_mode "set-url"
        SET_URL_FLAG=1
        shift
        ;;
      --remove)
        [ "$#" -ge 2 ] || die "Missing slug for --remove."
        set_mode "remove"
        REMOVE_SLUG="$2"
        shift 2
        ;;
      --remove=*)
        set_mode "remove"
        REMOVE_SLUG="${1#*=}"
        shift
        ;;
      --)
        shift
        EXTRA_SPOTDL_ARGS=("$@")
        break
        ;;
      -*)
        echo "Error: unknown option '$1'." >&2
        usage 1
        ;;
      *)
        POSITIONAL_ARGS+=("$1")
        shift
        ;;
    esac
  done
}

validate_slug() {
  local slug="$1"
  if [[ -z "$slug" ]] || [[ "$slug" == -* ]] || [[ ! "$slug" =~ ^[a-zA-Z0-9._-]+$ ]] || [[ "$slug" == "." ]] || [[ "$slug" == ".." ]]; then
    echo "Error: invalid slug '$slug'. Use only letters, numbers, '.', '_' and '-' (not starting with '-')." >&2
    return 1
  fi
}

check_destination() {
  if [ -z "$DEST_DIR" ]; then
    echo "Error: --dest (-d) is required." >&2
    usage 1
  fi

  if [ "$DEST_DIR" != "/" ]; then
    DEST_DIR="${DEST_DIR%/}"
  fi

  if [ ! -d "$DEST_DIR" ]; then
    die "Destination directory does not exist: '$DEST_DIR'."
  fi

  if [ ! -w "$DEST_DIR" ]; then
    die "Destination directory is not writable: '$DEST_DIR'."
  fi

  if [ "$REQUIRE_MOUNT" -eq 1 ]; then
    local mount_target
    mount_target="$(df -P "$DEST_DIR" 2>/dev/null | sed -n '2s/^[^%]*%[[:space:]]*//p')"
    if [ -z "$mount_target" ] || [ "$mount_target" = "/" ]; then
      die "'$DEST_DIR' is not on a separately mounted filesystem (--require-mount)."
    fi
  fi
}

resolve_python() {
  if [ -n "$VENV_DIR" ] && [ -x "$VENV_DIR/bin/python3" ]; then
    PYTHON_BIN="$VENV_DIR/bin/python3"
  elif [ -n "$VENV_DIR" ] && [ -x "$VENV_DIR/bin/python" ]; then
    PYTHON_BIN="$VENV_DIR/bin/python"
  elif command -v python3 >/dev/null 2>&1; then
    PYTHON_BIN="$(command -v python3)"
  else
    die "python3 not found in PATH."
  fi
}

resolve_spotdl() {
  if [ -n "$VENV_DIR" ]; then
    [ -x "$VENV_DIR/bin/spotdl" ] || die "spotdl not found in virtualenv '$VENV_DIR'."
    export PATH="$VENV_DIR/bin:$PATH"
  elif command -v spotdl >/dev/null 2>&1; then
    :
  elif [ -x "$DEFAULT_LOCAL_VENV/bin/spotdl" ]; then
    VENV_DIR="$DEFAULT_LOCAL_VENV"
    export PATH="$VENV_DIR/bin:$PATH"
  elif [ -x "$LEGACY_VENV/bin/spotdl" ]; then
    VENV_DIR="$LEGACY_VENV"
    export PATH="$VENV_DIR/bin:$PATH"
  else
    die "spotdl not found. Run install.sh, install spotdl in PATH, or pass --venv <dir>."
  fi

  resolve_python
}

check_ffmpeg() {
  if ! command -v ffmpeg >/dev/null 2>&1 \
    && [ ! -x "$HOME/.config/spotdl/ffmpeg" ] \
    && [ ! -x "$HOME/.spotdl/ffmpeg" ]; then
    die "ffmpeg not found. Install it with your package manager (e.g. 'sudo apt install ffmpeg') or run 'spotdl --download-ffmpeg'."
  fi
}

get_saved_queries() {
  local sync_file="$1"
  "$PYTHON_BIN" - "$sync_file" <<'PY'
import json
import sys

with open(sys.argv[1], "r", encoding="utf-8") as fh:
    data = json.load(fh)

queries = data.get("query") or []
print(", ".join(str(q) for q in queries))
PY
}

list_playlists() {
  local sync_dir="$DEST_DIR/.spotdl-sync"
  resolve_python

  if [ ! -d "$sync_dir" ]; then
    echo "No playlists registered yet in '$sync_dir'."
    return 0
  fi

  shopt -s nullglob
  local sync_files=("$sync_dir"/*.sync.spotdl)
  shopt -u nullglob

  if [ "${#sync_files[@]}" -eq 0 ]; then
    echo "No playlists registered yet in '$sync_dir'."
    return 0
  fi

  local file base slug queries
  for file in "${sync_files[@]}"; do
    base="$(basename "$file")"
    slug="${base%.sync.spotdl}"
    queries="$(get_saved_queries "$file" 2>/dev/null || echo "<error reading file>")"
    printf '%s\t%s\n' "$slug" "$queries"
  done
}

remove_playlist() {
  local slug="$1"
  local sync_file="$DEST_DIR/.spotdl-sync/${slug}.sync.spotdl"

  validate_slug "$slug"

  if [ ! -f "$sync_file" ]; then
    die "Playlist '$slug' is not registered (missing '$sync_file')."
  fi

  rm -f "$sync_file"
  echo "Removed registration for '$slug' ('$sync_file'). Audio files in '$DEST_DIR/$slug' were kept."
}

rename_playlist() {
  local old_slug="$1"
  local new_slug="$2"
  local sync_dir="$DEST_DIR/.spotdl-sync"
  local old_sync_file="$sync_dir/${old_slug}.sync.spotdl"
  local new_sync_file="$sync_dir/${new_slug}.sync.spotdl"
  local old_dir="$DEST_DIR/$old_slug"
  local new_dir="$DEST_DIR/$new_slug"

  validate_slug "$old_slug"
  validate_slug "$new_slug"

  if [ "$old_slug" = "$new_slug" ]; then
    die "Old and new slug are the same: '$old_slug'."
  fi

  [ -f "$old_sync_file" ] || die "Playlist '$old_slug' is not registered (missing '$old_sync_file')."
  [ ! -e "$new_sync_file" ] || die "Target slug '$new_slug' is already registered ('$new_sync_file')."
  [ ! -e "$new_dir" ] || die "Target directory already exists: '$new_dir'."

  local moved_dir=0
  if [ -d "$old_dir" ]; then
    mv "$old_dir" "$new_dir"
    moved_dir=1
  fi

  if ! mv "$old_sync_file" "$new_sync_file"; then
    if [ "$moved_dir" -eq 1 ] && [ -d "$new_dir" ] && [ ! -e "$old_dir" ]; then
      mv "$new_dir" "$old_dir" || true
    fi
    die "Failed to rename '$old_sync_file' to '$new_sync_file'."
  fi

  echo "Renamed playlist '$old_slug' to '$new_slug'."
}

set_playlist_url() {
  local slug="$1"
  local new_url="$2"
  local sync_dir="$DEST_DIR/.spotdl-sync"
  local sync_file="$sync_dir/${slug}.sync.spotdl"

  validate_slug "$slug"
  [ -n "$new_url" ] || die "Spotify playlist URL cannot be empty."

  if [ ! -f "$sync_file" ]; then
    die "Playlist '$slug' is not registered yet. Run without --set-url to register and sync it."
  fi

  resolve_python
  "$PYTHON_BIN" - "$sync_file" "$new_url" <<'PY'
import json
import os
import sys
import tempfile

sync_file, new_url = sys.argv[1], sys.argv[2]
with open(sync_file, "r", encoding="utf-8") as fh:
    data = json.load(fh)

if not isinstance(data, dict) or data.get("type") != "sync":
    raise SystemExit(f"Invalid sync file: {sync_file}")

data["query"] = [new_url]
parent_dir = os.path.dirname(sync_file)
fd, tmp_path = tempfile.mkstemp(prefix=".tmp-", suffix=".sync.spotdl", dir=parent_dir)
try:
    with os.fdopen(fd, "w", encoding="utf-8") as out:
        json.dump(data, out, indent=4, ensure_ascii=False)
    os.replace(tmp_path, sync_file)
except Exception:
    if os.path.exists(tmp_path):
        os.unlink(tmp_path)
    raise
PY

  echo "Updated URL for '$slug' to '$new_url'."
}

incremental_sync_one() {
  local slug="$1"
  local sync_file="$2"
  local output_template="$3"

  local extra_args=()
  if [ "${#EXTRA_SPOTDL_ARGS[@]}" -gt 0 ]; then
    extra_args=("${EXTRA_SPOTDL_ARGS[@]}")
  fi

  local rc=0
  "$PYTHON_BIN" - "$slug" "$sync_file" "$output_template" "${extra_args[@]}" <<'PY' || rc=$?
import json
import os
import subprocess
import sys
import tempfile

FALLBACK_CODE = 20

slug = sys.argv[1]
sync_file = sys.argv[2]
output_template = sys.argv[3]
extra_args = sys.argv[4:]

try:
    from spotdl.types.playlist import Playlist
    from spotdl.types.song import Song
    from spotdl.utils.arguments import parse_arguments
    from spotdl.utils.config import create_settings, generate_initial_config
    from spotdl.utils.formatter import create_file_name
    from spotdl.utils.spotify import SpotifyClient
except ImportError:
    raise SystemExit(FALLBACK_CODE)

try:
    with open(sync_file, "r", encoding="utf-8") as fh:
        sync_data = json.load(fh)
except Exception:
    raise SystemExit(FALLBACK_CODE)

if (
    not isinstance(sync_data, dict)
    or sync_data.get("type") != "sync"
    or not isinstance(sync_data.get("songs"), list)
    or not isinstance(sync_data.get("query"), list)
    or len(sync_data["query"]) != 1
):
    raise SystemExit(FALLBACK_CODE)

playlist_url = str(sync_data["query"][0])
if "spotify.com/playlist/" not in playlist_url and not playlist_url.startswith("spotify:playlist:"):
    raise SystemExit(FALLBACK_CODE)

if "{list-" in output_template:
    raise SystemExit(FALLBACK_CODE)

try:
    generate_initial_config()
    orig_argv = sys.argv
    try:
        sys.argv = ["spotdl", "sync", sync_file, "--output", output_template, *extra_args]
        arguments = parse_arguments()
        spotify_settings, downloader_settings, _ = create_settings(arguments)
    finally:
        sys.argv = orig_argv
except SystemExit:
    raise
except Exception:
    raise SystemExit(FALLBACK_CODE)

if (
    downloader_settings.get("m3u")
    or downloader_settings.get("playlist_numbering")
    or downloader_settings.get("ytm_data")
    or downloader_settings.get("save_file")
    or "{list-" in str(downloader_settings.get("output", ""))
):
    raise SystemExit(FALLBACK_CODE)

try:
    SpotifyClient.init(**spotify_settings)
except Exception as exc:
    # SpotifyClient raises if already initialized in the same process; ignore that case.
    if "already initialized" not in str(exc).lower():
        raise

_, current_songs = Playlist.get_metadata(playlist_url)

current_urls = []
seen_current = set()
for song in current_songs:
    if song.url and song.url not in seen_current:
        seen_current.add(song.url)
        current_urls.append(song.url)

old_entries = [e for e in sync_data["songs"] if isinstance(e, dict) and e.get("url")]
old_by_url = {}
for entry in old_entries:
    old_by_url.setdefault(entry["url"], entry)

removed_entries = [e for e in old_entries if e["url"] not in seen_current]
added_urls = [u for u in current_urls if u not in old_by_url]

missing_urls = []
seen_missing = set()
for entry in old_entries:
    url = entry["url"]
    if url not in seen_current or url in seen_missing:
        continue
    expected_path = create_file_name(
        Song.from_dict(entry),
        downloader_settings["output"],
        downloader_settings["format"],
        downloader_settings["restrict"],
    )
    if not expected_path.exists():
        seen_missing.add(url)
        missing_urls.append(url)

if not removed_entries and not added_urls and not missing_urls:
    print(f"Playlist '{slug}' is already up to date ({len(current_urls)} tracks).")
    raise SystemExit(0)

print(
    f"Playlist '{slug}' changes: +{len(added_urls)} added, "
    f"-{len(removed_entries)} removed, {len(missing_urls)} missing locally."
)

if not downloader_settings.get("sync_without_deleting"):
    for entry in removed_entries:
        old_path = create_file_name(
            Song.from_dict(entry),
            downloader_settings["output"],
            downloader_settings["format"],
            downloader_settings["restrict"],
        )
        if old_path.exists():
            print(f"Deleting '{old_path}'")
            old_path.unlink()
        if downloader_settings.get("sync_remove_lrc"):
            lrc_path = old_path.with_suffix(".lrc")
            if lrc_path.exists():
                lrc_path.unlink()

new_by_url = {}
if added_urls:
    fd, tmp_new_path = tempfile.mkstemp(prefix=".tmp-new-", suffix=".spotdl")
    os.close(fd)
    try:
        chunk_size = 100
        for idx in range(0, len(added_urls), chunk_size):
            chunk = added_urls[idx : idx + chunk_size]
            cmd = [
                "spotdl",
                "download",
                *chunk,
                "--output",
                output_template,
                "--save-file",
                tmp_new_path,
                *extra_args,
            ]
            subprocess.run(cmd, check=True)
            with open(tmp_new_path, "r", encoding="utf-8") as fh:
                batch_songs = json.load(fh)
            if isinstance(batch_songs, list):
                for item in batch_songs:
                    if isinstance(item, dict) and item.get("url"):
                        new_by_url[item["url"]] = item
    finally:
        if os.path.exists(tmp_new_path):
            os.unlink(tmp_new_path)

if missing_urls:
    chunk_size = 100
    for idx in range(0, len(missing_urls), chunk_size):
        chunk = missing_urls[idx : idx + chunk_size]
        cmd = [
            "spotdl",
            "download",
            *chunk,
            "--output",
            output_template,
            *extra_args,
        ]
        subprocess.run(cmd, check=True)

if added_urls or removed_entries:
    updated_songs = []
    for url in current_urls:
        if url in old_by_url:
            updated_songs.append(old_by_url[url])
        elif url in new_by_url:
            updated_songs.append(new_by_url[url])

    updated_data = {
        "type": "sync",
        "query": sync_data["query"],
        "songs": updated_songs,
    }
    parent_dir = os.path.dirname(sync_file)
    fd, tmp_sync_path = tempfile.mkstemp(prefix=".tmp-", suffix=".sync.spotdl", dir=parent_dir)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as out:
            json.dump(updated_data, out, indent=4, ensure_ascii=False)
        os.replace(tmp_sync_path, sync_file)
    except Exception:
        if os.path.exists(tmp_sync_path):
            os.unlink(tmp_sync_path)
        raise
PY
  return "$rc"
}

sync_one() {
  local slug="$1"
  local url="${2:-}"
  local sync_dir="$DEST_DIR/.spotdl-sync"
  local sync_file="$sync_dir/${slug}.sync.spotdl"
  local output_template="$DEST_DIR/$slug/$FILENAME_TEMPLATE"
  local common_args=(
    --output "$output_template"
  )

  if [ "${#EXTRA_SPOTDL_ARGS[@]}" -gt 0 ]; then
    common_args+=("${EXTRA_SPOTDL_ARGS[@]}")
  fi

  validate_slug "$slug"

  if [ -f "$sync_file" ]; then
    if [ -n "$url" ]; then
      local saved_queries
      saved_queries="$(get_saved_queries "$sync_file" 2>/dev/null || true)"
      if [ -n "$saved_queries" ] && [ "$saved_queries" != "$url" ]; then
        echo "Error: slug '$slug' is already registered for '$saved_queries' (provided: '$url')." >&2
        echo "Use '--set-url $slug <url>' or '--remove $slug' if you want to change it." >&2
        return 1
      fi
    fi

    echo "Syncing playlist '$slug'..."
    if [ "$FULL_SYNC" -eq 0 ]; then
      local inc_rc=0
      incremental_sync_one "$slug" "$sync_file" "$output_template" || inc_rc=$?
      if [ "$inc_rc" -eq 0 ]; then
        return 0
      elif [ "$inc_rc" -ne 20 ]; then
        return "$inc_rc"
      fi
    fi

    # Omit --save-file when passing an existing .sync.spotdl file:
    # spotdl 4.x rejects --save-file alongside a .spotdl query and updates it in place.
    spotdl sync "$sync_file" "${common_args[@]}"
  elif [ -n "$url" ]; then
    echo "Registering and syncing playlist '$slug'..."
    spotdl sync "$url" --save-file "$sync_file" "${common_args[@]}"
  else
    echo "Error: sync file '$sync_file' not found and no Spotify URL was provided." >&2
    return 1
  fi
}

sync_all() {
  local sync_dir="$DEST_DIR/.spotdl-sync"
  mkdir -p "$sync_dir"

  shopt -s nullglob
  local sync_files=("$sync_dir"/*.sync.spotdl)
  shopt -u nullglob

  if [ "${#sync_files[@]}" -eq 0 ]; then
    echo "No playlists registered yet in '$sync_dir'." >&2
    usage 1
  fi

  local failed=()
  local file base slug
  for file in "${sync_files[@]}"; do
    base="$(basename "$file")"
    slug="${base%.sync.spotdl}"
    if ! sync_one "$slug"; then
      failed+=("$slug")
      echo "Warning: failed to sync '$slug'." >&2
    fi
  done

  if [ "${#failed[@]}" -gt 0 ]; then
    die "Failed to sync playlist(s): ${failed[*]}"
  fi
}

main() {
  parse_args "$@"
  check_destination

  case "$MODE" in
    list)
      [ "${#POSITIONAL_ARGS[@]}" -eq 0 ] || usage 1
      list_playlists
      return 0
      ;;
    remove)
      [ "${#POSITIONAL_ARGS[@]}" -eq 0 ] || usage 1
      remove_playlist "$REMOVE_SLUG"
      return 0
      ;;
    rename)
      [ "${#POSITIONAL_ARGS[@]}" -eq 2 ] || usage 1
      rename_playlist "${POSITIONAL_ARGS[0]}" "${POSITIONAL_ARGS[1]}"
      return 0
      ;;
    set-url)
      [ "${#POSITIONAL_ARGS[@]}" -eq 2 ] || usage 1
      set_playlist_url "${POSITIONAL_ARGS[0]}" "${POSITIONAL_ARGS[1]}"
      return 0
      ;;
    all)
      [ "${#POSITIONAL_ARGS[@]}" -eq 0 ] || usage 1
      resolve_spotdl
      check_ffmpeg
      sync_all
      ;;
    sync)
      if [ "$SET_URL_FLAG" -eq 1 ]; then
        usage 1
      fi
      resolve_spotdl
      check_ffmpeg
      mkdir -p "$DEST_DIR/.spotdl-sync"

      case "${#POSITIONAL_ARGS[@]}" in
        2)
          sync_one "${POSITIONAL_ARGS[0]}" "${POSITIONAL_ARGS[1]}"
          ;;
        1)
          sync_one "${POSITIONAL_ARGS[0]}"
          ;;
        0)
          sync_all
          ;;
        *)
          usage 1
          ;;
      esac
      ;;
  esac
}

main "$@"
