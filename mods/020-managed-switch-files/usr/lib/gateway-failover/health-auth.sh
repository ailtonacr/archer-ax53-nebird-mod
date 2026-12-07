# HMAC-SHA256 over a fixed 32-byte random key, using standard hash applets.
# Do not log key material or pass it as process arguments.
gf_hex_valid() {
    [ "${#1}" -eq "$2" ] || return 1
    case "$1" in *[!0-9a-f]*|'') return 1;; esac
}
gf_hex_eq() {
    gf_hex_valid "${1:-}" 64 && gf_hex_valid "${2:-}" 64 || return 1
    LC_ALL=C awk -v a="$1" -v b="$2" 'BEGIN{
        diff=0
        for(i=1;i<=64;i++) if(substr(a,i,1)!=substr(b,i,1)) diff++
        exit (diff!=0)
    }'
}
gf_health_key_read() (
    # Return the validated hex snapshot only to the caller's private shell.
    # Suppress shell tracing even when a caller enables it for diagnostics.
    set +x
    local owner attrs size
    [ -f "$1" ] && [ ! -L "$1" ] || return 1
    owner=$(id -u) || return 1
    case "$owner" in ''|*[!0-9]*) return 1;; esac
    attrs=$(LC_ALL=C ls -nd "$1" 2>/dev/null) || return 1
    printf '%s\n' "$attrs" | LC_ALL=C awk -v owner="$owner" 'NR==1{ok=($1=="-rw-------"&&$3==owner)} END{exit !(NR==1&&ok)}' || return 1
    size=$(wc -c < "$1") || return 1
    [ "$size" -eq 64 ] || [ "$size" -eq 65 ] || return 1
    LC_ALL=C awk 'NR==1 && length($0)==64 && $0~/^[0-9a-f]+$/ {key=$0;ok=1}
        END{if(NR!=1||!ok)exit 1; print key}' "$1"
)
gf_health_key_ok() { gf_health_key_read "$1" >/dev/null; }
# BusyBox 1.19.4 awk truncates printf %c at NUL. Generate only ASCII
# octal escapes, then emit binary with the shell printf format. Never
# store the binary in a shell variable or use the incompatible %b path.
gf_emit_octal() {
    [ "${#1}" -eq "$2" ] || return 1
    case "$1" in *[!\\0-7]*) return 1;; esac
    printf "$1"
}
gf_hex_bytes() (
    local escaped
    escaped=$(LC_ALL=C awk 'function nib(c){return index("0123456789abcdef",c)-1}
        NR==1 && length($0)==64 && $0~/^[0-9a-f]+$/ {hex=$0;ok=1}
        END{if(NR!=1||!ok)exit 1;for(i=1;i<=64;i+=2)printf "\\%03o",16*nib(substr(hex,i,1))+nib(substr(hex,i+1,1))}') || return 1
    gf_emit_octal "$escaped" 128
)
gf_hmac_pad() (
    local escaped
    escaped=$(LC_ALL=C awk -v pad="$1" '
        function nib(c){return index("0123456789abcdef",c)-1}
        function bxor(a,b,r,m){r=0;m=1;while(a||b){if(a%2!=b%2)r+=m;a=int(a/2);b=int(b/2);m*=2};return r}
        NR==1 && length($0)==64 && $0~/^[0-9a-f]+$/ {hex=$0;ok=1}
        END{if(NR!=1||!ok)exit 1;for(i=1;i<=64;i++){v=0;if(i<=32)v=16*nib(substr(hex,i*2-1,1))+nib(substr(hex,i*2,1));printf "\\%03o",bxor(v,pad)}}') || return 1
    gf_emit_octal "$escaped" 256
)
gf_hmac() (
    # The stock BusyBox ash supports pipefail. Without it, a broken pad
    # producer could be mistaken for a valid digest of incomplete bytes.
    set +x
    set -o pipefail || return 1
    local key inner outer
    key=$(gf_health_key_read "$1") || return 1
    gf_hex_valid "$key" 64 || return 1
    inner=$({ printf '%s\n' "$key" | gf_hmac_pad 54 && printf '%s' "$2"; } | sha256sum) || return 1
    inner=${inner%% *}; gf_hex_valid "$inner" 64 || return 1
    outer=$({ printf '%s\n' "$key" | gf_hmac_pad 92 && printf '%s\n' "$inner" | gf_hex_bytes; } | sha256sum) || return 1
    outer=${outer%% *}; gf_hex_valid "$outer" 64 || return 1
    printf '%s\n' "$outer"
)
gf_health_nonce() {
    local nonce
    # Stock AX53 BusyBox has hexdump, not od. Require exactly 16 bytes.
    if command -v hexdump >/dev/null 2>&1; then
        nonce=$(hexdump -v -n 16 -e '16/1 "%02x"' /dev/urandom) || return 1
    elif command -v od >/dev/null 2>&1; then
        nonce=$(od -An -N16 -tx1 /dev/urandom) || return 1
        nonce=$(printf '%s' "$nonce" | tr -d ' \n') || return 1
    else
        return 1
    fi
    gf_hex_valid "$nonce" 32 || return 1
    printf '%s\n' "$nonce"
}
gf_health_reply() (
    local line="$1" nonce="$2" key="$3" context="$4" expected
    gf_hex_valid "$context" 64 || return 1
    set -f
    set -- $line
    [ "$#" -eq 4 ] && [ "$1" = GF2 ] && [ "$2" = "$nonce" ] || return 1
    case "$3" in ready|healthy|upstream-down|not-ready) ;; *) return 1;; esac
    [ "$line" = "GF2 $2 $3 $4" ] || return 1
    gf_hex_valid "$4" 64 || return 1
    expected=$(gf_hmac "$key" "GF2 response $2 $3 $context") || return 1
    gf_hex_eq "$4" "$expected" || return 1
    printf '%s\n' "$3"
)
gf_health_fetch() (
    local nonce mac body size canonical context="$3"
    tmp=""
    gf_hex_valid "$context" 64 || return 1
    nonce=$(gf_health_nonce) || return 1
    mac=$(gf_hmac "$1" "GF2 request $nonce $context") || return 1
    umask 077
    tmp=$(mktemp -d) || return 1
    trap 'if [ -n "${tmp:-}" ]; then rm -f "$tmp/response"; rmdir "$tmp"; fi' EXIT
    trap 'exit 1' HUP INT TERM
    # Stock wget 1.19.4 has no -T. The qualified external timeout is
    # mandatory. Foreground keeps wget in the outer adapter's process
    # group, so an outer hard deadline also terminates this inner fetch.
    # wget is a synchronous single-process applet, not a daemon launcher.
    (ulimit -f 1 && timeout --foreground -k 1 7 wget -Y off -q -O "$tmp/response" "http://$2:18765/cgi-bin/health?nonce=$nonce&mac=$mac") || return 1
    [ -f "$tmp/response" ] || return 1
    size=$(wc -c < "$tmp/response") || return 1
    [ "$size" -gt 0 ] && [ "$size" -le 160 ] || return 1
    body=$(cat "$tmp/response") || return 1
    canonical=$(printf '%s\n' "$body" | wc -c) || return 1
    [ "$size" -eq "$canonical" ] || return 1
    gf_health_reply "$body" "$nonce" "$1" "$context"
)

gf_hmac_selftest() (
    umask 077
    file=$(mktemp) || exit 1
    trap 'rm -f "$file"' EXIT
    trap 'exit 1' HUP INT TERM
    printf '%s\n' '000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f' > "$file"
    [ "$(gf_hmac "$file" 'GF1 selftest')" = 'a14355ea35517f700449d671620036445c207ef92e83a7ab9514f388287b935c' ] || return 1
    # Force NUL bytes in both HMAC pads, unlike the original fixture.
    printf '%s\n' '3636363636363636363636363636363636363636363636363636363636363636' > "$file"
    [ "$(gf_hmac "$file" 'GF2 diagnostic key check')" = '1cac4520bbb12afab47718d59bb06e3eb29b555d5be77a78eb3182bff2c65aa9' ] || return 1
    printf '%s\n' '5c5c5c5c5c5c5c5c5c5c5c5c5c5c5c5c5c5c5c5c5c5c5c5c5c5c5c5c5c5c5c5c' > "$file"
    [ "$(gf_hmac "$file" 'GF2 diagnostic key check')" = 'ced4bb8bb98296c11e2ff5bafd3a718fa1d944fc5e15056af511566563e26322' ]
)
