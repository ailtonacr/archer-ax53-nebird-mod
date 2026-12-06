"""Regression fixtures from AX53 v1 1.7.1-switch Build 2 kernel log."""
import pathlib, subprocess, tempfile

parser = pathlib.Path("mods/020-managed-switch-files/usr/lib/managed-switch/rtl-log.awk").resolve()
old = ["[  104.555515] S99zzzzboot_don (1207): drop_caches: 3",
       "[ 2890.860353] previous message"]
actual = ["[ 2925.950490] mbr=1001e",
          "[ 2925.950512] untag=1c",
          "[ 2925.951765] fid_msti=0",
          "[ 2925.954366] envlanpol=47776",
          "[ 2925.956216] ivl_en=1",
          "[ 2925.958860] meteridx=36674",
          "[ 2925.961315] vbpen=47856",
          "[ 2925.963823] vbpri=36674"]
def check(before, after, kind, expected=None):
    with tempfile.TemporaryDirectory() as d:
        a,b=pathlib.Path(d)/"before",pathlib.Path(d)/"after"
        a.write_text("\n".join(before)+"\n")
        b.write_text("\n".join(after)+"\n")
        result=subprocess.run(["awk","-v","kind="+kind,"-f",str(parser),str(a),str(b)],capture_output=True,text=True)
        if expected is None:
            assert result.returncode != 0 and not result.stdout, result
        else:
            assert result.returncode == 0 and result.stdout.strip() == expected, result
check(old, old+actual, "vlan", "65566|28")
check(old, old[1:]+actual, "vlan", "65566|28")
check(old, old+["[ 2959.415198] mbr=3001f","[ 2959.415228] untag=3001f"]+actual[2:], "vlan","196639|196639")
check(old, old+["[ 2925.974668] pvid=4094 priority=0"],"pvid","4094|0")
check(old, old+["[ 2926.090021] type=1"],"ptype","1")
check(old, old+actual+["[ 2925.999999] unknown message"],"vlan")
check(old, actual,"vlan")
check(old, old+actual[:2],"vlan")
check(old, old+[actual[0],"[ 2925.950512] untag=ffffffff"]+actual[2:],"vlan")
check(old, old+old+actual,"vlan")
check(old, old+["[ 2925.974668] pvid=4095 priority=0"],"pvid")
check(old, old+["[11377.670536]  get asic reg addr 7a9 value df"],"ingress","223")
check(old, old+["[11377.670536]  get asic reg addr 7a8 value df"],"ingress")
check(old, old+["[11377.670536]  get asic reg addr 7a9 value 10000"],"ingress")
check(old, old+["[11377.670536]  get asic reg addr 7a9 value df"]*2,"ingress")
check(old, old+["[11377.670536]  set asic reg addr 7a9 value df"],"ingress")
print("OK: physical getter parser accepts exact fresh records, rejects ambiguity/truncation/invalid masks")
