module("luci.controller.admin.managed_switch", package.seeall)

local http = require "luci.http"
local sys = require "luci.sys"
local controller = require "luci.model.controller"

local CLI = "/usr/sbin/ax53-switch"
local FAILOVER_CLI = "/usr/sbin/ax53-failover"

function index()
    entry({"admin", "managed_switch"}, call("_index"), "Switch / VLAN", 98).leaf = true
end

function _index()
    return controller._index(dispatch)
end

local function reply(data)
    return { success = true, data = data }
end

local function error_reply(code, message)
    return {
        success = false,
        errorcode = code,
        data = { error = message or code, code = code }
    }
end

local function scalar(value)
    if value == nil then return nil end
    local kind = type(value)
    if kind ~= "string" and kind ~= "number" then error("invalid parameter type") end
    local result = tostring(value)
    if #result > 128 or result:find("%c") then error("invalid parameter value") end
    return result
end

local function request_value(body, key)
    -- The stock transport may provide a decoded body or a form. Never mix
    -- sources within one request; reject arrays/objects rather than guessing.
    if body ~= nil then
        if type(body) ~= "table" then error("invalid request body") end
        return scalar(body[key])
    end
    return scalar(http.formvalue(key))
end

local function shell_quote(value)
    value = tostring(value or "")
    return "'" .. value:gsub("'", "'\\''") .. "'"
end

local function run_cli(args, executable)
    local parts = { executable or CLI }
    for i = 1, #args do parts[#parts + 1] = shell_quote(args[i]) end
    local cmd = table.concat(parts, " ")
    local output = sys.exec(cmd .. " 2>&1; printf '\\n__AX53_RC:%s\\n' $?") or ""
    local rc = tonumber(output:match("__AX53_RC:(%d+)%s*$")) or 1
    output = output:gsub("\n?__AX53_RC:%d+%s*$", "")
    return rc, output
end

local function parse_status_output(output)
    local data = {}
    local expected = { enabled=true, profile=true, wan_vid=true, lan_vid=true,
        trunk_port=true, access_ports=true, cpu_lan=true, cpu_wan=true,
        config=true, transition=true }
    data.linux_vlans, data.linux_bridges, data.linux_links = {}, {}, {}
    data.driver_readback = "unavailable"
    local vlan_raw, port_raw, section = {}, {}, "config"
    local sections = {
        ["--- rtl8367s/vlan ---"] = "vlan",
        ["--- rtl8367s/port ---"] = "port",
        ["--- linux/vlan ---"] = "linux_vlan",
        ["--- linux/bridge ---"] = "linux_bridge",
        ["--- linux/link ---"] = "linux_link"
    }
    for line in tostring(output):gmatch("[^\r\n]+") do
        if sections[line] then
            section = sections[line]
        elseif section == "vlan" then
            vlan_raw[#vlan_raw + 1] = line
        elseif section == "port" then
            port_raw[#port_raw + 1] = line
        elseif section == "linux_vlan" then
            local iface, vid, parent = line:match("^([%w_.:-]+)|(%d+)|([%w_.:-]+)$")
            if iface and tonumber(vid)>=1 and tonumber(vid)<=4094 then
                data.linux_vlans[#data.linux_vlans+1] = {iface=iface,vid=tonumber(vid),parent=parent}
            end
        elseif section == "linux_bridge" then
            local bridge, iface = line:match("^([%w_.:-]+)|([%w_.:-]+)$")
            if bridge then data.linux_bridges[#data.linux_bridges+1] = {bridge=bridge,iface=iface} end
        elseif section == "linux_link" then
            local iface, state = line:match("^([%w_.:-]+)|([%w_]+)$")
            if iface then data.linux_links[#data.linux_links+1] = {iface=iface,state=state} end
        elseif section == "config" then
            local key, value = line:match("^([%w_]+)=(.*)$")
            if key and expected[key] then
                if data[key] ~= nil then return nil, "duplicate status field" end
                if key == "enabled" or key == "wan_vid" or key == "lan_vid"
                    or key == "cpu_lan" or key == "cpu_wan" then
                    if not value:match("^%d+$") then return nil, "invalid numeric status" end
                    data[key] = tonumber(value)
                elseif key == "trunk_port" then
                    data.trunk_port = tonumber(value:match("^LAN([1-4])$"))
                    if not data.trunk_port then return nil, "invalid trunk status" end
                else
                    data[key] = value
                end
            end
        end
    end
    for key in pairs(expected) do
        if data[key] == nil or data[key] == "" then return nil, "missing status: " .. key end
    end
    if data.profile ~= "router-on-a-stick" or (data.transition ~= "idle" and data.transition ~= "pending" and data.transition ~= "deferred")
        or data.wan_vid < 1 or data.wan_vid > 4094 or data.lan_vid < 1 or data.lan_vid > 4094
        or data.wan_vid == data.lan_vid then return nil, "invalid status values" end
    for _, key in ipairs({"enabled", "cpu_lan", "cpu_wan"}) do
        if data[key] ~= 0 and data[key] ~= 1 then return nil, "invalid status flag" end
    end
    local seen = {}
    for port in data.access_ports:gmatch("%S+") do
        if not port:match("^[1-4]$") or seen[port] or tonumber(port) == data.trunk_port then
            return nil, "invalid access port status"
        end
        seen[port] = true
    end
    if not next(seen) then return nil, "empty access port status" end
    if (data.cpu_lan == 1 and data.lan_vid ~= 2) or (data.cpu_wan == 1 and data.wan_vid ~= 4094) then
        return nil, "invalid CPU VLAN status"
    end
    data.driver_vlan = table.concat(vlan_raw, "\n")
    data.driver_port = table.concat(port_raw, "\n")
    return data
end

local function current_status()
    local rc, output = run_cli({"status"})
    if rc ~= 0 then return nil, output ~= "" and output or "unable to read switch status" end
    return parse_status_output(output)
end

local function uint_value(body, name, min_value, max_value)
    local value = tostring(request_value(body, name) or "")
    if #value > 4 or not value:match("^[1-9]%d*$") then return nil, name .. " must be canonical numeric" end
    local number = tonumber(value)
    if not number or number < min_value or number > max_value then return nil, name .. " out of range" end
    return tostring(number)
end

local function bool_value(body, name)
    local value = tostring(request_value(body, name) or "")
    if value ~= "0" and value ~= "1" then return nil, name .. " must be 0 or 1" end
    return value
end

local function access_ports_value(body)
    local value = tostring(request_value(body, "access_ports") or "")
    local ports, seen = {}, {}
    for token in value:gmatch("%S+") do
        if not token:match("^[1-4]$") then return nil, "access_ports may contain only LAN ports 1..4" end
        if seen[token] then return nil, "access_ports contains a duplicate port" end
        seen[token] = true
        ports[#ports + 1] = token
    end
    if #ports == 0 then return nil, "at least one access port is required" end
    table.sort(ports)
    return table.concat(ports, " ")
end

local function gateway_status()
    -- Explicit UI qualification; normal CLI status is a lock-free snapshot.
    local rc, output = run_cli({"status", "--verify"}, FAILOVER_CLI)
    if rc ~= 0 then return nil, "gateway status unavailable" end
    local data, allowed = {}, {
        mode=true, phase=true, consecutive=true, probe=true, action=true,
        last_sample=true, first_sample=true, probe_duration_ms=true, suspect_elapsed_ms=true,
        monitor_interval_s=true, failure_threshold=true, recovery_threshold=true,
        adapter=true, journal=true, freshness=true, running=true, commissioned=true, auto_return=true,
        dhcp_state=true, recovery_stage=true,
    }
    for line in output:gmatch("[^\r\n]+") do
        local key, value = line:match("^([%w_]+)=(.*)$")
        if key and allowed[key] then
            if data[key] then return nil, "duplicate gateway status" end
            data[key] = value
        end
    end
    local modes = {disabled=true, observe=true, lab=true, auto=true}
    local phases = {NORMAL=true, SUSPECT=true, FAILOVER=true, RECOVERY=true, ERROR=true}
    if not modes[data.mode] or not phases[data.phase]
        or (data.adapter ~= "qualified" and data.adapter ~= "unqualified" and data.adapter ~= "unverified") then
        return nil, "invalid gateway status"
    end
    local freshness = {disabled=true, never=true, recent=true, stale=true}
    local probes = {unknown=true, healthy=true, ready=true, down=true, degraded=true, ["upstream-down"]=true,
        ["local-reachable"]=true, ["local-unreachable"]=true}
    local actions = {none=true, takeover=true, ["return"]=true, blocked=true}
    local journals = {none=true, ["stable:NORMAL"]=true, ["stable:FAILOVER"]=true,
        ["pending:takeover"]=true, ["pending:return"]=true}
    if not freshness[data.freshness] or not probes[data.probe] or not actions[data.action]
        or not journals[data.journal] or (data.running ~= "yes" and data.running ~= "no")
        or (data.commissioned ~= "yes" and data.commissioned ~= "no" and data.commissioned ~= "unknown")
        or (data.auto_return ~= "0" and data.auto_return ~= "1") then
        return nil, "invalid gateway status fields" end
    local dhcp_states = {active=true, held=true, off=true}
    local recovery_stages = {normal=true, ["failover-full"]=true, ["failover-dns-only"]=true, ["pending-recovery"]=true}
    if (data.dhcp_state ~= nil and not dhcp_states[data.dhcp_state])
        or (data.recovery_stage ~= nil and not recovery_stages[data.recovery_stage]) then
        return nil, "invalid gateway status fields" end
    local consecutive = data.consecutive
    if not consecutive or #consecutive > 4 or not consecutive:match("^%d+$") then
        return nil, "invalid sample field"
    end
    data.consecutive = tonumber(consecutive)
    local function monotonic_seconds(value)
        if not value or #value > 13 then return nil end
        local whole, fraction = value:match("^(%d+)%.?(%d*)$")
        if not whole or (#whole > 1 and whole:sub(1, 1) == "0") then return nil end
        if value:find("%.") and fraction == "" then return nil end
        if #fraction > 3 then return nil end
        return tonumber(value)
    end
    data.first_sample = monotonic_seconds(data.first_sample)
    data.last_sample = monotonic_seconds(data.last_sample)
    if data.first_sample == nil or data.last_sample == nil or data.first_sample > data.last_sample then
        return nil, "invalid sample chronology"
    end
    if data.probe_duration_ms ~= nil then
        if #data.probe_duration_ms > 5 or not data.probe_duration_ms:match("^%d+$") then
            return nil, "invalid probe duration"
        end
        data.probe_duration_ms = tonumber(data.probe_duration_ms)
    end
    for _, key in ipairs({"suspect_elapsed_ms", "monitor_interval_s", "failure_threshold", "recovery_threshold"}) do
        local value = data[key]
        if value ~= nil then
            if #value > 9 or not value:match("^%d+$") then return nil, "invalid monitor policy field" end
            data[key] = tonumber(value)
        end
    end
    return data
end

local function op_gateway_status()
    local data, err = gateway_status()
    if not data then return error_reply("gateway_status_failed", err) end
    return reply(data)
end

-- The UI represents a fresh qualified observation, not the physical LED.
-- Never start/stop switch_led or run ledcli from this endpoint.
local function op_gateway_wan_indicator()
    local rc, output = run_cli({"wan-indicator"}, FAILOVER_CLI)
    if rc~=0 then return error_reply("wan_indicator_failed","WAN health unavailable") end
    local value=output:match("^%s*(%a+)%s*$")
    if value~="green" and value~="orange" and value~="unknown" then
        return error_reply("wan_indicator_failed","invalid WAN indicator")
    end
    return reply({indicator=value,physical_led="stock"})
end

local function op_gateway_policy(command)
    local rc, output = run_cli({command}, FAILOVER_CLI)
    if rc ~= 0 then return error_reply("gateway_policy_failed", output) end
    -- Policy is already committed; do not claim the runner started if the
    -- vendor init call fails. The operator can retry/disable explicitly.
    local service_action = command == "set-disabled" and "stop" or "start"
    local service_rc, service_output = run_cli({service_action}, "/etc/init.d/gateway-failover")
    if service_rc ~= 0 then return error_reply("gateway_service_failed", "policy saved; service action failed: " .. service_output) end
    local data, err = gateway_status()
    if not data then return error_reply("gateway_status_failed", err) end
    local expected_mode = command == "set-auto" and "auto" or (command == "set-observe" and "observe" or "disabled")
    local expected_running = command == "set-disabled" and "no" or "yes"
    if data.mode ~= expected_mode or data.running ~= expected_running then
        return error_reply("gateway_service_failed", "policy saved; observer postcondition not verified")
    end
    return reply(data)
end

local network_keys = {"wan_ip", "wan_prefix", "upstream_gateway", "primary_wan_observed",
    "primary_dhcp_start", "primary_dhcp_end", "dhcp_start", "dhcp_end", "dns1", "dns2", "legacy_dns_alias"}

local function network_value(key, value)
    if type(value) ~= "string" or #value > 15 then return false end
    if (key == "wan_ip" or key == "wan_prefix" or key == "upstream_gateway") and value == "dhcp" then
        return true
    end
    if key == "wan_prefix" then
        return value:match("^[1-9]%d?$") and tonumber(value)>=8 and tonumber(value)<=30
    end
    if key == "primary_wan_observed" and value == "none" then return true end
    if key == "legacy_dns_alias" then return value == "none" or value == "172.24.0.53" end
    local a,b,c,d=value:match("^(%d+)%.(%d+)%.(%d+)%.(%d+)$")
    if not a then return false end
    for _,part in ipairs({a,b,c,d}) do
        if #part>3 or (#part>1 and part:sub(1,1)=="0") or tonumber(part)>255 then return false end
    end
    return true
end

local function network_revision(value)
    return type(value)=="string" and (value=="none" or (#value==64 and value:match("^[0-9a-f]+$")))
end

local function network_response(output)
    local allowed, data = {configured=true,revision=true}, {}
    for _,k in ipairs(network_keys) do allowed[k]=true end
    for line in output:gmatch("[^\r\n]+") do
        local k,v=line:match("^([%w_]+)=(.*)$")
        if not k or not allowed[k] or data[k]~=nil then return nil end
        if k=="revision" then
            if not network_revision(v) then return nil end
        elseif k~="configured" and not network_value(k,v) then return nil end
        data[k]=v
    end
    if not network_revision(data.revision) then return nil end
    if data.configured=="no" and data.revision=="none" then
        for _,k in ipairs(network_keys) do if data[k]~=nil then return nil end end
    elseif data.configured=="yes" and data.revision~="none" then
        for _,k in ipairs(network_keys) do if data[k]==nil then return nil end end
    else return nil end
    return data
end

local function op_network_profile(body, save)
    local args = {save and "set-network-profile" or "network-profile"}
    if save then
        local revision=request_value(body,"revision")
        if not network_revision(revision) then return error_reply("bad_request","invalid profile revision") end
        args[#args+1]=revision
        for _,k in ipairs(network_keys) do
            local value=request_value(body,k)
            if not network_value(k,value) then return error_reply("bad_request","invalid "..k) end
            args[#args+1]=value
        end
    end
    local rc,output=run_cli(args,FAILOVER_CLI)
    if rc~=0 then return error_reply("network_profile_failed",output) end
    local data=network_response(output)
    if not data or (save and data.configured~="yes") then return error_reply("network_profile_failed","invalid profile response") end
    return reply(data)
end

local function op_gateway_auto_return(value)
    local rc, output = run_cli({"set-auto-return", value}, FAILOVER_CLI)
    if rc ~= 0 then return error_reply("gateway_policy_failed", output) end
    return op_gateway_status()
end

local function op_status()
    local status, err = current_status()
    if not status then return error_reply("status_failed", err) end
    return reply(status)
end

local function op_physical()
    local rc, output = run_cli({"physical-status"})
    if rc ~= 0 then return error_reply("physical_read_failed", output) end
    local vlans, ports, seenV, seenP = {}, {}, {}, {}
    local ingress_raw
    for line in output:gmatch("[^\r\n]+") do
        local v,m,u = line:match("^vlan|(%d+)|(%d+)|(%d+)$")
        local p,vid,priority,ptype = line:match("^port|(%d+)|(%d+)|(%d+)|(%d+)$")
        local raw = line:match("^ingress|1961|(%d+)$")
        if v then
            v,m,u=tonumber(v),tonumber(m),tonumber(u)
            if v<1 or v>4094 or m>4294967295 or u>4294967295 or seenV[v] then return error_reply("invalid_physical_response") end
            seenV[v]=true
            vlans[#vlans+1]={vid=v,members=m,untag=u}
        elseif p then
            p,vid,priority,ptype=tonumber(p),tonumber(vid),tonumber(priority),tonumber(ptype)
            if not (p<=4 or p==16 or p==17) or vid<1 or vid>4094 or priority>7 or ptype>2 or seenP[p] then return error_reply("invalid_physical_response") end
            seenP[p]=true
            ports[#ports+1]={port=p,pvid=vid,priority=priority,ptype=ptype}
        elseif raw then
            raw=tonumber(raw)
            if ingress_raw~=nil or raw>65535 then return error_reply("invalid_physical_response") end
            ingress_raw=raw
        else return error_reply("invalid_physical_response") end
    end
    if #vlans<5 or #vlans>7 or #ports~=7 or ingress_raw==nil then return error_reply("incomplete_physical_response") end
    for v=1,5 do if not seenV[v] then return error_reply("incomplete_physical_response") end end
    return reply({scope="sampled", correlation="best_effort", ingress="raw_only", ingress_register=1961, ingress_raw=ingress_raw, qualification="incomplete", vlans=vlans, ports=ports})
end

local function op_save(body)
    local wan_vid, err = uint_value(body, "wan_vid", 1, 4094)
    if not wan_vid then return error_reply("bad_request", err) end
    local lan_vid
    lan_vid, err = uint_value(body, "lan_vid", 1, 4094)
    if not lan_vid then return error_reply("bad_request", err) end
    if lan_vid == wan_vid then return error_reply("bad_request", "WAN and LAN VLAN IDs must differ") end

    local trunk_port
    trunk_port, err = uint_value(body, "trunk_port", 1, 4)
    if not trunk_port then return error_reply("bad_request", err) end
    local access_ports
    access_ports, err = access_ports_value(body)
    if not access_ports then return error_reply("bad_request", err) end
    for token in access_ports:gmatch("%S+") do
        if token == trunk_port then return error_reply("bad_request", "trunk port cannot also be an access port") end
    end

    local cpu_lan
    cpu_lan, err = bool_value(body, "cpu_lan")
    if not cpu_lan then return error_reply("bad_request", err) end
    local cpu_wan
    cpu_wan, err = bool_value(body, "cpu_wan")
    if not cpu_wan then return error_reply("bad_request", err) end

    if cpu_lan == "1" and lan_vid ~= "2" then
        return error_reply("bad_request", "LAN VLAN must remain 2 while CPU/LAN management is enabled")
    end
    if cpu_wan == "1" and wan_vid ~= "4094" then
        return error_reply("bad_request", "WAN VLAN must remain 4094 while CPU/WAN membership is enabled")
    end

    local rc, output = run_cli({"configure", wan_vid, lan_vid, trunk_port, access_ports, cpu_lan, cpu_wan})
    if rc ~= 0 then return error_reply("save_failed", output ~= "" and output or "configuration rejected") end

    local status, status_err = current_status()
    if not status then return error_reply("status_failed", status_err) end
    status.message = output
    return reply(status)
end

local function op_simple(command)
    local rc, output = run_cli({command})
    if rc ~= 0 then return error_reply(command .. "_failed", output ~= "" and output or (command .. " failed")) end
    local status, status_err = current_status()
    if not status then return error_reply("status_failed", status_err) end
    status.message = output
    return reply(status)
end

local function op_apply()
    -- Single CLI transaction; backend owns serialization and intent journal.
    return op_simple("activate")
end

function dispatch(body)
    local ok, result = pcall(function()
        local operation = request_value(body, "operation") or "status"
        if operation == "status" then return op_status()
        elseif operation == "physical" then return op_physical()
        elseif operation == "gateway_status" then return op_gateway_status()
        elseif operation == "gateway_wan_indicator" then return op_gateway_wan_indicator()
        elseif operation == "gateway_network" then return op_network_profile(body,false)
        elseif operation == "gateway_network_save" then return op_network_profile(body,true)
        elseif operation == "gateway_auto" then return op_gateway_policy("set-auto")
        elseif operation == "gateway_auto_return_on" then return op_gateway_auto_return("1")
        elseif operation == "gateway_auto_return_off" then return op_gateway_auto_return("0")
        elseif operation == "gateway_manual_return" then
            local rc, output = run_cli({"manual-return"}, FAILOVER_CLI)
            if rc ~= 0 then return error_reply("gateway_return_failed", output) end
            return op_gateway_status()
        elseif operation == "gateway_observe" then return op_gateway_policy("set-observe")
        elseif operation == "gateway_disabled" then return op_gateway_policy("set-disabled")
        elseif operation == "save" then return op_save(body)
        elseif operation == "enable" then return op_apply()
        elseif operation == "disable" then return op_simple("disable")
        elseif operation == "apply" then return op_apply()
        elseif operation == "rollback" then return op_simple("rollback")
        else return error_reply("bad_request", "unknown operation") end
    end)
    if not ok then return error_reply("bad_request", "invalid request or controller failure") end
    return result
end
