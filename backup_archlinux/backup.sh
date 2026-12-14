#!/bin/bash

# Exit immediately if a command exits with a non-zero status
set -Eeuo pipefail
umask 077

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source "$SCRIPT_DIR/common.sh"
source "$SCRIPT_DIR/config.sh"

trap 'status ERROR "Failed at line $LINENO" >&2' ERR

AUTO_PUBLISH=1

case "${1:-}" in
"")
  ;;
--publish)
  ;;
--local-only)
  AUTO_PUBLISH=0
  ;;
-h | --help)
  cat <<'EOF'
Usage:
  backup.sh
  backup.sh --publish
  backup.sh --local-only

By default, create a local snapshot and prepare its publication.
--local-only skips publication. Both modes copy Windows configs into dot_files.
Git commit and push are not performed automatically.
EOF
  exit 0
  ;;
*)
  die "Unknown option: $1"
  ;;
esac

[[ $# -le 1 ]] ||
  die "Too many arguments"

BACKUP_ROOT="$BACKUP_STORAGE_ROOT"

require_commands pacman tar gpg getent cut mktemp flock sha256sum git rsync
[[ -e "$DOTFILES_DIR/.git" ]] || die "Not a Git repository: $DOTFILES_DIR"

mkdir -p -- "$BACKUP_ROOT"

# Prevent concurrent backups from publishing mixed results.
exec 9>"$LOCK_FILE"
flock -n 9 || die "Another backup is running"

# Generate all files here first. Existing backup files remain untouched.
WORK_DIR=$(mktemp -d "$BACKUP_ROOT/.pending.XXXXXXXX")
trap 'rm -rf -- "$WORK_DIR"' EXIT

PKG_LIST_DIR="$WORK_DIR/pkg-lists"
DATA_DIR="$WORK_DIR/data"

mkdir -p -- "$PKG_LIST_DIR" "$DATA_DIR"

echo "=== Arch Linux WSL Backup Pipeline ==="

status 1/8 "List explicitly installed official packages..."
pacman -Qqen >"$PKG_LIST_DIR/pkglist-pacman.txt"

status 2/8 "List explicitly installed foreign packages..."

# Query all explicit packages first, so an empty foreign set is valid
# without suppressing failures from the package database query.
pacman -Qqe >"$WORK_DIR/explicit-packages.txt"

: >"$PKG_LIST_DIR/pkglist-aur.txt"

while IFS= read -r pkg; do
  [[ -n "$pkg" ]] || continue

  if pacman -Qn -- "$pkg" >/dev/null 2>&1; then
    continue
  fi

  pacman -Q -- "$pkg" >/dev/null ||
    die "Package disappeared during backup: $pkg"

  printf '%s\n' "$pkg" >>"$PKG_LIST_DIR/pkglist-aur.txt"
done <"$WORK_DIR/explicit-packages.txt"
rm -- "$WORK_DIR/explicit-packages.txt"

status 3/8 "Archive sensitive credentials (.ssh, .gnupg)..."
SENSITIVE_DIRS=()
[ -d "$HOME/.ssh" ] && SENSITIVE_DIRS+=(".ssh")
[ -d "$HOME/.gnupg" ] && SENSITIVE_DIRS+=(".gnupg")

if ((${#SENSITIVE_DIRS[@]} > 0)); then
  tar \
    --exclude='.ssh/config' \
    --exclude='.gnupg/S.gpg-agent*' \
    --exclude='.gnupg/S.dirmngr' \
    -czf - -C "$HOME" -- "${SENSITIVE_DIRS[@]}" |
    gpg \
      --pinentry-mode loopback \
      --symmetric \
      --cipher-algo AES256 \
      --output "$DATA_DIR/secure_data.tar.gz.gpg"

  status OK "Credentials encrypted."
else
  status SKIP "No credentials found to archive."
fi

status 4/8 "Archive Codex configuration..."

CODEX_ITEMS=()

for item in "${CODEX_CONFIG_ITEMS[@]}"; do
  if [[ -e "$CODEX_CONFIG_DIR/$item" ]]; then
    CODEX_ITEMS+=("$item")
  fi
done

if ((${#CODEX_ITEMS[@]} > 0)); then
  tar \
    --exclude='skills/.system' \
    --exclude='*/__pycache__' \
    --exclude='*.pyc' \
    -czf - \
    -C "$CODEX_CONFIG_DIR" -- "${CODEX_ITEMS[@]}" |
    gpg \
      --pinentry-mode loopback \
      --symmetric \
      --cipher-algo AES256 \
      --output "$DATA_DIR/codex_config.tar.gz.gpg"

  status OK "Codex configuration encrypted and archived."
else
  status SKIP "No Codex configuration found."
fi

status 5/8 "Archive system configuration files..."

ARCHIVE_SYSTEM_CONFIGS=("${SYSTEM_CONFIGS[@]}")

for file in "${SYSTEM_CONFIGS[@]}"; do
  [[ -r "/$file" ]] ||
    die "Cannot read system configuration: /$file"
done

for file in "${OPTIONAL_SYSTEM_CONFIGS[@]}"; do
  if [[ -e "/$file" ]]; then
    [[ -r "/$file" ]] ||
      die "Cannot read optional system configuration: /$file"

    ARCHIVE_SYSTEM_CONFIGS+=("$file")
  else
    status SKIP "Optional configuration not found: /$file"
  fi
done

tar -czf "$DATA_DIR/sys_config.tar.gz" \
  -C / -- "${ARCHIVE_SYSTEM_CONFIGS[@]}"

tar -tzf "$DATA_DIR/sys_config.tar.gz" >/dev/null

status OK "System configuration archived."

status 6/8 "Record default shell..."
DEFAULT_SHELL=$(getent passwd "$(id -un)" | cut -d: -f7)

[[ "$DEFAULT_SHELL" == /* && -x "$DEFAULT_SHELL" ]] ||
  die "Invalid default shell: $DEFAULT_SHELL"

printf '%s\n' "$DEFAULT_SHELL" >"$DATA_DIR/default_shell.txt"

status OK "Default shell: $DEFAULT_SHELL"

status 7/8 "Copy Windows WezTerm and Nushell configs into dot_files and the snapshot..."

WIN_HOME=$(resolve_windows_home)

printf 'skipped\n' >"$DATA_DIR/wezterm-status.txt"

if [[ -n "$WIN_HOME" ]]; then
  WEZTERM_WIN_DIR="$WIN_HOME/.config/wezterm"

  if [[ -d "$WEZTERM_WIN_DIR" &&
    -f "$WEZTERM_WIN_DIR/wezterm.lua" ]]; then
    mkdir -p -- "$WEZTERM_DOTFILES_DIR"

    # Windows is authoritative; mirror its contents into dotfiles.
    # Ignore Windows permissions and timestamps; compare file contents.
    rsync -rc \
      --delete \
      --itemize-changes \
      --exclude='.git' \
      -- "$WEZTERM_WIN_DIR/" "$WEZTERM_DOTFILES_DIR/"

    # Archive the synchronized WSL copy.
    tar -czf "$DATA_DIR/wezterm.tar.gz" \
      -C "$WEZTERM_DOTFILES_DIR" .

    tar -tzf "$DATA_DIR/wezterm.tar.gz" >/dev/null

    printf 'included\n' >"$DATA_DIR/wezterm-status.txt"
    status OK "Windows WezTerm synchronized and archived."
  else
    warn "Windows WezTerm configuration missing or incomplete: $WEZTERM_WIN_DIR"
  fi
else
  warn "Windows profile unavailable; skipping WezTerm"
fi

printf 'skipped\n' >"$DATA_DIR/windows-nushell-status.txt"

if [[ -n "$WIN_HOME" ]]; then
  NUSHELL_WIN_DIR="$WIN_HOME/AppData/Roaming/nushell"
  NUSHELL_DOTFILES_DIR="$DOTFILES_DIR/windows_configs/nushell"

  if [[ -f "$NUSHELL_WIN_DIR/config.nu" ]]; then
    mkdir -p -- "$NUSHELL_DOTFILES_DIR"

    # Windows is authoritative for these configuration files.
    # Exclude history, plugin registries, and runtime data.
    rsync -rc \
      --delete \
      --itemize-changes \
      --include='/config.nu' \
      --include='/env.nu' \
      --include='/theme.nu' \
      --exclude='*' \
      -- "$NUSHELL_WIN_DIR/" "$NUSHELL_DOTFILES_DIR/"

    # Archive only the explicitly managed configuration files.
    NUSHELL_FILES=()

    for name in config.nu env.nu theme.nu; do
      if [[ -f "$NUSHELL_DOTFILES_DIR/$name" ]]; then
        NUSHELL_FILES+=("$name")
      fi
    done

    tar -czf "$DATA_DIR/windows-nushell.tar.gz" \
      -C "$NUSHELL_DOTFILES_DIR" -- "${NUSHELL_FILES[@]}"

    tar -tzf "$DATA_DIR/windows-nushell.tar.gz" >/dev/null

    printf 'included\n' >"$DATA_DIR/windows-nushell-status.txt"
    status OK "Windows Nushell synchronized and archived."
  else
    warn "Windows Nushell configuration not found: $NUSHELL_WIN_DIR"
  fi
else
  warn "Windows profile unavailable; Nushell backup skipped"
fi

status 8/8 "Check local Git status (no fetch)..."
for dir in "${CHECK_DIRS[@]}"; do
  [[ -e "$dir/.git" ]] || continue

  changes=$(git -C "$dir" status --short)
  if [[ -n "$changes" ]]; then
    warn "Uncommitted changes in $dir. Commit and push changes needed for recovery."
    printf '%s\n' "$changes"
  fi

  if upstream=$(git -C "$dir" rev-parse --abbrev-ref '@{upstream}' 2>/dev/null); then
    ahead=$(git -C "$dir" rev-list --count "$upstream..HEAD")
    if ((ahead > 0)); then
      warn "$dir is $ahead commit(s) ahead of $upstream. Push before restoring elsewhere."
    fi
  else
    warn "No upstream for $dir. Check that the current commit is available remotely."
  fi
done

git -C "$DOTFILES_DIR" rev-parse HEAD \
  >"$DATA_DIR/dotfiles-commit.txt"

status INFO "Finalizing local snapshot..."

# Publish a complete generation as a separate directory.
SNAPSHOT_ID="$(date -u +%Y%m%dT%H%M%SZ)-${WORK_DIR##*.pending.}"
SNAPSHOT_DIR="$BACKUP_ROOT/snapshots/$SNAPSHOT_ID"

mkdir -p -- "$BACKUP_ROOT/snapshots"

(
  cd -- "$WORK_DIR"
  sha256sum \
    pkg-lists/pkglist-pacman.txt \
    pkg-lists/pkglist-aur.txt \
    data/default_shell.txt \
    data/sys_config.tar.gz \
    >SHA256SUMS

  sha256sum data/wezterm-status.txt >>SHA256SUMS

  sha256sum data/windows-nushell-status.txt >>SHA256SUMS
  if [[ -f data/windows-nushell.tar.gz ]]; then
    sha256sum data/windows-nushell.tar.gz >>SHA256SUMS
  fi

  sha256sum data/dotfiles-commit.txt >>SHA256SUMS

  if [[ -f data/secure_data.tar.gz.gpg ]]; then
    sha256sum data/secure_data.tar.gz.gpg >>SHA256SUMS
  fi

  if [[ -f data/wezterm.tar.gz ]]; then
    sha256sum data/wezterm.tar.gz >>SHA256SUMS
  fi

  if [[ -f data/codex_config.tar.gz.gpg ]]; then
    sha256sum data/codex_config.tar.gz.gpg >>SHA256SUMS
  fi

  sha256sum --check SHA256SUMS
)

touch "$WORK_DIR/COMPLETE"
mv -T -- "$WORK_DIR" "$SNAPSHOT_DIR"
trap - EXIT

status OK "Local snapshot saved."
printf 'Snapshot: %s\n' "$SNAPSHOT_DIR"

if ((AUTO_PUBLISH)); then
  # Use a separate Bash process so errexit remains effective
  # inside the publication function, even though its result is checked here.
  # The parent keeps the operation lock throughout publication.
  if ! bash -Eeuo pipefail -c '
    SCRIPT_DIR=$1
    source "$SCRIPT_DIR/common.sh"
    source "$SCRIPT_DIR/config.sh"

    publish_snapshot "$2"
  ' backlinux-publish "$SCRIPT_DIR" "$SNAPSHOT_DIR"; then
    status ERROR "Local backup succeeded, but publication failed" >&2
    printf 'Snapshot retained: %s\n' "$SNAPSHOT_DIR" >&2
    printf 'Retry with: bash %q %q\n' \
      "$SCRIPT_DIR/publish.sh" "$SNAPSHOT_DIR" >&2
    exit 2
  fi
else
  status SKIP "Publication skipped (--local-only)."
fi
