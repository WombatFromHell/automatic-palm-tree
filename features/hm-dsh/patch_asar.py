#!/usr/bin/env python3
"""Rewrite lib/main.js inside an Electron app.asar: make Linux skip hide-on-close.

Fails loud if the anchor is missing, ambiguous, or the repacked header won't re-parse.
Layout per electron/asar src/disk.ts + src/pickle.ts:
  [u32 4][u32 headerBufLen][u32 payloadSize][u32 jsonLen][json][zero pad][packed blobs]
Payload size = 4 + alignInt(jsonLen, 4); data starts at 8 + headerBufLen.
Usage: patch_asar.py <app.asar>
"""
import hashlib, json, struct, sys

OLD = 'if (quitting || shellInstallerOwnsQuit || sessionEnding) return;'
NEW = ('if (quitting || shellInstallerOwnsQuit || sessionEnding || '
       '(process.platform !== "win32" && process.platform !== "darwin")) return;')
TARGET = 'lib/main.js'


def parse(data):
    # asar header: [u32 sizePickle.payload=4][u32 headerBufLen][u32 payloadSize][u32 jsonLen][json][pad]
    header_buf_len = struct.unpack_from('<I', data, 4)[0]
    json_len = struct.unpack_from('<I', data, 12)[0]
    header = json.loads(data[16:16 + json_len])
    return header, 8 + header_buf_len


def leaves(node, prefix=''):
    for name, ent in node['files'].items():
        path = f'{prefix}/{name}' if prefix else name
        if 'files' in ent:
            yield from leaves(ent, path)
        else:
            yield path, ent


def main():
    asar = sys.argv[1]
    data = open(asar, 'rb').read()
    header, data_start = parse(data)
    original = dict(leaves(header))

    def read(blob_start, e):
        a = blob_start + int(e['offset'])
        return data[a:a + int(e['size'])]

    ent = original[TARGET]
    content = read(data_start, ent).decode('utf-8')
    count = content.count(OLD)
    assert count == 1, f'anchor found {count} times, expected exactly 1'
    patched = content.replace(OLD, NEW).encode('utf-8')

    # Rebuild the tree in original order; unpacked entries keep their flag, packed
    # entries get fresh sequential offsets. Read contents before mutating anything.
    blobs = {path: read(data_start, e) for path, e in original.items() if 'offset' in e}
    blobs[TARGET] = patched

    # Keep the integrity block honest for the one file we changed (fuse is off in
    # this build, but a stale hash is a lie; multi-block files can't be patched
    # this way, so refuse instead).
    integ = ent.get('integrity')
    if integ is not None:
        assert integ.get('algorithm') == 'SHA256'
        assert int(integ['blockSize']) >= len(patched), 'multi-block file: recompute per-block hashes'
        new_hash = hashlib.sha256(patched).hexdigest()
        integ = {**integ, 'hash': new_hash, 'blocks': [new_hash]}

    offset = 0
    assignments = {}
    def assign(node, prefix=''):
        nonlocal offset
        out = {}
        for name, ent in node['files'].items():
            path = f'{prefix}/{name}' if prefix else name
            if 'files' in ent:
                out[name] = {k: v for k, v in ent.items() if k != 'files'}
                out[name]['files'] = assign(ent, path)
            elif 'unpacked' in ent:
                out[name] = ent  # verbatim: no offset/size to rebase
            else:
                assignments[path] = offset
                offset += len(blobs[path])
                new_ent = {k: v for k, v in ent.items() if k not in ('size', 'offset', 'integrity')}
                new_ent['size'] = len(blobs[path])
                new_ent['offset'] = str(offset - len(blobs[path]))
                if 'integrity' in ent:
                    new_ent['integrity'] = integ if path == TARGET else ent['integrity']
                assert set(new_ent) == set(ent), f'{path}: entry keys drifted'
                out[name] = new_ent
        return out
    new_header = {'files': assign(header)}

    body = json.dumps(new_header, separators=(',', ':')).encode('utf-8')
    pad = (-len(body)) % 4
    payload = struct.pack('<II', 4 + len(body) + pad, len(body)) + body + b'\0' * pad
    pieces = [struct.pack('<II', 4, len(payload)), payload]
    # assignments is built with strictly increasing offsets, so dict order == blob order;
    # the verify loop below fails loud if that ever stops holding.
    pieces.extend(blobs[path] for path in assignments)
    out = b''.join(pieces)

    # Verify: re-parse and check the patched file and every other packed entry.
    check, start2 = parse(out)
    out_packed = {p for p, e in leaves(check) if 'offset' in e}
    assert out_packed == set(blobs), 'packed entry set drift'
    out_unpacked = {p for p, e in leaves(check) if 'unpacked' in e}
    assert out_unpacked == {p for p, e in original.items() if 'unpacked' in e}, 'unpacked set drift'
    for path, e in leaves(check):
        if 'offset' not in e:
            continue
        a = start2 + int(e['offset'])
        chunk = out[a:a + int(e['size'])]
        assert chunk == (patched if path == TARGET else blobs[path]), path
    open(asar, 'wb').write(out)
    print(f'patched {asar}: {TARGET} rewritten, {len(assignments)} packed files reoffsetted')


if __name__ == '__main__':
    main()
