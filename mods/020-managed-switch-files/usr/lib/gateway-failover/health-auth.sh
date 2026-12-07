# HMAC-SHA256 authentication and GF3/GF2 peer protocol.
# Authentication verifies identity, credentials, message integrity, and replay
# protection ONLY. It never depends on network profile hashes, WAN IP/prefix,
# upstream gateway, DNS, DHCP pools, firmware version, or config equality.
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

# BusyBox 1.19.4 awk truncates printf %c at NUL. Generate only ASCII octal
# escapes, then emit binary with shell printf.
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
    set +x
    if (set -o pipefail) 2>/dev/null; then set -o pipefail; fi
    local key inner outer pad_in pad_out inner_bytes
    key=$(gf_health_key_read "$1") || return 1
    gf_hex_valid "$key" 64 || return 1
    pad_in=$(LC_ALL=C awk -v pad=54 '
        function nib(c){return index("0123456789abcdef",c)-1}
        function bxor(a,b,r,m){r=0;m=1;while(a||b){if(a%2!=b%2)r+=m;a=int(a/2);b=int(b/2);m*=2};return r}
        NR==1 && length($0)==64 && $0~/^[0-9a-f]+$/ {hex=$0;ok=1}
        END{if(NR!=1||!ok)exit 1;for(i=1;i<=64;i++){v=0;if(i<=32)v=16*nib(substr(hex,i*2-1,1))+nib(substr(hex,i*2,1));printf "\\%03o",bxor(v,pad)}}' <<EOF
$key
EOF
    ) || return 1
    [ "${#pad_in}" -eq 256 ] || return 1
    inner=$({ gf_emit_octal "$pad_in" 256 && printf '%s' "$2"; } | sha256sum) || return 1
    inner=${inner%% *}; gf_hex_valid "$inner" 64 || return 1
    pad_out=$(LC_ALL=C awk -v pad=92 '
        function nib(c){return index("0123456789abcdef",c)-1}
        function bxor(a,b,r,m){r=0;m=1;while(a||b){if(a%2!=b%2)r+=m;a=int(a/2);b=int(b/2);m*=2};return r}
        NR==1 && length($0)==64 && $0~/^[0-9a-f]+$/ {hex=$0;ok=1}
        END{if(NR!=1||!ok)exit 1;for(i=1;i<=64;i++){v=0;if(i<=32)v=16*nib(substr(hex,i*2-1,1))+nib(substr(hex,i*2,1));printf "\\%03o",bxor(v,pad)}}' <<EOF
$key
EOF
    ) || return 1
    [ "${#pad_out}" -eq 256 ] || return 1
    inner_bytes=$(LC_ALL=C awk 'function nib(c){return index("0123456789abcdef",c)-1}
        NR==1 && length($0)==64 && $0~/^[0-9a-f]+$/ {hex=$0;ok=1}
        END{if(NR!=1||!ok)exit 1;for(i=1;i<=64;i+=2)printf "\\%03o",16*nib(substr(hex,i,1))+nib(substr(hex,i+1,1))}' <<EOF
$inner
EOF
    ) || return 1
    [ "${#inner_bytes}" -eq 128 ] || return 1
    outer=$({ gf_emit_octal "$pad_out" 256 && gf_emit_octal "$inner_bytes" 128; } | sha256sum) || return 1
    outer=${outer%% *}; gf_hex_valid "$outer" 64 || return 1
    printf '%s\n' "$outer"
)

gf_health_nonce() {
    local nonce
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

# Validate canonical peer identity tokens: <control_vid>:<ax53_ip>:<peer_ip>
gf_peer_id_valid() {
    printf '%s\n' "${1:-}" | LC_ALL=C awk -F: '
        function ipv4(s,a,n,i){n=split(s,a,".");if(n!=4)return 0;for(i=1;i<=4;i++)if(a[i]!~/^(0|[1-9][0-9]?[0-9]?)$/||a[i]+0>255)return 0;return 1}
        NF==3 && $1~/^[1-9][0-9]?[0-9]?[0-9]?$/ && $1+0>=6 && $1+0<=4093 && ipv4($2) && ipv4($3) && $2!=$3 {ok=1}
        END{exit !(NR==1 && ok)}'
}

gf_peer_id_build() {
    local id="${GF_CONTROL_VID:-}:${GF_CONTROL_IP:-}:${GF_PEER_IP:-}"
    gf_peer_id_valid "$id" || return 1
    printf '%s\n' "$id"
}

# Validate operational info payload token (alphanumeric, dots, slashes, commas, hyphens, equals, underscore; no spaces).
gf_health_info_valid() {
    local info="${1:-}"
    [ -n "$info" ] && [ "${#info}" -le 128 ] || return 1
    case "$info" in
        *[!A-Za-z0-9._,/:=-]*) return 1;;
    esac
    return 0
}

# Classify an authenticated peer's operational payload without ever failing authentication.
# Prints:
#   available <state> <info>
#   unavailable <state> <info>
#   incompatible-config <state> <info>
gf_health_classify_peer() {
    local state="$1" info="${2:--}" pool_tok start_ip end_ip
    if [ "$info" != "-" ] && [ -n "${GF_POOL_START:-}" ] && [ -n "${GF_POOL_END:-}" ]; then
        pool_tok=$(printf '%s\n' "$info" | awk -F',' '{for(i=1;i<=NF;i++)if($i~/^pool=/){sub(/^pool=/,"",$i);print $i;exit}}')
        if [ -n "$pool_tok" ] && [ "$pool_tok" != none ]; then
            start_ip=${pool_tok%-*}
            end_ip=${pool_tok#*-}
            if ! LC_ALL=C awk -v a1="$GF_POOL_START" -v b1="$GF_POOL_END" -v a2="$start_ip" -v b2="$end_ip" '
                function ipv4(s,x,i){if(split(s,x,".")!=4)return 0;for(i=1;i<=4;i++)if(x[i]!~/^(0|[1-9][0-9]?[0-9]?)$/||x[i]+0>255)return 0;return 1}
                function num(s,x){split(s,x,".");return ((x[1]*256+x[2])*256+x[3])*256+x[4]}
                BEGIN{
                    if(!ipv4(a1)||!ipv4(b1)||!ipv4(a2)||!ipv4(b2)) exit 1
                    l1=num(a1); h1=num(b1); l2=num(a2); h2=num(b2)
                    if(l1>h1 || l2>h2) exit 1
                    exit (l1<=h2 && l2<=h1) ? 1 : 0
                }' </dev/null; then
                printf 'incompatible-config %s %s\n' "$state" "$info"
                return 0
            fi
        fi
    fi
    case "$state" in
        healthy|ready) printf 'available %s %s\n' "$state" "$info" ;;
        upstream-down|not-ready) printf 'unavailable %s %s\n' "$state" "$info" ;;
        *) return 1 ;;
    esac
}

# Verify a GF3 (decoupled) or GF2 (rolling-migration fallback) response.
# Explicit diagnostic exit codes:
#   0: authenticated; stdout emits "<state>" (or "<class> <state> <info>" when detailed=1)
#  10: invalid-credential (key missing/unreadable/bad permissions or HMAC mismatch)
#  11: invalid-message (malformed syntax, wrong protocol, wrong nonce/replay)
gf_health_reply_ex() (
    local line="$1" nonce="$2" key="$3" peer_id="$4" legacy_ctx="${5:-}" detailed="${6:-0}"
    local proto rnonce state info rmac expected classified
    gf_health_key_ok "$key" || exit 10
    gf_hex_valid "$nonce" 32 || exit 11
    set -f
    set -- $line
    proto="${1:-}"
    if [ "$proto" = GF3 ]; then
        gf_peer_id_valid "$peer_id" || exit 11
        [ "$#" -eq 5 ] || exit 11
        rnonce="$2" state="$3" info="$4" rmac="$5"
        [ "$line" = "GF3 $rnonce $state $info $rmac" ] || exit 11
        [ "$rnonce" = "$nonce" ] || exit 11
        case "$state" in ready|healthy|upstream-down|not-ready) ;; *) exit 11;; esac
        gf_health_info_valid "$info" || exit 11
        gf_hex_valid "$rmac" 64 || exit 11
        expected=$(gf_hmac "$key" "GF3 response $rnonce $peer_id $state $info") || exit 10
        gf_hex_eq "$rmac" "$expected" || exit 10
        if [ "$detailed" = 1 ]; then
            classified=$(gf_health_classify_peer "$state" "$info") || exit 11
            printf '%s\n' "$classified"
        else
            printf '%s\n' "$state"
        fi
        exit 0
    elif [ "$proto" = GF2 ] && [ -n "$legacy_ctx" ]; then
        gf_hex_valid "$legacy_ctx" 64 || exit 11
        [ "$#" -eq 4 ] || exit 11
        rnonce="$2" state="$3" rmac="$4"
        [ "$line" = "GF2 $rnonce $state $rmac" ] || exit 11
        [ "$rnonce" = "$nonce" ] || exit 11
        case "$state" in ready|healthy|upstream-down|not-ready) ;; *) exit 11;; esac
        gf_hex_valid "$rmac" 64 || exit 11
        expected=$(gf_hmac "$key" "GF2 response $rnonce $state $legacy_ctx") || exit 10
        gf_hex_eq "$rmac" "$expected" || exit 10
        if [ "$detailed" = 1 ]; then
            classified=$(gf_health_classify_peer "$state" "-") || exit 11
            printf '%s\n' "$classified"
        else
            printf '%s\n' "$state"
        fi
        exit 0
    fi
    exit 11
)

# Backwards-compatible wrapper accepting either:
#   gf_health_reply LINE NONCE KEY PEER_ID_OR_LEGACY_CTX [LEGACY_CTX]
gf_health_reply() {
    local line="$1" nonce="$2" key="$3" arg4="${4:-}" arg5="${5:-}"
    if gf_peer_id_valid "$arg4"; then
        gf_health_reply_ex "$line" "$nonce" "$key" "$arg4" "$arg5" 0
    elif gf_hex_valid "$arg4" 64; then
        gf_health_reply_ex "$line" "$nonce" "$key" "99:192.168.250.1:192.168.250.2" "$arg4" 0
    else
        return 1
    fi
}

# Perform HTTP health exchange with explicit classification:
#   stdout on RC=0: "<class> <state> <info>" (when detailed=1) or "<state>" (when detailed=0)
#   RC=10: invalid-credential (HTTP 403 or response HMAC mismatch)
#   RC=11: invalid-message (malformed response / replay nonce mismatch)
#   RC=12: comm-failure (timeout, connection refused, unreachable, HTTP 5xx)
gf_health_fetch_ex() (
    local key="$1" peer_ip="$2" peer_id="$3" legacy_ctx="${4:-}" detailed="${5:-0}"
    local nonce mac body size canonical rc=0 url hdr_status
    tmp=""
    gf_health_key_ok "$key" || exit 10
    gf_peer_id_valid "$peer_id" || exit 11
    nonce=$(gf_health_nonce) || exit 11
    umask 077
    tmp=$(mktemp -d) || exit 12
    trap 'if [ -n "${tmp:-}" ]; then rm -f "$tmp/response" "$tmp/err"; rmdir "$tmp" 2>/dev/null || :; fi' EXIT
    trap 'exit 12' HUP INT TERM

    mac=$(gf_hmac "$key" "GF3 request $nonce $peer_id") || exit 10
    url="http://$peer_ip:18765/cgi-bin/health?proto=GF3&nonce=$nonce&mac=$mac"
    if ! (ulimit -f 1 && timeout --foreground -k 1 7 wget -Y off -q -O "$tmp/response" "$url" 2>"$tmp/err"); then
        hdr_status=$(cat "$tmp/err" 2>/dev/null || :)
        # Rolling migration fallback: if peer is still running un-upgraded GF2
        # (returns 403 on proto=GF3 query string) and caller provided a legacy
        # context, try one authenticated GF2 request with a fresh nonce.
        if [ -n "$legacy_ctx" ] && gf_hex_valid "$legacy_ctx" 64 &&
            printf '%s\n' "$hdr_status" | grep -Eq '403|Forbidden'; then
            rm -f "$tmp/response" "$tmp/err"
            nonce=$(gf_health_nonce) || exit 11
            mac=$(gf_hmac "$key" "GF2 request $nonce $legacy_ctx") || exit 10
            url="http://$peer_ip:18765/cgi-bin/health?nonce=$nonce&mac=$mac"
            if ! (ulimit -f 1 && timeout --foreground -k 1 7 wget -Y off -q -O "$tmp/response" "$url" 2>"$tmp/err"); then
                hdr_status=$(cat "$tmp/err" 2>/dev/null || :)
                if printf '%s\n' "$hdr_status" | grep -Eq '403|Forbidden'; then
                    exit 10
                fi
                exit 12
            fi
        else
            if printf '%s\n' "$hdr_status" | grep -Eq '403|Forbidden'; then
                exit 10
            fi
            exit 12
        fi
    fi

    [ -f "$tmp/response" ] || exit 12
    size=$(wc -c < "$tmp/response") || exit 12
    [ "$size" -gt 0 ] && [ "$size" -le 256 ] || exit 11
    body=$(cat "$tmp/response") || exit 12
    canonical=$(printf '%s\n' "$body" | wc -c) || exit 11
    [ "$size" -eq "$canonical" ] || exit 11
    gf_health_reply_ex "$body" "$nonce" "$key" "$peer_id" "$legacy_ctx" "$detailed" || rc=$?
    exit "$rc"
)

# Standard fetch returning the verified peer state (healthy|ready|upstream-down|not-ready) on RC=0.
# Accepts: gf_health_fetch KEY PEER_IP [PEER_ID] [LEGACY_CTX]
gf_health_fetch() {
    local key="$1" peer_ip="$2" arg3="${3:-}" arg4="${4:-}" peer_id="" legacy_ctx=""
    if gf_peer_id_valid "$arg3"; then
        peer_id="$arg3"
        legacy_ctx="$arg4"
    else
        peer_id=$(gf_peer_id_build 2>/dev/null || printf '99:192.168.250.1:%s' "$peer_ip")
        if gf_hex_valid "$arg3" 64; then
            legacy_ctx="$arg3"
        fi
    fi
    gf_health_fetch_ex "$key" "$peer_ip" "$peer_id" "$legacy_ctx" 0
}

gf_hmac_selftest() (
    umask 077
    file=$(mktemp) || exit 1
    trap 'rm -f "$file"' EXIT
    trap 'exit 1' HUP INT TERM
    printf '%s\n' '000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f' > "$file"
    [ "$(gf_hmac "$file" 'GF1 selftest')" = 'a14355ea35517f700449d671620036445c207ef92e83a7ab9514f388287b935c' ] || return 1
    printf '%s\n' '3636363636363636363636363636363636363636363636363636363636363636' > "$file"
    [ "$(gf_hmac "$file" 'GF2 diagnostic key check')" = '1cac4520bbb12afab47718d59bb06e3eb29b555d5be77a78eb3182bff2c65aa9' ] || return 1
    printf '%s\n' '5c5c5c5c5c5c5c5c5c5c5c5c5c5c5c5c5c5c5c5c5c5c5c5c5c5c5c5c5c5c5c5c' > "$file"
    [ "$(gf_hmac "$file" 'GF2 diagnostic key check')" = 'ced4bb8bb98296c11e2ff5bafd3a718fa1d944fc5e15056af511566563e26322' ]
)
