#!/usr/bin/env python3
"""Synthetic crosscheck tests; never run the hardware collector in tests."""
import importlib.util
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location('portmap', root / 'verify-rtl-port-map.py')
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)
sample = (m.HEADER + '\n' + ''.join(f'ptype\t{i}\t{int(i == 16)}\n' for i in m.MAP)
          + 'reg\t07a9\tdf\nreg\t07aa\t1000\n').encode()
r = m.analyze(sample)
assert r['sdk_mapping_consistent'] and r['qualification'] == 'INCOMPLETE'
assert not r['linux_mapping_independently_proven'] and not r['traffic_isolation_proven']
assert not m.analyze(sample.replace(b'1000', b'4000'))['sdk_mapping_consistent']
for bad in (sample.replace(b'ptype\t17\t0', b'ptype\t16\t0'), sample.replace(b'\tdf', b'\tffff'),
            sample.replace(b'\t1000', b'\t10000'), sample.replace(b'ptype\t17\t0\n', b'')):
    try:
        m.analyze(bad)
    except ValueError:
        pass
    else:
        raise AssertionError('bad sample accepted')
collector = root / 'collect-rtl-port-map.sh'
subprocess.run(['sh', '-n', str(collector)], check=True)
# Extract and exercise the exact parser embedded in the streamed collector.
awk = collector.read_text().split('awk -v kind="$kind" -v id="$id" \'\n', 1)[1].split('\' "$tmp/before"', 1)[0]
with tempfile.TemporaryDirectory() as tmp:
    before, after = Path(tmp) / 'before', Path(tmp) / 'after'
    anchor = '[  123.000001] prior message\n'
    before.write_text(anchor)
    for kind, ident, reply, wanted in (
        ('reg', '07a9', 'get asic reg addr 7a9 value df', 'reg\t07a9\tdf'),
        ('reg', '07aa', 'get asic reg addr 7aa value 1000', 'reg\t07aa\t1000'),
        ('ptype', '16', 'type=1', 'ptype\t16\t1'),
        ('reg', '07aa', 'get asic reg addr 7a9 value df', None),
        ('ptype', '16', 'type=3', None),
        ('reg', '07aa', 'get asic reg addr 7aa value 10000', None),
        ('reg', '07aa', 'get asic reg addr 7aa value 1000\n[  123.000003] extra', None),
    ):
        after.write_text(anchor + '[  123.000002] ' + reply + '\n')
        p = subprocess.run(['awk', '-v', 'kind=' + kind, '-v', 'id=' + ident, awk,
                            str(before), str(after)], capture_output=True, text=True)
        if wanted is None:
            assert p.returncode != 0, (kind, ident, reply)
        else:
            assert p.returncode == 0 and p.stdout.strip() == wanted, (kind, ident, reply)
print('OK: SDK comparison and exact fresh register parser, synthetic fixtures only')
