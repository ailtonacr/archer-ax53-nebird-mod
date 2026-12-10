#!/bin/bash
set -euo pipefail

usage() {
  cat >&2 <<'EOF'
Usage:
  scripts/stamp-switch-build.sh stamp <rootfs-dir> <build-number> <verified-metadata>
  scripts/stamp-switch-build.sh advance <expected-build-number>
EOF
  exit 2
}

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_FILE="$PROJECT_ROOT/BUILD"

read_build() {
  test -f "$BUILD_FILE" || { echo "Error: BUILD not found" >&2; exit 1; }
  local n
  n="$(tr -d '[:space:]' < "$BUILD_FILE")"
  case "$n" in ''|*[!0-9]*) echo "Error: BUILD must be a positive integer" >&2; exit 1;; esac
  [ "$n" -ge 1 ] || { echo "Error: BUILD must be >= 1" >&2; exit 1; }
  printf '%s\n' "$n"
}

case "${1:-}" in
  stamp)
    [ "$#" -eq 4 ] || usage
    rootfs="$2"
    build_no="$3"
    case "$build_no" in ''|*[!0-9]*) echo "Error: invalid build number" >&2; exit 1;; esac
    [ "$build_no" -ge 1 ] || exit 1
    [ "$(read_build)" = "$build_no" ] || { echo "Error: BUILD mismatch" >&2; exit 1; }
    [ -f "$4" ] && [ ! -L "$4" ] || { echo "Error: verified metadata file required" >&2; exit 1; }
    # The build-context verifier writes only these seven non-secret fields.
    # Parse as data, never as shell syntax; reject missing/duplicate fields.
    expected_branch=feat/managed-switch-router-on-a-stick
    if [ "$build_no" -ge 19 ]; then expected_branch=feat/build19-native-first; fi
    identity="$(LC_ALL=C awk -v branch="$expected_branch" -F= '
      {lines[NR]=$0}
      NF!=2 || seen[$1]++ {bad=1; next}
      $1=="git_commit" || $1=="git_tree" {
        if(length($2)!=40 || $2!~/^[0-9a-f]+$/)bad=1; next
      }
      $1=="git_branch" {if($2!=branch)bad=1; next}
      $1=="source_archive_sha256" || $1=="stock_sha256" || $1=="timeout_receipt_sha256" {
        if(length($2)!=64 || $2!~/^[0-9a-f]+$/)bad=1; next
      }
      $1=="toolchain_image_id" {
        if(length($2)!=71 || $2!~/^sha256:[0-9a-f]+$/)bad=1; next
      }
      {bad=1}
      END {if(bad || NR!=7)exit 1; for(i=1;i<=NR;i++)print lines[i]}
    ' "$4")" || { echo "Error: invalid verified metadata" >&2; exit 1; }

    timeout_receipt="$rootfs/usr/share/licenses/ax53-timeout/receipt.json"
    [ -f "$timeout_receipt" ] && [ ! -L "$timeout_receipt" ] || { echo "Error: staged timeout receipt missing" >&2; exit 1; }
    actual="$(sha256sum "$timeout_receipt")" || exit 1
    expected="$(printf '%s\n' "$identity" | sed -n 's/^timeout_receipt_sha256=//p')"
    [ "${actual%% *}" = "$expected" ] || { echo "Error: staged timeout receipt differs from frozen identity" >&2; exit 1; }

    soft_file="$rootfs/etc/partition_config/soft-version"
    test -f "$soft_file" || { echo "Error: missing $soft_file" >&2; exit 1; }

    current_soft="$(sed -n 's/^soft_ver://p' "$soft_file" | head -n1)"
    test -n "$current_soft" || { echo "Error: soft_ver missing" >&2; exit 1; }

    base_version="${current_soft%% *}"
    base_version="${base_version%%-switch*}"
    case "$base_version" in ''|*[!0-9A-Za-z._-]*) echo "Error: unexpected base version" >&2; exit 1;; esac

    display_version="${base_version}-switch mod Build ${build_no}"
    tmp="${soft_file}.tmp.$$"
    awk -v version="$display_version" '
      BEGIN { replaced=0 }
      /^soft_ver:/ { print "soft_ver:" version; replaced=1; next }
      { print }
      END { if (!replaced) exit 42 }
    ' "$soft_file" > "$tmp" || { rm -f "$tmp"; exit 1; }
    mv "$tmp" "$soft_file"

    built_at="$(date -u +%Y-%m-%dT%H:%M:%SZ)"

    meta="$rootfs/etc/managed-switch-build"
    cat > "$meta" <<EOF
build=$build_no
base_version=$base_version
display_version=$display_version
$identity
built_at_utc=$built_at
EOF
    chmod 0644 "$meta"

    echo "Stamped firmware identity: $display_version"
    ;;

  advance)
    [ "$#" -eq 2 ] || usage
    expected="$2"
    current="$(read_build)"
    [ "$current" = "$expected" ] || {
      echo "Error: BUILD changed during build (expected $expected, found $current)" >&2
      exit 1
    }
    next=$((current + 1))
    tmp="${BUILD_FILE}.tmp.$$"
    printf '%s\n' "$next" > "$tmp"
    mv "$tmp" "$BUILD_FILE"
    echo "Next firmware build number: $next"
    ;;

  *) usage ;;
esac
