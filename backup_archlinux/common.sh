#!/bin/bash
# Helpers shared by the backup, publication, restore and sync scripts.
# Shell options, traps, and workflow execution belong to the entry scripts.

# Color just the label, using the actual output descriptor after redirection.
status() {
  local label=$1 color
  shift
  if [[ -t 1 && -z "${NO_COLOR:-}" && ${TERM:-dumb} != dumb ]]; then
    case "$label" in
    OK) color=32 ;;
    WARN) color=33 ;;
    ERROR) color='1;31' ;;
    SKIP) color=2 ;;
    PREVIEW) color=34 ;;
    *) color=36 ;;
    esac
    printf '\033[%sm[%s]\033[0m %s\n' "$color" "$label" "$*"
  else
    printf '[%s] %s\n' "$label" "$*"
  fi
}

die() {
  status ERROR "$@" >&2
  exit 1
}

warn() {
  status WARN "$@" >&2
}

require_commands() {
  local cmd
  for cmd in "$@"; do
    command -v "$cmd" >/dev/null 2>&1 ||
      die "Required command not found: $cmd"
  done
}

as_target() {
  runuser -u "$TARGET_USER" -- \
    env \
    -u HTTP_PROXY -u HTTPS_PROXY -u ALL_PROXY \
    HOME="$TARGET_HOME" \
    USER="$TARGET_USER" \
    LOGNAME="$TARGET_USER" \
    http_proxy="$PROXY_URL" \
    https_proxy="$PROXY_URL" \
    all_proxy="$SOCKS_URL" \
    "$@"
}

# Hide only Stow's routine preview notice. pipefail preserves conflict failures.
check_stow() {
  status INFO "Checking Stow conflicts..." >&2
  "$@" --simulate --restow "${STOW_PACKAGES[@]}" 2>&1 |
    sed '/^WARNING: in simulation mode so not modifying filesystem\.$/d' >&2
}

# Print an empty string when WSL interop is unavailable.
resolve_windows_home() {
  local profile windows_home

  if ! command -v cmd.exe >/dev/null 2>&1 ||
    ! command -v wslpath >/dev/null 2>&1; then
    return 0
  fi

  if ! profile=$(cmd.exe /c "echo %USERPROFILE%" 2>/dev/null); then
    return 0
  fi

  profile=${profile//$'\r'/}
  [[ -n "$profile" ]] || return 0

  if windows_home=$(wslpath "$profile"); then
    printf '%s\n' "$windows_home"
  fi

  return 0
}

publish_snapshot() (
  set -Eeuo pipefail
  umask 077

  local snapshot
  local work_dir

  require_commands realpath tar sha256sum mktemp gzip

  snapshot=$(realpath -- "$1")

  [[ -f "$snapshot/COMPLETE" ]] ||
    die "Snapshot is incomplete"

  [[ -s "$snapshot/SHA256SUMS" ]] ||
    die "Snapshot checksum manifest is missing"

  (
    cd -- "$snapshot"
    sha256sum --check --strict SHA256SUMS
  )

  mkdir -p -- "$PUBLISHED_DIR"

  work_dir=$(mktemp -d "$PUBLISHED_DIR/.publish.XXXXXXXX")
  trap 'rm -rf -- "$work_dir"' EXIT

  status INFO "Preparing publication without outer encryption..."

  tar -czf "$work_dir/latest.tar.gz" \
    -C "$snapshot" .

  # Read the complete archive to detect compression errors.
  gzip -t "$work_dir/latest.tar.gz"

  (
    cd -- "$work_dir"
    sha256sum latest.tar.gz >SHA256SUMS
    sha256sum --check --strict SHA256SUMS
  )

  mv -f -- \
    "$work_dir/latest.tar.gz" \
    "$PUBLISHED_DIR/latest.tar.gz"

  mv -f -- \
    "$work_dir/SHA256SUMS" \
    "$PUBLISHED_DIR/SHA256SUMS"

  status OK "Publication prepared locally: $PUBLISHED_DIR/latest.tar.gz"
  status INFO "Git commit and push are still required to publish remotely."
)

configure_pacman_downloads() (
  set -Eeuo pipefail

  [[ "$EUID" -eq 0 ]] ||
    die "Configuring pacman requires root"

  require_commands awk cp install mktemp pacman-conf

  [[ "$PACMAN_PARALLEL_DOWNLOADS" =~ ^[1-9][0-9]*$ ]] ||
    die "Invalid PACMAN_PARALLEL_DOWNLOADS"

  case "$PACMAN_DISABLE_DOWNLOAD_TIMEOUT" in
  0 | 1) ;;
  *) die "PACMAN_DISABLE_DOWNLOAD_TIMEOUT must be 0 or 1" ;;
  esac

  [[ "$PACMAN_MIRROR_URL" == https://* &&
    "$PACMAN_MIRROR_URL" != *[[:space:]]* ]] ||
    die "PACMAN_MIRROR_URL must be an HTTPS URL without whitespace"

  [[ -f /etc/pacman.conf ]] ||
    die "/etc/pacman.conf not found"

  # Preserve the original configuration once, including across reruns.
  if [[ ! -e /etc/pacman.conf.backlinux-before ]]; then
    cp -a -- \
      /etc/pacman.conf \
      /etc/pacman.conf.backlinux-before
  fi

  if [[ -f /etc/pacman.d/mirrorlist &&
    ! -e /etc/pacman.d/mirrorlist.backlinux-before ]]; then
    cp -a -- \
      /etc/pacman.d/mirrorlist \
      /etc/pacman.d/mirrorlist.backlinux-before
  fi

  local work_dir
  work_dir=$(mktemp -d /etc/.backlinux-pacman.XXXXXXXX)
  trap 'rm -rf -- "$work_dir"' EXIT

  # Change only download options within [options].
  awk \
    -v parallel="$PACMAN_PARALLEL_DOWNLOADS" \
    -v disable_timeout="$PACMAN_DISABLE_DOWNLOAD_TIMEOUT" '
    /^[[:space:]]*\[[^]]+\][[:space:]]*$/ {
      in_options = ($0 ~ /^[[:space:]]*\[options\][[:space:]]*$/)

      print

      if (in_options) {
        found_options++
        print "ParallelDownloads = " parallel

        if (disable_timeout == 1) {
          print "DisableDownloadTimeout"
        }
      }

      next
    }

    in_options &&
    /^[[:space:]]*ParallelDownloads[[:space:]]*=/ {
      next
    }

    in_options &&
    /^[[:space:]]*DisableDownloadTimeout([[:space:]]*(#.*)?)?$/ {
      next
    }

    { print }

    END {
      if (found_options != 1) {
        exit 1
      }
    }
  ' /etc/pacman.conf >"$work_dir/pacman.conf"

  printf 'Server = %s\n' "$PACMAN_MIRROR_URL" \
    >"$work_dir/mirrorlist"

  # Check that pacman can parse the proposed configuration.
  pacman-conf \
    --config "$work_dir/pacman.conf" \
    ParallelDownloads >/dev/null

  install -o root -g root -m 0644 \
    "$work_dir/mirrorlist" \
    /etc/pacman.d/mirrorlist

  install -o root -g root -m 0644 \
    "$work_dir/pacman.conf" \
    /etc/pacman.conf

  printf 'Pacman mirror: %s\n' "$PACMAN_MIRROR_URL"
  printf 'Parallel downloads: %s\n' "$PACMAN_PARALLEL_DOWNLOADS"
  printf 'Download timeout disabled: %s\n' \
    "$PACMAN_DISABLE_DOWNLOAD_TIMEOUT"
)
