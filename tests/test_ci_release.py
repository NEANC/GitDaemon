"""以合成 GitHub 元数据和小型 OCI 镜像验证发布边界。"""
import hashlib
import io
import json
import sys
import tarfile
import unittest
import zipfile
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


def archive(extra=None, arch="amd64", damage=False, user="10001:10001"):
    """构造符合单平台 OCI 布局的最小归档，支持逐项破坏。"""
    files = {"oci-layout": b'{"imageLayoutVersion":"1.0.0"}'}

    def blob(kind, value):
        """将一个内容寻址对象放入测试归档。"""
        raw = value if isinstance(value, bytes) else json.dumps(value).encode()
        key = digest(raw)
        files["blobs/sha256/" + key[7:]] = raw
        return {"mediaType": "application/vnd.oci.image." + kind, "size": len(raw), "digest": key}

    cfg = blob("config.v1+json", {"os": "linux", "architecture": arch, "config": {
        "User": user, "Labels": {"org.opencontainers.image.revision": SHA}}})
    layer = blob("layer.v1.tar+gzip", b"layer data")
    manifest = blob("manifest.v1+json", {"schemaVersion": 2, "config": cfg, "layers": [layer]})
    files["index.json"] = json.dumps({"schemaVersion": 2, "manifests": [manifest]}).encode()
    if damage:
        files["blobs/sha256/" + layer["digest"][7:]] = b"other data"
    buf = io.BytesIO()
    with tarfile.open(fileobj=buf, mode="w") as tar:
        for name, raw in files.items():
            member = tarfile.TarInfo(name)
            member.size = len(raw)
            tar.addfile(member, io.BytesIO(raw))
        if extra:
            tar.addfile(extra)
    return buf.getvalue()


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

    def test_zip(self):
        """平台外层 ZIP 不接受额外路径或摘要错误。"""
        for name in ("candidate.tar", "../candidate.tar", "/candidate.tar"):
            buf = io.BytesIO()
            with zipfile.ZipFile(buf, "w") as z:
                z.writestr(name, b"oci")
            raw = buf.getvalue()
            if name == "candidate.tar":
                self.assertEqual(r.unpack(raw, digest(raw)), b"oci")
            else:
                with self.assertRaises(ValueError):
                    r.unpack(raw, digest(raw))
            with self.assertRaises(ValueError):
                r.unpack(raw, digest(b"wrong"))

    def test_oci(self):
        """拒绝路径穿越、链接、重复目标、摘要错误、错误平台、身份或提交。"""
        self.assertTrue(r.validate(archive(), SHA)[0].startswith("sha256:"))
        link = tarfile.TarInfo("link")
        link.type = tarfile.SYMTYPE
        link.linkname = "/outside"
        for raw in (archive(link), archive(tarfile.TarInfo("../other")), archive(tarfile.TarInfo("index.json")),
                    archive(damage=True), archive(arch="arm64"), archive(user="0")):
            with self.assertRaises(ValueError):
                r.validate(raw, SHA)
        with self.assertRaises(ValueError):
            r.validate(archive(), "f"*40)

    def test_runtime_archive(self):
        """运行时清单从已验证对象重建，不采信归档自带的标签和路径。"""
        manifest, config, blobs = r.validate(archive(), SHA)
        buf = io.BytesIO()
        r.runtime_archive(buf, manifest, blobs, "product")
        with tarfile.open(fileobj=io.BytesIO(buf.getvalue())) as tar:
            item, = json.load(tar.extractfile("manifest.json"))
            self.assertEqual(item["RepoTags"], ["git-daemon:product"])
            self.assertEqual(digest(tar.extractfile(item["Config"]).read()), config)
            self.assertEqual(tar.extractfile(item["Layers"][0]).read(), b"layer data")
            self.assertNotIn("index.json", tar.getnames())

    def test_latest_failure_reports_verified_tag(self):
        """更新浮动标签失败时保留正式标签独立成功的记录。"""
        verified = []
        with self.assertRaises(ValueError):
            r.publish("v2", True, SHA, "digest", lambda _: None, lambda _: None,
                      lambda tag: "digest" if tag == "v2" else "wrong", verified.append)
        self.assertEqual(verified, ["v2"])

    def test_publish_order(self):
        """旧提交冲突禁止写入，正式标签核验失败不得更新 latest。"""
        writes = []
        r.publish("v1", True, SHA, "digest", lambda _: SHA, writes.append, lambda _: "digest")
        self.assertEqual(writes, ["v1", "latest"])
        for old in ("x"*40, ""):
            with self.assertRaises(ValueError):
                r.publish("v1", True, SHA, "digest", lambda _: old, writes.append, lambda _: "digest")
        with self.assertRaises(ValueError):
            r.publish("v2", True, SHA, "digest", lambda _: None, writes.append, lambda _: "other")
        self.assertEqual(writes, ["v1", "latest", "v2"])


if __name__ == "__main__":
    unittest.main()
