gf_managed_profile_matches() {
    [ -f "$1" ] && [ ! -L "$1" ] || return 1
    awk -F= '
        /^#/ || /^$/ {next}
        NF!=2 || $1 !~ /^(enabled|profile|wan_vid|lan_vid|trunk_port|access_ports|cpu_lan|cpu_wan)$/ || seen[$1]++ {bad=1;next}
        {value=$2; if(value ~ /^"[^"]*"$/) {sub(/^"/,"",value);sub(/"$/,"",value)}; v[$1]=value}
        END {
            if(bad || v["enabled"]!="1" || v["profile"]!="router-on-a-stick" ||
                v["wan_vid"]!="4094" || v["lan_vid"]!="2" ||
                v["trunk_port"]!="1" || v["cpu_lan"]!="1" || v["cpu_wan"]!="0") exit 1
            n=split(v["access_ports"],a,/ +/)
            if(n!=3)exit 1
            for(i=1;i<=n;i++)if(a[i] !~ /^[234]$/ || ports[a[i]]++)exit 1
        }' "$1"
}
