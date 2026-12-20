-- Lua 5.1 only: stub the stock dispatcher and privileged CLI.
-- Never execute a shell, touch the router, or load stock bytecode.
local status = table.concat({
    "config=/tp_data/managed-switch/config", "enabled=0", "profile=router-on-a-stick",
    "wan_vid=4094", "lan_vid=2", "trunk_port=LAN1", "access_ports=2 3 4",
    "cpu_lan=1", "cpu_wan=0", "transition=idle", "--- rtl8367s/vlan ---",
    "mock table", "",
}, "\n")
local calls, form, result, fail = {}, {}, status, false
local network = "configured=no\nrevision=none\n"
local network_saved = table.concat({"configured=yes","revision="..string.rep("a",64),"wan_ip=192.168.0.250","wan_prefix=24","upstream_gateway=192.168.0.1","primary_wan_observed=192.168.0.21","primary_dhcp_start=172.24.0.100","primary_dhcp_end=172.24.0.249","dhcp_start=172.24.0.60","dhcp_end=172.24.0.89","dns1=1.1.1.1","dns2=8.8.8.8","legacy_dns_alias=none",""}, "\n")
local wan_indicator="unknown"
local gateway = "mode=disabled\nphase=NORMAL\nadapter=unqualified\nconsecutive=0\nprobe=unknown\naction=none\nlast_sample=0\nfirst_sample=0\nfreshness=disabled\njournal=none\nrunning=no\nauto_ready=no\nauto_return=0\n"
package.loaded["luci.http"] = { formvalue = function(k) return form[k] end }
package.loaded["luci.sys"] = {
    exec = function(cmd)
        calls[#calls + 1] = cmd
        if fail then return "failed\n__AX53_RC:1\n" end
        if cmd:find("/usr/sbin/ax53-failover", 1, true) then
            if cmd:find("'wan-indicator'",1,true) then return wan_indicator .. "\n__AX53_RC:0\n" end
            if cmd:find("'network-profile'",1,true) then return network .. "\n__AX53_RC:0\n" end
            if cmd:find("'set-network-profile'",1,true) then network=network_saved; return network .. "\n__AX53_RC:0\n" end
            if cmd:find("'status'", 1, true) then return gateway .. "\n__AX53_RC:0\n" end
            if cmd:find("'set-observe'", 1, true) then gateway = gateway:gsub("mode=disabled", "mode=observe") end
            if cmd:find("'set-disabled'", 1, true) then gateway = gateway:gsub("mode=observe", "mode=disabled"):gsub("mode=auto", "mode=disabled") end
            if cmd:find("'set-auto'",1,true) then
                if gateway:find("auto_ready=no",1,true) then return "automatic policy not ready\n__AX53_RC:1\n" end
                gateway=gateway:gsub("mode=disabled","mode=auto")
            end
            if cmd:find("'set-auto-return'",1,true) then
                gateway=gateway:gsub("auto_return=[01]",cmd:find("'1'",1,true) and "auto_return=1" or "auto_return=0")
            end
            return "\n__AX53_RC:0\n"
        end
        if cmd:find("/etc/init.d/gateway-failover", 1, true) then
            if cmd:find("'start'",1,true) then gateway=gateway:gsub("running=no","running=yes") end
            if cmd:find("'stop'",1,true) then gateway=gateway:gsub("running=yes","running=no") end
            return "\n__AX53_RC:0\n"
        end
        if cmd:find("'physical-status'", 1, true) then return result .. "\n__AX53_RC:0\n" end
        if cmd:find("'status'", 1, true) then return result .. "\n__AX53_RC:0\n" end
        return "mock mutation\n__AX53_RC:0\n"
    end,
}
package.loaded["luci.model.controller"] = { _index = function(fn) return fn({operation="status"}) end }
assert(loadfile(arg[1]))()
local controller = assert(package.loaded["luci.controller.admin.managed_switch"])
local function invoke(body)
    calls = {}
    return controller.dispatch(body)
end
local function reject(body)
    assert(invoke(body).success == false)
    assert(#calls == 0, "invalid input reached CLI")
end
assert(invoke({operation="status"}).success)
result = status:gsub("wan_vid=4094\n", "")
assert(not invoke({operation="status"}).success, "missing status field accepted")
result = status:gsub("enabled=0\n", "enabled=0\nenabled=1\n")
assert(not invoke({operation="status"}).success, "duplicate status accepted")
result = "vlan|1|196639|196639\nvlan|2|65566|28\nvlan|3|0|0\nvlan|4|0|0\nvlan|5|0|0\nvlan|4094|3|1\nport|0|4094|0|0\nport|1|2|0|0\nport|2|2|0|0\nport|3|2|0|0\nport|4|2|0|0\nport|16|1|0|1\nport|17|1|0|0\ningress|1961|223\n"
local physical = result
local response = invoke({operation="physical"})
assert(response.success and response.data.ingress_raw==223 and response.data.qualification=="incomplete")
result = physical:gsub("ingress|1961|223\n", "")
assert(not invoke({operation="physical"}).success)
result = physical .. "ingress|1961|223\n"
assert(not invoke({operation="physical"}).success)
result = physical:gsub("ingress|1961|223", "ingress|1961|65536")
assert(not invoke({operation="physical"}).success)
result = status
reject({operation={"status","rollback"}})
reject({operation="not-supported"})
reject("not a table")
reject({operation="save", wan_vid={"4094"}})
reject({operation="save", wan_vid="0409"})
form = {wan_vid="4094"}
reject({operation="save"})
form = {}
assert(invoke({operation="apply"}).success)
assert(#calls == 2 and calls[1]:find("'activate'",1,true), "apply must be single mutation")
assert(invoke({operation="gateway_status"}).data.mode == "disabled")
gateway = "mode=auto\nphase=NORMAL\nadapter=unqualified\nconsecutive=0\nprobe=healthy\naction=none\nlast_sample=0\nfirst_sample=0\nfreshness=recent\njournal=stable:NORMAL\nrunning=no\nauto_ready=yes\nauto_return=0\n"
local incoherent_gateway = invoke({operation="gateway_status"})
assert(incoherent_gateway.success)
assert(incoherent_gateway.data.adapter == "unqualified" and incoherent_gateway.data.auto_ready == "yes")
gateway = "mode=disabled\nphase=NORMAL\nadapter=unqualified\nconsecutive=0\nprobe=unknown\naction=none\nlast_sample=0\nfirst_sample=0\nfreshness=disabled\njournal=none\nrunning=no\nauto_ready=no\nauto_return=0\n"
local saved_gateway = gateway
gateway = gateway:gsub("probe=unknown", "probe=ready") .. "dhcp_state=held\nrecovery_stage=failover-dns-only\n"
local st_held = invoke({operation="gateway_status"}).data
assert(st_held.probe == "ready" and st_held.dhcp_state == "held" and st_held.recovery_stage == "failover-dns-only")
gateway = saved_gateway .. "dhcp_state=bogus\n"
assert(not invoke({operation="gateway_status"}).success)
gateway = saved_gateway .. "recovery_stage=bogus\n"
assert(not invoke({operation="gateway_status"}).success)
gateway = saved_gateway
assert(invoke({operation="gateway_observe"}).data.mode == "observe")
assert(#calls == 3 and calls[2]:find("/etc/init.d/gateway-failover",1,true) and calls[2]:find("'start'",1,true))
assert(invoke({operation="gateway_disabled"}).data.mode == "disabled")
assert(not invoke({operation="gateway_auto"}).success)
gateway=gateway:gsub("auto_ready=no","auto_ready=yes"):gsub("adapter=unqualified","adapter=qualified")
assert(invoke({operation="gateway_auto"}).data.mode=="auto")
assert(invoke({operation="gateway_disabled"}).data.mode=="disabled")
fail = true
assert(not invoke({operation="apply"}).success, "CLI failure became success")
print("OK: Lua 5.1 controller input, status and transaction contracts")

fail = false
assert(invoke({operation="gateway_network"}).data.configured=="no")
local body={operation="gateway_network_save",revision="none",wan_ip="192.168.0.250",wan_prefix="24",upstream_gateway="192.168.0.1",primary_wan_observed="192.168.0.21",primary_dhcp_start="172.24.0.100",primary_dhcp_end="172.24.0.249",dhcp_start="172.24.0.60",dhcp_end="172.24.0.89",dns1="1.1.1.1",dns2="8.8.8.8",legacy_dns_alias="none"}
assert(invoke(body).data.wan_ip=="192.168.0.250")
assert(#calls==1 and calls[1]:find("'set-network-profile' 'none' '192.168.0.250' '24'",1,true))
assert(invoke({operation="gateway_network"}).data.configured=="yes")
for _,bad in ipairs({"192.168.0.999","192.168.0.025","192.168.0.250;bad","1.2.3.4\nfoo"}) do
    body.wan_ip=bad; reject(body)
end
body.wan_ip="192.168.0.250"; body.wan_prefix="31"; reject(body)
body.wan_prefix="24"; body.revision="bad"; reject(body)
network=network_saved.."wan_ip=192.168.0.250\n"
assert(not invoke({operation="gateway_network"}).success)
network=network_saved:gsub("dns1=1.1.1.1\n","")
assert(not invoke({operation="gateway_network"}).success)
print("OK: network profile controller validation and serialization")

for _,value in ipairs({"green","orange","unknown"}) do
    wan_indicator=value
    local r=invoke({operation="gateway_wan_indicator"})
    assert(r.success and r.data.indicator==value and r.data.physical_led=="stock")
    assert(#calls==1 and calls[1]:find("'wan-indicator'",1,true))
end
wan_indicator="green orange"
assert(not invoke({operation="gateway_wan_indicator"}).success)
fail=true
assert(not invoke({operation="gateway_wan_indicator"}).success)
print("OK: read-only WAN indicator controller and malformed response rejection")
