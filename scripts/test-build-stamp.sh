#!/bin/bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/scripts" "$tmp/rootfs/etc/partition_config"
cp "$root/scripts/stamp-switch-build.sh" "$tmp/scripts/"
printf '6\n' > "$tmp/BUILD"
soft="$tmp/rootfs/etc/partition_config/soft-version"
printf 'soft_ver:1.7.1 stock\n' > "$soft"
meta="$tmp/identity"
mkdir -p "$tmp/rootfs/usr/share/licenses/ax53-timeout"
receipt="$tmp/rootfs/usr/share/licenses/ax53-timeout/receipt.json"
printf "fixture receipt\n" > "$receipt"
receipt_hash=$(sha256sum "$receipt"); receipt_hash=${receipt_hash%% *}
{
  printf 'git_commit=%040d\n' 1
  printf 'git_branch=feat/managed-switch-router-on-a-stick\n'
  printf 'git_tree=%040d\n' 2
  printf 'source_archive_sha256=%064d\n' 3
  printf 'stock_sha256=%064d\n' 4
  printf 'toolchain_image_id=sha256:%064d\n' 5
  printf 'timeout_receipt_sha256=%s\n' "$receipt_hash"
} > "$meta"
run() { bash "$tmp/scripts/stamp-switch-build.sh" stamp "$tmp/rootfs" "$@"; }
cp "$soft" "$tmp/original"
if run 6; then exit 1; fi
if run 7 "$meta"; then exit 1; fi
sed 's/git_commit=/unexpected=/' "$meta" > "$tmp/bad"
if run 6 "$tmp/bad"; then exit 1; fi
cp "$meta" "$tmp/bad"; head -n 1 "$meta" >> "$tmp/bad"
if run 6 "$tmp/bad"; then exit 1; fi
sed 's/git_commit=.*/git_commit=unknown/' "$meta" > "$tmp/bad"
if run 6 "$tmp/bad"; then exit 1; fi
ln -s "$meta" "$tmp/link"
if run 6 "$tmp/link"; then exit 1; fi
printf "changed\n" > "$receipt"
if run 6 "$meta"; then exit 1; fi
printf "fixture receipt\n" > "$receipt"
cmp "$tmp/original" "$soft"
[ ! -e "$tmp/rootfs/etc/managed-switch-build" ]
run 6 "$meta"
grep -Fxq 'soft_ver:1.7.1-switch mod Build 6' "$soft"
while IFS= read -r line; do grep -Fxq "$line" "$tmp/rootfs/etc/managed-switch-build"; done < "$meta"
grep -Fxq 'build=6' "$tmp/rootfs/etc/managed-switch-build"
! grep -q unknown "$tmp/rootfs/etc/managed-switch-build"
echo 'OK: stamp requires verified identity, rejects malformed input before mutation, preserves all seven fields without .git'
