"""在隔离的发布作业中只复制已核验的 OCI 数据。"""
import base64
import json
import os
import re
import subprocess
import tempfile
from pathlib import Path
from urllib.error import HTTPError
from urllib.parse import urlencode
from urllib.request import HTTPRedirectHandler, Request, build_opener
from release import digest, publish, require

REGCTL_SHA = "5d29de7d03b04b50e03d7504bf57430d0d0cb434ffa126989b09960f1b0180e4"
ACCEPT = ", ".join(["application/vnd.oci.image.manifest.v1+json", "application/vnd.oci.image.index.v1+json",
                    "application/vnd.docker.distribution.manifest.v2+json",
                    "application/vnd.docker.distribution.manifest.list.v2+json"])


class NoRedirect(HTTPRedirectHandler):
    """令认证材料只发往固定的注册表域名。"""

    def redirect_request(self, *args):
        """拒绝携带认证头的重定向。"""
        return None


def request(path, auth):
    """仅请求 GHCR 的令牌或清单，限制响应大小。"""
    req = Request("https://ghcr.io/" + path, headers={"Authorization": auth, "Accept": ACCEPT})
    with build_opener(NoRedirect).open(req, timeout=30) as response:
        raw = response.read(4194305)
        require(response.status == 200 and len(raw) <= 4194304, "注册表响应异常")
        return raw


def lookup(image, tag, auth, inspect):
    """只有明确的清单或仓库缺失允许首次创建。"""
    try:
        manifest = request(f"v2/{image}/manifests/{tag}", auth)
    except HTTPError as exc:
        with exc:
            if exc.code == 404:
                errors = json.loads(exc.read(65536))["errors"]
                if len(errors) == 1 and errors[0]["code"] in ("MANIFEST_UNKNOWN", "NAME_UNKNOWN"):
                    return None
        raise
    config = inspect(f"ghcr.io/{image}@{digest(manifest)}")
    revision = (config.get("config", {}).get("Labels") or {}).get("org.opencontainers.image.revision")
    require(re.fullmatch("[a-f0-9]{40}", revision or ""), "已有标签缺少完整源码身份")
    return revision


def push(repo, tag, latest, sha, manifest, files, confirmed):
    """固定目的仓库与工具身份，在一次性私有目录内登录、复制并读回。"""
    image = repo.split("/")[0].lower() + "/git-daemon"
    user = os.environ["GITHUB_ACTOR"]
    token = os.environ["GH_TOKEN"]
    basic = base64.b64encode(f"{user}:{token}".encode()).decode()
    query = urlencode({"service": "ghcr.io", "scope": f"repository:{image}:pull,push"})
    auth = "Bearer " + json.loads(request("token?" + query, "Basic " + basic))["token"]
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        exe = root / "regctl"
        url = "https://github.com/regclient/regclient/releases/download/v0.12.0/regctl-linux-amd64"
        subprocess.run(["curl", "-fsSL", "--proto", "=https", "--proto-redir", "=https",
                        "--retry", "3", "-o", exe, url], check=True, env={"PATH": os.environ["PATH"]})
        require(digest(exe.read_bytes()) == "sha256:" + REGCTL_SHA, "传输工具校验失败")
        exe.chmod(0o700)
        layout = root / "image"
        (layout / "blobs/sha256").mkdir(parents=True)
        for name, data in files.items():
            (layout / name).write_bytes(data)
        env = {"HOME": tmp, "PATH": os.environ["PATH"], "REGCTL_CONFIG": str(root / "regctl.json"),
               "DOCKER_CONFIG": str(root / "docker")}

        def reg(*args, stdin=None):
            """使用参数数组调用校验过的工具，不继承作业令牌。"""
            return subprocess.check_output([exe, *args], env=env, input=stdin, timeout=300)

        reg("registry", "login", "ghcr.io", "-u", user, "--pass-stdin", stdin=token.encode())

        def inspect(ref):
            """按不可变摘要读取已有镜像配置。"""
            return json.loads(reg("image", "inspect", ref, "--format", "raw-body"))

        def copy(dest):
            """每个目标均复制同一个已验证 manifest。"""
            reg("image", "copy", f"ocidir://{layout}@{manifest}", f"ghcr.io/{image}:{dest}")

        def verify(dest):
            """重新获取远端清单计算实际摘要。"""
            return digest(request(f"v2/{image}/manifests/{dest}", auth))

        publish(tag, latest, sha, manifest, lambda name: lookup(image, name, auth, inspect), copy, verify, confirmed)
