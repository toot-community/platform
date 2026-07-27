#!/usr/bin/env python3
"""
Clear Longhorn snapshot-controller attachment tickets that match the known
"logically removed snapshot keeps volume attached" failure mode.

Default mode is read-only. Add --execute to patch Longhorn VolumeAttachment CRs.
"""

from __future__ import annotations

import argparse
import json
import os
import subprocess
import sys
import time


LONGHORN_NAMESPACE = "longhorn-system"
SNAPSHOT_TICKET_PREFIX = "snapshot-controller-"
SNAPSHOT_TICKET_TYPE = "snapshot-controller"
CSI_TICKET_TYPE = "csi-attacher"


class Candidate:
    def __init__(self, volume, ticket, snapshot, node):
        self.volume = volume
        self.ticket = ticket
        self.snapshot = snapshot
        self.node = node
        self.safe = True
        self.reasons = []
        self.warnings = []

    def reject(self, reason):
        self.safe = False
        self.reasons.append(reason)

    def warn(self, warning):
        self.warnings.append(warning)


def json_pointer_escape(value):
    return value.replace("~", "~0").replace("/", "~1")


def snapshot_name_from_ticket(ticket_id):
    if not ticket_id.startswith(SNAPSHOT_TICKET_PREFIX):
        return None
    return ticket_id[len(SNAPSHOT_TICKET_PREFIX) :]


def get_in(obj, path, default=None):
    current = obj
    for key in path:
        if not isinstance(current, dict) or key not in current:
            return default
        current = current[key]
    return current


def dict_len(value):
    return len(value) if isinstance(value, dict) else 0


def engine_volume_name(engine):
    spec_name = get_in(engine, ["spec", "volumeName"])
    if spec_name:
        return spec_name

    name = get_in(engine, ["metadata", "name"], "")
    if name.endswith("-e-0"):
        return name[:-4]
    return None


def purge_is_active_or_unknown(engine):
    status = engine.get("status", {})

    if status.get("snapshotPurgeStatus"):
        return True

    for purge_status in (status.get("purgeStatus") or {}).values():
        if purge_status.get("isPurging"):
            return True
        if purge_status.get("error"):
            return True
        if purge_status.get("progress") not in (None, 0):
            return True
        if purge_status.get("state"):
            return True

    return False


def evaluate_volume_attachment(volume_attachment, snapshots_by_name, engines_by_volume, node_filter=None):
    volume = get_in(volume_attachment, ["metadata", "name"]) or get_in(volume_attachment, ["spec", "volume"])
    tickets = get_in(volume_attachment, ["spec", "attachmentTickets"], {}) or {}
    ticket_statuses = get_in(volume_attachment, ["status", "attachmentTicketStatuses"], {}) or {}
    candidates = []

    for ticket_id, ticket in sorted(tickets.items()):
        if ticket.get("type") != SNAPSHOT_TICKET_TYPE:
            continue

        node_id = ticket.get("nodeID", "")
        if node_filter and node_id != node_filter:
            continue

        snapshot_name = snapshot_name_from_ticket(ticket_id)
        candidate = Candidate(volume, ticket_id, snapshot_name, node_id)
        candidates.append(candidate)

        if not snapshot_name:
            candidate.reject("Ticket id does not use the snapshot-controller-<snapshot> shape")
            continue

        status = ticket_statuses.get(ticket_id, {})
        if status.get("satisfied") is not True:
            candidate.reject("Attachment ticket is not satisfied=true")

        other_non_csi_tickets = [
            other_id
            for other_id, other_ticket in sorted(tickets.items())
            if other_id != ticket_id and other_ticket.get("type") != CSI_TICKET_TYPE
        ]
        if other_non_csi_tickets:
            candidate.reject(
                "Other non-CSI attachment tickets are present: "
                + ", ".join(other_non_csi_tickets)
            )

        csi_tickets = [
            other_id
            for other_id, other_ticket in sorted(tickets.items())
            if other_ticket.get("type") == CSI_TICKET_TYPE
        ]
        if csi_tickets:
            candidate.warn(
                "CSI ticket(s) are present; removing this snapshot ticket will not detach the volume while the workload remains attached"
            )

        snapshot = snapshots_by_name.get(snapshot_name)
        if not snapshot:
            candidate.reject("Matching Longhorn Snapshot CR is missing")
            continue

        if get_in(snapshot, ["spec", "volume"]) != volume:
            candidate.reject("Snapshot CR points at a different volume")

        if not get_in(snapshot, ["metadata", "deletionTimestamp"]):
            candidate.reject("Snapshot CR is not marked for deletion")

        finalizers = get_in(snapshot, ["metadata", "finalizers"], []) or []
        if "longhorn.io" not in finalizers:
            candidate.reject("Snapshot CR does not have the longhorn.io finalizer")

        if get_in(snapshot, ["status", "markRemoved"]) is not True:
            candidate.reject("Snapshot CR is not markRemoved=true")

        if get_in(snapshot, ["status", "readyToUse"]) is not False:
            candidate.reject("Snapshot CR is not readyToUse=false")

        if get_in(snapshot, ["status", "error"]):
            candidate.reject("Snapshot CR has a non-empty status.error")

        if dict_len(get_in(snapshot, ["status", "children"], {})) < 1:
            candidate.reject("Snapshot CR has no children; this does not match the logically-removed snapshot case")

        engine = engines_by_volume.get(volume)
        if not engine:
            candidate.reject("No Longhorn Engine CR found for volume")
            continue

        if get_in(engine, ["status", "currentState"]) != "running":
            candidate.reject("Engine is not running")

        if purge_is_active_or_unknown(engine):
            candidate.reject("Engine reports active or non-idle snapshot purge state")

        engine_snapshot = get_in(engine, ["status", "snapshots", snapshot_name])
        if not engine_snapshot:
            candidate.reject("Engine snapshot metadata is missing")
            continue

        if engine_snapshot.get("removed") is not True:
            candidate.reject("Engine snapshot metadata is not removed=true")

        if dict_len(engine_snapshot.get("children", {})) < 1:
            candidate.reject("Engine snapshot metadata has no children")

    return candidates


def parse_json_output(stdout):
    starts = [index for index in (stdout.find("{"), stdout.find("[")) if index != -1]
    if not starts:
        raise ValueError("kubectl did not return JSON")
    return json.loads(stdout[min(starts) :])


def run_kubectl(args, namespace=None, context=None, kubectl="kubectl"):
    command = [kubectl]
    if context:
        command.extend(["--context", context])
    if namespace:
        command.extend(["-n", namespace])
    command.extend(args)

    result = subprocess.run(command, text=True, capture_output=True)
    if result.returncode != 0:
        if result.stderr:
            sys.stderr.write(result.stderr)
        if result.stdout:
            sys.stderr.write(result.stdout)
        raise SystemExit(result.returncode)
    return result.stdout


def kubectl_json(args, namespace=None, context=None, kubectl="kubectl"):
    stdout = run_kubectl(args + ["-o", "json"], namespace=namespace, context=context, kubectl=kubectl)
    return parse_json_output(stdout)


def load_state(args):
    namespace = args.namespace
    context = args.context
    kubectl = args.kubectl

    volume_attachments = kubectl_json(
        ["get", "volumeattachments.longhorn.io"],
        namespace=namespace,
        context=context,
        kubectl=kubectl,
    ).get("items", [])
    snapshots = kubectl_json(
        ["get", "snapshots.longhorn.io"],
        namespace=namespace,
        context=context,
        kubectl=kubectl,
    ).get("items", [])
    engines = kubectl_json(
        ["get", "engines.longhorn.io"],
        namespace=namespace,
        context=context,
        kubectl=kubectl,
    ).get("items", [])

    snapshots_by_name = {get_in(snapshot, ["metadata", "name"]): snapshot for snapshot in snapshots}
    engines_by_volume = {
        volume_name: engine
        for engine in engines
        for volume_name in [engine_volume_name(engine)]
        if volume_name
    }

    return volume_attachments, snapshots_by_name, engines_by_volume


def collect_candidates(args):
    volume_attachments, snapshots_by_name, engines_by_volume = load_state(args)
    candidates = []

    volume_filter = set(args.volume or [])
    ticket_filter = set(args.ticket or [])

    for volume_attachment in volume_attachments:
        volume = get_in(volume_attachment, ["metadata", "name"])
        if volume_filter and volume not in volume_filter:
            continue

        for candidate in evaluate_volume_attachment(
            volume_attachment, snapshots_by_name, engines_by_volume, args.node
        ):
            if ticket_filter and candidate.ticket not in ticket_filter:
                continue
            candidates.append(candidate)

    return candidates


def print_candidates(candidates, show_blocked=True):
    safe = [candidate for candidate in candidates if candidate.safe]
    blocked = [candidate for candidate in candidates if not candidate.safe]

    print(f"Safe stale ticket candidates: {len(safe)}")
    for candidate in safe:
        print(
            f"SAFE volume={candidate.volume} snapshot={candidate.snapshot} "
            f"ticket={candidate.ticket} node={candidate.node}"
        )
        for warning in candidate.warnings:
            print(f"  warning: {warning}")

    if show_blocked:
        print(f"Blocked snapshot-controller tickets: {len(blocked)}")
        for candidate in blocked:
            print(
                f"BLOCKED volume={candidate.volume} snapshot={candidate.snapshot} "
                f"ticket={candidate.ticket} node={candidate.node}"
            )
            for reason in candidate.reasons:
                print(f"  reason: {reason}")
            for warning in candidate.warnings:
                print(f"  warning: {warning}")
    elif blocked:
        print(f"Blocked snapshot-controller tickets: {len(blocked)} (hidden)")


def patch_ticket(args, candidate):
    patch = [
        {
            "op": "remove",
            "path": f"/spec/attachmentTickets/{json_pointer_escape(candidate.ticket)}",
        }
    ]
    run_kubectl(
        [
            "patch",
            "volumeattachments.longhorn.io",
            candidate.volume,
            "--type=json",
            "-p",
            json.dumps(patch),
        ],
        namespace=args.namespace,
        context=args.context,
        kubectl=args.kubectl,
    )


def ticket_still_present(args, candidate):
    volume_attachment = kubectl_json(
        ["get", "volumeattachments.longhorn.io", candidate.volume],
        namespace=args.namespace,
        context=args.context,
        kubectl=args.kubectl,
    )
    tickets = get_in(volume_attachment, ["spec", "attachmentTickets"], {}) or {}
    return candidate.ticket in tickets


def execute(args, initial_candidates):
    safe_candidates = [candidate for candidate in initial_candidates if candidate.safe]
    if not safe_candidates:
        print("No safe stale tickets to remove.")
        return 0

    exit_code = 0
    for initial_candidate in safe_candidates:
        latest_candidates = collect_candidates(args)
        matching = [
            candidate
            for candidate in latest_candidates
            if candidate.volume == initial_candidate.volume and candidate.ticket == initial_candidate.ticket
        ]
        if not matching:
            print(f"SKIP volume={initial_candidate.volume} ticket={initial_candidate.ticket}: ticket disappeared")
            continue

        candidate = matching[0]
        if not candidate.safe:
            print(f"SKIP volume={candidate.volume} ticket={candidate.ticket}: no longer passes safety checks")
            for reason in candidate.reasons:
                print(f"  reason: {reason}")
            exit_code = 1
            continue

        print(f"PATCH volume={candidate.volume} ticket={candidate.ticket}")
        patch_ticket(args, candidate)

        if args.wait_seconds > 0:
            time.sleep(args.wait_seconds)

        if ticket_still_present(args, candidate):
            print(
                f"WARNING volume={candidate.volume} ticket={candidate.ticket}: ticket is still present or was recreated"
            )
            exit_code = 1
        else:
            print(f"REMOVED volume={candidate.volume} ticket={candidate.ticket}")

    return exit_code


def build_parser():
    parser = argparse.ArgumentParser(
        description="Safely remove stale Longhorn snapshot-controller attachment tickets."
    )
    parser.add_argument("--namespace", default=os.environ.get("LONGHORN_NAMESPACE", LONGHORN_NAMESPACE))
    parser.add_argument("--context", default=None, help="kubectl context to use")
    parser.add_argument("--kubectl", default=os.environ.get("KUBECTL", "kubectl"))
    parser.add_argument("--node", help="only consider tickets pinned to this Longhorn node")
    parser.add_argument("--volume", action="append", help="only consider this Longhorn volume; repeatable")
    parser.add_argument("--ticket", action="append", help="only consider this exact ticket id; repeatable")
    parser.add_argument("--execute", action="store_true", help="actually remove safe tickets")
    parser.add_argument(
        "--wait-seconds",
        type=int,
        default=10,
        help="seconds to wait after each patch before checking whether the ticket stayed removed",
    )
    parser.add_argument("--hide-blocked", action="store_true", help="do not print blocked tickets")
    return parser


def main(argv=None):
    args = build_parser().parse_args(argv)
    candidates = collect_candidates(args)
    print_candidates(candidates, show_blocked=not args.hide_blocked)

    if not args.execute:
        print("Dry-run only. Re-run with --execute to remove SAFE tickets.")
        return 0

    return execute(args, candidates)


if __name__ == "__main__":
    raise SystemExit(main())
