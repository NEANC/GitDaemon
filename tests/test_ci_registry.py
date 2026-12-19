"""模拟 GHCR 的认证、资源缺失和同名标签查询。"""
import io
import sys
import unittest
from pathlib import Path
from unittest.mock import patch
from urllib.error import HTTPError

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "ci"))
import registry


class RegistryTests(unittest.TestCase):
    """只有明确的清单不存在响应可以进入新标签写入路径。"""

    def test_missing(self):
        """拒绝认证、网络、网关及未解释的错误响应。"""
        for status, code in [(401, "UNAUTHORIZED"), (403, "DENIED"), (500, "UNKNOWN"),
                             (404, "OTHER"), (404, "MANIFEST_UNKNOWN"), (404, "NAME_UNKNOWN")]:
            body = ('{"errors":[{"code":"' + code + '"}]}').encode()
            stream = io.BytesIO(body)
            error = HTTPError("https://ghcr.io/", status, "", {}, stream)
            with self.subTest(status=status, code=code), patch.object(registry, "request", side_effect=error):
                if status == 404 and code in ("MANIFEST_UNKNOWN", "NAME_UNKNOWN"):
                    self.assertIsNone(registry.lookup("neanc/git-daemon", "v1", "auth", None))
                else:
                    with self.assertRaises(HTTPError):
                        registry.lookup("neanc/git-daemon", "v1", "auth", None)
                self.assertTrue(stream.closed)

    def test_existing(self):
        """旧镜像按查询得到的 manifest 摘要读取，缺少提交信息时拒绝覆盖。"""
        sha = "a"*40
        seen = []

        def inspect(ref):
            """记录对固定摘要的读取。"""
            seen.append(ref)
            return {"config": {"Labels": {"org.opencontainers.image.revision": sha}}}

        with patch.object(registry, "request", return_value=b"manifest"):
            self.assertEqual(registry.lookup("neanc/git-daemon", "v1", "auth", inspect), sha)
            self.assertEqual(seen, ["ghcr.io/neanc/git-daemon@" + registry.digest(b"manifest")])
            with self.assertRaises(ValueError):
                registry.lookup("neanc/git-daemon", "v1", "auth", lambda _: {})


if __name__ == "__main__":
    unittest.main()
