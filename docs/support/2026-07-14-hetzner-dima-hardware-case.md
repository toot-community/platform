# Hetzner support case: repeated ECC/MCE errors on `5.9.13.35`

## Robot ticket fields

**Server:** dedicated server with main IPv4 `5.9.13.35`

**Subject:** Repeated ECC/MCE errors on 5.9.13.35 - request hardware diagnostics and replacement

**Message:**

```text
Hello Hetzner Support,

We are seeing a severe and repeatable ECC/Machine Check problem on the dedicated
server with main IPv4 5.9.13.35 (hostname tc-prod-wk-dima). We have removed the
affected database replica from its read path. The server is cordoned, drained,
and READY FOR MAINTENANCE. We would like you to perform a full hardware check,
with particular attention to RAM, DIMM slots, the CPU memory controller, and
the mainboard.

The Linux EDAC counter currently reports:

- 48,509 corrected ECC errors since the current boot
- 0 uncorrected ECC errors
- all 48,509 errors on mc0 / csrow0 / channel1
- memory type: unbuffered DDR4, SECDED ECC

The retained kernel log contains 327 complete corrected Machine Check records
between 2026-07-13 06:49:46 UTC and 08:04:31 UTC. Of these, 110 have the
MC18_STATUS overflow bit set. Almost every record identifies the same physical
address and all records have the same IPID and syndrome:

- MC18_STATUS: 0x9c2040000000011b or 0xdc2040000000011b
- Error address: 0x0000000bd22d08c0 (326/327 retained records)
- IPID: 0x0000009600150f00
- Syndrome: 0x35b700400a800d00
- Decoder: AMD Unified Memory Controller, L3/GEN, memory read
- EDAC location: mc0 / csrow0 / channel1

Representative kernel record:

  mce: [Hardware Error]: Machine check events logged
  [Hardware Error]: Corrected error, no action required.
  [Hardware Error]: CPU:0 (17:71:0) MC18_STATUS[-|CE|MiscV|AddrV|-|-|SyndV|CECC|-|-|-]: 0x9c2040000000011b
  [Hardware Error]: Error Addr: 0x0000000bd22d08c0
  [Hardware Error]: IPID: 0x0000009600150f00, Syndrome: 0x35b700400a800d00
  [Hardware Error]: Unified Memory Controller Ext. Error Code: 0
  EDAC MC0: 1 CE Cannot decode normalized address on mc#0csrow#0channel#1 (csrow:0 channel:1 page:0x0 offset:0x0 grain:64 syndrome:0x40)
  [Hardware Error]: cache level: L3/GEN, tx: GEN, mem-tx: RD

Historical monitoring shows that the counter began increasing shortly after
the current boot and escalated sharply from 2026-07-03 through 2026-07-13. The
two other physical servers in the same cluster both report 0 corrected and 0
uncorrected ECC errors over the same 21-day observation period. One of those
servers uses the same ASRock Rack B450D4U-V1L mainboard, BIOS L2.12, CPU type,
RAM model, and RAM speed, and has no EDAC errors.

Hardware inventory:

- Mainboard: ASRock Rack B450D4U-V1L
- BIOS: American Megatrends L2.12, 2024-08-30
- CPU: AMD Ryzen 9 3900, 12 cores / 24 threads
- RAM: 4 x 32 GiB Samsung M391A4G43MB1-CTD ECC UDIMM at 2666 MT/s
- DIMM serials: 041B30CC, 041B30D5, 041B2F76, 041B31D4
- OS: Talos Linux v1.13.5, kernel 6.18.36-talos

We found no uncorrected/fatal MCE, kernel panic, thermal trip/throttling,
watchdog lockup, NVMe timeout/reset, block I/O error, filesystem error, or PCIe
AER error in the retained host logs. Both NVMe controllers are live and all
PCIe AER counters for them are zero. This points to the memory path rather than
the storage devices, although you are welcome to include the storage devices
in the full hardware test.

Please:

1. Run a full offline memory and hardware diagnostic.
2. Identify and replace the faulty DIMM, DIMM slot, mainboard, or CPU/memory
   controller as indicated by your test results.
3. The server is `READY FOR MAINTENANCE`. You may power it down and proceed
   with diagnostics and replacement as soon as possible; no separate
   appointment is required.
4. Preserve both installed NVMe devices and all data. Do not reinstall the OS,
   repartition, initialize, wipe, or replace either NVMe device without our
   explicit approval.

Installed NVMe devices that must be preserved:

- Samsung MZQLB1T9HAJR-00007, serial S439NA0N407833
- Samsung MZQLB1T9HAJR-00007, serial S439NA0N407836

The server is available for an offline test now. Please let us know whether you
need us to boot the Rescue System or whether your data-center technician will
handle the diagnostic environment.

Kind regards,
```

## Before submitting

- Open the request from the server with main IPv4 `5.9.13.35` in Robot so it is
  routed to the correct data-center team.
- Verify immediately before submitting that the node remains cordoned and
  drained and that the remaining cluster is healthy.
- Attach or paste the relevant sections of
  `2026-07-14-dima-hardware-evidence.txt` if support asks for raw evidence.
- The node was successfully drained on 2026-07-14 at approximately 13:21 UTC.
