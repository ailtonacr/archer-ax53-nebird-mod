#!/usr/bin/env python3
import importlib.util
from pathlib import Path
import unittest
import hashlib

HERE=Path(__file__).resolve().parent
def load(name,path):
    spec=importlib.util.spec_from_file_location(name,path)
    module=importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module
p=load("plan",HERE/"plan-rtl-vid1.py")
fixture=load("snapshot",HERE/"test-rtl-snapshot.py")

class Plan(unittest.TestCase):
    def setUp(self):
        # Match the previously measured stock PVID of CPU16.
        self.raw=fixture.snapshot("stock").replace("port\t16\t2\t0\t1","port\t16\t1\t0\t1").encode()
    def test_exact_targets_and_rollback(self):
        result=p.plan(self.raw,99)
        self.assertEqual(result["source_sha256"],hashlib.sha256(self.raw).hexdigest())
        self.assertEqual(result["qualification"],"INCOMPLETE")
        self.assertEqual(result["target_changes"][0]["after"],[0,0])
        self.assertEqual(result["rollback_targets"][-1]["after"],[0x3001f,0x3001f])
        self.assertEqual(result["unchanged"]["vlan:4094"],[3,1])
    def test_unknown_state_rejected(self):
        for raw in (self.raw.replace(b"100\t0\t0\n",b"100\t1\t1\n"),
                    self.raw.replace(b"1\t3001f\t3001f",b"1\t1\t1"),
                    self.raw.replace(b"port\t17\t1\t0\t0",b"port\t17\t2\t0\t0"),
                    self.raw.replace(b"accept\t4096",b"accept\t4100"),
                    self.raw[:-20]):
            with self.subTest(raw=raw[-50:]):
                with self.assertRaises(ValueError):
                    p.plan(raw,99)
    def target(self):
        return (self.raw.replace(b"1\t3001f\t3001f\n", b"1\t0\t0\n")
                .replace(b"\n99\t0\t0\n", b"\n99\t10002\t0\n")
                .replace(b"port\t1\t2\t0\t0\n", b"port\t1\t2\t0\t1\n")
                .replace(b"accept\t4096\n", b"accept\t4100\n"))
    def test_exact_round_trip_is_evidence_not_qualification(self):
        target = self.target()
        result = p.verify_round_trip(self.raw,99,target,self.raw)
        self.assertEqual(result["qualification"],"INCOMPLETE")
        self.assertEqual(result["target_sha256"],hashlib.sha256(target).hexdigest())
        self.assertEqual(result["rollback_sha256"],hashlib.sha256(self.raw).hexdigest())
        self.assertEqual(result["checked_each_capture"],{"vlans":4094,"ports":7,"registers":2})
    def test_unplanned_target_and_rollback_drift_rejected(self):
        target = self.target()
        for drift in (target.replace(b"100\t0\t0\n", b"100\t1\t1\n"),
                      target.replace(b"port\t17\t1\t0\t0", b"port\t17\t2\t0\t0"),
                      target.replace(b"ingress\t223", b"ingress\t222"),
                      target.replace(b"99\t10002\t0",b"99\t10002\t2")):
            with self.subTest(drift=drift[-60:]):
                with self.assertRaisesRegex(ValueError,"target snapshot mismatch"):
                    p.verify_round_trip(self.raw,99,drift,self.raw)
        with self.assertRaisesRegex(ValueError,"rollback snapshot mismatch"):
            p.verify_round_trip(self.raw,99,target,target)
        with self.assertRaises(ValueError):
            p.verify_round_trip(self.raw,99,target[:-20],self.raw)
    def test_invalid_control(self):
        for vid in (1,2,3,4,5,4094,4095):
            with self.assertRaises(ValueError):
                p.plan(self.raw,vid)

if __name__=="__main__":
    unittest.main()
