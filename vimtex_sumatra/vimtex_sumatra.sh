#!/usr/bin/env bash

set -euo pipefail

# ------------------------------------------------------------
# 修改成你实际的 SumatraPDF.exe
# ------------------------------------------------------------

SUMATRA_WIN='C:\Program Files\SumatraPDF\SumatraPDF.exe'

SUMATRA="$(wslpath -u "$SUMATRA_WIN")"

if [[ ! -f "$SUMATRA" || ! -x "$SUMATRA" ]]; then
    label='[ERROR]'
    if [[ -t 2 && -z "${NO_COLOR:-}" && ${TERM:-dumb} != dumb ]]; then
        label=$'\033[1;31m[ERROR]\033[0m'
    fi
    printf '%s SumatraPDF not found or not executable: %s\n' "$label" "$SUMATRA" >&2
    exit 1
fi

# ------------------------------------------------------------
# VimTeX 传进来的 Linux 路径转换成 Windows 路径
# ------------------------------------------------------------

args=()

for arg in "$@"; do
    if [[ "$arg" == /* || "$arg" == ./* || "$arg" == ../* || -e "$arg" ]]; then
        args+=("$(wslpath -w "$arg")")
    else
        args+=("$arg")
    fi
done

"$SUMATRA" "${args[@]}" >/dev/null 2>&1 &
