"""校验 GitHub 来源与单平台 OCI 数据，限定镜像发布的目标和顺序。"""
import hashlib
import io
import json
import re
import stat
import tarfile
import zipfile

LIMIT = 160 * 1024 * 1024
WORKFLOW = ".github/workflows/Docker-Image-CI.yml"
DIGEST = r"sha256:[0-9a-f]{64}"
OCI = "application/vnd.oci.image."


def require(ok, reason):
    """对无法核实的输入拒绝放行，不打印不可信内容。"""
    if not ok:
        raise ValueError(reason)


def digest(raw):
    """返回 OCI 使用的带算法前缀的摘要。"""
    return "sha256:" + hashlib.sha256(raw).hexdigest()


def check_run(run, repo, workflow_id, run_id, attempt, sha):
    """按重新查询的 API 记录绑定事件、工作流、执行轮次和源码。"""
    require(run["repository"]["full_name"] == repo and run["workflow_id"] == workflow_id
            and run["path"] == WORKFLOW, "工作流来源不符")
    require(run["id"] == run_id and run["run_attempt"] == attempt and run["head_sha"] == sha
            and re.fullmatch("[0-9a-f]{40}", sha), "运行身份或源码不符")
    require(run["status"] == "completed" and run["conclusion"] == "success"
            and run["event"] in ("push", "workflow_dispatch", "pull_request"), "验证未成功或事件不受支持")


def pr_tag(run, prs, repo, branch):
    """仅接受唯一且当前仍有效的 PR，不从归档读取编号。"""
    require(len(prs) == 1, "无法唯一关联 PR")
    pr = prs[0]
    require(pr["state"] == "open" and pr["base"]["repo"]["full_name"] == repo
            and pr["base"]["ref"] == branch and pr["head"]["sha"] == run["head_sha"]
            and pr["head"]["repo"]["full_name"] == run["head_repository"]["full_name"]
            and type(pr["number"]) is int and pr["number"] > 0, "PR 已关闭或身份、分支已变化")
    return f"pr-{pr['number']}-{run['head_sha'][:7]}"


def release_tag(event, ref, sha):
    """严格分开手动短哈希、正式标签和 PR 的命名空间。"""
    require(re.fullmatch("[0-9a-f]{40}", sha), "缺少完整提交")
    if event == "workflow_dispatch":
        return sha[:7], False
    require(event == "push" and re.fullmatch(r"[A-Za-z0-9_][A-Za-z0-9_.-]{0,127}", ref)
            and ref.lower() != "latest" and not ref.lower().startswith("pr-")
            and not re.fullmatch("[a-fA-F0-9]{7}", ref), "正式标签无效或保留")
    return ref, True


def artifact(items, run, role="candidate"):
    """拒绝旧轮次、重复、过期、体积异常和缺失平台摘要的产物。"""
    require(role in ("candidate", "tools"), "非法产物用途")
    name = f"{role}-{run['id']}-{run['run_attempt']}"
    found = [a for a in items if a["name"] == name]
    require(len(found) == 1, "本轮候选产物不唯一")
    item = found[0]
    require(item["expired"] is False and 0 < item["size_in_bytes"] <= LIMIT and item["id"] > 0
            and re.fullmatch(DIGEST, item.get("digest") or ""), "平台产物无效")
    require(item["workflow_run"]["id"] == run["id"] and item["workflow_run"]["head_sha"] == run["head_sha"],
            "产物与运行记录不符")
    return item


def unpack(raw, expected, role="candidate"):
    """先验平台摘要，再按唯一固定文件名读取，绝不展开外部路径。"""
    require(len(raw) <= LIMIT and digest(raw) == expected, "ZIP 摘要错误")
    with zipfile.ZipFile(io.BytesIO(raw)) as z:
        require(len(z.infolist()) == 1, "ZIP 条目不唯一")
        info = z.infolist()[0]
        require(role in ("candidate", "tools") and info.orig_filename == role + ".tar" and 0 < info.file_size <= LIMIT
                and stat.S_IFMT(info.external_attr >> 16) in (0, stat.S_IFREG), "ZIP 成员非法")
        with z.open(info) as member:
            data = member.read(LIMIT + 1)
        require(len(data) == info.file_size, "归档体积错误")
        return data


def validate(raw, sha, pr=None):
    """只读取受限的单镜像 OCI 数据，按摘要逐层核对，不展开文件系统层。"""
    require(0 < len(raw) <= LIMIT, "OCI 体积异常")
    files = {}
    with tarfile.open(fileobj=io.BytesIO(raw), mode="r:") as tar:
        for i, member in enumerate(tar):
            require(i < 128, "OCI 条目过多")
            if member.isdir() and member.name in ("blobs", "blobs/sha256"):
                continue
            name = member.name
            require(member.type in (tarfile.REGTYPE, tarfile.AREGTYPE) and not member.sparse
                    and name not in files and (name in ("index.json", "oci-layout", "manifest.json")
                    or re.fullmatch(r"blobs/sha256/[0-9a-f]{64}", name)), "归档路径、类型或条目非法")
            require(0 <= member.size <= LIMIT and member.offset_data + member.size <= len(raw), "归档截断")
            files[name] = tar.extractfile(member).read()
    require(json.loads(files["oci-layout"]) == {"imageLayoutVersion": "1.0.0"}, "错误的 OCI 版本")
    index = json.loads(files["index.json"])
    require(index["schemaVersion"] == 2 and len(index["manifests"]) == 1, "需要唯一镜像")
    used = {}

    def read_blob(desc, types):
        """仅采信与实际大小和内容同时匹配的普通 OCI 对象。"""
        key = desc["digest"]
        require(re.fullmatch(DIGEST, key) and desc["mediaType"] in types
                and "urls" not in desc and "data" not in desc, "OCI 描述符非法")
        path = "blobs/sha256/" + key[7:]
        value = files.get(path)
        require(value and len(value) == desc["size"] and digest(value) == key, "OCI 对象摘要或长度错误")
        used[path] = value
        return value

    desc = index["manifests"][0]
    manifest = json.loads(read_blob(desc, (OCI+"manifest.v1+json",)))
    require(manifest["schemaVersion"] == 2 and 0 < len(manifest["layers"]) <= 64, "无效镜像层数")
    cfg = json.loads(read_blob(manifest["config"], (OCI+"config.v1+json",)))
    require(cfg["os"] == "linux" and cfg["architecture"] == "amd64"
            and cfg["config"]["User"] == "10001:10001", "镜像平台或身份不符")
    labels = cfg["config"]["Labels"]
    require(labels["org.opencontainers.image.revision"] == sha, "镜像提交不符")
    if pr is not None:
        require(labels.get("io.gitdaemon.pr") == str(pr)
                and labels.get("io.gitdaemon.usage") == "validation-only", "缺少 PR 验证标记")
    for layer in manifest["layers"]:
        read_blob(layer, (OCI+"layer.v1.tar+gzip", OCI+"layer.v1.tar"))
    require(not (files.keys() - used.keys() - {"index.json", "oci-layout", "manifest.json"}), "多余镜像对象")
    used["oci-layout"] = files["oci-layout"]
    used["index.json"] = json.dumps({"schemaVersion": 2, "manifests": [
        {key: desc[key] for key in ("mediaType", "digest", "size")}]}).encode()
    return desc["digest"], manifest["config"]["digest"], used


def runtime_archive(stream, manifest_digest, files, role):
    """只用已校验的 config 和层重建 Docker 导入清单，保留原始 OCI 对象供发布。"""
    require(role in ("product", "tools"), "未知镜像用途")
    manifest = json.loads(files["blobs/sha256/" + manifest_digest[7:]])
    config = "blobs/sha256/" + manifest["config"]["digest"][7:]
    layers = ["blobs/sha256/" + layer["digest"][7:] for layer in manifest["layers"]]
    metadata = json.dumps([{"Config": config, "RepoTags": ["git-daemon:" + role],
                            "Layers": layers}]).encode()
    with tarfile.open(fileobj=stream, mode="w") as tar:
        for name in dict.fromkeys([config, *layers, "manifest.json"]):
            data = metadata if name == "manifest.json" else files[name]
            entry = tarfile.TarInfo(name)
            entry.size = len(data)
            tar.addfile(entry, io.BytesIO(data))


def publish(tag, latest, sha, expected, lookup, copy, query, confirmed=None):
    """同名标签仅允许同提交重建，正式标签读回一致后再更新 latest。"""
    old = lookup(tag)
    require(old is None or old == sha, "标签冲突或已有提交不可核验")
    for destination in ([tag, "latest"] if latest else [tag]):
        copy(destination)
        require(query(destination) == expected, "远端摘要不匹配")
        if confirmed:
            confirmed(destination)
        print(f"已核验 {destination} {expected}", flush=True)
