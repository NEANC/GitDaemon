"""以合成 GitHub 元数据和小型 OCI 镜像验证发布边界。"""
import hashlib
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "ci"))
try:
    import release as r
except ModuleNotFoundError:
    r = None

SHA = "abcdef0" + "1" * 33
REPO = "NEANC/GitDaemon"


def digest(data):
    """独立计算测试夹具的 OCI 描述符摘要。"""
    return "sha256:" + hashlib.sha256(data).hexdigest()


class ReleaseTests(unittest.TestCase):
    """检查事件身份、标签空间、归档和不可覆盖约束。"""

    def setUp(self):
        """各测试从独立的有效 PR 及运行记录开始。"""
        self.assertIsNotNone(r, "缺少受信任发布器")
        self.run = dict(id=41, run_attempt=2, event="pull_request", status="completed",
                        conclusion="success", workflow_id=7, path=".github/workflows/Docker-Image-CI.yml",
                        repository={"full_name": REPO}, head_repository={"full_name": "fork/repo"},
                        head_sha=SHA, head_branch="topic")
        self.pr = dict(number=12, state="open", base={"ref": "master", "repo": {"full_name": REPO}},
                       head={"sha": SHA, "repo": {"full_name": "fork/repo"}})

    def test_event_policy(self):
        """错误仓库、事件、执行轮次、提交或工作流均不能获得资格。"""
        r.check_run(self.run, REPO, 7, 41, 2, SHA)
        for key, value in dict(repository={"full_name": "alien/r"}, event="schedule", id=1,
                               run_attempt=1, conclusion="failure", head_sha="0"*40,
                               workflow_id=8, path="other.yml", status="queued").items():
            with self.subTest(key=key), self.assertRaises(ValueError):
                r.check_run(dict(self.run, **{key: value}), REPO, 7, 41, 2, SHA)

    def test_pr(self):
        """仅接收唯一、开放且仍指向受验提交的 PR。"""
        self.assertEqual(r.pr_tag(self.run, [self.pr], REPO, "master"), "pr-12-abcdef0")
        for prs in ([], [self.pr, self.pr], [dict(self.pr, state="closed")],
                    [dict(self.pr, number=0)], [dict(self.pr, head=dict(self.pr["head"], sha="0"*40))],
                    [dict(self.pr, base=dict(self.pr["base"], ref="other"))]):
            with self.assertRaises(ValueError):
                r.pr_tag(self.run, prs, REPO, "master")

    def test_tag_spaces(self):
        """手动选择标签仍只用七位 SHA，正式标签不得覆盖保留命名空间。"""
        self.assertEqual(r.release_tag("workflow_dispatch", "v1", SHA), ("abcdef0", False))
        self.assertEqual(r.release_tag("push", "v1.2-rc", SHA), ("v1.2-rc", True))
        for tag in ("", "latest", "abcdef0", "ABCDEF0", "pr-9", "-a", "a/b", "x"*129, "a\n"):
            with self.assertRaises(ValueError):
                r.release_tag("push", tag, SHA)

    def test_artifact(self):
        """只允许同一次运行的当前 attempt 的唯一、有摘要且未过期的产物。"""
        a = dict(name="candidate-41-2", id=54, size_in_bytes=42, expired=False,
                 digest=digest(b"zip"), workflow_run={"id": 41, "head_sha": SHA})
        self.assertEqual(r.artifact([a], self.run)["id"], 54)
        for items in ([], [a,a], [dict(a,expired=True)], [dict(a,name="candidate-41-1")],
                      [dict(a,digest=None)], [dict(a,size_in_bytes=10**10)],
                      [dict(a,workflow_run={"id":40,"head_sha":SHA})]):
            with self.assertRaises(ValueError):
                r.artifact(items, self.run)

if __name__ == "__main__":
    unittest.main()
