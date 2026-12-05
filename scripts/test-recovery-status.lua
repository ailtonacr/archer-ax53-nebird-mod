local file, fixture = arg[1], arg[2]
local f = assert(io.open(fixture)); local output = f:read("*a"); f:close()
package.preload["luci.http"] = function() return {formvalue=function() return nil end} end
package.preload["luci.sys"] = function() return {exec=function(cmd)
    if cmd:find("'physical-status'",1,true) then
        return [[vlan|1|196639|196639
vlan|2|65566|28
vlan|3|0|0
vlan|4|0|0
vlan|5|0|0
vlan|4094|3|1
port|0|4094|0|0
port|1|2|0|0
port|2|2|0|0
port|3|2|0|0
port|4|2|0|0
port|16|1|0|1
]].."\n__AX53_RC:0\n"
    end
    assert(cmd:find("'status'",1,true))
    return output.."\n__AX53_RC:0\n"
end} end
package.preload["luci.model.controller"] = function() return {} end
dofile(file)
local reply = luci.controller.admin.managed_switch.dispatch({operation="status"})
assert(reply.success)
local d=reply.data
assert(d.driver_readback=="unavailable" and d.driver_vlan=="" and d.driver_port=="")
assert(#d.linux_vlans==2 and d.linux_vlans[1].vid==2)
assert(#d.linux_bridges==1 and d.linux_bridges[1].iface=="eth1.2")
assert(#d.linux_links>=2)
print("OK: native status response separates Linux observations and unavailable ASIC")

local physical = luci.controller.admin.managed_switch.dispatch({operation="physical"})
assert(physical.success)
assert(physical.data.scope=="sampled" and physical.data.ingress=="unknown")
assert(#physical.data.vlans==6 and physical.data.vlans[1].members==196639)
assert(#physical.data.ports==6 and physical.data.ports[6].ptype==1)
print("OK: physical status response reflects real fixture and partial scope")
