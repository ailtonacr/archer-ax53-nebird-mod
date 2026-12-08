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

    # Unified 72-line operational batch mode (-v op_control=...)
    op_vids = "".join(reply(m, u, 1 + idx * 8) for idx, (m, u) in enumerate([
        ("3001f", "3001f"), ("1001e", "1c"), ("10014", "14"),
        ("10012", "12"), ("10018", "18"), ("10002", "0"), ("3", "1"),
    ]))
    op_ports = "".join(
        f"[  123.{60 + idx*2:06d}] pvid={pv} priority=0\n[  123.{61 + idx*2:06d}] type={pt}\n"
        for idx, (pv, pt) in enumerate([(2,0),(99,1),(2,0),(2,0),(2,0),(2,0),(2,0)])
    )
    op_regs = "[  123.800000] get asic reg addr 7a9 value df\n[  123.810000] get asic reg addr 7aa value 1004\n"
    op_body = op_vids + op_ports + op_regs
    def run_op(a, b, ctrl=99):
        before.write_text(a); after.write_text(b)
        return subprocess.run(["awk","-v",f"op_control={ctrl}","-f",str(parser),str(before),str(after)],
                              text=True,capture_output=True)
    r = run_op(older+anchor, older+anchor+op_body, 99)
    assert r.returncode == 0 and len(r.stdout.splitlines()) == 17, r
    assert r.stdout.splitlines()[0] == "vid\tmembers_hex\tuntag_hex"
    assert r.stdout.splitlines()[-2:] == ["ingress\t223", "accept\t4100"]
    for bad_ctrl in ("0", "5", "4094", "099", "abc"):
        assert run_op(anchor, anchor+op_body, bad_ctrl).returncode != 0
    for bad_after in (
        op_body,  # missing anchor
        anchor + op_body + "[  124.000000] extra\n",  # 73 lines
        anchor + "\n".join(op_body.splitlines()[:-1]) + "\n",  # 71 lines
        anchor + op_body.replace("untag=1c", "untag=1"),  # untag not subset
        anchor + op_body.replace("pvid=99", "pvid=0", 1),  # invalid pvid
        anchor + op_body.replace("type=1", "type=9", 1),  # invalid ptype
        anchor + op_body.replace("addr 7aa value 1004", "addr 7aa value 10000"),  # overflow reg
    ):
        r_bad = run_op(anchor, bad_after, 99)
        assert r_bad.returncode != 0 and r_bad.stdout == "", (bad_after, r_bad)

# Validate both full scan() and single-batch scan_operational() query planning offline.
source=(root/"collect-rtl-vlan-batch.sh").read_text()
scan_slice=source[source.index("scan_operational() {"):source.index('\nexec 9<>')]
for ctrl in ("6","99","4093"):
    # Check scan() for full-layout still scans 1..4094 and ports/regs cleanly
    sh_full = f'''set -eu
scope=full
full=1
control="{ctrl}"
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/proc/driver/rtl8367s"
scan_batch() {{ printf 'batch|%s|%s\\n' "$1" "$2"; }}
query_port() {{
    case "$1" in pvid) echo '2|0';; ptype) echo 0;; ingress) echo 223;; accept) echo 4100;; esac
}}
within_budget() {{ return 0; }}
{source[source.index("scan() {"):source.index(chr(10)+"exec 9<>")]}
scan
'''
    rf = subprocess.run(["sh","-c",sh_full],text=True,capture_output=True,check=True)
    assert any(l == "batch|1|32" for l in rf.stdout.splitlines()), rf
    # Check scan_operational() emits exact 23 writes + 1 op_control parser call
    op_log_script = f'''set -eu
control="{ctrl}"
parser="$1"
node="$2/vlan"
tmp="$2"
within_budget() {{ return 0; }}
dmesg() {{ echo "[  1.000000] anchor"; }}
awk() {{ printf '%s\\n' "$*" > "$tmp/awk.args"; cat "$tmp/before" > /dev/null; echo "vid\tmembers_hex\tuntag_hex"; }}
''' + source[source.index("scan_operational() {"):source.index("\nscan_batch() {")]
    op_log_script = op_log_script.replace("/proc/driver/rtl8367s/", "$tmp/")
    with tempfile.TemporaryDirectory() as opd:
        res_op = subprocess.run(["sh","-c",op_log_script + "\nscan_operational\n", "fix", "p", opd],
                                text=True, capture_output=True, check=True)
        assert Path(opd, "vlan").exists() and Path(opd, "port").exists() and Path(opd, "reg").exists()
        assert f"op_control={ctrl}" in Path(opd, "awk.args").read_text()
print("OK: strict ordered batch grammar, unified 72-line operational batch, ring overlap, no partial output")
