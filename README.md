# flashdrive-sync

A lightweight Bash wrapper around [`spotdl`](https://github.com/spotDL/spotify-downloader) (`spotdl sync`) to mirror multiple public Spotify playlists into separate `<slug>` subfolders on a USB flash drive or any local directory, downloading newly added tracks and deleting tracks that are removed from the playlist on Spotify.

---

## Features

- Syncs multiple Spotify playlists into `<dest_dir>/<slug>/` subfolders (`{artist} - {title}.{output-ext}` by default).
- Fast incremental re-sync by default: fetches only the playlist's track list, compares it against `<slug>.sync.spotdl`, checks for missing local files, deletes removed tracks, and downloads only newly added or missing tracks (falling back to full `spotdl sync` when needed, or when `--full-sync` is passed).
- Mirrors playlist removals (tracks removed from the Spotify playlist are deleted from `<dest_dir>/<slug>/` on the next sync; pass `-- --sync-without-deleting` if you ever want to keep them).
- Stores portable sync state inside `<dest_dir>/.spotdl-sync/<slug>.sync.spotdl`.
- Handles `spotdl` 4.x's `--save-file` quirk automatically (passes `--save-file` on initial registration, omits it on subsequent syncs).
- Continues batch syncing remaining playlists if one fails, reporting all failures at the end.
- Supports `--list`, `--rename`, `--set-url`, `--remove`, custom `--template`, optional `--require-mount` check, and forwarding extra flags to `spotdl` after `--`.

---

## Requirements

- Linux (tested on Ubuntu 26.04) or any POSIX system with Bash, `python3`, and `df`
- [`spotdl`](https://github.com/spotDL/spotify-downloader) (`>=4.6,<5`)
- `ffmpeg` installed on `PATH` (or downloaded via `spotdl --download-ffmpeg`)

---

## Installation

### Quick install (recommended)

Clone the repository and run [install.sh](install.sh):

```bash
git clone https://github.com/bernardoazevedo/flashdrive-sync.git
cd flashdrive-sync
sudo apt update && sudo apt install -y python3-venv ffmpeg
./install.sh
```

By default, `install.sh`:
1. Creates a Python virtualenv at `~/.local/share/flashdrive-sync/venv` and installs `spotdl>=4.6,<5`.
2. Symlinks `flashdrive-sync.sh` to `~/.local/bin/flashdrive-sync`.

If `~/.local/bin` is not in your `PATH`, add it to `~/.bashrc` or `~/.zshrc`:

```bash
export PATH="$HOME/.local/bin:$PATH"
```

#### Installer options

```bash
./install.sh --venv ~/venvs/spotdl-env   # Use a custom virtualenv path
./install.sh --copy                      # Copy script instead of symlinking
./install.sh --skip-venv                 # Use an existing spotdl already in PATH
./install.sh --download-ffmpeg           # Let spotdl download a local ffmpeg binary
```

### Manual installation

```bash
mkdir -p ~/.local/share/flashdrive-sync ~/.local/bin
python3 -m venv ~/.local/share/flashdrive-sync/venv
~/.local/share/flashdrive-sync/venv/bin/pip install --upgrade pip "spotdl>=4.6,<5"
chmod +x flashdrive-sync.sh
ln -s "$PWD/flashdrive-sync.sh" ~/.local/bin/flashdrive-sync
```

---

## Usage

You must always specify the destination directory with `-d` / `--dest`.

### Register and sync a new playlist

```bash
flashdrive-sync -d "/media/$USER/MY_USB" roadtrip "https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M"
```

- Creates `/media/$USER/MY_USB/.spotdl-sync/roadtrip.sync.spotdl`.
- Downloads audio files into `/media/$USER/MY_USB/roadtrip/{artist} - {title}.mp3`.
- `<slug>` may contain letters, numbers, `.`, `_`, and `-` (and cannot start with `-`).

### Sync a single registered playlist

```bash
flashdrive-sync -d "/media/$USER/MY_USB" roadtrip
```

### Sync all registered playlists

```bash
flashdrive-sync -d "/media/$USER/MY_USB" --all
# or short form:
flashdrive-sync -d "/media/$USER/MY_USB" -a
```

Runs the sync command sequentially (one by one) for every playlist registered in `<dest_dir>/.spotdl-sync/*.sync.spotdl` (also works without `--all` when no `<slug>` is provided).

### List registered playlists

```bash
flashdrive-sync -d "/media/$USER/MY_USB" --list
```

### Rename, update URL, or remove a registration

```bash
# Rename a playlist slug and its subfolder without re-downloading tracks
flashdrive-sync -d "/media/$USER/MY_USB" --rename roadtrip chill-drive

# Point an existing slug to a different Spotify playlist URL
flashdrive-sync -d "/media/$USER/MY_USB" --set-url roadtrip "https://open.spotify.com/playlist/NEW_PLAYLIST_ID"

# Remove registration (.sync.spotdl) while keeping downloaded audio files
flashdrive-sync -d "/media/$USER/MY_USB" --remove roadtrip
```

### Options and forwarding extra `spotdl` flags

```bash
# Require destination to live on a non-root mounted filesystem (useful for USB drives)
flashdrive-sync -d "/media/$USER/MY_USB" --require-mount

# Force a full 'spotdl sync' instead of the fast incremental diff check
flashdrive-sync -d "/media/$USER/MY_USB" --full-sync roadtrip

# Use a custom virtualenv or filename template
flashdrive-sync -d "/media/$USER/MY_USB" --venv ~/venvs/spotdl-env --template "{artists} - {title}.{output-ext}"

# Forward extra arguments directly to spotdl after '--'
flashdrive-sync -d "/media/$USER/MY_USB" roadtrip -- --threads 8 --bitrate 320k
```

---

## `spotdl` Configuration (`~/.config/spotdl/config.json`)

On its first run, `spotdl` automatically generates `~/.config/spotdl/config.json` and loads it (`"load_config": true`). Common settings you can customize there:

- `"format": "mp3"` — Output audio format.
- `"bitrate": "128k"` — Conversion bitrate (`"192k"`, `"320k"`, `"auto"`, etc.).
- `"threads": 4` — Number of parallel worker threads.
- `"overwrite": "skip"` — Skip files that already exist on disk.
- `"audio_providers": ["youtube-music"]` — Audio source provider.
- `"use_official_api": false` — Uses `SpotipyFree` without requiring API keys.

### Optional: Speed up metadata lookup with the official Spotify API

If you have credentials from the [Spotify Developer Dashboard](https://developer.spotify.com/dashboard), set `client_id`, `client_secret`, and `"use_official_api": true` in `~/.config/spotdl/config.json`. This avoids the slower per-track web scraping overhead of `SpotipyFree`.

---

## Troubleshooting

### Script appears stuck after `Found N songs in ... (Playlist)`

This is normal when `"use_official_api"` is `false`. Before creating `<slug>.sync.spotdl` or starting downloads, `spotdl` resolves full metadata (`track`, `artist`, and `album`) for every song in the playlist via `SpotipyFree` with no terminal output at `INFO` level. For larger playlists, this step can take a few minutes.

To verify it is still working or inspect progress:

```bash
ps -ef | grep spotdl
# or run with debug logging:
flashdrive-sync -d "/media/$USER/MY_USB" roadtrip -- --log-level DEBUG
```

### Common errors

- **`Error: --dest (-d) is required.`**
  Always pass `-d <path>` or `--dest <path>`.
- **`Error: Destination directory does not exist: ...`**
  Make sure your flash drive is plugged in and mounted, or create the target folder first.
- **`Error: '...' is not on a separately mounted filesystem (--require-mount).`**
  The target directory resolves to `/` instead of a mounted drive/partition.
- **`Error: ffmpeg not found...`**
  Install `ffmpeg` with your package manager (e.g. `sudo apt install ffmpeg`) or run `spotdl --download-ffmpeg`.

---

## Development & Tests

Run the offline test suite (uses a mocked `spotdl` binary in a temporary directory):

```bash
./tests/test_flashdrive_sync.sh
```

---

## License

[MIT](LICENSE)
