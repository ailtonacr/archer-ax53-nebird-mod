#!/usr/bin/env python3
"""Exercise the exact batch parser with synthetic logs; never invoke collector."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parent
parser = root / "rtl-vlan-batch.awk"
subprocess.run(["sh", "-n", str(root / "collect-rtl-vlan-batch.sh")], check=True)
anchor = "[  123.000000] unique previous line\n"
older = "[  122.000000] older line\n"
def reply(m, u, offset):
    fields = [f"mbr={m}", f"untag={u}", "fid_msti=0", "envlanpol=0",
              "ivl_en=1", "meteridx=0", "vbpen=0", "vbpri=0"]
    return "".join(f"[  123.{offset+i:06d}] {s}\n" for i,s in enumerate(fields))
valid = reply("3001f","3001f",1) + reply("1001e","1c",9)
with tempfile.TemporaryDirectory() as tmp:
    before, after = Path(tmp)/"before", Path(tmp)/"after"
    def run(a,b,first=1,last=2):
        before.write_text(a); after.write_text(b)
        return subprocess.run(["awk","-v",f"first={first}","-v",f"last={last}","-f",str(parser),str(before),str(after)],
                              text=True,capture_output=True)
    for b in (anchor+valid,older+anchor+valid):
        r=run(older+anchor,b)
        assert r.returncode==0 and r.stdout=="1\t3001f\t3001f\n2\t1001e\t1c\n",r
    for a,b in ((anchor,valid),(anchor+anchor,anchor+valid),(anchor,anchor+anchor+valid),
                (anchor,anchor+valid+"[  124.000000] extra\n"),(anchor,anchor+valid.replace("untag=1c","untag=1")),
                (anchor,anchor+valid.replace("mbr=1001e","mbr=bogus")),(anchor,anchor+valid.replace("fid_msti=0","wrong=0",1)),
                (anchor,anchor+valid.splitlines(keepends=True)[0]),(anchor,anchor+valid+reply("0","0",17))):
        r=run(a,b)
        assert r.returncode!=0 and r.stdout=="",(a,b,r)
    for first,last in ((0,1),(2,1),(1,33),(4094,4095)):
        assert run(anchor,anchor+valid,first,last).returncode!=0
print("OK: strict ordered batch grammar, ring overlap, no partial output; synthetic fixtures only")
