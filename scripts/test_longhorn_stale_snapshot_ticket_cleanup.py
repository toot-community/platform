#!/usr/bin/env python3
import importlib.util
import pathlib
import unittest


SCRIPT = pathlib.Path(__file__).with_name("longhorn_stale_snapshot_ticket_cleanup.py")


def load_module():
    spec = importlib.util.spec_from_file_location("cleanup", SCRIPT)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


class CandidateEvaluationTest(unittest.TestCase):
    def setUp(self):
        self.cleanup = load_module()

    def volume_attachment(self, tickets):
        return {
            "metadata": {"name": "pvc-test"},
            "spec": {"attachmentTickets": tickets, "volume": "pvc-test"},
            "status": {
                "attachmentTicketStatuses": {
                    ticket_id: {"satisfied": True} for ticket_id in tickets
                }
            },
        }

    def stale_snapshot(self):
        return {
            "metadata": {
                "name": "hourly-v-stale",
                "deletionTimestamp": "2026-06-10T12:00:27Z",
                "finalizers": ["longhorn.io"],
            },
            "spec": {"volume": "pvc-test"},
            "status": {
                "markRemoved": True,
                "readyToUse": False,
                "children": {"hourly-v-child": True},
                "error": None,
            },
        }

    def running_engine(self, *, purging=False, removed=True):
        return {
            "metadata": {"name": "pvc-test-e-0"},
            "spec": {"volumeName": "pvc-test"},
            "status": {
                "currentState": "running",
                "snapshotPurgeStatus": None,
                "purgeStatus": {
                    "tcp://10.0.0.1:10000": {
                        "isPurging": purging,
                        "progress": 25 if purging else 0,
                        "error": "",
                        "state": "in-progress" if purging else "",
                    }
                },
                "snapshots": {
                    "hourly-v-stale": {
                        "removed": removed,
                        "children": {"hourly-v-child": True},
                    }
                },
            },
        }

    def evaluate(self, va, snapshot=None, engine=None, node=None):
        snapshots = {}
        if snapshot is not None:
            snapshots[snapshot["metadata"]["name"]] = snapshot
        engines = {}
        if engine is not None:
            engines["pvc-test"] = engine
        return self.cleanup.evaluate_volume_attachment(va, snapshots, engines, node)

    def test_accepts_logically_removed_snapshot_with_no_active_purge(self):
        ticket = "snapshot-controller-hourly-v-stale"
        va = self.volume_attachment(
            {
                ticket: {
                    "id": ticket,
                    "nodeID": "node-a",
                    "type": "snapshot-controller",
                },
                "csi-live": {
                    "id": "csi-live",
                    "nodeID": "node-a",
                    "type": "csi-attacher",
                },
            }
        )

        candidates = self.evaluate(va, self.stale_snapshot(), self.running_engine(), "node-a")

        self.assertEqual(len(candidates), 1)
        self.assertTrue(candidates[0].safe)
        self.assertEqual(candidates[0].snapshot, "hourly-v-stale")

    def test_rejects_when_snapshot_is_not_deleting(self):
        ticket = "snapshot-controller-hourly-v-stale"
        va = self.volume_attachment(
            {ticket: {"id": ticket, "nodeID": "node-a", "type": "snapshot-controller"}}
        )
        snapshot = self.stale_snapshot()
        snapshot["metadata"].pop("deletionTimestamp")

        candidates = self.evaluate(va, snapshot, self.running_engine(), "node-a")

        self.assertFalse(candidates[0].safe)
        self.assertIn("Snapshot CR is not marked for deletion", candidates[0].reasons)

    def test_rejects_when_engine_purge_is_active(self):
        ticket = "snapshot-controller-hourly-v-stale"
        va = self.volume_attachment(
            {ticket: {"id": ticket, "nodeID": "node-a", "type": "snapshot-controller"}}
        )

        candidates = self.evaluate(
            va, self.stale_snapshot(), self.running_engine(purging=True), "node-a"
        )

        self.assertFalse(candidates[0].safe)
        self.assertIn("Engine reports active or non-idle snapshot purge state", candidates[0].reasons)

    def test_rejects_when_engine_snapshot_is_not_removed(self):
        ticket = "snapshot-controller-hourly-v-stale"
        va = self.volume_attachment(
            {ticket: {"id": ticket, "nodeID": "node-a", "type": "snapshot-controller"}}
        )

        candidates = self.evaluate(
            va, self.stale_snapshot(), self.running_engine(removed=False), "node-a"
        )

        self.assertFalse(candidates[0].safe)
        self.assertIn("Engine snapshot metadata is not removed=true", candidates[0].reasons)

    def test_rejects_when_other_non_csi_ticket_exists(self):
        ticket = "snapshot-controller-hourly-v-stale"
        va = self.volume_attachment(
            {
                ticket: {
                    "id": ticket,
                    "nodeID": "node-a",
                    "type": "snapshot-controller",
                },
                "backup-job": {
                    "id": "backup-job",
                    "nodeID": "node-a",
                    "type": "backup-controller",
                },
            }
        )

        candidates = self.evaluate(va, self.stale_snapshot(), self.running_engine(), "node-a")

        self.assertFalse(candidates[0].safe)
        self.assertIn("Other non-CSI attachment tickets are present: backup-job", candidates[0].reasons)


if __name__ == "__main__":
    unittest.main()
