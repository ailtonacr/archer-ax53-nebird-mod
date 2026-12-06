"""Offline tests for full VLAN inventory framing and safety interpretation."""
import importlib.util
from pathlib import Path
spec = importlib.util.spec_from_file_location("inventory", Path(__file__).with_name("verify-rtl-vlan-inventory.py"))
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
entries = {1: ("3001f", "3001f"), 2: ("1001e", "1c"), 4094: ("3", "1")}
rows = [module.HEADER] + [
    f"{v}\t{entries.get(v, ('0','0'))[0]}\t{entries.get(v, ('0','0'))[1]}"
    for v in range(1, 4095)
]
def data(lines):
    return ("\n".join(lines)+"\n").encode()
r = module.analyze(data(rows))
assert r["inventory_complete"] and r["vlan_count"] == 4094
assert r["empty_count"] == 4091 and r["wan_access_shared_vids"] == [1]
assert not r["atomic_snapshot"] and not r["traffic_isolation_proven"]
assert r["qualification"] == "INCOMPLETE"
for bad in (rows[:-1], rows[:9]+[rows[8]]+rows[10:],
            rows[:2]+["2\t0\t1"]+rows[3:],
            rows[:3]+["3\tzz\t0"]+rows[4:]):
    try:
        module.analyze(data(bad))
    except ValueError:
        pass
    else:
        raise AssertionError("invalid data accepted")
changed = rows[:]
changed[3] = "3\t80000000\t0"
assert module.analyze(data(changed))["unexpected_port_bits_vids"] == [3]
print("OK: full inventory validates every VID, detects shared WAN/access, rejects malformed or incomplete input; never qualifies failover")
