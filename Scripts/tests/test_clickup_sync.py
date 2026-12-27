"""Replay the workflow's Python step against in-memory GitHub and ClickUp responses."""
from io import BytesIO
import json
import os
from pathlib import Path
import tempfile
from textwrap import dedent
from urllib.error import HTTPError
from urllib.parse import parse_qs, urlsplit
import unittest
from unittest.mock import patch


WORKFLOW = Path(__file__).resolve().parents[2] / ".github/workflows/clickup-sync.yml"
STEP = dedent(WORKFLOW.read_text().split("python3 - <<'PY'\n", 1)[1]).rsplit("\nPY", 1)[0]


class ClickUpSyncTests(unittest.TestCase):
    def test_manual_backfill_and_events_share_a_queue_without_replacing_pending_runs(self):
        section = WORKFLOW.read_text().split("\nconcurrency:\n", 1)[1].split("\n\n", 1)[0]
        fields = dict(line.strip().split(": ", 1) for line in section.splitlines()
                      if line.strip() and not line.lstrip().startswith("#"))
        self.assertEqual(fields["group"], "clickup-sync-${{ github.repository }}")
        self.assertEqual(fields["queue"], "max")
        self.assertEqual(fields["cancel-in-progress"], "false")

    def setUp(self):
        self.issue = dict(number=12, state="open", title="Current", body="Updated", labels=[],
                          user={"login": "author"}, html_url="https://github.com/test/repo/issues/12")
        self.task = {"id": "t", "name": "[#12] Old", "status": {"type": "custom"}}
        self.updates = []
        self.comments = []
        self.creations = 0
        self.lost_reply = False
        self.fail_before_write = False

    def api(self, request, **_):
        method = request.method
        url = urlsplit(request.full_url)
        body = json.loads(request.data) if request.data else {}
        if url.hostname == "api.github.com":
            self.assertEqual(method, "GET")
            self.assertEqual(url.path, "/repos/test/repo/issues/12")
            return BytesIO(json.dumps(self.issue).encode())
        self.assertEqual(url.hostname, "api.clickup.com")
        route = (method, url.path)
        if route == ("GET", "/api/v2/list/list/task"):
            result = {"tasks": [self.task] if self.task else []}
        elif route == ("PUT", "/api/v2/task/t"):
            self.updates.append(body)
            result = self.task
        elif route == ("GET", "/api/v2/task/t/comment"):
            start = 0
            if url.query:
                query = parse_qs(url.query)
                self.assertEqual(set(query), {"start_id", "start"})
                start = next(i + 1 for i, comment in enumerate(self.comments)
                             if comment["id"] == query["start_id"][0] and comment["date"] == query["start"][0])
            result = {"comments": self.comments[start:start + 25]}
        elif route == ("POST", "/api/v2/task/t/comment"):
            self.creations += 1
            if self.fail_before_write:
                raise TimeoutError("No response")
            result = dict(body, id="created", date="99")
            self.comments.insert(0, result)
            if self.lost_reply:
                raise HTTPError(request.full_url, 502, "Lost reply", {}, BytesIO())
        else:
            self.fail(route)
        return BytesIO(json.dumps(result).encode())

    def replay(self, comment_id=None, pull=False):
        payload = {"issue": dict(self.issue, title="Earlier", state="open")}
        if pull:
            payload["issue"]["pull_request"] = {}
        if comment_id is not None:
            payload["comment"] = {"id": comment_id, "body": "Same text", "user": {"login": "test"}}
        with tempfile.TemporaryDirectory() as folder:
            event = Path(folder) / "event.json"
            event.write_text(json.dumps(payload))
            env = dict(GITHUB_EVENT_NAME="issues" if comment_id is None else "issue_comment",
                       GITHUB_EVENT_PATH=str(event), GITHUB_REPOSITORY="test/repo", CLICKUP_LIST_ID="list",
                       CLICKUP_TOKEN="local", GH_TOKEN="local", STATUS_OPEN="to do", STATUS_CLOSED="complete")
            with patch.dict(os.environ, env, clear=True), patch("urllib.request.urlopen", self.api), patch("time.sleep"):
                exec(compile(STEP, str(WORKFLOW), "exec"), {})

    def test_older_event_uses_current_issue_and_preserves_custom_open_status(self):
        self.replay()
        self.assertNotIn("status", self.updates[-1])
        self.assertEqual(self.updates[-1]["name"], "[#12] Current")
        self.issue["state"] = "closed"
        self.replay()
        self.assertEqual(self.updates[-1]["status"], "complete")
        self.task["status"]["type"] = "closed"
        self.replay()
        self.assertNotIn("status", self.updates[-1])
        self.issue["state"] = "open"
        self.replay()
        self.assertEqual(self.updates[-1]["status"], "to do")

    def test_lost_reply_and_replay_after_pagination_do_not_duplicate_a_comment(self):
        self.lost_reply = True
        self.replay(90)
        self.lost_reply = False
        self.comments[:0] = [dict(id=str(i), date=str(100 + i), comment_text="Same text") for i in range(26)]
        self.replay(90)
        self.assertEqual(self.creations, 1)
        self.replay(91)
        self.assertEqual(self.creations, 2)
        self.assertIn("issues/12#issuecomment-91", self.comments[0]["comment_text"])
        self.replay(92, pull=True)
        self.assertEqual(self.creations, 2)

    def test_uncertain_delivery_stops_instead_of_repeating_the_post(self):
        self.fail_before_write = True
        with self.assertRaisesRegex(SystemExit, "outcome uncertain"):
            self.replay(91)
        self.assertEqual(self.creations, 1)
