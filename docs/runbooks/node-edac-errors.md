# Node EDAC/ECC memory errors

These alerts are generated from the Linux EDAC counters exported by node-exporter.
Correctable errors were repaired by ECC before reaching the operating system, but
an increasing count can indicate a degrading DIMM, memory channel, motherboard, or
CPU memory controller. An uncorrectable error means ECC could not recover the data
and must be treated as a potential integrity and availability incident.

## Alert levels

- `NodeEDACCorrectableErrors` warns when a node records 1–9 new correctable errors
  in 15 minutes.
- `NodeEDACCorrectableErrorsBurst` is critical when a node records at least 10 new
  correctable errors in 15 minutes.
- `NodeEDACUncorrectableErrors` is critical whenever the uncorrectable-error counter
  is non-zero.

The counters normally reset when the node reboots. The alert expressions use
`increase()` for correctable errors so counter resets do not create a false burst.

## Triage

1. Identify the Kubernetes node from the alert's node-exporter `instance` address.
2. Confirm the current EDAC counters and determine which memory controller, channel,
   and DIMM location is accumulating errors.
3. Capture Talos kernel messages before rebooting the node:

   ```shell
   talosctl -n <node-ip> dmesg | rg -i 'edac|mce|machine check|hardware error'
   ```

4. Check whether the node also shows I/O latency, pod failures, kernel panics,
   thermal events, or PCIe/NVMe errors. These can be consequences or independent
   failures and should not be assumed to have the same cause without evidence.
5. Compare the EDAC counters with the other physical nodes to establish whether the
   problem is isolated.

## Mitigation

- For a single correctable error, retain the evidence and watch whether it recurs.
- For a correctable-error burst, prepare a controlled cordon and drain. Verify spare
  capacity, PodDisruptionBudgets, database leadership, and replicated storage first.
- For any uncorrectable error, prioritize evacuation. Avoid scheduling new workloads
  and drain the node as soon as doing so is safer than leaving workloads in place.
- Do not reboot before collecting EDAC and MCE evidence; retained kernel records and
  counters may be lost.

After evacuation, provide the server vendor with timestamps, the affected EDAC
channel/DIMM location, MCE records, hardware inventory, firmware version, and a
comparison with unaffected nodes. Keep the node cordoned until the hardware has
been inspected or replaced and a post-maintenance memory test is clean.

## Case history

- [`2026-07-14 - Repeated EDAC/MCE memory errors on tc-prod-wk-dima`](../rca/2026-07-14-dima-edac-memory-errors.md)
  documents a 48,509-error intermittent fault, a clean but non-conclusive vendor
  test, the production-load validation used before returning the node to service,
  and the stricter recurrence policy for that node.
