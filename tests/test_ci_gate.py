"""用同一份 OCI 夹具绑定隔离验证和发布阶段。"""
import json
import os
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "ci"))
from test_ci_release import archive, REPO, SHA
import gate


class GateTests(unittest.TestCase):
    """发布作业必须重新下载并复核验证作业指定的精确对象。"""

    def setUp(self):
        """构造同一事件、两个角色的归档及只读 API 替身。"""
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.item = dict(id=23, digest="sha256:" + "2"*64)
        self.run = dict(id=11, run_attempt=1, head_sha=SHA)
        event = self.root / "event.json"
        event.write_text(json.dumps({"workflow_run": self.run}))
        for context in (
            patch.dict(os.environ, GITHUB_REPOSITORY=REPO, GITHUB_SHA="b"*40, GITHUB_EVENT_PATH=str(event),
                       GITHUB_OUTPUT=str(self.root / "output"), GITHUB_STEP_SUMMARY=str(self.root / "summary")),
            patch.object(gate, "api_reader", return_value=lambda _: {}),
            patch.object(gate, "authorize", return_value=({}, "v1", True, None)),
            patch.object(gate, "check_tree"), patch.object(gate, "get_image", return_value=self.item),
            patch.object(gate, "download", return_value=archive()),
        ):
            context.start()
            self.addCleanup(context.stop)

    def test_prepare_publish(self):
        """验证和发布必须绑定相同 ID、ZIP、归档和清单。"""
        gate.execute("prepare", self.root)
        self.assertTrue((self.root / "product.tar").is_file())
        self.assertTrue((self.root / "tools.tar").is_file())
        key = (self.root / "output").read_text().strip().split("=")[1]
        with patch.dict(os.environ, VERIFIED_KEY=key), patch.object(gate, "push") as push:
            gate.execute("publish", self.root)
            push.assert_called_once()
            for field, value in (("id", 24), ("digest", "sha256:"+"3"*64)):
                with patch.dict(self.item, {field: value}), self.assertRaises(ValueError):
                    gate.execute("publish", self.root)
            push.assert_called_once()

    def test_missing_proof(self):
        """验证作业没有产出身份时发布器不得写注册表。"""
        with patch.dict(os.environ, VERIFIED_KEY=""), patch.object(gate, "push") as push:
            with self.assertRaises(ValueError):
                gate.execute("publish", self.root)
            push.assert_not_called()

    def test_pr_stops_before_download(self):
        """即使工作流误触发，PR 也不能下载全量验收产物或写入注册表。"""
        with patch.object(gate, "authorize", return_value=({}, "pr-3-abcdef0", False, 3)), \
                patch.object(gate, "push") as push:
            for mode in ("prepare", "publish"):
                with self.subTest(mode=mode), self.assertRaisesRegex(ValueError, "PR 产物仅用于快速验证"):
                    gate.execute(mode, self.root)
            gate.download.assert_not_called()
            push.assert_not_called()

    def test_manual_keeps_short_tag(self):
        """手动构建通过全量验收后仅发布短哈希标签。"""
        with patch.object(gate, "authorize", return_value=({}, SHA[:7], False, None)), \
                patch.object(gate, "push") as push:
            gate.execute("prepare", self.root)
            key = (self.root / "output").read_text().strip().split("=")[1]
            with patch.dict(os.environ, VERIFIED_KEY=key):
                gate.execute("publish", self.root)
            push.assert_called_once()
            self.assertEqual(push.call_args.args[:4], (REPO, SHA[:7], False, SHA))


if __name__ == "__main__":
    unittest.main()
