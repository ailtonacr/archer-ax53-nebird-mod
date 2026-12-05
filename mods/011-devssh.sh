#!/bin/bash -e
#
# Enable the validated development SSH service (dropbear :2222), independent
# of the vendor dropbear service. It binds only to the current LAN address.
#
# Public-key login is proven on real hardware. Password login is disabled using the previously proven stock flags.
# Host identity is generated on-device under /tp_data/devssh; no private key is packaged.
#
# A single operator-supplied ECDSA P-256 public key is required at build time.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$PROJECT_ROOT"

if [ -z "${ROOTFS_DIR:-}" ]; then
  if [ -d "rootfs" ]; then ROOTFS_DIR="$PROJECT_ROOT/rootfs"
  elif [ -d "squashfs-root" ]; then ROOTFS_DIR="$PROJECT_ROOT/squashfs-root"
  else echo "Error: no rootfs dir" >&2; exit 1; fi
else
  case "$ROOTFS_DIR" in
    /*) ;;
    *) ROOTFS_DIR="$PROJECT_ROOT/$ROOTFS_DIR" ;;
  esac
fi
[ -d "$ROOTFS_DIR" ] || { echo "Error: rootfs does not exist: $ROOTFS_DIR" >&2; exit 1; }

FILES="$SCRIPT_DIR/011-devssh-files"
R="$ROOTFS_DIR"

echo "### Dev SSH (dropbear :2222, LAN only) ###"
echo "    rootfs: $R"

echo "[1/3] installing init + explicitly supplied public key ..."
key_file="${DEVSSH_AUTHORIZED_KEY_FILE:-}"
[ -n "$key_file" ] && [ -f "$key_file" ] && [ ! -L "$key_file" ] || {
  echo "Error: DEVSSH_AUTHORIZED_KEY_FILE must point to the operator's ECDSA P-256 public key" >&2; exit 1;
}
# Only a single OpenSSH public-key record, no options or private material.
awk 'NR==1 && $1=="ecdsa-sha2-nistp256" && $2~/^[A-Za-z0-9+\/=]+$/ {ok=1} END{exit !(NR==1&&ok)}' "$key_file" || {
  echo "Error: expected exactly one ECDSA P-256 public key" >&2; exit 1;
}
command -v ssh-keygen >/dev/null || { echo "Error: ssh-keygen required for public key validation" >&2; exit 1; }
ssh-keygen -l -f "$key_file" >/dev/null || { echo "Error: invalid public key encoding" >&2; exit 1; }
(cd "$FILES" && cp -a --parents etc/init.d/devssh "$R/")
mkdir -p "$R/etc/dropbear"
install -m 0600 "$key_file" "$R/etc/dropbear/authorized_keys"
chmod 0755 "$R/etc/init.d/devssh"
chmod 0600 "$R/etc/dropbear/authorized_keys"

echo "[2/3] enabling S55devssh ..."
mkdir -p "$R/etc/rc.d"
ln -sfn "../init.d/devssh" "$R/etc/rc.d/S55devssh"

echo "[3/3] verifying ..."
for f in etc/init.d/devssh etc/dropbear/authorized_keys etc/rc.d/S55devssh; do
  [ -e "$R/$f" ] || { echo "Missing $f" >&2; exit 1; }
done

grep -Eq '^[[:space:]]*-L[[:space:]\\]*$' "$R/etc/init.d/devssh" || {
  echo "Error: devssh must allow SSH sessions (-L)" >&2
  exit 1
}
if grep -Eq '^[[:space:]]*-C[[:space:]\\]*$' "$R/etc/init.d/devssh"; then
  echo "Error: -C would replace the vendor account path" >&2
  exit 1
fi

grep -Eq '^[[:space:]]*-s[[:space:]\\]*$' "$R/etc/init.d/devssh" || exit 1
grep -Eq '^[[:space:]]*-g[[:space:]\\]*$' "$R/etc/init.d/devssh" || exit 1
cmp -s "$key_file" "$R/etc/dropbear/authorized_keys" || exit 1
echo "### Dev SSH enabled (key-only) ###"
