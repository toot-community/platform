# 2026-07-14 - Repeated EDAC/MCE memory errors on `tc-prod-wk-dima`

## Summary

`tc-prod-wk-dima` (`5.9.13.35`) accumulated 48,509 corrected ECC memory
errors during one boot. All errors were reported on the same logical EDAC
location, `mc0/csrow0/channel1`, and retained Machine Check records almost
always referenced the same physical address, IPID, and syndrome. The other two
physical workers reported no corrected or uncorrected ECC errors over the same
observation period.

The node was cordoned and drained, and Hetzner performed an offline hardware
check and stress test. Hetzner found no reproducible CPU, DIMM, NVMe, NIC, PCIe,
or system-log fault and did not replace hardware. A clean offline test does not
invalidate the earlier kernel evidence: the most accurate conclusion is an
**intermittent, currently non-reproducible memory-path fault**. The affected
component could have been a DIMM, DIMM slot, mainboard trace, CPU memory
controller, or a transient firmware/electrical condition.

After the maintenance reboot, dima was returned to production under sustained
Longhorn rebuild load. Its corrected and uncorrected EDAC counters remained at
zero, there were no new hardware-error kernel records, and all 15 Longhorn
volumes ultimately returned to healthy state with all 45 replicas `RW`.

The node remains in service, but any new corrected error on dima should be
treated as a recurrence of this case rather than as an unrelated first event.

## Impact

- Dima was unavailable to the cluster while cordoned, drained, and offline for
  the Hetzner test.
- A toot.community PostgreSQL read replica on dima had been unavailable or
  lagging and was later removed from the read path.
- Users intermittently saw HTTP 500 responses, empty home timelines, and failed
  notification requests. Mastodon could retrieve timeline identifiers from
  Redis while subsequent database reads through the stale replica returned an
  incomplete view.
- The observed Rails `NoMethodError` in `StatusRelationshipsPresenter` was
  consistent with incomplete status relationship data. It was not evidence of
  Redis corruption.
- The separate `InvalidMimeType ("*" is not a valid MIME type)` exception was a
  malformed HTTP MIME value and was not attributed to this hardware incident.
- No uncorrected ECC error, confirmed data corruption, or data loss was
  observed.

Correctable ECC errors are normally repaired before software consumes the
affected data. Their usual immediate effect is therefore a kernel/EDAC event,
not an application exception. A high-rate storm can add interrupt and logging
overhead and, more importantly, indicates an elevated risk of a future
uncorrectable error. The application symptoms in this case were operationally
associated with the prolonged node and replica outage; they were not proven to
have been caused by bad memory reaching Mastodon.

## Timeline

Times are UTC unless noted otherwise.

| Time | Event |
|---|---|
| 2026-06-23 14:00 | VictoriaMetrics first records an increase in dima's corrected EDAC counter. |
| 2026-07-03 through 2026-07-13 | The error rate accelerates, with several days adding thousands of corrected errors. |
| 2026-07-13 06:49-08:04 | Retained kernel log contains 327 complete corrected Machine Check records. |
| 2026-07-14 | Investigation confirms 48,509 corrected and 0 uncorrected errors, isolated to dima and logical channel `mc0/csrow0/channel1`. |
| 2026-07-14, before 13:21 | The stale toot.community PostgreSQL read replica is removed from the read path. |
| 2026-07-14 approximately 13:21 | Dima is successfully cordoned and drained. |
| 2026-07-14 13:43 | An `edac-util -v` equivalent is captured directly from Linux EDAC sysfs for Hetzner. |
| 2026-07-14 | Hetzner is authorized to take the server offline for a five-to-six-hour full hardware check. |
| 2026-07-14 18:45 | Dima boots again after Hetzner's maintenance window. |
| 2026-07-15 | Hetzner reports all CPU, DIMM, NVMe, NIC, PCIe, stress, and system-log checks successful, with no fault found. |
| 2026-07-15 approximately 06:30 | Dima is uncordoned and resumes production scheduling. Longhorn begins rebuilding third replicas. |
| 2026-07-15 06:37-06:55 | Several concurrent Longhorn file-sync attempts fail with `connection reset by peer` and are automatically retried. No instance-manager restart, node pressure, Cilium error, or kernel hardware/network error accompanies them. |
| 2026-07-15 07:00 | The toot.community Redis replica on dima finishes rebuilding and becomes `RW`. |
| 2026-07-15 07:24 | The VictoriaLogs replica rebuild completes. |
| 2026-07-15 07:31 | The VictoriaMetrics replica rebuild completes. All 15 Longhorn volumes are healthy and all 45 replicas are `RW`. |

## Evidence before maintenance

### EDAC counters

| Counter/location | Value |
|---|---:|
| `mc0/ce_count` | 48,509 |
| `mc0/ue_count` | 0 |
| `mc0/csrow0/channel1` corrected | 48,509 |
| All other channels corrected | 0 |

The counter was intermittent rather than continuously increasing. Daily
increases ranged from single digits to several thousand errors. Dima's peers
`tc-prod-wk-yuka` and `tc-prod-wk-lyuba` both remained at zero corrected and
zero uncorrected errors over the same 21-day metrics window. Lyuba is a useful
control because it uses the same mainboard, BIOS, CPU family, RAM model, and
memory speed.

### Machine Check pattern

The kernel retained 327 complete corrected Machine Check records. Of those,
326 referenced address `0x0000000bd22d08c0`; all 327 shared:

- IPID `0x0000009600150f00`;
- syndrome `0x35b700400a800d00`;
- AMD Unified Memory Controller decoding;
- logical location `mc0/csrow0/channel1`;
- a corrected memory-read error classification.

This repetition made random software or generic log noise implausible. The AMD
EDAC driver could not decode the normalized address into a guaranteed physical
DIMM slot, so the evidence could not identify one field-replaceable unit by
serial number.

### Other hardware signals

The retained host logs contained no uncorrected/fatal MCE, kernel panic,
thermal trip, watchdog lockup, NVMe timeout/reset, block I/O error, filesystem
error, PCIe AER error, OOM kill, or RCU stall. Dima did show intermittent
system-disk write latency during part of the MCE window, but there was no NVMe,
PCIe, or block-layer error proving a common cause. The earlier sustained I/O
lag case was primarily on yuka, not dima.

Full raw evidence is retained in:

- [`../support/2026-07-14-dima-hardware-evidence.txt`](../support/2026-07-14-dima-hardware-evidence.txt)
- [`../support/2026-07-14-dima-edac-util-equivalent.txt`](../support/2026-07-14-dima-edac-util-equivalent.txt)
- [`../support/2026-07-14-hetzner-dima-hardware-case.md`](../support/2026-07-14-hetzner-dima-hardware-case.md)

## Hetzner result

Hetzner reported the following offline checks as successful:

- CPU and clock speed;
- four memory modules with serials `041B30D5`, `041B30CC`, `041B31D4`, and
  `041B2F76`;
- both Samsung NVMe devices, including SMART tests and error counters;
- NIC negotiated speed, NIC error counters, and PCIe error counters;
- full stress test;
- system-log inspection.

No fault was reproduced and no component was replaced. This result establishes
that the server passed the vendor's test at that time. It does not explain the
48,509 earlier corrected errors or prove that an intermittent fault cannot
recur.

## Recovery validation

Before dima was returned to service:

- the node had completed the Hetzner test and rebooted cleanly;
- current EDAC counters were zero;
- no new MCE or hardware-error kernel records were present;
- the remaining cluster had healthy database primaries and sufficient replica
  capacity.

After uncordoning, validation continued through a full production storage
rebuild rather than stopping at Kubernetes `Ready`:

- all CNPG clusters reported every configured instance ready;
- all three toot.community Redis pods were ready, including the member on dima;
- the dima Longhorn instance-manager remained ready with zero restarts and no
  memory, disk, or PID pressure;
- transient rebuild resets stopped after the initial high-concurrency period;
- all Longhorn volumes became healthy and every replica became `RW`;
- toot.community's instance and public-timeline APIs returned HTTP 200;
- final EDAC values remained `ce_count=0`, `ue_count=0`, affected-channel
  count `0`, and affected-rank/DIMM count `0`.

## Root-cause assessment

### Confirmed

- Linux and node-exporter observed a real, large corrected-ECC counter increase.
- Kernel Machine Check records consistently identified one memory-controller
  path and nearly one physical address.
- The signal was isolated to dima; peer nodes remained clean.
- The toot.community read replica on the long-cordoned node was stale or lagging
  and had to be removed from the read path.
- Before this incident, EDAC metrics were scraped but no alert notified on an
  increasing counter. Detection depended on manual investigation.

### Not confirmed

- Which DIMM, slot, mainboard path, or CPU memory-controller component caused
  the corrected errors.
- Whether the intermittent system-disk latency and ECC storm had a common
  physical cause.
- That corrected ECC data reached an application or corrupted persistent data.
- That the Longhorn rebuild resets were hardware-induced. Their successful
  retries, absence of host/network errors, and cessation as concurrent rebuilds
  completed point instead to transient rebuild pressure.

### Working conclusion

The incident was an intermittent memory-path fault that was not reproducible
during Hetzner's offline test. Rebooting cleared the counters, not the historical
evidence. Dima can remain in service while clean, but recurrence should trigger
immediate evidence capture and renewed vendor escalation.

## Detection and monitoring

Commit `2510128` added the `node-hardware` VictoriaMetrics rule group and the
[`node-edac-errors.md`](../runbooks/node-edac-errors.md) response runbook:

| Alert | Condition | Severity |
|---|---|---|
| `NodeEDACCorrectableErrors` | 1-9 new correctable errors within 15 minutes, sustained for 2 minutes | warning |
| `NodeEDACCorrectableErrorsBurst` | At least 10 new correctable errors within 15 minutes, sustained for 2 minutes | critical |
| `NodeEDACUncorrectableErrors` | Uncorrectable counter greater than zero | critical |

The correctable rules use `increase()` so a reboot and counter reset do not
create a false burst. The uncorrectable rule deliberately remains active for
the lifetime of a boot once a non-zero error has been recorded.

### Dima-specific recurrence policy

Because dima already has this history, any new corrected EDAC event on it is a
recurrence even if it only triggers the warning threshold:

1. Capture the current counters, affected channel/rank, Talos `dmesg`, boot
   time, and exact first/last event timestamps before rebooting.
2. Check MCE address, IPID, and syndrome against this RCA.
3. Compare dima with yuka and lyuba over the same metrics window.
4. If the same channel, address, IPID, or syndrome recurs, cordon the node after
   verifying cluster capacity and prepare a controlled drain.
5. Reopen the Hetzner case with the new post-test evidence and request component
   replacement even if a second generic stress test is clean.
6. Treat any uncorrectable error as an integrity and availability incident and
   evacuate the node as soon as cluster safety permits.

### Routine checks

The alert is the primary detector. During maintenance or follow-up inspection,
use the runbook and verify both aggregate and per-location counters:

```sh
talosctl -n 5.9.13.35 read /sys/devices/system/edac/mc/mc0/ce_count
talosctl -n 5.9.13.35 read /sys/devices/system/edac/mc/mc0/ue_count
talosctl -n 5.9.13.35 read /sys/devices/system/edac/mc/mc0/csrow0/ch1_ce_count
talosctl -n 5.9.13.35 dmesg | rg -i 'edac|mce|machine check|hardware error'
```

Also verify that all three rules remain loaded and healthy in vmalert after
monitoring changes. A healthy, inactive rule means evaluation works and no
current threshold is crossed; absence of the rule is not a clean bill of
health.

## Follow-up actions

- [x] Remove the stale toot.community PostgreSQL replica from the read path.
- [x] Cordon and drain dima before vendor maintenance.
- [x] Supply Hetzner with EDAC sysfs, MCE, inventory, peer-comparison, and
  storage/PCIe evidence.
- [x] Run the Hetzner offline hardware and stress test.
- [x] Validate dima under sustained production and Longhorn rebuild load before
  closing recovery.
- [x] Add warning and critical EDAC alerts and a response runbook.
- [ ] Keep dima under heightened EDAC observation for at least 30 days after
  the 2026-07-14 maintenance reboot.
- [ ] Reopen the Hetzner case and request component replacement on any matching
  recurrence.
- [ ] When this RCA is reviewed after the observation period, record whether
  dima remained at zero or append the recurrence and replacement outcome.
