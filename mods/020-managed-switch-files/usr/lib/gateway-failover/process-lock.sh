# Shared runtime locks. A dead owner does not prove its children or vendor
# writers are quiescent; never automatically reclaim a network lock.
gf_durable_sync() {
    local t0="" t1="" dt_ms=0 p rc=0 fallback=0
    if command -v gf_mono_now_safe >/dev/null 2>&1; then
        t0=$(gf_mono_now_safe)
    fi
    if [ "${GF_FORCE_GLOBAL_SYNC:-0}" != 1 ] && command -v fsync >/dev/null 2>&1; then
        for p in "$@"; do
            [ -e "$p" ] && [ ! -L "$p" ] || { rc=1; break; }
            fsync "$p" 2>/dev/null || { rc=1; break; }
        done
        if [ "$rc" -ne 0 ]; then
            fallback=1
            sync || return 1
        fi
    else
        fallback=1
        sync || return 1
    fi
    if command -v gf_telemetry_emit >/dev/null 2>&1; then
        t1=$(gf_mono_now_safe)
        dt_ms=$(gf_mono_diff_ms "$t0" "$t1")
        gf_telemetry_emit durability fsync durable-sync 0 "$dt_ms" "targets=$# fallback=$fallback"
    fi
}

gf_durable_install() {
    local tmp="$1" target="$2" dir
    dir=${target%/*}
    [ "$dir" != "$target" ] || dir=.
    gf_durable_sync "$tmp" && mv "$tmp" "$target" && gf_durable_sync "$dir"
}

gf_durable_remove() {
    local target="$1" dir
    dir=${target%/*}
    [ "$dir" != "$target" ] || dir=.
    rm -f "$target" && gf_durable_sync "$dir"
}

gf_sleep_ms() {
    local ms="${1:-100}" sec
    case "$ms" in ''|*[!0-9]*) ms=100;; esac
    if [ "$ms" -le 0 ]; then return 0; fi
    if command -v usleep >/dev/null 2>&1; then
        usleep $((ms * 1000)) 2>/dev/null && return 0
    fi
    case "$(command -v sleep 2>/dev/null || :)" in
        /*)
            sec=$(LC_ALL=C awk -v ms="$ms" 'BEGIN{printf "%.3f\n", ms/1000}' </dev/null 2>/dev/null || echo 1)
            sleep "$sec" 2>/dev/null && return 0;;
    esac
    [ "$ms" -ge 1000 ] || return 1
    sleep 1
}

gf_poll_now() {
    if command -v gf_mono_now >/dev/null 2>&1; then
        gf_mono_now
        return $?
    fi
    local tok s frac
    IFS=' ' read -r tok _ < "${GF_CLOCK_FILE:-/proc/uptime}" 2>/dev/null || return 1
    case "$tok" in
        *.*.*) return 1;;
        *.*)
            s=${tok%%.*}; frac=${tok#*.}
            case "$s" in ''|*[!0-9]*) return 1;; esac
            case "$frac" in ''|*[!0-9]*) return 1;; esac;;
        *)
            case "$tok" in ''|*[!0-9]*) return 1;; esac;;
    esac
    printf '%s\n' "$tok"
}

_gf_poll_elapsed_ms() {
    local start="${1:-}" now s0 f0 s1 f1 ds dms elapsed
    [ -n "$start" ] || return 1
    now=$(gf_poll_now 2>/dev/null) || return 1
    case "$start:$now" in *.*.*:*|*:*.*.*) return 1;; esac
    case "$start" in *.*) s0=${start%%.*}; f0=${start#*.};; *) s0=$start; f0='';; esac
    case "$now" in *.*) s1=${now%%.*}; f1=${now#*.};; *) s1=$now; f1='';; esac
    case "$s0:$s1" in *[!0-9:]*|:*) return 1;; esac
    [ -n "$s0" ] && [ -n "$s1" ] || return 1
    case "$f0:$f1" in *[!0-9:]*) return 1;; esac
    if [ "${#f0}" -le 3 ] && [ "${#f1}" -le 3 ] && [ "${#s0}" -le 9 ] && [ "${#s1}" -le 9 ]; then
        while [ "${#f0}" -lt 3 ]; do f0="${f0}0"; done
        while [ "${#f1}" -lt 3 ]; do f1="${f1}0"; done
        while case "$s0" in 0[0-9]*) s0=${s0#0};; *) false;; esac; do :; done
        while case "$s1" in 0[0-9]*) s1=${s1#0};; *) false;; esac; do :; done
        case "$f0" in 00[0-9]) f0=${f0#00};; 0[0-9][0-9]) f0=${f0#0};; esac
        case "$f1" in 00[0-9]) f1=${f1#00};; 0[0-9][0-9]) f1=${f1#0};; esac
        if [ "$s1" -lt "$s0" ] || { [ "$s1" -eq "$s0" ] && [ "$f1" -lt "$f0" ]; }; then
            return 2
        fi
        ds=$((s1 - s0))
        if [ "$ds" -le 2000000 ]; then
            dms=$((f1 - f0))
            if [ "$dms" -lt 0 ]; then
                ds=$((ds - 1))
                dms=$((dms + 1000))
            fi
            printf '%s\n' "$((ds * 1000 + dms))"
            return 0
        fi
    fi
    elapsed=$(LC_ALL=C awk -v t0="$start" -v t1="$now" 'BEGIN {
        if (t0 !~ /^[0-9]+([.][0-9]+)?$/ || t1 !~ /^[0-9]+([.][0-9]+)?$/) exit 1
        if (t1 + 0 < t0 + 0) exit 2
        printf "%.0f\n", ((t1 - t0) * 1000)
    }' </dev/null 2>/dev/null) || return $?
    case "$elapsed" in ''|*[!0-9]*) return 1;; esac
    printf '%s\n' "$elapsed"
}

gf_poll_expired() {
    local start="${1:-}" budget_ms="${2:-0}" elapsed rc=0
    case "$budget_ms" in ''|*[!0-9]*) return 1;; esac
    elapsed=$(_gf_poll_elapsed_ms "$start") || rc=$?
    case "$rc" in
        2) return 0;;
        0) [ "$elapsed" -ge "$budget_ms" ]; return $?;;
        *) return 1;;
    esac
}

gf_poll_fresh() {
    local start="${1:-}" max_age_ms="${2:-0}" elapsed rc=0
    case "$max_age_ms" in ''|*[!0-9]*) return 1;; esac
    elapsed=$(_gf_poll_elapsed_ms "$start") || rc=$?
    [ "$rc" -eq 0 ] && [ "$elapsed" -lt "$max_age_ms" ]
}

gf_proc_start() {
    local pid="$1" line
    case "$pid" in ''|*[!0-9]*) return 1;; esac
    [ "$pid" -gt 1 ] || return 1
    [ -r "/proc/$pid/stat" ] || return 1
    IFS= read -r line 2>/dev/null < "/proc/$pid/stat" || return 1
    # Strip PID and the parenthesized comm, which can itself contain spaces/).
    line=${line##*) }
    set -- $line
    [ "$#" -ge 20 ] || return 1
    shift 19
    case "$1" in ''|*[!0-9]*) return 1;; esac
    printf '%s\n' "$1"
}
gf_identity() {
    local start
    start=$(gf_proc_start "$1") || return 1
    printf '%s %s\n' "$1" "$start"
}
# The same exact owner record is used for directory locks and arming freeze.
# Never open a symlink, FIFO, device or unbounded malformed record.
gf_owner_record_read() (
    local file="$1" raw pid start extra bytes
    [ -f "$file" ] && [ ! -L "$file" ] || return 1
    exec 7<"$file" || return 1
    [ -f /proc/self/fd/7 ] || return 1
    bytes=$(wc -c < /proc/self/fd/7) || return 1
    [ "$bytes" -gt 0 ] && [ "$bytes" -le 32 ] || return 1
    IFS= read -r raw <&7 || return 1
    IFS=' ' read -r pid start extra <<EOF
$raw
EOF
    case "$pid" in ''|0*|*[!0-9]*) return 1;; esac
    case "$start" in ''|0*|*[!0-9]*) return 1;; esac
    [ -z "$extra" ] && [ "${#pid}" -le 10 ] &&
        [ "$pid" -gt 1 ] && [ "$pid" -le 2147483647 ] &&
        [ "${#start}" -le 20 ] || return 1
    [ "$raw" = "$pid $start" ] && [ "$bytes" -eq $((${#raw}+1)) ] || return 1
    printf '%s\n' "$raw"
)

gf_owner_state() {
    local file="$1" raw pid start current state
    [ -e "$file" ] || [ -L "$file" ] || { echo absent; return; }
    raw=$(gf_owner_record_read "$file") || { echo unknown; return; }
    pid=${raw%% *}
    start=${raw#* }
    if current=$(gf_proc_start "$pid"); then
        if [ "$current" = "$start" ]; then state=live; else state=stale; fi
    elif [ ! -d "/proc/$pid" ]; then state=stale
    else state=unknown
    fi
    # Never classify a replacement owner by the preceding owner's PID.
    if [ "$(gf_owner_record_read "$file" 2>/dev/null || :)" = "$raw" ]; then
        echo "$state"
    else
        echo unknown
    fi
}
gf_lock_state() (
    set +f
    local dir="$1" entry state
    [ -e "$dir" ] || [ -L "$dir" ] || { echo absent; return; }
    [ -d "$dir" ] && [ ! -L "$dir" ] || { echo unknown; return; }
    # A directory with unexpected objects is not a recoverable canonical
    # lock. Preserve its owner and every extra object for investigation.
    for entry in "$dir"/* "$dir"/.[!.]* "$dir"/..?*; do
        [ -e "$entry" ] || [ -L "$entry" ] || continue
        [ "$entry" = "$dir/owner" ] || { echo unknown; return; }
    done
    state=$(gf_owner_state "$dir/owner") || { echo unknown; return; }
    case "$state" in
        live|stale) echo "$state";;
        *)
            # The owner can disappear during normal release. Only report
            # absent if the directory itself is gone; never reclaim it.
            if [ ! -e "$dir" ] && [ ! -L "$dir" ]; then echo absent; else echo unknown; fi;;
    esac
)
gf_lock_release() {
    local dir="$1" identity
    identity=$(gf_identity "$$") || return 1
    [ "$(gf_lock_state "$dir")" = live ] &&
        [ "$(gf_owner_record_read "$dir/owner" 2>/dev/null)" = "$identity" ] || return 1
    rm -f "$dir/owner" && rmdir "$dir"
}
gf_lock_acquire() {
    local dir="$1" maintenance="$2" identity
    [ ! -e "$maintenance" ] && [ ! -L "$maintenance" ] || return 75
    identity=$(gf_identity "$$") || return 1
    mkdir "$dir" 2>/dev/null || return 75
    if ! printf '%s\n' "$identity" > "$dir/owner"; then
        # Unknown lock is deliberately retained; do not delete another owner.
        return 1
    fi
    if [ -e "$maintenance" ] || [ -L "$maintenance" ]; then
        gf_lock_release "$dir" || return 1
        return 75
    fi
}
gf_lock_recover_stale() {
    local dir="$1" owner
    [ -e "$dir" ] || [ -L "$dir" ] || return 0
    owner=$(gf_owner_record_read "$dir/owner") || return 1
    [ "$(gf_lock_state "$dir")" = stale ] &&
        [ "$(gf_owner_record_read "$dir/owner")" = "$owner" ] || return 1
    # The caller still must own the maintenance guard and confirm
    # quiescence of all descendants. Stale PID alone is insufficient.
    rm -f "$dir/owner" && rmdir "$dir"
}
gf_observer_pid() {
    local dir="$1" pid start extra current verb
    [ "$(gf_lock_state "$dir")" = live ] || return 1
    read -r pid start extra < "$dir/owner" || return 1
    [ "$(gf_proc_start "$pid")" = "$start" ] || return 1
    [ -r "/proc/$pid/cmdline" ] || return 1
    # Both the executable argument and the observe-only runner verb must match.
    tr '\000' '\n' < "/proc/$pid/cmdline" | awk -v needle=/usr/sbin/ax53-failover '$0==needle {found=1} END{exit !found}' || return 1
    case "${2:-}" in
        observe) verb=run;;
        auto) verb=run-auto;;
        disabled) return 1;;
        "") verb='run|run-auto';;
        *) return 1;;
    esac
    tr '\000' '\n' < "/proc/$pid/cmdline" | grep -Eq "^($verb)$" || return 1
    [ "$(gf_proc_start "$pid")" = "$start" ] || return 1
    printf '%s\n' "$pid"
}

gf_proc_parent() {
    local pid="$1" line
    case "$pid" in ''|*[!0-9]*) return 1;; esac
    [ -r "/proc/$pid/stat" ] || return 1
    IFS= read -r line 2>/dev/null < "/proc/$pid/stat" || return 1
    line=${line##*) }
    set -- $line
    case "${2:-}" in ''|*[!0-9]*) return 1;; esac
    printf '%s\n' "$2"
}
gf_lock_owned_by_ancestor() {
    local dir="$1" pid start raw current="$$" depth=0 parent
    [ "$(gf_lock_state "$dir")" = live ] || return 1
    raw=$(gf_owner_record_read "$dir/owner") || return 1
    pid=${raw%% *}; start=${raw#* }
    while [ "$current" -gt 1 ] && [ "$depth" -lt 32 ]; do
        if [ "$current" = "$pid" ]; then
            [ "$(gf_proc_start "$pid")" = "$start" ] &&
                [ "$(gf_owner_record_read "$dir/owner")" = "$raw" ]
            return $?
        fi
        parent=$(gf_proc_parent "$current") || return 1
        [ "$parent" -gt 0 ] && [ "$parent" != "$current" ] || return 1
        current=$parent
        depth=$((depth+1))
    done
    return 1
}

# Shared data-only controller policy reader. Consumers select the existing
# phase-specific admission contract; no policy is changed by this reader.
# Output is a fixed five-field tuple, never executable shell input.
gf_controller_policy_read() {
    local file="$1" contract="${2:-configured}" bytes
    case "$contract" in configured|disarmed|desired) ;; *) return 1;; esac
    [ -f "$file" ] && [ ! -L "$file" ] || return 1
    bytes=$(wc -c < "$file") || return 1
    [ "$bytes" -gt 0 ] && [ "$bytes" -le 4096 ] || return 1
    LC_ALL=C awk -F= -v contract="$contract" '
        /^#/ || /^$/ {
            if(contract=="desired")bad=1
            next
        }
        NF!=2 || $1!~/^(mode|interval|fail_samples|recovery_samples|auto_return)$/ || seen[$1]++ {
            bad=1;next
        }
        {value[$1]=$2;n++}
        END {
            if(bad||n!=5||value["mode"]!~/^(disabled|observe|lab|auto)$/||
               value["auto_return"]!~/^[01]$/)exit 1
            for(k in value){
                if(k=="mode"||k=="auto_return")continue
                if(value[k]!~/^[1-9][0-9]*$/||length(value[k])>4||
                   value[k]+0>3600)exit 1
            }
            if(value["fail_samples"]+0<2||value["recovery_samples"]+0<2)exit 1
            if(contract=="disarmed"&&(value["mode"]!~/^(disabled|observe)$/||
               value["interval"]+0<2))exit 1
            if(contract=="desired"&&value["mode"]!~/^(lab|auto)$/)exit 1
            print value["mode"],value["interval"],value["fail_samples"],
                  value["recovery_samples"],value["auto_return"]
        }' "$file"
}

gf_controller_policy_mode() {
    local row
    row=$(gf_controller_policy_read "$@") || return 1
    printf '%s\n' "${row%% *}"
}

# Canonical one-line durable journal; missing is distinct from malformed.
# Caller owns the network lock for writes. Never follow a symlink/FIFO.
gf_journal_read() {
    local file="$1" value size
    [ -e "$file" ] || [ -L "$file" ] || { printf '%s\n' none; return 0; }
    [ -f "$file" ] && [ ! -L "$file" ] || return 1
    size=$(wc -c < "$file") || return 1
    case "$size" in ''|*[!0-9]*) return 1;; esac
    [ "$size" -le 32 ] || return 1
    IFS= read -r value < "$file" || return 1
    case "$value" in stable:NORMAL|stable:FAILOVER|pending:takeover|pending:return) ;; *) return 1;; esac
    [ "$size" -eq $((${#value}+1)) ] || return 1
    printf '%s\n' "$value"
}
gf_journal_is() {
    local value
    value=$(gf_journal_read "$1") || return 1
    [ "$value" = "$2" ]
}
gf_journal_normal_or_absent() {
    local value
    value=$(gf_journal_read "$1") || return 1
    case "$value" in none|stable:NORMAL) return 0;; *) return 1;; esac
}
gf_journal_pending() {
    local value
    value=$(gf_journal_read "$1") || return 1
    case "$value" in pending:takeover|pending:return) return 0;; *) return 1;; esac
}
gf_journal_stable() {
    local value
    value=$(gf_journal_read "$1") || return 1
    case "$value" in stable:NORMAL|stable:FAILOVER) return 0;; *) return 1;; esac
}
gf_journal_write() {
    local file="$1" value="$2" tmp t0="" t1="" dt_ms=0 rc=0
    case "$value" in stable:NORMAL|stable:FAILOVER|pending:takeover|pending:return) ;; *) return 1;; esac
    if command -v gf_mono_now_safe >/dev/null 2>&1; then t0=$(gf_mono_now_safe); fi
    # Preserve corrupt evidence for manual investigation.
    gf_journal_read "$file" >/dev/null || return 1
    tmp=$(mktemp "$file.tmp.XXXXXX") || return 1
    if ! chmod 0600 "$tmp" || ! printf '%s\n' "$value" > "$tmp" ||
        ! gf_durable_install "$tmp" "$file"; then
        rm -f "$tmp"
        rc=1
    else
        gf_journal_is "$file" "$value" || rc=1
    fi
    if command -v gf_telemetry_emit >/dev/null 2>&1; then
        t1=$(gf_mono_now_safe)
        dt_ms=$(gf_mono_diff_ms "$t0" "$t1")
        gf_telemetry_emit durability journal "journal-write:$value" "$rc" "$dt_ms"
    fi
    return "$rc"
}

# Boot identity: verify exact canonical kernel UUID, not an uptime guess.
gf_boot_id_read() {
    local file="$1" value bytes h='[0-9a-f]' h4 h8 h12
    [ -f "$file" ] && [ ! -L "$file" ] || return 1
    IFS= read -r value < "$file" || return 1
    # procfs boot_id has zero stat size; read a bounded textual record.
    bytes=$(wc -c < "$file") || return 1
    [ "$bytes" -eq 37 ] && [ "${#value}" -eq 36 ] || return 1
    h4=$h$h$h$h h8=$h$h$h$h$h$h$h$h h12=$h8$h4
    case "$value" in $h8-$h4-$h4-$h4-$h12) printf '%s\n' "$value";; *) return 1;; esac
}
gf_boot_id_current() { gf_boot_id_read /proc/sys/kernel/random/boot_id; }
gf_boot_id_changed() {
    local old current
    old=$(gf_boot_id_read "$1") && current=$(gf_boot_id_current) || return 1
    [ "$old" != "$current" ]
}
gf_boot_id_record() {
    local file="$1" value tmp
    value=$(gf_boot_id_current) || return 1
    [ ! -L "$file" ] || return 1
    [ ! -e "$file" ] || [ -f "$file" ] || return 1
    tmp=$(mktemp "$file.tmp.XXXXXX") || return 1
    if ! chmod 0600 "$tmp" || ! printf '%s\n' "$value" > "$tmp" || ! gf_durable_install "$tmp" "$file"; then
        rm -f "$tmp"; return 1
    fi
    [ "$(gf_boot_id_read "$file")" = "$value" ]
}

# Initialize the shared native lock inode only when absent.
gf_native_switch_lock_init() (
    umask 077
    local file="$1"
    [ ! -L "$file" ] || return 1
    if [ ! -e "$file" ]; then
        (set -C; : > "$file") 2>/dev/null || :
    fi
    [ -f "$file" ] && [ ! -L "$file" ]
)

# Volatile monotonic boot timing log (zero flash writes, bounded to 64 lines).
gf_boot_mark() {
    local phase="$1" run="${GF_RUN_ROOT:-/var/run}" log up
    log="$run/ax53-boot-timing.log"
    [ -d "$run" ] && [ ! -L "$log" ] || return 0
    if [ -f "$log" ] && [ "$(wc -l < "$log" 2>/dev/null || echo 0)" -ge 64 ]; then
        return 0
    fi
    up=$(gf_poll_now 2>/dev/null) || up=0
    printf '%s %s\n' "${up:-0}" "$phase" >> "$log" 2>/dev/null || :
}

# Ephemeral lock-bound handoff (volatile RAM only, unlinked immediately on consume).
# Stores the original observation timestamp and original profile digest immutably;
# only explicit journal-state promotion is permitted without extending TTL/digest.
gf_txn_ctx_transition_valid() {
    case "${1:-}:${2:-}:${3:-}" in
        stable:NORMAL:stable:NORMAL:primary|\
        stable:NORMAL:pending:takeover:primary|\
        stable:FAILOVER:stable:FAILOVER:fallback|\
        stable:FAILOVER:pending:return:fallback|\
        pending:takeover:pending:takeover:fallback|\
        pending:takeover:pending:return:fallback)
            return 0;;
        *) return 1;;
    esac
}

gf_txn_ctx_digest() {
    local d="$1" sum f
    for f in "$d/gateway-failover/board.conf" "$d/gateway-failover/platform.conf" "$d/managed-switch/config"; do
        [ -f "$f" ] && [ ! -L "$f" ] || return 1
    done
    sum=$(sha256sum "$d/gateway-failover/board.conf" "$d/gateway-failover/platform.conf" "$d/managed-switch/config" 2>/dev/null) || return 1
    sum=$(printf '%s\n' "$sum" | sha256sum 2>/dev/null) || return 1
    sum=${sum%% *}
    [ "${#sum}" -eq 64 ] || return 1
    printf '%s\n' "$sum"
}

# An observation is a single canonical record, not a mutable cache.
# Read once, validate the complete byte count, and return the exact tuple.
gf_txn_ctx_read() {
    local file="$1" bytes record
    local opid ostart boot digest observed expected asic stamp extra
    [ -f "$file" ] && [ ! -L "$file" ] || return 1
    bytes=$(wc -c < "$file") || return 1
    [ "$bytes" -gt 0 ] && [ "$bytes" -le 256 ] || return 1
    IFS= read -r record < "$file" || return 1
    [ "$bytes" -eq $((${#record}+1)) ] || return 1
    IFS=' ' read -r opid ostart boot digest observed expected asic stamp extra <<EOF
$record
EOF
    [ -z "$extra" ] &&
        [ "$record" = "$opid $ostart $boot $digest $observed $expected $asic $stamp" ] || return 1
    case "$opid:$ostart" in *[!0-9:]*|:*|*:) return 1;; esac
    case "$opid" in 0*) return 1;; esac
    case "$ostart" in 0*) return 1;; esac
    [ "${#opid}" -le 10 ] && [ "$opid" -gt 1 ] &&
        [ "$opid" -le 2147483647 ] && [ "${#ostart}" -le 20 ] || return 1
    case "$digest" in ''|*[!0-9a-f]*) return 1;; esac
    [ "${#digest}" -eq 64 ] || return 1
    # Exact boot and clock syntax. Live equality/freshness is checked separately.
    printf '%s\n' "$boot $stamp" | LC_ALL=C awk '
        NF==2 && length($1)==36 && $1~/^[a-f0-9-]+$/ &&
        $2~/^[0-9]+(\.[0-9]+)?$/ && length($2)<=24 {
            split($1,a,"-")
            if(length(a[1])==8&&length(a[2])==4&&length(a[3])==4&&
               length(a[4])==4&&length(a[5])==12)ok=1
        } END {exit !(NR==1&&ok)}' || return 1
    gf_txn_ctx_transition_valid "$observed" "$expected" "$asic" || return 1
    printf '%s\n' "$record"
}

# All context consumers use the same ownership/freshness predicate. The
# expected journal is explicit because journal promotion happens AFTER
# the caller durably records the transition. No timestamp is renewed here.
gf_txn_ctx_live_matches() {
    local lock="$1" data="$2" journal="$3" age="$4" record="$5"
    local opid ostart boot digest observed expected asic stamp
    local live_owner live_boot live_digest live_journal
    IFS=' ' read -r opid ostart boot digest observed expected asic stamp <<EOF
$record
EOF
    gf_lock_owned_by_ancestor "$lock" || return 1
    IFS= read -r live_owner < "$lock/owner" 2>/dev/null || return 1
    [ "$live_owner" = "$opid $ostart" ] || return 1
    live_boot=$(gf_boot_id_current) || return 1
    [ "$boot" = "$live_boot" ] || return 1
    live_journal=$(gf_journal_read "$data/gateway-failover/journal") || return 1
    [ "$live_journal" = "$journal" ] || return 1
    live_digest=$(gf_txn_ctx_digest "$data") || return 1
    [ "$digest" = "$live_digest" ] && gf_poll_fresh "$stamp" "$age"
}

# Shared atomic RAM publication, with readback of the exact canonical tuple.
# Only the network lock owner may call this helper. It never syncs to flash.
gf_txn_ctx_publish() (
    umask 077
    local file="$1" record="$2" dir tmp
    dir=${file%/*}
    [ "$dir" != "$file" ] && [ -d "$dir" ] && [ ! -L "$dir" ] || return 1
    [ ! -L "$file" ] && { [ ! -e "$file" ] || [ -f "$file" ]; } || return 1
    tmp=$(mktemp "$file.tmp.XXXXXX") || return 1
    trap 'rm -f "$tmp"' EXIT
    trap 'exit 1' HUP INT TERM
    printf '%s\n' "$record" > "$tmp" && chmod 0600 "$tmp" &&
        [ "$(gf_txn_ctx_read "$tmp")" = "$record" ] &&
        mv "$tmp" "$file" &&
        [ "$(gf_txn_ctx_read "$file")" = "$record" ]
)

gf_txn_ctx_discard() {
    # Absence is part of the postcondition. A failed unlink cannot be
    # interpreted as a one-time observation successfully consumed.
    rm -f "$1" 2>/dev/null &&
        [ ! -e "$1" ] && [ ! -L "$1" ]
}

gf_txn_ctx_write() {
    local file="$1" lock="$2" data="$3" journal="$4" state="$5"
    local owner boot record observed_ts="${6:-}" observed_digest="${7:-}"
    [ "$#" -eq 7 ] || return 1
    gf_txn_ctx_transition_valid "$journal" "$journal" "$state" || return 1
    gf_lock_owned_by_ancestor "$lock" || return 1
    IFS= read -r owner < "$lock/owner" 2>/dev/null || return 1
    boot=$(gf_boot_id_current) || return 1
    [ -n "$observed_digest" ] && [ -n "$observed_ts" ] || return 1
    record="$owner $boot $observed_digest $journal $journal $state $observed_ts"
    gf_txn_ctx_live_matches "$lock" "$data" "$journal" 3000 "$record" || return 1
    gf_txn_ctx_publish "$file" "$record"
}

gf_txn_ctx_promote_journal() {
    local file="$1" lock="$2" data="$3" from_journal="$4" to_journal="$5"
    local expected_asic="$6" age="${7:-3000}" record
    local opid ostart boot digest observed expected asic stamp
    if record=$(gf_txn_ctx_read "$file"); then
        IFS=' ' read -r opid ostart boot digest observed expected asic stamp <<EOF
$record
EOF
        if [ "$observed" = "$from_journal" ] && [ "$expected" = "$from_journal" ] &&
            [ "$asic" = "$expected_asic" ] &&
            gf_txn_ctx_transition_valid "$observed" "$to_journal" "$asic" &&
            gf_txn_ctx_live_matches "$lock" "$data" "$to_journal" "$age" "$record" &&
            gf_txn_ctx_publish "$file" "$opid $ostart $boot $digest $observed $to_journal $asic $stamp"; then
            return 0
        fi
    fi
    gf_txn_ctx_discard "$file" || :
    return 1
}

gf_txn_ctx_consume() {
    local file="$1" lock="$2" data="$3" journal="$4" expected_asic="$5" age="${6:-3000}"
    local record opid ostart boot digest observed expected asic stamp
    record=$(gf_txn_ctx_read "$file") || { gf_txn_ctx_discard "$file" || :; return 1; }
    gf_txn_ctx_discard "$file" || return 1
    IFS=' ' read -r opid ostart boot digest observed expected asic stamp <<EOF
$record
EOF
    [ "$expected" = "$journal" ] && [ "$asic" = "$expected_asic" ] &&
        gf_txn_ctx_live_matches "$lock" "$data" "$journal" "$age" "$record"
}

# Check whether a live administrative CLI is waiting for ax53-network.lock so
# supervised periodic sampling yields cleanly without starving admin commands.
gf_admin_waiting_present() (
    set +f
    local run="${1:-${GF_RUN_ROOT:-/var/run}}" f state
    for f in "$run"/ax53-admin.waiting.*; do
        [ -e "$f" ] || [ -L "$f" ] || continue
        state=$(gf_owner_state "$f")
        case "$state" in
            live) return 0;;
            stale) rm -f "$f" 2>/dev/null || :;;
        esac
    done
    return 1
)
