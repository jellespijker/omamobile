# r0s cellular: data, SMS and calls on the Shannon 5133AP (2026-12-06)

Status: **research done, first kernel step built, nothing run on the
phone.** The CP boots to ONLINE with its radio off (MODEM.md). This note
answers what it takes to get mobile data, SMS and calls, and adds the
smallest safe step: the IPC channels as root-only character devices
(branch `modem/ipc1`) plus a decoder (`tests/r0s-ipc.py`). Every step that
can make the phone transmit is marked **[RADIO: consent + SIM]** and is not
to be run without the user's explicit yes for that step.

Tags as in MODEM.md: [V] seen in a capture, in source or in the image, [I]
inferred. Sources: `R` = stock `libsec-ril.so` (vendor image, read
statically: symbols, strings, a few disassembled message builders), `L` =
stock `logcat-radio.txt`, `M` = stock CPIF memlogger (`br2/dumpstate_board.txt`),
`D` = stock dtbo 7, `V` = vendor kernel source (`vendor-s5e9925`), `F` = the
CP firmware's strings (`modem.bin` from the radio backup, counted and
grepped for message names only), `LSI` = libsamsung-ipc (GPL-2.0+) and its
Shannon fork, `SID` = samsungipcd (GPL-2.0). Nothing below quotes an
identifier; the stock capture had a SIM in it and stays private.

## 1. Verdict

- **Protocol: known.** Stock `rild` speaks Samsung IPC, protocol 4.1, the
  same message family as libsamsung-ipc: the same 7-byte header and the
  same group and command numbers for everything the old library knows, plus
  newer groups. It is carried in SIPC5 link frames on SBD channels 235/236.
  It is **not** the Pixel's SIT protocol, so the repository's
  `omamobile-modem-sit` cannot talk to this modem as is (its upper half,
  the socket API, ModemManager bridge and apps, can be reused).
- **LTE data: realistic.** Needs one kernel piece we don't have (the packet
  processor's downlink, plus rmnet netdevs and the uplink) and a userspace
  client for about a dozen IPC messages. A public fork has already done the
  userspace part on an older Shannon phone with the same protocol version
  (data on LTE through ModemManager). Estimate **4-7 weeks** to working
  data, of which 1.5-3 are kernel.
- **SMS: realistic if the network still delivers SMS outside IMS** (SMS
  over SGs/NAS on LTE). Same IPC family (`SMS_SEND_MSG`, `SMS_INCOMING_MSG`,
  `SMS_DELIVER_REPORT`), **+1-2 weeks** after data. Whether a Dutch LTE-only
  network delivers SMS that way to a phone without IMS registration is
  unknown until a SIM test [I]; if it does not, SMS falls under the next
  point.
- **Calls: effectively out of reach.** 2G and 3G are gone in NL, so voice
  is VoLTE. On the Galaxy the IMS/SIP stack runs on the **application
  processor** (`imsservice` app and `libsec-ims.so` in the system image),
  not in the CP: the CP firmware has no SIP stack (no `Via:`,
  `Security-Client` or IMS-AKA strings) but does have the media side
  (`NS_AIMS_VOICE_RTP_QUALITY_IND`, MMTEL) and messages such as "Call
  waiting is disabled in AP IMS" [F]. VoLTE would mean writing an IMS UE
  (IMS-AKA via the SIM, IPsec, P-CSCF from the bearer's PCO, MMTel/SDP) and
  reverse-engineering how `libsec-ims` hands voice media to the CP over IPC
  groups 0x16/0x1C, then per-carrier tuning. That is many months with no
  guarantee. (The Pixel stack in this repo could do VoLTE because Google's
  Shannon has the IMS stack **inside** the CP; this one doesn't.) Emergency
  calls are not available either.
- **Realistic target: LTE data + SMS (if the network allows it), no voice.**

## 2. The protocol stock rild speaks

### 2.1 Layers [V]

| Layer | What | Evidence |
|---|---|---|
| Ring | SBD ring pair per channel in the IPC region; channel 235 = `umts_ipc0` (SIM slot 1), 236 = `umts_ipc1` (slot 2), both `IPC_FMT` | D `iod,ch = 0xeb, ch_count 2, format 0`; MODEM.md 2.6 |
| Link | SIPC5 frame: `cfg` (0xF8, low bits: padding/ext-len/multi-frame), channel, len16 (header included), payload. No padding on this link (`link_attrs 0x7c9` lacks `IPC_ALIGNED`). A frame longer than a 4 KiB slot continues headerless in the next slots; multi-frame (cfg & 3 = 3) adds a control byte (bit 7 "more", 7-bit id) | V `sipc5.h`, `link_device_memory_sbd.c` (`check_more`), `modem_io_device.c` (`rx_frame_with_link_header`), D `mif,protocol = 0` (SIPC, not SIT) |
| Message | Samsung IPC: `u16 length, u8 mseq, u8 aseq, u8 group, u8 index, u8 type`, then data | R log format "len msgSeq ackSeq mainCmd subCmd cmdType"; disassembled builders below; LSI `struct ipc_fmt_header` |
| Version | `IpcProtocol41` (1383 symbols), "Samsung RIL v5.0" | R symbols; L `RIL Daemon version` |

The CP calls its side "SIPC" too: its log tags are `[SIPC_0_SMS]`,
`[SIPC_1_SEC]`, `[SIPC_0_GPS]`, `[SIPC_0_JAL]` (one per SIM; JAL is the
JSON layer that `IpcProtocol41Json` talks to) [F].

### 2.2 Bytes from the stock RIL [V, R]

Builders whose bytes are unambiguous (offset 0 = message start):

| Function | Bytes | Meaning |
|---|---|---|
| `Ipc41PacketBuilder::BuildIpcMiscMobileEquipmentVersion` | `08 00 00 00 0a 01 02 ff` | len 8, MISC 0x0A01 (ME_VERSION), GET, data 0xff (libsamsung-ipc sends the same 0xff) |
| `IpcProtocol41Power::IpcTxRadioPower` | len 9, `01 07 01` + `01 00` or `02 02` (+ byte 4 when a flag is set) | PWR 0x0107 PHONE_STATE, EXEC, request LPM 0x0001 / NORMAL 0x0202 = libsamsung-ipc's `IPC_PWR_PHONE_STATE_REQUEST_*`. **This is the radio-on message** |
| `IpcProtocol41Power::IpcTxGetModemStatus` | `07 00 00 00 01 09 02` | PWR 0x0109, GET (new in 4.1) |
| `IpcProtocol41Sim::IpcTxGetPinStatus` | `07 00 00 00 05 01 02` | SEC 0x0501 PIN_STATUS, GET |
| `IpcProtocol41Misc::IpcTxGetTimeInfo` | `07 00 00 00 0a 05 02` | MISC 0x0A05 TIME_INFO, GET |
| `IpcProtocol41Data::IpcTxDefinePdpContext` | `.. 0d 01 03 01 ..` | GPRS 0x0D01 DEFINE_PDP_CONTEXT, SET |
| `IpcProtocol41Sms::IpcTxSendSms` | `.. 04 01 ..` | SMS 0x0401 SEND_MSG |
| `IpcProtocol41Misc::IpcTxRawAtCommand` | `08 00 00 00 0a 71 03 01` | MISC 0x0A71: AT commands tunnelled in IPC |

`JsonUtil::ConvertMainCmdIdtoString` names groups 0x02 call, 0x07 disp,
0x08 net, 0x0D gprs, 0x0F cfg. A scan of the `IpcProtocol41*::IpcTx*` functions
(about 590; 300-odd build their header from constants) gives, per class: Power 0x01, Call
0x02, Sms 0x04, Sim 0x05, Pb 0x06, Display 0x07, Net 0x08, Sound 0x09,
Misc 0x0A, Svcmode 0x0B, Ss 0x0C, Data 0x0D, Stk 0x0E, Config 0x0F, Imei
0x10, Sap 0x12, Factory 0x13, Ims 0x16, eMBMS 0x17, Mms 0x18, Iil 0x1C,
Domestic 0x20, a second Misc 0x22, Oes 0x26. Message types: requests EXEC 1,
GET 2, SET 3, CFRM 4, EVENT 5; CP to AP INDI 1, RESP 2, NOTI 3; the generic
answer is GEN 0x8001 (`IPC_GEN_PHONE_RES`, code 0x8000 = success).

### 2.3 Against libsamsung-ipc

**Same:** header layout and length rule; group numbers 0x01-0x13 and 0x80;
every command number checked in both (PWR 0x0102/03/07, CALL
0x0201/03/04/06, SMS 0x0401/03/05/06/07/0A/0E, SEC 0x0501/02/03/05/08, NET
0x0801/02/03/04/08/0A/0B/0D, MISC 0x0A01/05, GPRS 0x0D01/03/04/09/0E/0F,
GEN 0x8001); the PHONE_STATE request values; the ME_VERSION magic. The
Shannon fork found the RIL's command-name table agrees with every number
the library already had.

**Different / new:**

- Link: SIPC5 over SBD rings in shared memory, not the HSIC/MIPI/DPRAM
  links of the old devices. Userspace doesn't see this: one `read()` of
  stock `umts_ipc0` = one IPC message, as on the old kernels, so the
  library's FMT send/receive works unchanged on our char device.
- New groups 0x16+ (IMS, eMBMS, MMS, IIL "IMS interface layer", Domestic,
  OES) and new commands in old groups (PWR 0x0109 modem status, GPRS
  0x0D12-0x0D25 incl. 0x0D14 LTE attach APN, MISC 0x0A71 AT tunnel), and a
  JSON payload mode for some commands (`JsonUtil::IsSupportJsonCmd`: CFG
  0x0F3B and per-group lists the CP announces).
- RFS: the library knows only the old NV-item RFS (group 0x42,
  NV_READ/WRITE_ITEM on `nv_data.bin`). This CP uses a **file** RFS on
  channel 245 (`RFS_OPEN_FILE`, `READ_FILE`, `WRITE_FILE`, `LSEEK_FILE`,
  `RENAME_FILE`, `MAKE_DIR`, `NV_WRITE_ALL_ITEM`, ... served by rild's `Nv`
  class) [R]. **Never run the library's RFS handler here**: it writes
  `/efs/nv_data.bin`.
- Data: the PDP context set-up needs two Shannon-only messages first
  (below, from the Shannon fork).

**Prior art on a Shannon with protocol 4.1** (a Galaxy J4, Exynos 7570):
the libsamsung-ipc fork `manoedinata/libsamsung-ipc` commit bba6a0d
("Add the messages needed for packet data on Shannon (LTE) modems") and
`manoedinata/samsungipcd` (an AT-command proxy over libsamsung-ipc, with a
ModemManager plugin; data on `rmnet0` verified on LTE, SMS and CS calls
"upstream, not re-tested"). Their findings that matter here [LSI, SID]:

- The modem boots CS-only; data needs `NET_SERVICE_DOMAIN_CONFIG` (0x0808)
  = CS+PS (value 0x01) and `GPRS_LTE_ATTACH_APN_INFO` (0x0D14, 194 bytes)
  before the PDP context; then `GPRS_DEFINE_PDP_CONTEXT` + `GPRS_PDP_CONTEXT`
  activate and `GPRS_IP_CONFIGURATION` (0x0D09) brings the address; the host
  puts it on rmnet as a /32.
- The attach profile makes the modem re-register for a few seconds.
- `SEC_RSIM_ACCESS` in the old layout is refused on Shannon.

### 2.4 ModemManager, oFono

- ModemManager upstream: **no** plugin for Samsung IPC, SIPC, SIT or
  Shannon (its `samsung` plugin is for AT-based USB dongles). The out-of-tree
  `mm-plugin-samsungipcd` drives samsungipcd's AT emulation; it needs the
  AT ports to be real ttys (an out-of-tree `ttygsm` driver).
- oFono: upstream has no Samsung IPC driver; there are out-of-tree forks
  with libsamsung-ipc support, not maintained for LTE.
- This repository: `omamobile-mmd` serves `org.freedesktop.ModemManager1`
  from `omamobile-sitd`'s JSON socket (Pixel). A Samsung-IPC daemon that
  speaks the same socket protocol gets ModemManager-compatible clients
  (GNOME Calls, Chatty, the shell) for free (route A below).

## 3. Data path

Stock [V, M, D]:

- `rmnet0`..`rmnet7` are netdevs on SIPC channels 10-17 (`iod,io_type 2`,
  attrs 0x2180 = no link header, SBD, multi-channel). RIL logs
  `gsm net prefix: rmnet`.
- **Downlink: the packet processor**, version 2, `desc_mode 1` (socket
  buffers), NetRX manager with 10000 descriptors of 2496 bytes, NAPI,
  exclusive mailbox interrupts, region at 0x8_9080_0000 (CP view
  0xa_9080_0000, 36-bit), set up at `INIT_START` (`pktproc_init`). The CP
  learns the layout from the info block the AP writes there (`struct
  pktproc_info_v2`: queues, `desc_mode`, IRQ mode, max packet size).
- **Uplink: pktproc UL**, 2 queues (high-priority ACKs and normal),
  enabled by AP capability bit 0 (`AP_CAP_0_PKTPROC_UL`). Without that bit
  (our driver sends AP capability 0) the uplink falls back to the SBD
  "multipdp" rings, channels 10/11, which our driver already lays out: the
  real channel (10-17) goes in the top 16 bits of the slot length
  (`sbd_pio_tx`).
- Stock also opens the pktproc window with SMC `CP_BOOT_EXT_BAAW` (MODEM.md
  2.5 #3) right after RE_INIT; our boot runs with `ext_baaw=0`.

Kernel work for data (none done yet):

1. Boot with `ext_baaw=1` (one SMC, stock's arguments; a boot-sequence
   change, so one boot on its own) and keep the pktproc region reserved
   (it is: `cp-rmem1`).
2. pktproc DL v2: port `link_rx_pktproc.c` (our tree has Google's copy with
   the same code paths; it needs the shmem side and `cpif_netrx_mng`,
   `cpif_vmapper`, `cpif_page`, ~700 lines from V). Cheaper first try [I]:
   write the info block with `desc_mode 0` (ring buffer, no NetRX manager);
   whether this CP firmware accepts ring mode is unknown.
3. rmnet0-7 as raw-IP netdevs (`ARPHRD_RAWIP`), uplink on SBD 10/11 first
   (no capability bit), pktproc UL later for throughput.
4. Cheaper experiment before 2 [I]: leave the pktproc info block zero and
   see whether the CP falls back to the SBD multipdp rings for downlink too.

Estimate: 1.5-3 weeks including an attended test of each piece.

## 4. Userspace routes

| | Route | Effort | Blockers | Risks |
|---|---|---|---|---|
| **A** (recommended) | Our own daemon (`omamobile-sipcd`, Python, written from the protocol facts, no GPL code) that speaks Samsung IPC 4.1 on `/dev/r0s_ipc0` and **the same JSON socket API as `omamobile-sitd`**, so `omamobile-mmd`, the shell and the apps work unchanged; data on rmnet as on the Pixel (`data_network.py` logic) | 2-3 weeks to SIM state, registration and data; +1-2 weeks SMS. Total with kernel: **4-7 weeks** | kernel data path (section 3); a SIM | radio-on is a real step (consent); network-specific attach APN; NV changes not kept (fine); SMS outside IMS may be refused by the network |
| **A2** | Port the Shannon fork of libsamsung-ipc (an `r0s` device profile with transport only: no boot, no power, **no RFS client**) + samsungipcd + its ModemManager plugin | 1.5-3 weeks userspace + kernel; plus a tty driver for the AT ports | GPL-2.0 (ship as separate GPL packages); needs `ttygsm` or similar out-of-tree tty driver; MM plugin out of tree | AT emulation layer is a second protocol to debug; the library's NV/RFS code writes `/efs` and must be compiled out; prototype quality |
| **B** | Stock `rild` (`libsec-ril.so`) in a bionic chroot, as GNSS's stock HAL | 5-9 weeks | rild registers HIDL `IRadio` 1.6 + `ISehRadio` 2.2 services: a client must implement the HIDL response/indication callbacks by hand (no NDK, as for GNSS); dozens of Samsung properties, sqlite databases, `/data/vendor/secradio`; it opens `umts_boot0`, `umts_rfs0`, `umts_router` and issues CPIF ioctls our driver doesn't have | rild serves RFS itself (thread `MBM`) **and its `Nv` class backs up, restores and rewrites `nv_data.bin`, `.nv_data.bak` and checksums under `/mnt/vendor/efs`**; it can also request CP resets. Still no VoLTE (that is the Java `imsservice`). Gives nothing A doesn't, for more risk |
| **C** | AT commands to the CP's own AT interpreter on `umts_router` (SBD channel 25) | 2-3 days to probe; unknown to finish | a char device for channel 25 (same code as ipc0); MM needs a real tty and a connect method for a net port | the CP has a 3GPP AT parser (`+CEREG`, `+CGACT`, `+CGDCONT`, `+CMGS`, `+CFUN` strings [F]) and the Pixel stack used `AT+CFUN` on its router channel, but many commands are forwarded to the AP RIL (`IpcTxAtCmdForwardResult`, MISC 0x0A71) and coverage is unknown. A useful side channel, not a full route |

How to keep efs safe in route B (and for an RFS server in any route):

- Give the chroot a **tmpfs** tree for `/mnt/vendor/efs` and
  `/mnt/vendor/cpefs`, filled at start with `debugfs -c` read-only dumps
  (the way `r0s-modem.service` already copies `nv_data.bin`), mode 0700,
  wiped at stop. Never bind a block device, never mount `efs` (the
  initramfs storage guard keeps it `ro=1` anyway).
- Whatever rild or the CP writes (NV deltas, `nv.log`, backups, checksum
  files) lands in RAM and is lost at reboot. **The CP tolerates that** as
  far as we can test: the CP loads its NV from our copy at every boot
  (`nvStatus 0`), and the 4-hour soak (M9) ran with RFS not answered at
  all, which is harsher than answered-and-forgotten. What we lose is
  learned state (last cells, network-provided settings), so each boot
  starts cold; registration takes longer, nothing more [I].
- rild's own checksum logic (`Nv::CheckNvDataChecksum`, `RestoreNvData`)
  might decide the copy is bad and "restore" from `.nv_data.bak` or write
  defaults (`CreateDefaultNvData`). In RAM that is harmless, but the CP
  would then get different NV at the next start only if the copy were
  written back, which it never is.

## 5. What is built (laptop only)

Kernel branch **`modem/ipc1`** (from `modem/cp2` 0a54a7cb2), worktree
`~/omamobile-kernel/wt/modem-ipc1`, output `~/omamobile-kernel/out-ipc1`.
`exynos2200-cp` gains, with the rat_mode guard unchanged:

- `/dev/r0s_ipc0` (SBD 235) and `/dev/r0s_ipc1` (SBD 236), mode 0600, one
  opener each, opened only while the CP is ONLINE. A `read()` returns one
  IPC message (SIPC5 header removed; long frames and multi-frames
  reassembled), `poll()` works, `-EIO` once the CP leaves ONLINE.
- Receive: on the CP's data interrupt (`cp2ap_msg` with `INT_VALID |
  SEND_DATA`, until now only counted as "non-cmd") and at open, the DL
  ring of each **open** channel is drained into a queue (128 messages; the
  oldest is dropped beyond that). A channel nobody has open is not touched,
  so with no reader the CP sees exactly what it sees today.
- Send: refused (`-EPERM`) unless module parameter `ipc_tx=1`, and then
  only whole messages that match a fixed kernel list of read-only GET
  requests: MISC_ME_VERSION, MISC_ME_SN, MISC_TIME_INFO, PWR modem status,
  SEC_PIN_STATUS. PWR_PHONE_STATE (radio power), NET, CALL, SMS, GPRS, CFG,
  IMEI, RFS and the AT tunnel are not on it. A refused write is logged with
  its group/index/type only. A sent frame goes into the next UL slot and is
  announced with `INT_VALID | SEND_DATA` on mailbox line 0, as
  `sbd_pio_tx` + `shmem_send_ap2cp_irq`.
- `status` adds `data interrupts N; ipc_tx 0|1` and per channel `open, rx,
  queued, dropped, bad, tx, refused`.
- Parameters: `ipc_dev` (1: create the devices), `ipc_tx` (0, writable at
  runtime).

Decoder **`device/r0s/tests/r0s-ipc.py`** (stdlib Python, phone or laptop):
`listen`, `query version|modem-status|sim-status|time|serial`, `decode FILE`,
`selftest`. It prints names, types, sequence numbers and lengths; payloads
only for a few messages, and then only states and the firmware version
string (SIM status, phone state, registration state without area/cell
identities, GEN answers). The serial-number (IMEI), IMSI and subscriber
number answers print "payload hidden". `--save` keeps raw messages in a
0600 file that must stay private.

Checks: `selftest` passes (including the version request's bytes against
the stock builder). Build, checkpatch, W=1: section 7.

## 6. Staged plan

Rules for every phone step: the ones in MODEM.md section 6 (dmesg stream
to the laptop first, stop on UFS errors, `CP watchdog`, rat_mode != 0;
recover with `systemctl reboot`). **No SIM in the tray** until a step says
otherwise. After each run `grep -iE 'imei|imsi|iccid|msisdn'` the copied
logs, and keep `--save` files under `~/android/reference/r0s-modem/` only.

**I0. Flash and boot `modem/ipc1` (one boot, no TX).** Kernel and modules
from `out-ipc1` with the `exynos2200-r0s-modem` DTB, as MODEM.md 8.5.
r0s-modem.service brings the CP up as before. Copy the decoder:
`scp -i ~/.ssh/omamobile_ed25519 device/r0s/tests/r0s-ipc.py root@172.16.42.1:/root/`.
Pass: `stage online`, `rat_mode 0`, `ls -l /dev/r0s_ipc*` shows two 0600
root devices, `status` shows `ipc0 open 0 ... refused 0`. Rollback: the
`out-cp2` kernel.

**I1. Read the backlog (no TX, low risk).**

```sh
python3 /root/r0s-ipc.py listen --dev /dev/r0s_ipc0 --seconds 60 --save /root/ipc0.cap
python3 /root/r0s-ipc.py listen --dev /dev/r0s_ipc1 --seconds 60 --save /root/ipc1.cap
cat /sys/bus/platform/devices/15940000.modem/status | grep -E 'rat_mode|ipc|sbd ch 23'
```

Expect: about 31 messages on ipc0 and 12 on ipc1 at once (the counts the
SBD rings held after M8), then a trickle; `sbd ch 235 DL rp` follows `wp`.
Likely names [I]: PWR_PHONE_PWR_UP, SEC_PIN_STATUS "card not present",
DISP_ICON_INFO, NET_REGIST "none", MISC_TIME_INFO, CFG/JSON capability
lists. Pass: every line decodes, `bad 0`, rat_mode 0, no watchdog for 10
minutes after. Stop: `bad` growing (framing differs: keep the capture,
decode offline), any CP crash.

**I2. Read-only queries (TX of GET requests only, low risk).**

```sh
echo 1 > /sys/module/exynos2200_cp/parameters/ipc_tx
python3 /root/r0s-ipc.py query version
python3 /root/r0s-ipc.py query modem-status
python3 /root/r0s-ipc.py query sim-status
python3 /root/r0s-ipc.py query time
echo 0 > /sys/module/exynos2200_cp/parameters/ipc_tx
```

Expect: a RESP with `aseq 41` for each (version: the CP firmware build
string). Optional, only if wanted: `query serial` (prints "payload
hidden"). Pass: answers, rat_mode 0 throughout, refused 0. Stop: no answer
at all (check `sbd ch 235 UL rp` moved: the CP did not consume the slot),
any rat_mode change.

**I3. Drain RFS (optional, no TX).** Same char-device code for channel 245
read-only, to learn the RFS frame format from real requests (headers only
in the log). Needed before an RFS server, not before data.

**D1. Kernel data path offline.** `ext_baaw`, pktproc DL (ring mode first),
rmnet0-7, UL over SBD 10/11. Build, checkpatch, W=1; no phone.

**D2. ext_baaw boot (one boot, no TX).** `modprobe exynos2200-cp
ext_baaw=1`: the SMC returns as on stock, CP ONLINE, GNSS fix still works.

**D3. pktproc init (one boot, no TX).** Info block written, CP ONLINE,
capability exchange as stock, no watchdog for 30 min, GNSS still works.

**U1. `omamobile-sipcd` offline.** SIM state, registration, the data
sequence of 2.3, SMS PDU send/receive, behind the sitd socket API; test
against a simulator built from captured I1/I2 messages.

**R1. [RADIO: consent + SIM] First radio-on.** SIM in, PIN off, a plan
with data. `NET_SERVICE_DOMAIN_CONFIG` CS+PS, then `PWR_PHONE_STATE`
NORMAL (the radio-on message), wait for NET_REGIST home/roaming. The
rat_mode guard must be switched off for this boot (`radio_guard=0`), so the
user's yes covers that too. Stop: no registration in 3 min (radio back to
LPM), any CP crash.

**R2. [RADIO: consent + SIM] Data.** Attach APN (0x0D14), define and
activate context 1, `GPRS_IP_CONFIGURATION` -> rmnet0 /32, ping, a
download. Then NetworkManager/omamobile-mmd integration.

**R3. [RADIO: consent + SIM] SMS.** Receive first (send one from another
phone), then one send with the user's number of choice. If the network
answers SMS only over IMS, stop here: SMS needs IMS (section 1).

**R4. Not planned: voice.** VoLTE needs an AP-side IMS stack (section 1).
Revisit only if an open IMS UE becomes available.

## 7. Built and checked offline

- Commit 86b4441ea on `modem/ipc1` (parent `modem/cp2` 0a54a7cb2), one
  file, +536/-4. Release `7.3.0-rc6-omamobile-push1-g86b4441ea9f5`.
- `bin/omamobile kernel`, `r0s-gpu-pass2-j4.sh`, `bin/omamobile modules`
  with `KERNEL_DIR=~/omamobile-kernel/wt/modem-ipc1
  KERNEL_OUT=~/omamobile-kernel/out-ipc1`: all three pass. Outputs
  `out-ipc1/arch/arm64/boot/Image.gz`,
  `out-ipc1/arch/arm64/boot/dts/exynos/exynos2200-r0s-modem.dtb`,
  `out-ipc1/modules-7.3.0-rc6-omamobile-push1-g86b4441ea9f5.tar.zst`
  (1873 modules). Logs `~/omamobile-kernel/build-ipc1{,-pass2,-mod}.log`.
- clang `W=1` on the driver: no warnings. `checkpatch --strict` on the
  code: clean (on the commit only the expected trailer notes: no
  Signed-off-by, which the human adds).
- `modinfo`: no alias (still never autoloads); new parameters `ipc_dev`,
  `ipc_tx`.
- `r0s-ipc.py selftest`: passes; the version request it builds is
  byte-identical to the stock `BuildIpcMiscMobileEquipmentVersion`.
- Not tested: anything on the phone. The ring arithmetic is shared with the
  layout that MODEM.md section 7 checked against stock and with `rfs_peek`,
  which read real frames on channel 245; the receive and send paths have
  never met the CP.

## 8. Sources

- Stock vendor image: `/vendor/lib64/libsec-ril.so` (5022144 bytes),
  `/vendor/etc/init/vendor.samsung.rild.rc`; system image:
  `priv-app/imsservice`, `lib64/libsec-ims.so`, `librtp.so`, `libSRTP.so`.
- Stock captures (private): `logcat-radio.txt`, `br2/dumpstate_board.txt`.
- Stock dtbo 7 `fragment@modemif` (iodevs, pktproc).
- Vendor kernel source SM-S901B: `drivers/soc/samsung/cpif/`
  (`link_device_memory_sbd.c`, `link_device.c`, `modem_io_device.c`,
  `ipc_io_device.c`, `include/sipc5.h`, `link_rx_pktproc.h`).
- libsamsung-ipc (GPL-2.0+), Shannon fork https://github.com/manoedinata/libsamsung-ipc
  (commit bba6a0d); samsungipcd (GPL-2.0) https://github.com/manoedinata/samsungipcd,
  upstream https://gitlab.com/sleirsgoevy/samsungipcd. Read for facts only;
  no code copied.
- This repo: `device/cheetah/MODEM-CLIENT.md`, `MODEM-SIT-RESEARCH.md`,
  `IMS-SHANNON.md` (the Pixel's SIT stack and its CP-side IMS).

## 9. Follow-up 2026-12-06: resets on `modem/ipc1`, and is the CP receiving?

### 9.1 What happened (reported, phone run by the coordinator)

g86b4441ea9f5 (`-modem` DTB): boot 1 reset about 43 s after CP ONLINE
with no reader (only `ls` of the nodes and `cat status`); boot 2 ran
3.5 min clean, then I1 `listen` decoded 40 messages on ipc0 and the phone
reset at about the end of the 60 s run (the SSH session dropped while the
script was printing its summary). No panic, empty pstore, no CP watchdog
line, and the journal ends minutes earlier (it wasn't flushed). The phone
is back on `modem/cp2` (4 h soak clean).

### 9.2 Analysis against `modem/cp2`

With no reader, the only runtime difference was: the CP's data interrupt
(already counted on cp2) also queued a work item, and that work item
returned without touching anything because no channel was open. Device
registration at probe is `misc_register` only; `status` gained counters
only. No new register, mailbox or ring access happens without an open
device. I found **no code path that explains boot 1**. It is still not
proven innocent: two resets in ten minutes against none in a four-hour
soak is a real signal. The ring code itself reads the same slots that
`rfs_peek` already read safely on cp2.

What an empty pstore means: the board's ramoops has a 1 MiB console
record (`exynos2200-r0s.dts`), so a warm reset that keeps DRAM should
leave the previous boot's console. Empty means DRAM wasn't kept or the
reset came from below Linux (PMIC power fault or the SoC watchdog). The
same was true of every earlier reset on this phone (UFS, camera), so
pstore has never worked here as a crash record.

Contributing factors to rule out [I]: the battery or charger state (the
soak ran on the charger), and whether the CP's own activity changed once
its rings were drained (on cp2, ring 235 sat full at 31 messages).

### 9.3 Change: commit b6839dfe0 on `modem/ipc1`, release `7.3.0-rc6-omamobile-push1-gb6839dfe0429`

Built in `out-ipc1` (kernel, pass 2, modules: all pass; tarball
`modules-7.3.0-rc6-omamobile-push1-gb6839dfe0429.tar.zst`); W=1 and
checkpatch clean; no module alias. The superseded g86b4441ea9f5 build is
gone from `out-ipc1`.

- `ipc_dev` now **defaults to 0**: no nodes, and the data interrupt
  schedules nothing unless a channel is open. With default options the
  kernel's runtime behaviour equals cp2.
- `ipc_debug=1` logs every drain (rp -> wp), send (group/index/type/len)
  and open/close with counters, never payloads.

### 9.4 Next try: one change per boot, all on the charger, note the battery %

Before each boot's tests (laptop, as soon as SSH answers; `dmesg -w` first
prints the whole ring buffer, so the boot-time modem lines are included):

```sh
ssh -i ~/.ssh/omamobile_ed25519 root@172.16.42.1 'dmesg -w' \
  | tee ~/android/reference/r0s-modem/runs/$(date +%H%M)-dmesg.txt
```

Optional, on the phone, so the on-disk journal ends close to a reset:
`mkdir -p /etc/systemd/journald.conf.d && printf '[Journal]\nSyncIntervalSec=5s\n' > /etc/systemd/journald.conf.d/90-r0s-test.conf && systemctl restart systemd-journald`
(remove it afterwards).

| Boot | Options | Run | Tells us |
|---|---|---|---|
| T1 | defaults (`ipc_dev=0`) | 30 min idle, `status` every 5 min | resets here = not the IPC code (build or environment) |
| T2 | `ipc_dev=1 ipc_debug=1` | 30 min, no reader | resets here = registration or the interrupt path |
| T3 | `ipc_dev=1 ipc_debug=1` | `listen` 60 s, then 15 min idle | the drain, or the CP's behaviour once its ring is drained |

Options go in `/etc/modprobe.d/omamobile-r0s-modem-test.conf` (`options
exynos2200-cp ipc_dev=1 ipc_debug=1`); remove the file afterwards.

After any reset, before anything else:

1. the tail of the dmesg stream file (the last IPC lines, `CP watchdog`,
   `ufshcd`, `SError`);
2. `ls /sys/fs/pstore/`;
3. a fresh read-only copy of the `debug` partition (found by `PARTNAME`,
   `ro=1`, `iflag=direct`, as the 38-partition backup), and on the laptop
   `strings -n4 debug.img | grep -E 'WDT:[01], P'`. sboot logs its reset
   status there ("WDT:1, PFR:..." in the 2026-12-04 backup): WDT = a
   watchdog reset, otherwise look at the PFR/PMIC fields. The partition is
   private (it holds boot logs).

### 9.5 Is the CP receiving or transmitting?

- **The I1 decodes of NET_REGIST ("act 123 domain 34 status 0x61") and
  DISP_ICON_INFO ("rssi 4") were wrong.** The decoder applied the old
  11- and 4-byte layouts to 179- and 19-byte protocol 4.1 messages; the
  values are noise and say nothing about radio activity. Fixed: those now
  print "4.1 layout, not decoded", and DISP_RSSI_INFO prints only how many
  payload bytes are neither 0x00 nor 0xff (shape, no values).
- **The CP announces its own radio state** in `PWR_PHONE_STATE` (0x0107)
  NOTI: byte 0 = 2, 3 or 4 is radio on, anything else is off. This is how
  stock rild reads it (`IpcProtocol41Power::IpcRxPwrState`, disassembled
  [R]). The decoder now prints it, with `<<<` when it is ON. Zero-risk check
  now: `python3 r0s-ipc.py decode /root/ipc0.cap` with the new script. Look
  for PWR_PHONE_STATE and PWR_PHONE_PWR_UP; the excerpt starts at mseq
  0x10, so the first 16 messages (where the CP's power-up messages would
  be) may be in the capture but not in the excerpt.
- **Stock does the same while its radio is off** [V, L]: the CP reported
  RADIO_OFF at 11:07:47.6, rild already got a network-state indication for
  slot 2 at 11:07:50.6, and the radio state went ON only at 11:07:51.0, when
  the RIL connected. Samsung rild has its own `RadioPowerUpHandler`, so on
  stock it is rild, not the CP, that sends the power-on. So NET/DISP status
  messages before power-on are normal, and don't mean the CP is searching.
- **Transmit risk: very low, for three independent reasons.**
  1. The CP boots in LPM and only `PWR_PHONE_STATE` NORMAL leaves it; nothing
     sends that (the kernel refuses it).
  2. rat_mode stayed 0.
  3. Even a CP in normal mode with **no SIM** can only camp in limited
     service. That is receive-only: a UE without a USIM does not attach and
     opens an RRC connection (and with it PRACH) only for an emergency call,
     which only the AP can start (CALL_OUTGOING, refused).

  What can't be excluded from the laptop: firmware behaviour outside 3GPP
  (test modes), but nothing here enters them. If a capture ever shows
  PWR_PHONE_STATE ON, the guard's premise is wrong: reboot to cp2 and stop.
- **Forcing strict LPM.** The only clean lever is the one rild uses for
  airplane mode: `PWR_PHONE_STATE` EXEC with LPM, 9 bytes `09 00 <mseq> 00
  01 07 01 01 00` (stock `IpcTxRadioPower` state 1). It can only switch
  the radio off. Adding exactly these bytes to the kernel allow-list is a
  one-line change. It is still a write to the CP, so it is the user's
  call, and it is needed only if a capture shows the radio ON. **Don't
  edit the NV copy** to force flight mode: which item does it is unknown,
  the CP checks its NV at boot (`nvStatus`), and a wrong edit breaks GNSS
  too.

## 10. The CP turns its radio on by itself: `modem/lpm1` (2026-12-06)

**Finding [V, phone].** Decoding `/root/ipc0.cap` with the corrected
decoder: mseq 01 PWR_PHONE_PWR_UP, mseq 05/06/0a/0b SEC_PIN_STATUS "card
not present", mseq 07 GEN_PHONE_RES (SMS_CBS_CFG GET, error 0x000d), **mseq
08 PWR_PHONE_STATE state 0x02 = radio ON**, while rat_mode stayed 0. So
after INIT_END this CP leaves LPM on its own. The rat_mode guard never saw
it. MODEM.md section 4 was wrong. With no SIM the CP can only camp in
limited service (receive only; no attach, no RRC without an emergency call
from the AP), so transmission is very unlikely, but radio on is not what
we promised. The CP was stopped and r0s-modem.service disabled until a fix
runs.

### 10.1 Kernel `modem/lpm1` (from `modem/cp2`, not from ipc1)

Worktree `~/omamobile-kernel/wt/modem-lpm1`, output
`~/omamobile-kernel/out-lpm1`. One commit on cp2 (see section 10.4).

- `lpm_at_online` (default 1, needs `init_end=1`): right after ONLINE the
  driver sends **exactly one** IPC message on ring 235, `09 00 01 00 01 07
  01 01 00` = PWR_PHONE_STATE EXEC LPM, the stock `IpcTxRadioPower` bytes
  for state 1 (airplane mode). It is one frame in the next UL slot plus the
  data interrupt (`INT_VALID | SEND_DATA` on mailbox line 0). There is no
  character device and no userspace path.
- Then, for up to `lpm_timeout` (10) s, it looks for a PWR_PHONE_STATE
  report (NOTI or RESP) queued **after** the request whose state is not
  2/3/4. Found: `radio_state LPM confirmed`. Not found: "RADIO: LPM not
  confirmed ... resetting the CP", the CP is reset (off-stopped) and
  `stage online` fails. The GEN_PHONE_RES answer code is recorded too
  (0x8000 = accepted).
- Guard: every second while ONLINE, a newer PWR_PHONE_STATE with state
  2/3/4 resets the CP ("RADIO: CP reports its radio ON ... after LPM"). The
  rat_mode check stays.
- `status`: `radio_state LPM|ON|unknown (state N, lpm sent S confirmed C,
  answer A)`.
- **Ring 235 is never consumed.** Its read pointer is never written, as on
  cp2. The driver only peeks at the queued slots (as `rfs_peek` does on
  ring 245) and parses the SIPC5 start, the channel and the 7-byte IPC
  header. The one new write is the UL frame. This keeps the CP's view of
  the DL ring identical to the 4-hour soak.
- **The price of not draining.** The ring holds 31 messages. In the
  capture the CP queued about one every 1.5 s, so after roughly a minute
  the ring is full. From then on, later radio-state reports are not
  visible, which is logged once ("IPC ring 235 full ..."), and only
  rat_mode is watched. A request sent when the ring is already full is
  not made: the CP is reset instead, because the answer couldn't be seen.
  To keep watching for the whole uptime the ring has to be drained (what
  ipc1 did; the resets there are unexplained, see section 9). Draining
  is not needed to see the LPM confirmation: the request goes out within
  about a second of ONLINE, when about 10 slots are used.
- Not tested on the phone. The UL send path has never run before (ipc1's
  I2 queries were not approved). The confirmation rule assumes the CP
  answers LPM with a PWR_PHONE_STATE report, as it reported "on". If it
  answers only with GEN_PHONE_RES, the driver fails closed and the CP is
  reset: then GNSS stays off and the rule needs one more look.

### 10.2 Does GNSS work with the CP in LPM?

- **Stock: yes in practice.** Airplane mode on stock is exactly this
  request (rild `IpcTxRadioPower` state 1 -> PWR_PHONE_STATE LPM), and
  Galaxy phones keep GPS in airplane mode [I, common knowledge; no stock
  capture of airplane mode + GPS here].
- **Firmware [F]:** Kepler's RF requests are served by the CP's `[GNSS-IF]`
  device manager: `GNSS_RFIC_START_STOP_REQ`,
  `HALDEVMNG_RficstartStopRequestHandler`, the `MARCONI_ON/OFF` state
  machine. Nothing in its strings ties it to the radio state, flight mode
  or a RAT. There is a "Hardware off-1/-2" branch in the link-status
  handler whose condition is unknown.
- **Our own evidence is confounded.** M7 (no INIT_END) failed with "CP RFIC
  resp timeout", and M8 (INIT_END) and the 670-fix run worked, **with the
  radio on** (the CP had switched it on). So we have not yet seen the RF
  grant in LPM. The test below decides. If GNSS fails in LPM, the user has
  to choose: GPS (radio on, no SIM, receive-only in practice) or radio off
  (no GPS, or a USB GNSS receiver).

### 10.3 One-boot test (attended, on the charger, no SIM)

Laptop, with the phone up on cp2:

```sh
cd ~/dev/jellespijker/phone/omamobile
R0S_DTB=exynos2200-r0s-modem ~/omamobile-kernel/r0s-pack-boot.sh ~/omamobile-kernel/out-lpm1
#   (+ the recovery image as usual)
DEVICE=r0s KERNEL_OUT=~/omamobile-kernel/out-lpm1 KERNEL_DIR=~/omamobile-kernel/wt/modem-lpm1 bin/omamobile modules-push
scp -i ~/.ssh/omamobile_ed25519 ~/dev/jellespijker/phone/modem-pkg/omamobile-r0s-modem-0.2.0-1-any.pkg.tar.zst root@172.16.42.1:/var/tmp/
```

Phone (root), still on cp2 (0.2.0's start script refuses the cp2 module,
so nothing boots the CP before the new kernel):

```sh
OMARCHY_ALLOW_DIRECT_PACMAN=1 pacman -U /var/tmp/omamobile-r0s-modem-0.2.0-1-any.pkg.tar.zst
grep lpm /usr/lib/modprobe.d/omamobile-r0s-modem.conf   # ... lpm_at_online=1 lpm_timeout=10
ls /etc/modprobe.d/ | grep -i -E 'r0s-modem|exynos2200' # nothing that overrides it
systemctl enable r0s-modem.service
```

Flash with `~/omamobile-kernel/r0s-cycle.sh ~/omamobile-kernel/out-lpm1`.
Start the stream the moment SSH answers (`dmesg -w` replays the boot):

```sh
ssh -i ~/.ssh/omamobile_ed25519 root@172.16.42.1 'dmesg -w' \
  | tee ~/android/reference/r0s-modem/runs/$(date +%H%M)-lpm1-dmesg.txt
```

Phone, right after boot:

```sh
D=/sys/bus/platform/devices/15940000.modem
uname -r                                  # 7.3.0-rc6-omamobile-push1-g<lpm1>
journalctl -b -u r0s-modem -o cat         # ... CP ONLINE (rat_mode 0, radio_state LPM)
dmesg | grep -E 'IPC ring 235|PWR_PHONE_STATE|radio_state|RADIO:'
grep -E '^(stage|radio_state)|rat_mode' $D/status
```

Pass: `IPC ring 235: N messages queued, radio state 2 before the request`
(N about 10; state 2 confirms the finding), `PWR_PHONE_STATE LPM -> CP`,
`radio_state LPM confirmed by the CP (state 0x1, ... ms, answer 0x8000)`
within a few seconds of `CP ONLINE`. `status`: `stage online`, `radio_state
LPM (state 1, lpm sent 1 confirmed 1, answer 32768)`, `rat_mode 0`.

Watch for 30 min (every 30 s):

```sh
for i in $(seq 60); do date +%T; grep -E '^(stage|radio_state)|rat_mode|wdt' $D/status; sleep 30; done
```

GNSS (Location on; outdoors or at a window for a fix):

```sh
omamobile-gnss on
sudo -u "$USER_NAME" /usr/lib/geoclue-2.0/demos/where-am-i -t 120   # as the session user; don't paste positions
journalctl -b -u omamobile-gnss -u r0s-gnss --no-pager | grep -c -E 'rfic request fail|CP RFIC resp timeout'   # 0
journalctl -b -u omamobile-gnss -u r0s-gnss --no-pager | grep -c 'CP RFIC resp:'                              # > 0
grep -E '^(stage|radio_state)' $D/status   # still online / LPM after the session
```

Pass: no `rfic request fail`, a `CP RFIC resp:` line, NMEA flowing (a fix
outdoors), radio_state still LPM, rat_mode 0.

**Stop conditions:**

- **any `RADIO:` line**, or `radio_state ON` in status: the CP is reset by
  the driver. Then `systemctl disable r0s-modem`, reboot, report;
- `stage` other than online;
- `CP watchdog`, an `ufshcd` error or SError;
- a phone reset: keep the stream file, then the `debug` partition copy of
  section 9.4.

Fail-closed behaviour to expect (not errors in the test): if LPM isn't
confirmed, r0s-modem logs `FAILED: stage online: off-stopped` or `FAILED: the
CP did not confirm radio off`, the CP stays off, and the GNSS units refuse
with "online but its radio is not confirmed off" or "is 'off-stopped'".

If GNSS fails in LPM (radio_state LPM but `rfic request fail` keeps
coming): stop, `omamobile-gnss off`, and give the user the choice of 10.2.
Do not turn off `lpm_at_online` without the user's yes.

Rollback: `systemctl disable r0s-modem` and reboot (CP never booted), or
flash the cp2 kernel and keep the service disabled.

### 10.4 Built and checked

- Commit d0a80034e on `modem/lpm1` (parent `modem/cp2` 0a54a7cb2), one
  file, +232/-3. Release `7.3.0-rc6-omamobile-push1-gd0a80034e6f9`.
- `bin/omamobile kernel`, `r0s-gpu-pass2-j4.sh`, `bin/omamobile modules`
  into `out-lpm1`: all pass (1873 modules,
  `modules-7.3.0-rc6-omamobile-push1-gd0a80034e6f9.tar.zst`; DTB
  `exynos2200-r0s-modem.dtb`). Logs `~/omamobile-kernel/build-lpm1{,-pass2,-mod}.log`.
- clang W=1 on the driver: no warnings. checkpatch --strict: code clean;
  on the commit only the trailer notes (Signed-off-by is the human's).
- modinfo: no alias; parameters `lpm_at_online`, `lpm_timeout`.
- Package `omamobile-r0s-modem` 0.2.0 (`~/dev/jellespijker/phone/modem-pkg`,
  sha256 48e908ad...): conf `init_end=1 radio_guard=1 lpm_at_online=1
  lpm_timeout=10`; `r0s-modem-start` refuses a module without
  `lpm_at_online` (so it never boots the CP on cp2 or ipc1) and requires
  `radio_state LPM ... confirmed 1` after online, else writes `off` and
  fails; `r0s-modem-online` (the GNSS units' gate) also requires it.
  shellcheck clean.

### 10.5 Run 1 failed closed (2026-12-06 14:46), and the fix

What the coordinator saw: `IPC ring 235: 0 messages queued, radio state
-1 before the request`, `PWR_PHONE_STATE LPM -> CP` in the same
millisecond, then after 10 s `RADIO: LPM not confirmed ... 0 messages`, CP
reset, service failed. The radio was not left on.

- **The kernel log of that run was lost.** The stream file holds only a
  BusyBox usage message: SSH answered from the initramfs, whose `dmesg` has
  no `-w`. So "INIT_END -> CP" can't be checked from it. In the code
  INIT_END is sent in the PHONE_START handler **before** the stage becomes
  ONLINE whenever `init_end=1` (the package sets it), so it preceded the
  request by microseconds. Too early: stock waits for INIT_END to be
  processed (150 ms) and refuses IPC writes before it ("INIT_END is not
  done", `ipc_io_device.c`).
- **Ring empty for 10 s:** the CP's IPC took longer than 10 s to come up.
  M8 saw the rings fill within ~30 s, not within 10. A likely reason [I]:
  on stock, rild answers the CP's RFS (file) requests at boot. Here they go
  unanswered and the CP's start-up waits on their timeouts. Stock's CP
  reported its radio state about 0.9 s after ONLINE.
- **`active 0` in the final status** was read after the CP was reset;
  `cp_active` (cp2ap bit 5, the vendor's `sbi_lte_active`) is the CP-alive
  line, so 0 there is expected.
- **Was the frame taken?** Unknown from that run. The `status` saved then
  has a line `sbd ch 235 UL rp X wp Y`: rp = wp means the CP took the
  frame, rp < wp means it never read it. The new build logs this itself.

New sequence (commit on `modem/lpm1`, section 10.6): INIT_END (in the
PHONE_START handler) -> ONLINE -> 150 ms -> wait up to `lpm_ready_timeout`
(60 s) for `cp_active` = 1 **and** PWR_PHONE_PWR_UP or a PWR_PHONE_STATE
report in ring 235 -> send LPM -> log when the CP's UL rp passes the frame
-> wait up to `lpm_timeout` (15 s) for a report that is not 2/3/4.
Any failure resets the CP. The failure line names the UL pointers and
whether the frame was taken.

**The radio-on window, plainly.** In the I1 capture the CP reported
PWR_PHONE_PWR_UP at mseq 01 and radio ON at mseq 08. We send LPM within
about 100 ms of seeing PWR_UP (or the first state report). If the CP
switches on before our request is processed, its radio is on for that
gap, typically a few seconds, until it applies LPM. Without a SIM that is
receive-only (cell search, no attach, no RRC without an emergency call).
This window can't be closed from our side: stock never sends IPC before
INIT_END is done (the kernel refuses it), there is no earlier channel, and
the CP sends nothing before INIT_END. Stock's own CP reported RADIO_OFF at
boot, so either stock's rild got LPM in first or the stock CP starts in
LPM for a reason we don't reproduce (NV/RFS state). Unknown.

### 10.6 Next one-boot run (`out-lpm1`, package 0.2.1)

Build: section 10.7. Package `omamobile-r0s-modem` 0.2.1: options
`lpm_ready_timeout=60 lpm_timeout=15`, start-script timeout 150 s, unit
`TimeoutStartSec=240`. Install as in 10.3 (`pacman -U` of
`omamobile-r0s-modem-0.2.1-1-any.pkg.tar.zst`, `modules-push` from
`out-lpm1`, `r0s-pack-boot.sh` with `exynos2200-r0s-modem`, then
`r0s-cycle.sh ~/omamobile-kernel/out-lpm1`). The service stays enabled.

Kernel log capture (laptop). Wait for the **real** root, then read
`/dev/kmsg`: it replays the whole boot buffer and follows, and works with
any `cat`:

```sh
until ssh -o ConnectTimeout=3 -i ~/.ssh/omamobile_ed25519 root@172.16.42.1 test -x /usr/bin/systemctl 2>/dev/null; do sleep 2; done
ssh -i ~/.ssh/omamobile_ed25519 root@172.16.42.1 'cat /dev/kmsg' \
  | tee ~/android/reference/r0s-modem/runs/$(date +%H%M)-lpm1b-kmsg.txt
```

(The service may still be in its wait when this connects; that's fine,
the replay includes everything since boot.)

Phone:

```sh
D=/sys/bus/platform/devices/15940000.modem
uname -r                                # ...-g<new lpm1 commit>
systemctl status r0s-modem --no-pager | head -5    # may still be "activating" for up to ~80 s
journalctl -b -u r0s-modem -o cat
dmesg | grep -E 'INIT_END|CP ONLINE|IPC ring 235|PWR_PHONE_STATE|LPM frame|radio_state|RADIO:'
grep -E '^(stage|radio_state)|rat_mode|sbd ch 235' $D/status
```

Expected lines, in order:

1. `INIT_END -> CP`, then `CP ONLINE (...)`;
2. `IPC ring 235 after T ms: N messages, cp_active 1, PWR_UP 1, radio state S`
   (T is anything up to 60000; record T, N, S; S may be 2);
3. `PWR_PHONE_STATE LPM -> CP (UL rp a wp a -> a+1)`;
4. `LPM frame taken by the CP after X ms (UL rp a+1)`;
5. `radio_state LPM confirmed by the CP (state 0x1, Y ms, answer 0x8000)`.

Status: `stage online`, `radio_state LPM (state 1, lpm sent 1 confirmed 1,
answer 32768)`, `rat_mode 0`, `sbd ch 235 UL rp == wp`. Then the 30-minute
watch and the GNSS check exactly as in 10.3.

Reading a failure (the CP is reset in every case, which is safe):

| Last driver line | Meaning | Next |
|---|---|---|
| `the CP's IPC did not come up within 60 s` (with `cp_active 0`) | the CP never signalled alive after INIT_END | check the INIT_END line; compare with M8's timing |
| same, with `cp_active 1, PWR_UP 0, radio state -1, 0 messages` | alive, but nothing on ring 235 | the CP's IPC waits for something else (RFS answers?); stop and report |
| `LPM not confirmed ... frame NOT taken` | the CP never read our UL slot | UL path or timing bug: report the UL rp/wp |
| `LPM not confirmed ... frame taken`, a state report ON or none | the CP took the request and ignored it, or answers another way | report `answer` (the GEN code) and the state |

Stop conditions as in 10.3: any `RADIO:` line, `radio_state ON`, a CP
watchdog, UFS errors, a phone reset. Keep the kmsg file.

### 10.7 Built and checked (second lpm1 commit)

- Commit aafcc8cde on `modem/lpm1` (on d0a80034e). Release
  `7.3.0-rc6-omamobile-push1-gaafcc8cde9c8`; `out-lpm1` rebuilt (kernel,
  pass 2, modules: all pass, 1873 modules,
  `modules-7.3.0-rc6-omamobile-push1-gaafcc8cde9c8.tar.zst`; the old
  d0a80034e tarball was removed so `modules-push` can't pick it).
- clang W=1: no warnings; checkpatch --strict: code clean (trailer notes
  only); modinfo: no alias, parameters `lpm_at_online`,
  `lpm_ready_timeout`, `lpm_timeout`.
- Package 0.2.1 (sha256 ac496899...), shellcheck clean.
