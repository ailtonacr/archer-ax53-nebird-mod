#!/usr/bin/env python3
"""Test candidate complete snapshot conversion, never run the hardware collector."""
from pathlib import Path
import os
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
SCRIPTS = ROOT / "scripts"
LIB = ROOT / "mods/020-managed-switch-files/usr/lib"
PARSER = SCRIPTS / "rtl-snapshot.awk"
POLICY = LIB / "gateway-failover/rtl-readback.awk"
PORT_PARSER = LIB / "managed-switch/rtl-log.awk"


def run(*args, data=""):
    return subprocess.run([os.environ.get("AX53_TEST_AWK", "awk"), *map(str, args)], input=data, text=True, capture_output=True)


def snapshot(mode="primary"):
    masks = {2: (65566, 28), 99: (65538, 0), 4094: (3, 1)}
    if mode == "fallback":
        masks[2] = (65564, 28)
        masks[4094] = (65537, 1)
    if mode == "stock":
        masks = {1: (0x3001f, 0x3001f), 2: (0x1001e, 0x1c), 4094: (3, 1)}
    rows = ["vid\tmembers_hex\tuntag_hex"]
    for vid in range(1, 4095):
        m,u = masks.get(vid, (0,0))
        rows.append(f"{vid}\t{m:x}\t{u:x}")
    for port in (0,1,2,3,4,16,17):
        pv = 4094 if port == 0 else 1 if port == 17 else 99 if port == 1 and mode == "fallback" else 2
        pt = int(port == 16 or (port == 1 and mode != "stock"))
        rows.append(f"port\t{port}\t{pv}\t0\t{pt}")
    rows += ["ingress\t223", "accept\t4096" if mode == "stock" else "accept\t4100"]
    return "\n".join(rows)+"\n"


class Snapshot(unittest.TestCase):
    def test_primary_and_fallback_complete_contract(self):
        for mode in ("primary", "fallback"):
            raw = snapshot(mode)
            r = run("-f", PARSER, data=raw)
            self.assertEqual(r.returncode, 0, r.stderr)
            self.assertEqual(len(r.stdout.splitlines()), 4103)
            self.assertEqual(run("-v", "require_full=1", "-v", "control=99", "-v", f"mode={mode}", "-f", POLICY, data=r.stdout).returncode, 0)

    def test_stock_residual_vlan_is_not_qualified(self):
        r = run("-f", PARSER, data=snapshot("stock"))
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("1 196639 196639\n", r.stdout)
        self.assertNotEqual(run("-v", "require_full=1", "-v", "control=99", "-v", "mode=primary", "-f", POLICY, data=r.stdout).returncode, 0)

    def test_reject_invalid_or_incomplete_snapshot_without_output(self):
        base = snapshot()
        for bad in (
            base.replace("100\t0\t0\n", "", 1),
            base.replace("100\t0\t0\n", "101\t0\t0\n", 1),
            base.replace("100\t0\t0\n", "100\t20\t0\n", 1),
            base.replace("100\t0\t0\n", "100\t1\t2\n", 1),
            base.replace("port\t17\t1\t0\t0\n", ""),
            base.replace("port\t17\t1\t0\t0\n", "port\t16\t1\t0\t0\n"),
            base.replace("port\t0\t4094", "port\t00\t4094"),
            base.replace("port\t16\t2\t0\t1", "port\t16\t2\t0\t2"),
            base.replace("accept\t4100", "accept\t4096"),
            base.replace("ingress\t223", "ingress\t65535"),
            base+"extra\n",
        ):
            with self.subTest(tail=bad[-100:]):
                r = run("-f", PARSER, data=bad)
                self.assertNotEqual(r.returncode, 0)
                self.assertEqual(r.stdout, "")

    def test_exact_raw_state_classifier(self):
        stock = snapshot("stock").replace("port\t16\t2\t0\t1", "port\t16\t1\t0\t1")
        cleared = stock.replace("1\t3001f\t3001f\n", "1\t0\t0\n")
        tagged = cleared.replace("port\t1\t2\t0\t0", "port\t1\t2\t0\t1").replace("accept\t4096", "accept\t4100")
        primary = tagged.replace("\n99\t0\t0\n", "\n99\t10002\t0\n")
        wan_fenced = primary.replace("4094\t3\t1", "4094\t1\t1")
        lan_fenced = wan_fenced.replace("2\t1001e\t1c", "2\t1001c\t1c")
        fenced = lan_fenced.replace("port\t1\t2\t0\t1", "port\t1\t99\t0\t1")
        fallback = fenced.replace("4094\t1\t1", "4094\t10001\t1")
        wan_test = fenced.replace("4094\t1\t1", "4094\t3\t1")
        wan_test_pvid = wan_test.replace("port\t1\t99\t0\t1", "port\t1\t2\t0\t1")
        def classify(raw, control=99):
            return run("-v","classify=1","-v",f"control={control}","-f",PARSER,data=raw)
        def scoped(raw, control=99):
            lines=raw.splitlines()
            return "\n".join([lines[0],*([lines[v] for v in (1,2,3,4,5,control,4094)]),*lines[4095:]])+"\n"
        def classify_scoped(raw, control=99):
            return run("-v","scope=operational","-v","classify=1","-v",f"control={control}","-f",PARSER,data=raw)
        for mode,raw in zip(("stock","vid1-cleared","vid1-tagged","primary","wan-fenced","lan-fenced","fenced","fallback","wan-test","wan-test-pvid"),(stock,cleared,tagged,primary,wan_fenced,lan_fenced,fenced,fallback,wan_test,wan_test_pvid)):
            with self.subTest(mode=mode):
                r=classify(raw)
                self.assertEqual((r.returncode,r.stdout),(0,mode+"\n"),r.stderr)
                short=scoped(raw)
                self.assertEqual(len(short.splitlines()),17)
                r=classify_scoped(short)
                self.assertEqual((r.returncode,r.stdout),(0,mode+"\n"),r.stderr)
                self.assertNotEqual(classify(short).returncode,0)
                self.assertNotEqual(classify_scoped(raw).returncode,0)
        # Omitted VLANs are NOT inferred to be empty. Only audit scope can
        # see unexpected VID100; the seven-VID observation has no authority.
        unexpected=primary.replace("\n100\t0\t0\n","\n100\t1\t1\n")
        self.assertNotEqual(classify(unexpected).returncode,0)
        self.assertEqual(classify_scoped(scoped(unexpected)).stdout,"primary\n")
        short=scoped(primary)
        for bad in (short.replace("3\t0\t0\n",""),short.replace("3\t0\t0\n","3\t1\t1\n"),
                    short.replace("3\t0\t0\n","4\t0\t0\n"),short.replace("99\t10002\t0","100\t10002\t0"),
                    short.replace("port\t16\t1\t0\t1","port\t16\t1\t1\t1"),
                    short.replace("accept\t4100","accept\t4096"),short.replace("ingress\t223","ingress\t479"),
                    short+"100\t0\t0\n"):
            r=classify_scoped(bad)
            self.assertEqual(r.stdout,"")
            self.assertNotEqual(r.returncode,0)
        self.assertNotEqual(run("-v","scope=operational","-v","control=99","-f",PARSER,data=short).returncode,0)
        for bad in (primary.replace("port\t16\t1\t0\t1","port\t16\t1\t1\t1"),
                    primary.replace("ingress\t223","ingress\t479"),
                    primary.replace("accept\t4100","accept\t5124"),
                    primary.replace("\n100\t0\t0\n","\n100\t1\t1\n"),
                    primary.replace("port\t16\t1\t0\t1","port\t16\t2\t0\t1"),
                    primary[:-20]):
            r=classify(bad)
            self.assertNotEqual(r.returncode,0)
            self.assertEqual(r.stdout,"")
        for vid in (1,2,3,4,5,4094):
            self.assertNotEqual(classify(primary,vid).returncode,0)

    def test_operational_dispatch_classifies_once_and_rejects_unknown(self):
        source=(LIB/"gateway-failover/board-qualification").read_text()
        funcs=source[source.index("layout_state() {"):source.index("control_matches() {")]
        with tempfile.TemporaryDirectory() as tmp:
            reader=Path(tmp)/"rtl-readback"
            reader.write_text("#!/bin/sh\n[ \"$1:$2\" = classify:99 ] || exit 1\nprintf '%s\\n' call >> \"$LIB/calls\"\nprintf '%s\\n' \"$STATE\"\n")
            reader.chmod(0o755)
            for state, expected, ok in (("primary","primary fenced fallback",True),
                                         ("fallback","primary fenced fallback",True),
                                         ("vid1-tagged","unarmed",True),
                                         ("wan-test","primary fallback",False),
                                         ("unknown","primary fallback",False)):
                calls=Path(tmp)/"calls"
                if calls.exists(): calls.unlink()
                cmd=f'LIB="$1"; GF_CONTROL_VID=99; export LIB STATE; STATE="$2"\n{funcs}\nlayout_matches {expected}'
                r=subprocess.run(["sh","-c",cmd,"fixture",tmp,state],capture_output=True,text=True)
                self.assertEqual(r.returncode==0,ok,r.stderr)
                self.assertEqual(calls.read_text().splitlines(),["call"])

    def test_reader_dispatch_uses_raw_observation_and_requires_owner(self):
        # Private fixture only: neither real collector nor driver is run.
        # The mock ownership executable exists exclusively in this test.
        import shutil
        source=LIB/"gateway-failover"
        with tempfile.TemporaryDirectory() as tmp:
            root=Path(tmp)
            for name in ("rtl-readback","process-lock.sh"):
                shutil.copy2(source/name,root/name)
            shutil.copy2(PARSER,root/"rtl-snapshot.awk")
            raw=snapshot().replace("port\t16\t2\t0\t1","port\t16\t1\t0\t1")
            lines=raw.splitlines()
            scoped="\n".join([lines[0],*[lines[v] for v in (1,2,3,4,5,99,4094)],*lines[4095:]])+"\n"
            (root/"capture").write_text(scoped)
            collector=root/"rtl-full-diagnostic"
            collector.write_text('''#!/bin/sh
[ "$#" -eq 7 ] && [ "$3" = --operational-layout ] && [ "$7" = 99 ] || exit 1
case "$1:$6" in --confirmed-local-lab:10|--scoped-observation:7) ;; *) exit 1;; esac
printf '%s\n' "$1" >> "$GF_LIB_ROOT/calls"
cat "$GF_LIB_ROOT/capture"
[ ! -e "$GF_LIB_ROOT/collector-fail" ]
''')
            collector.chmod(0o755)
            env={**os.environ,"GF_LIB_ROOT":tmp,"GF_RUN_ROOT":tmp}
            def invoke(*args, lock=True):
                cmd='set -eu; . "$GF_LIB_ROOT/process-lock.sh"; '
                if lock:
                    cmd+="gf_lock_acquire \"$GF_RUN_ROOT/ax53-network.lock\" \"$GF_RUN_ROOT/maintenance\"; trap 'gf_lock_release \"$GF_RUN_ROOT/ax53-network.lock\"' EXIT; "
                cmd+='sh "$GF_LIB_ROOT/rtl-readback" "$@"'
                return subprocess.run(["sh","-c",cmd,"fixture",*args],env=env,text=True,capture_output=True)
            r=invoke("classify","99")
            self.assertNotEqual(r.returncode,0)
            self.assertEqual(r.stdout,"")
            self.assertFalse((root/"calls").exists())
            r=invoke("observe","99","10","--confirmed-local-lab")
            self.assertEqual((r.returncode,r.stdout),(0,"observed_state=primary\nscope=operational\nqualification=INCOMPLETE\n"),r.stderr)
            owner=root/"rtl-ownership"
            owner.write_text('''#!/bin/sh
[ "$#" -eq 10 ] && [ "$1:$2" = with-readback:99 ] || exit 1
[ ! -e "$GF_LIB_ROOT/owner-fail" ] || exit 1
shift 2
"$@"
''')
            owner.chmod(0o755)
            r=invoke("classify","99",lock=False)
            self.assertNotEqual(r.returncode,0)
            self.assertEqual(r.stdout,"")
            r=invoke("classify","99")
            self.assertEqual((r.returncode,r.stdout),(0,"primary\n"),r.stderr)
            self.assertEqual(invoke("primary","99").returncode,0)
            self.assertNotEqual(invoke("fallback","99").returncode,0)
            self.assertEqual((root/"calls").read_text().splitlines(),["--confirmed-local-lab"]+["--scoped-observation"]*3)
            for failure in ("owner-fail","collector-fail"):
                (root/failure).touch()
                r=invoke("classify","99")
                self.assertNotEqual(r.returncode,0)
                self.assertEqual(r.stdout,"")
                (root/failure).unlink()
            for bad in ("primary\n",scoped.replace("3\t0\t0\n",""),raw):
                (root/"capture").write_text(bad)
                r=invoke("classify","99")
                self.assertNotEqual(r.returncode,0)
                self.assertEqual(r.stdout,"")
            owner.unlink()
            owner.symlink_to(collector)
            r=invoke("classify","99")
            self.assertNotEqual(r.returncode,0)
            self.assertEqual(r.stdout,"")
            for vid in ("1","5","4094","099","x"):
                self.assertNotEqual(invoke("classify",vid).returncode,0)

    def test_correlated_accept_register_response(self):
        with tempfile.TemporaryDirectory() as tmp:
            before, after = Path(tmp)/"before", Path(tmp)/"after"
            anchor = "[  123.000000] prior line\n"
            before.write_text(anchor)
            after.write_text(anchor+"[  123.000001] get asic reg addr 7aa value 1004\n")
            r=run("-v","kind=accept","-f",PORT_PARSER,before,after)
            self.assertEqual((r.returncode,r.stdout),(0,"4100\n"))
            for suffix in ("get asic reg addr 7a9 value 1004","get asic reg addr 7aa value 10000","get asic reg addr 7aa value bogus"):
                after.write_text(anchor+"[  123.000001] "+suffix+"\n")
                r=run("-v","kind=accept","-f",PORT_PARSER,before,after)
                self.assertNotEqual(r.returncode,0)
                self.assertEqual(r.stdout,"")


if __name__ == "__main__":
    unittest.main()
