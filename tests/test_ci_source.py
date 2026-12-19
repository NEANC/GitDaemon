"""验证只读 API 绑定、工作流版本和产物轮次。"""
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "ci"))
from source import authorize, check_tree, current_tag, get_image
from release import WORKFLOW

SHA = "a" * 40
REPO = "NEANC/GitDaemon"


class SourceTests(unittest.TestCase):
    """伪造运行记录时仍必须通过各项独立的服务端核验。"""

    def setUp(self):
        """准备一次带附注标签和固定产物的成功运行。"""
        self.run = dict(id=15, run_attempt=2, event="push", head_branch="v1", head_sha=SHA,
                        repository={"full_name": REPO}, head_repository={"full_name": REPO},
                        path=WORKFLOW, workflow_id=8, conclusion="success", status="completed")
        self.job = dict(status="completed", conclusion="success", name="build-amd64",
                        started_at="2026-01-01T00:00:00Z", completed_at="2026-01-01T00:05:00Z",
                        run_attempt=2, head_sha=SHA)
        self.data = {"": {"default_branch": "master", "full_name": REPO},
                     "/actions/workflows/Docker-Image-CI.yml": {"id": 8, "path": WORKFLOW},
                     "/actions/runs/15": self.run,
                     "/actions/runs/15/attempts/2/jobs": {"total_count": 1, "jobs": [self.job]},
                     "/git/ref/tags/v1": {"object": {"type": "tag", "sha": "b"*40}},
                     "/git/tags/" + "b"*40: {"object": {"type": "commit", "sha": SHA}}}

    def test_authority(self):
        """拒绝执行记录漂移、跳过、额外作业和标签被重新指向。"""
        self.assertEqual(authorize(self.data.__getitem__, REPO, 15, 2, SHA)[1:], ("v1", True, None))
        for change in ({"conclusion": "skipped"}, {"name": "other"}, {"run_attempt": 1}):
            with self.subTest(change=change), self.assertRaises(ValueError):
                self.job.update(change)
                authorize(self.data.__getitem__, REPO, 15, 2, SHA)
            self.setUp()
        self.data["/git/tags/" + "b"*40]["object"]["sha"] = "d"*40
        with self.assertRaises(ValueError):
            current_tag(self.data.__getitem__, self.run, REPO, "master")

    def test_fork(self):
        """无内嵌关联时只能采用 API 唯一且分支一致的开放 PR。"""
        self.run.update(event="pull_request", head_branch="topic", head_repository={"full_name": "fork/x"})
        pr = {"number": 3, "state": "open", "head": {"sha": SHA, "ref": "topic", "repo": {"full_name": "fork/x"}},
              "base": {"ref": "master", "repo": {"full_name": REPO}}}
        self.data["/commits/" + SHA + "/pulls?per_page=100"] = [pr]
        self.data["/pulls/3"] = pr
        self.assertEqual(current_tag(self.data.__getitem__, self.run, REPO, "master"), ("pr-3-aaaaaaa", False, 3))
        self.run["pull_requests"] = [{"number": 5}]
        with self.assertRaises(ValueError):
            current_tag(self.data.__getitem__, self.run, REPO, "master")

    def test_tree(self):
        """流程、测试或构建配方变化及符号链接都不允许在受信任作业执行。"""
        paths = [WORKFLOW, "tests", "ci", "docker", "Dockerfile", ".dockerignore", "compose.yml", ".gitattributes"]
        tree = {"truncated": False, "tree": [dict(path=p, sha=SHA, mode="100644") for p in paths]}
        check_tree(tree, tree)
        for key in paths:
            changed = [dict(e, sha="c"*40) if e["path"] == key else e for e in tree["tree"]]
            with self.assertRaises(ValueError):
                check_tree(tree, dict(tree, tree=changed))
        with self.assertRaises(ValueError):
            check_tree(tree, dict(tree, truncated=True))
        with self.assertRaises(ValueError):
            check_tree(tree, dict(tree, tree=tree["tree"] + [dict(path="scripts/link", mode="120000", sha=SHA)]))

    def test_attempt_binding(self):
        """旧轮次预先上传的同名文件不能与本轮作业关联。"""
        item = dict(id=42, name="candidate-15-2", size_in_bytes=1024, expired=False,
                    workflow_run={"id": 15, "head_sha": SHA}, digest="sha256:"+"f"*64,
                    created_at="2026-01-01T00:02:00Z")
        self.data["/actions/runs/15/artifacts?per_page=100"] = {"total_count": 1, "artifacts": [item]}
        self.assertEqual(get_image(self.data.__getitem__, self.run, self.job, "candidate")["id"], 42)
        item.update(created_at="2025-12-31T00:00:00Z")
        with self.assertRaises(ValueError):
            get_image(self.data.__getitem__, self.run, self.job, "candidate")


if __name__ == "__main__":
    unittest.main()
