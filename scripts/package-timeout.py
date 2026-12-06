#!/usr/bin/env python3
"""Verify and stage an externally qualified, static ARM GNU timeout.

No compilation, downloading, network operations or execution of the candidate.
Source and license are retained by the operator for GPL compliance. The report
is an operator-provided test record, not a signature or proof of its origin.
"""
import argparse
import hashlib
import json
from pathlib import Path
import re
import shutil
import stat
import struct
import sys

MAX_BINARY = 2 * 1024 * 1024
SUCCESS = 'OK: timeout preserves status/output, TERM deadline, KILL grace and descendant group termination'


def regular(path):
    if not stat.S_ISREG(path.lstat().st_mode):
        raise ValueError(f'expected regular file: {path.name}')
    return path


def digest(path):
    h = hashlib.sha256()
    with regular(path).open('rb') as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b''):
            h.update(chunk)
    return h.hexdigest()


def validate_elf(path):
    path = regular(path)
    if not 52 <= path.stat().st_size <= MAX_BINARY:
        raise ValueError('unexpected timeout binary size')
    data = path.read_bytes()
    if data[:7] != b'\x7fELF\x01\x01\x01':
        raise ValueError('expected ELF32 little-endian executable')
    kind, machine, version, entry, phoff, _, flags, ehsize, phsize, phnum, *_ = struct.unpack_from('<HHIIIIIHHHHHH', data, 16)
    if (kind, machine, version, ehsize, phsize) != (2, 40, 1, 52, 32) or flags & 0xff000000 != 0x05000000:
        raise ValueError('expected ARM EABI5 static ET_EXEC')
    if not 1 <= phnum <= 128 or phoff < 52 or phoff + phnum * phsize > len(data):
        raise ValueError('invalid ELF program headers')
    executable = False
    for i in range(phnum):
        typ, offset, vaddr, _, filesz, memsz, perms, _ = struct.unpack_from('<IIIIIIII', data, phoff + i * phsize)
        if typ in (2, 3):  # PT_DYNAMIC / PT_INTERP
            raise ValueError('dynamic runtime dependency rejected')
        if typ == 1:
            if filesz > memsz or offset + filesz > len(data):
                raise ValueError('invalid load segment')
            if perms & 1 and vaddr <= (entry & ~1) < vaddr + filesz:
                executable = True
    if not executable:
        raise ValueError('entry point not in a file-backed executable load segment')


def validate_report(path, binary_sha):
    path = regular(path)
    if path.stat().st_size > 4096:
        raise ValueError('unexpected timeout test report size')
    lines = path.read_text(encoding='ascii').splitlines()
    if len(lines) != 4 or lines[0] != SUCCESS or lines[1] != 'timeout_contract=1' or lines[2] != 'machine=armv7l' or lines[3] != f'timeout_sha256={binary_sha}':
        raise ValueError('missing matching successful ARMv7 timeout contract report')


def receipt(binary, source, license_file, report, version):
    if not re.fullmatch(r'[0-9]+\.[0-9]+(?:\.[0-9]+)?', version):
        raise ValueError('invalid coreutils version')
    validate_elf(binary)
    binary_sha = digest(binary)
    validate_report(report, binary_sha)
    if regular(license_file).stat().st_size > 100000 or 'GNU GENERAL PUBLIC LICENSE' not in license_file.read_text(encoding='utf-8'):
        raise ValueError('GNU license text required')
    return {'schema_version': 1, 'origin': 'GNU coreutils timeout', 'version': version,
            'binary_sha256': binary_sha, 'source_sha256': digest(source),
            'license_sha256': digest(license_file), 'report_sha256': digest(report)}


def unique(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError('duplicate receipt field')
        result[key] = value
    return result


def verify(receipt_file, binary, source, license_file, report):
    data = json.loads(regular(receipt_file).read_text(encoding='utf-8'), object_pairs_hook=unique)
    if not isinstance(data, dict) or type(data.get('schema_version')) is not int or data.get('schema_version') != 1 or not isinstance(data.get('version'), str):
        raise ValueError('invalid timeout receipt')
    if data != receipt(binary, source, license_file, report, data['version']):
        raise ValueError('timeout input receipt mismatch')
    return data


def stage(rootfs, binary, license_file, receipt_file, data):
    rootfs = rootfs.resolve(strict=True)
    def safe_dir(rel):
        directory = rootfs
        for part in rel.split('/'):
            directory = directory / part
            if not directory.exists() and not directory.is_symlink():
                directory.mkdir()
            if not stat.S_ISDIR(directory.lstat().st_mode):
                raise ValueError('symlink or non-directory in staging path')
        return directory
    dest = safe_dir('usr/bin') / 'timeout'
    evidence = safe_dir('usr/share/licenses/ax53-timeout')
    targets = [(dest, binary, 0o755), (evidence / 'COPYING', license_file, 0o644),
               (evidence / 'receipt.json', receipt_file, 0o644)]
    for target, _, _ in targets:
        if target.exists() or target.is_symlink():
            raise ValueError(f'refusing to replace {target.name}')
    created = []
    try:
        for target, source, mode in targets:
            with target.open('xb') as out:
                created.append(target)
                with regular(source).open('rb') as inp:
                    shutil.copyfileobj(inp, out)
            target.chmod(mode)
        if digest(dest) != data['binary_sha256'] or digest(evidence / 'COPYING') != data['license_sha256']:
            raise ValueError('staged artifact differs from receipt')
    except (OSError, ValueError):
        for target in reversed(created):
            target.unlink()
        raise


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest='action', required=True)
    for action in ('record', 'verify', 'stage'):
        p = sub.add_parser(action)
        for arg in ('receipt', 'binary', 'source', 'license', 'report'):
            p.add_argument('--' + arg, required=True, type=Path)
        if action == 'record':
            p.add_argument('--version', required=True)
        if action == 'stage':
            p.add_argument('--rootfs', required=True, type=Path)
    args = parser.parse_args()
    try:
        if args.action == 'record':
            data = receipt(args.binary, args.source, args.license, args.report, args.version)
            with args.receipt.open('x', encoding='utf-8') as out:
                json.dump(data, out, sort_keys=True, indent=2)
                out.write('\n')
        else:
            data = verify(args.receipt, args.binary, args.source, args.license, args.report)
            if args.action == 'stage':
                stage(args.rootfs, args.binary, args.license, args.receipt, data)
        print('OK: timeout artifact', data['binary_sha256'])
        return 0
    except (OSError, ValueError, struct.error) as exc:
        print(f'TIMEOUT ARTIFACT FAILED: {exc}', file=sys.stderr)
        return 1


if __name__ == '__main__':
    sys.exit(main())
