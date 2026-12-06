#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Read and decode the Shannon 5133AP's Samsung IPC (protocol 4.1) messages.

Runs on the phone as root against /dev/r0s_ipc0 or /dev/r0s_ipc1 (kernel
branch modem/ipc1, exynos2200-cp), or on the laptop against a saved capture.
A read of the device returns one IPC message, SIPC5 link header already
removed:

    u16 length (whole message, header included), u8 mseq, u8 aseq,
    u8 group, u8 index, u8 type, then the data

Privacy: by default only names, types, sequence numbers and lengths are
printed. A payload is decoded only for the few messages listed in DECODERS,
and those print states and version strings, never a number, an address or
an identifier. The serial-number answer (it holds the IMEI) is never
printed. --save writes the raw messages to a private file (mode 0600): it
can contain identifiers, so it never leaves the phone or the private
reference folder, and never goes into a repository.

Usage:
  r0s-ipc.py listen [--dev D] [--seconds N] [--save FILE]
  r0s-ipc.py query version|modem-status|sim-status|time|serial [--dev D]
  r0s-ipc.py decode FILE
  r0s-ipc.py selftest

query needs `echo 1 > /sys/module/exynos2200_cp/parameters/ipc_tx`; the
kernel refuses every message that is not one of the same read-only GET
requests, whatever this script sends.
"""
import argparse
import os
import re
import select
import struct
import sys
import time

GROUPS = {
    0x01: 'PWR', 0x02: 'CALL', 0x04: 'SMS', 0x05: 'SEC', 0x06: 'PB',
    0x07: 'DISP', 0x08: 'NET', 0x09: 'SND', 0x0A: 'MISC', 0x0B: 'SVC',
    0x0C: 'SS', 0x0D: 'GPRS', 0x0E: 'SAT', 0x0F: 'CFG', 0x10: 'IMEI',
    0x11: 'GPS', 0x12: 'SAP', 0x13: 'FACTORY', 0x16: 'IMS', 0x17: 'EMBMS',
    0x18: 'MMS', 0x1C: 'IIL', 0x20: 'DOMESTIC', 0x22: 'MISC2', 0x26: 'OES',
    0x42: 'RFS', 0x80: 'GEN',
}

# Command numbers: the Samsung IPC numbering (as in Replicant's
# libsamsung-ipc), checked against the stock libsec-ril.so for 4.1.
COMMANDS = {
    0x0101: 'PWR_PHONE_PWR_UP', 0x0102: 'PWR_PHONE_PWR_OFF',
    0x0103: 'PWR_PHONE_RESET', 0x0104: 'PWR_BATT_STATUS',
    0x0105: 'PWR_BATT_TYPE', 0x0106: 'PWR_BATT_COMP',
    0x0107: 'PWR_PHONE_STATE', 0x0108: 'PWR_BATT_VOLTAGE',
    0x0109: 'PWR_MODEM_STATUS',
    0x0201: 'CALL_OUTGOING', 0x0202: 'CALL_INCOMING', 0x0203: 'CALL_RELEASE',
    0x0204: 'CALL_ANSWER', 0x0205: 'CALL_STATUS', 0x0206: 'CALL_LIST',
    0x0207: 'CALL_BURST_DTMF', 0x0208: 'CALL_CONT_DTMF',
    0x0209: 'CALL_WAITING', 0x020A: 'CALL_LINE_ID',
    0x0401: 'SMS_SEND_MSG', 0x0402: 'SMS_INCOMING_MSG',
    0x0403: 'SMS_READ_MSG', 0x0404: 'SMS_SAVE_MSG', 0x0405: 'SMS_DEL_MSG',
    0x0406: 'SMS_DELIVER_REPORT', 0x0407: 'SMS_DEVICE_READY',
    0x0408: 'SMS_SEL_MEM', 0x0409: 'SMS_STORED_MSG_COUNT',
    0x040A: 'SMS_SVC_CENTER_ADDR', 0x040B: 'SMS_SVC_OPTION',
    0x040C: 'SMS_MEM_STATUS', 0x040D: 'SMS_CBS_MSG', 0x040E: 'SMS_CBS_CFG',
    0x040F: 'SMS_STORED_MSG_STATUS', 0x0410: 'SMS_PARAM_COUNT',
    0x0411: 'SMS_PARAM',
    0x0501: 'SEC_PIN_STATUS', 0x0502: 'SEC_PHONE_LOCK',
    0x0503: 'SEC_CHANGE_LOCKING_PW', 0x0504: 'SEC_SIM_LANG',
    0x0505: 'SEC_RSIM_ACCESS', 0x0506: 'SEC_GSIM_ACCESS',
    0x0507: 'SEC_SIM_ICC_TYPE', 0x0508: 'SEC_LOCK_INFORMATION',
    0x0509: 'SEC_IMS_AUTH', 0x050F: 'SEC_SIM_APPS_INFO',
    0x0601: 'PB_ACCESS', 0x0602: 'PB_STORAGE', 0x0603: 'PB_STORAGE_LIST',
    0x0604: 'PB_ENTRY_INFO', 0x0605: 'PB_3GPB_CAPA',
    0x0701: 'DISP_ICON_INFO', 0x0702: 'DISP_HOMEZONE_INFO',
    0x0706: 'DISP_RSSI_INFO',
    0x0801: 'NET_PREF_PLMN', 0x0802: 'NET_PLMN_SEL',
    0x0803: 'NET_SERVING_NETWORK', 0x0804: 'NET_PLMN_LIST',
    0x0805: 'NET_REGIST', 0x0806: 'NET_SUBSCRIBER_NUM',
    0x0807: 'NET_BAND_SEL', 0x0808: 'NET_SERVICE_DOMAIN_CONFIG',
    0x0809: 'NET_POWERON_ATTACH', 0x080A: 'NET_MODE_SEL',
    0x080B: 'NET_ACQ_ORDER', 0x080C: 'NET_IDENTITY',
    0x080D: 'NET_PREFERRED_NETWORK_INFO',
    0x0A01: 'MISC_ME_VERSION', 0x0A02: 'MISC_ME_IMSI', 0x0A03: 'MISC_ME_SN',
    0x0A05: 'MISC_TIME_INFO', 0x0A0C: 'MISC_DEBUG_LEVEL',
    0x0A71: 'MISC_AT_COMMAND',
    0x0B01: 'SVC_ENTER', 0x0B02: 'SVC_END',
    0x0C01: 'SS_WAITING', 0x0C02: 'SS_CLI', 0x0C03: 'SS_BARRING',
    0x0C05: 'SS_FORWARDING', 0x0C06: 'SS_INFO', 0x0C07: 'SS_MANAGE_CALL',
    0x0C08: 'SS_USSD',
    0x0D01: 'GPRS_DEFINE_PDP_CONTEXT', 0x0D02: 'GPRS_QOS', 0x0D03: 'GPRS_PS',
    0x0D04: 'GPRS_PDP_CONTEXT', 0x0D09: 'GPRS_IP_CONFIGURATION',
    0x0D0E: 'GPRS_DATA_DORMANT', 0x0D10: 'GPRS_CALL_STATUS',
    0x0D11: 'GPRS_PORT_LIST', 0x0D14: 'GPRS_LTE_ATTACH_APN_INFO',
    0x0D1B: 'GPRS_SET_APN_INFO', 0x0D1D: 'GPRS_MOBILE_DATA_STATUS',
    0x0E01: 'SAT_PROFILE_DOWNLOAD', 0x0E02: 'SAT_ENVELOPE_CMD',
    0x0E03: 'SAT_PROACTIVE_CMD',
    0x1001: 'IMEI_START', 0x1002: 'IMEI_CHECK_DEVICE_INFO',
    0x4201: 'RFS_NV_READ_ITEM', 0x4202: 'RFS_NV_WRITE_ITEM',
    0x8001: 'GEN_PHONE_RES',
}

TYPES_TX = {1: 'EXEC', 2: 'GET', 3: 'SET', 4: 'CFRM', 5: 'EVENT'}
TYPES_RX = {1: 'INDI', 2: 'RESP', 3: 'NOTI'}

# The same read-only GET requests the kernel allows (cp_ipc_tx_allow[]).
QUERIES = {
    'version': (0x0A, 0x01, b'\xff'),
    'serial': (0x0A, 0x03, b'\x01'),
    'time': (0x0A, 0x05, b''),
    'modem-status': (0x01, 0x09, b''),
    'sim-status': (0x05, 0x01, b''),
}

PIN_STATUS = {
    0x00: 'ready', 0x01: 'SIM lock required', 0x02: 'inside PF error',
    0x03: 'PIN (SC) locked', 0x04: 'FDN locked', 0x05: 'network locked',
    0x06: 'network subset locked', 0x07: 'provider locked',
    0x08: 'corporate locked', 0x80: 'card not present', 0x81: 'card error',
    0x82: 'init complete', 0x83: 'phonebook init complete',
}
# The CP's own radio state, as stock rild reads it (IpcRxPwrState, NOTI):
# 2, 3 or 4 = radio on, anything else = off (LPM).
RADIO_ON_STATES = (0x02, 0x03, 0x04)
REG_STATUS = {1: 'none', 2: 'home', 3: 'searching', 4: 'emergency only',
              5: 'unknown', 6: 'roaming'}
FIRMWARE = re.compile(r'^[A-Z0-9][A-Z0-9_.-]{5,31}$')


def cmd_name(group, index):
    c = (group << 8) | index
    if c in COMMANDS:
        return COMMANDS[c]
    return '%s_%02X' % (GROUPS.get(group, 'G%02X' % group), index)


def cstr(b):
    return b.split(b'\0', 1)[0].decode('ascii', errors='replace')


def d_pin_status(data):
    if not data:
        return ''
    return 'SIM %s' % PIN_STATUS.get(data[0], 'status %#04x' % data[0])


def d_phone_state(data):
    if not data:
        return ''
    if data[0] in RADIO_ON_STATES:
        return 'RADIO ON (state %#04x) <<<' % data[0]
    return 'radio off / LPM (state %#04x)' % data[0]


def d_summary(data):
    # A shape only, no values: how much of the payload is not "empty".
    filled = sum(1 for b in data if b not in (0x00, 0xff))
    return '%d of %d bytes neither 0x00 nor 0xff' % (filled, len(data))


def d_version(data):
    # 1 byte, then 32-byte fields: software version first. Only a string
    # that looks like a firmware build is shown; the rest stays hidden.
    sw = cstr(data[1:33]) if len(data) > 1 else ''
    if FIRMWARE.match(sw):
        return 'software %s (other fields hidden)' % sw
    return 'software version not in the expected form (hidden)'


def d_icon(data):
    if len(data) != 4:      # the old 4-byte layout only; 4.1 differs
        return '4.1 layout, not decoded; ' + d_summary(data)
    if len(data) < 2:
        return ''
    return 'flags %#04x rssi %d' % (data[0], data[1])


def d_regist(data):
    # act, domain, status; the area and cell identities that follow are
    # location data and are not shown.
    if len(data) != 11:     # the old 11-byte layout only; 4.1 differs
        return '4.1 layout, not decoded'
    return 'act %d domain %d status %s' % (
        data[0], data[1], REG_STATUS.get(data[2], '%#04x' % data[2]))


def d_gen_res(data):
    if len(data) < 5:
        return ''
    g, i, t, code = struct.unpack_from('<BBBH', data)
    ok = 'ok' if code & 0x7fff == 0 else 'error %#06x' % code
    return 'for %s %s: %s' % (cmd_name(g, i), TYPES_TX.get(t, t), ok)


def d_hidden(data):
    return 'payload hidden (identifier)'


DECODERS = {
    0x0501: d_pin_status, 0x0107: d_phone_state, 0x0A01: d_version,
    0x0701: d_icon, 0x0805: d_regist, 0x8001: d_gen_res,
    0x0706: d_summary,
    0x0A02: d_hidden, 0x0A03: d_hidden, 0x0806: d_hidden,
}


def decode(msg, rx=True):
    """One line for one message; never prints raw payload bytes."""
    if len(msg) < 7:
        return 'short message (%d bytes)' % len(msg)
    length, mseq, aseq, group, index, typ = struct.unpack_from('<HBBBBB', msg)
    data = msg[7:]
    types = TYPES_RX if rx else TYPES_TX
    line = '%s %-28s %-5s mseq %02x aseq %02x len %d' % (
        '<' if rx else '>', cmd_name(group, index),
        types.get(typ, 'T%02X' % typ), mseq, aseq, length)
    if length != len(msg):
        line += ' (read %d)' % len(msg)
    dec = DECODERS.get((group << 8) | index)
    if dec:
        try:
            text = dec(data)
        except (IndexError, struct.error):
            text = 'payload not in the expected form'
        if text:
            line += ': ' + text
    return line


class Capture:
    MAGIC = b'R0SIPC1\n'

    def __init__(self, path):
        fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        self.f = os.fdopen(fd, 'wb')
        self.f.write(self.MAGIC)
        self.t0 = time.monotonic()

    def add(self, rx, msg):
        ms = int((time.monotonic() - self.t0) * 1000)
        self.f.write(struct.pack('<cIH', b'<' if rx else b'>', ms, len(msg)))
        self.f.write(msg)
        self.f.flush()


def read_capture(path):
    with open(path, 'rb') as f:
        if f.read(8) != Capture.MAGIC:
            raise SystemExit('%s: not an r0s-ipc capture' % path)
        while True:
            h = f.read(7)
            if len(h) < 7:
                return
            d, ms, n = struct.unpack('<cIH', h)
            yield d == b'<', ms, f.read(n)


def open_dev(path):
    try:
        return os.open(path, os.O_RDWR | os.O_NONBLOCK)
    except OSError as e:
        hint = {16: 'already open elsewhere', 19: 'the CP is not online'}
        raise SystemExit('%s: %s%s' % (path, e.strerror,
                         ' (%s)' % hint[e.errno] if e.errno in hint else ''))


def read_msgs(fd, deadline):
    while True:
        left = deadline - time.monotonic()
        if left <= 0:
            return
        r, _, _ = select.select([fd], [], [], left)
        if not r:
            return
        while True:
            try:
                yield os.read(fd, 65536)
            except BlockingIOError:
                break
            except OSError as e:
                raise SystemExit('read: %s (the CP left ONLINE?)' % e.strerror)


def cmd_listen(a):
    fd = open_dev(a.dev)
    cap = Capture(a.save) if a.save else None
    n = 0
    for msg in read_msgs(fd, time.monotonic() + a.seconds):
        n += 1
        print(decode(msg), flush=True)
        if cap:
            cap.add(True, msg)
    print('%d messages in %d s' % (n, a.seconds))


def cmd_query(a):
    group, index, data = QUERIES[a.what]
    mseq = 0x41
    msg = struct.pack('<HBBBBB', 7 + len(data), mseq, 0, group, index, 2) + data
    fd = open_dev(a.dev)
    cap = Capture(a.save) if a.save else None
    try:
        os.write(fd, msg)
    except OSError as e:
        why = ' (set ipc_tx=1 first)' if e.errno == 1 else ''
        raise SystemExit('write refused: %s%s' % (e.strerror, why))
    print(decode(msg, rx=False))
    if cap:
        cap.add(False, msg)
    for r in read_msgs(fd, time.monotonic() + a.timeout):
        print(decode(r), flush=True)
        if cap:
            cap.add(True, r)
        if len(r) >= 7 and r[3] == mseq:
            return
    print('no answer within %d s' % a.timeout)


def cmd_decode(a):
    for rx, ms, msg in read_capture(a.file):
        print('%7.3f %s' % (ms / 1000, decode(msg, rx)))


def cmd_selftest(_):
    def m(g, i, t, data=b'', mseq=0, aseq=0):
        return struct.pack('<HBBBBB', 7 + len(data), mseq, aseq, g, i, t) + data
    ver = b'\x01' + b'S901BXXU0AAA1'.ljust(32, b'\0') + b'REV1.0'.ljust(32, b'\0')
    cases = [
        (m(0x01, 0x01, 3), 'PWR_PHONE_PWR_UP'),
        (m(0x05, 0x01, 3, b'\x80\x00'), 'card not present'),
        (m(0x01, 0x07, 3, b'\x01'), 'radio off'),
        (m(0x01, 0x07, 3, b'\x02'), 'RADIO ON'),
        (m(0x08, 0x05, 3, bytes(172)), '4.1 layout'),
        (m(0x07, 0x06, 3, bytes(493)), '0 of 493'),
        (m(0x0A, 0x01, 2, ver, 0, 0x41), 'software S901BXXU0AAA1'),
        (m(0x0A, 0x03, 2, b'\x01\x0f' + b'3' * 15), 'payload hidden'),
        (m(0x08, 0x05, 3, bytes([4, 3, 2, 0, 1, 2, 3, 4, 5, 6, 0])),
         'status home'),
        (m(0x80, 0x01, 2, bytes([0x0A, 0x01, 2, 0, 0x80])), 'MISC_ME_VERSION GET: ok'),
        (m(0x26, 0x05, 3, b'xx'), 'OES_05'),
    ]
    ok = True
    for msg, want in cases:
        got = decode(msg)
        good = want in got and '333' not in got and '\\x' not in got
        ok &= good
        print('%s %s' % ('ok  ' if good else 'FAIL', got))
    q = QUERIES['version']
    req = struct.pack('<HBBBBB', 8, 0, 0, q[0], q[1], 2) + q[2]
    good = req == bytes.fromhex('08000000 0a0102ff'.replace(' ', ''))
    ok &= good
    print('%s version request %s (stock IpcTxBaseBandVersion bytes)' %
          ('ok  ' if good else 'FAIL', req.hex()))
    sys.exit(0 if ok else 1)


def main():
    p = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    s = p.add_subparsers(dest='cmd', required=True)
    li = s.add_parser('listen')
    li.add_argument('--dev', default='/dev/r0s_ipc0')
    li.add_argument('--seconds', type=int, default=10)
    li.add_argument('--save')
    qu = s.add_parser('query')
    qu.add_argument('what', choices=sorted(QUERIES))
    qu.add_argument('--dev', default='/dev/r0s_ipc0')
    qu.add_argument('--timeout', type=int, default=5)
    qu.add_argument('--save')
    de = s.add_parser('decode')
    de.add_argument('file')
    s.add_parser('selftest')
    a = p.parse_args()
    {'listen': cmd_listen, 'query': cmd_query, 'decode': cmd_decode,
     'selftest': cmd_selftest}[a.cmd](a)


if __name__ == '__main__':
    main()
