local file, fixture = arg[1], arg[2]
local f = assert(io.open(fixture)); local output = f:read("*a"); f:close()
package.preload["luci.http"] = function() return {formvalue=function() return nil end} end
package.preload["luci.sys"] = function() return {exec=function(cmd)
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
