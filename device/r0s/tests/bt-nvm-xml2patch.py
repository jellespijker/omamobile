#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Turn the stock bt_nvm_loading.xml into btqca nvm_patch_file lines, and
rebuild the NVM the stock HAL sends, to compare with the kernel's log.

Runs on the laptop. Reads vendor files as data; writes nothing but stdout.
The output holds vendor values: copy it to the phone, never commit it.

  bt-nvm-xml2patch.py patch XML > r0s-nvm-patch.txt
      "tag:offset=value" lines, one per byte the XML sets
  bt-nvm-xml2patch.py stock XML NVM [--baud 0x11] [--dump]
      the NVM as the stock HAL sends it (PatchDLManager::ReadTlvInfo with
      UpdateNvmFromXML, then UpdateNewNvmFormat: tag 17 byte 1 = baud code,
      tag 27 bytes 1, 5-8 = 03 / 01 01 09 08), its size and zlib CRC32, the
      same figures the kernel logs as "QCA r0s: NVM as sent: N bytes, crc32 X".
      Tag 2 (BD address) is left as in the file: stock may write the
      phone's address there, so a mismatch confined to tag 2 is expected.

The XML semantics (stock HAL, ParseXMLTag_override): a <TagNN> with
ChangeType "default" sets data[Offset_k] = Changes_k; ChangeType "entire"
replaces the tag's data with the comma-separated list in <Changes>.
"""
import struct
import sys
import xml.etree.ElementTree as ET
import zlib


def xml_edits(path):
    """Yield (tag, offset, value) for every byte the XML sets."""
    root = ET.parse(path).getroot()
    for el in root:
        if not el.tag.startswith('Tag') or not el.tag[3:].isdigit():
            continue
        tag = int(el.tag[3:])
        ctype = el.find('ChangeType').get('type')
        changes = el.find('Changes')
        if ctype == 'entire':
            vals = [int(v, 0) for v in changes.text.replace('\n', '').split(',')
                    if v.strip()]
            for off, val in enumerate(vals):
                yield tag, off, val
            continue
        offsets = [int(o.get('value'), 0) for o in el.find('Offset')]
        vals = [int(c.get('value'), 0) for c in changes]
        if len(offsets) != len(vals):
            sys.exit(f'Tag{tag}: {len(offsets)} offsets, {len(vals)} changes')
        for off, val in zip(offsets, vals):
            yield tag, off, val


def nvm_tags(buf):
    """Yield (tag, data offset in buf, length) for a type-2 NVM TLV."""
    tl = struct.unpack_from('<I', buf, 0)[0]
    base = 4
    if tl & 0xff == 4:
        base = 8
        tl = struct.unpack_from('<I', buf, 4)[0]
    if tl & 0xff != 2:
        sys.exit(f'NVM TLV type {tl & 0xff}, expected 2')
    idx, end = base, base + (tl >> 8)
    while idx + 12 <= end:
        tag, tlen = struct.unpack_from('<HH', buf, idx)
        yield tag, idx + 12, tlen
        idx += 12 + tlen


def main():
    if len(sys.argv) >= 3 and sys.argv[1] == 'patch':
        print(f'# from {sys.argv[2]} (vendor data: do not commit)')
        for tag, off, val in xml_edits(sys.argv[2]):
            print(f'{tag}:{off}=0x{val:02x}')
        return
    if len(sys.argv) >= 4 and sys.argv[1] == 'stock':
        baud = 0x11
        if '--baud' in sys.argv:
            baud = int(sys.argv[sys.argv.index('--baud') + 1], 0)
        buf = bytearray(open(sys.argv[3], 'rb').read())
        tags = {t: (o, n) for t, o, n in nvm_tags(buf)}
        for tag, off, val in xml_edits(sys.argv[2]):
            o, n = tags[tag]
            if off >= n:
                sys.exit(f'Tag{tag} offset {off} beyond length {n}')
            buf[o + off] = val
        o, n = tags[17]
        buf[o + 1] = baud
        o, n = tags[27]
        buf[o + 1] = 0x03
        buf[o + 5:o + 9] = bytes([0x01, 0x01, 0x09, 0x08])
        print(f'NVM as stock sends it: {len(buf)} bytes, crc32 '
              f'{zlib.crc32(bytes(buf)) & 0xffffffff:08x} (tag 17 baud 0x{baud:02x})')
        if '--dump' in sys.argv:
            for off in range(0, len(buf), 32):
                print(f'NVM {off:04x}: {buf[off:off + 32].hex(" ")}')
        return
    sys.exit(__doc__)


if __name__ == '__main__':
    main()
