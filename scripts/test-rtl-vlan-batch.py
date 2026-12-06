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
# Validate the actual scan() planning logic offline, with no driver, dmesg
# or runtime file access: extract the function and substitute only getters.
source=(root/"collect-rtl-vlan-batch.sh").read_text()
scan=source[source.index("scan() {"):source.index('\nexec 9<>')]
shell='''set -eu
scope=operational
full=1
control="$1"
scan_batch() { printf 'batch|%s|%s\n' "$1" "$2"; }
query_port() {
    case "$1" in pvid) echo '2|0';; ptype) echo 0;; ingress) echo 223;; accept) echo 4100;; esac
}
within_budget() { return 0; }
'''+scan+"\nscan\n"
for control in ("6","99","4093"):
    result=subprocess.run(["sh","-c",shell,"fixture",control],text=True,capture_output=True,check=True)
    assert [line for line in result.stdout.splitlines() if line.startswith("batch|")]==[
        "batch|1|5",f"batch|{control}|{control}","batch|4094|4094"],result
    assert len([line for line in result.stdout.splitlines() if line.startswith("port\t")])==7
    assert result.stdout.endswith("ingress\t223\naccept\t4100\n")
print("OK: strict ordered batch grammar, ring overlap, no partial output; synthetic fixtures only")
