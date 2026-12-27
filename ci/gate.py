"""在独立的只读验证作业和写入作业中重复验证候选身份。"""
import json
import os
import sys
from pathlib import Path
from registry import push
from release import digest, require, runtime_archive, validate
from source import api_reader, authorize, check_tree, download, get_image


def report(message):
    """只记录已核验的身份及摘要，不打印请求或凭据。"""
    with open(os.environ["GITHUB_STEP_SUMMARY"], "a", encoding="utf-8") as summary:
        print(message, file=summary)
        print(file=summary)


def execute(mode, work):
    """从平台事件获取不可由构建归档指定的来源和发布目标。"""
    require(mode in ("prepare", "publish"), "无效模式")
    repo = os.environ["GITHUB_REPOSITORY"]
    trusted = os.environ["GITHUB_SHA"]
    run = json.loads(Path(os.environ["GITHUB_EVENT_PATH"]).read_bytes())["workflow_run"]
    run_id, attempt, sha = run["id"], run["run_attempt"], run["head_sha"]
    read = api_reader(repo)
    job, tag, latest, pr = authorize(read, repo, run_id, attempt, sha)
    require(pr is None, "PR 产物仅用于快速验证")
    check_tree(read(f"/git/trees/{trusted}?recursive=1"), read(f"/git/trees/{sha}?recursive=1"))
    report(f"来源 `{repo}` · `{run.get('event')}` · `{sha}` · `{sha[:7]}` · "
           f"构建 {run_id} / {attempt} · 校验器 `{trusted}` · 目标 `{tag}` · linux/amd64")
    for role in (("candidate", "tools") if mode == "prepare" else ("candidate",)):
        item = get_image(read, run, job, role)
        raw = download(repo, item, role)
        manifest, config, files = validate(raw, sha)
        identity = [repo, trusted, run_id, attempt, sha, tag, latest, item["id"], item["digest"],
                    digest(raw), manifest, config]
        key = digest(json.dumps(identity).encode())[7:]
        report(f"{role} · 产物 {item['id']} · ZIP `{item['digest']}` · 归档 `{digest(raw)}` · "
               f"清单 `{manifest}` · 配置 `{config}`")
        if mode == "publish":
            require(key == os.getenv("VERIFIED_KEY"), "验证身份与本次下载不一致")
            push(repo, tag, latest, sha, manifest, files,
                 lambda name: report(f"已发布并读回 `{name}` · `{manifest}`"))
            return
        name = "product" if role == "candidate" else "tools"
        (work / f"{name}.oci").write_bytes(raw)
        (work / f"{name}.config").write_text(config + "\n", encoding="ascii")
        with (work / f"{name}.tar").open("wb") as stream:
            runtime_archive(stream, manifest, files, name)
        if role == "candidate":
            with open(os.environ["GITHUB_OUTPUT"], "a", encoding="ascii") as outputs:
                print(f"key={key}", file=outputs)
    with (work / "archives.sha256").open("w", encoding="ascii") as checksums:
        for name in ("product.oci", "tools.oci", "product.tar", "tools.tar"):
            print(digest((work / name).read_bytes())[7:], " " + name, file=checksums)


if __name__ == "__main__":
    execute(sys.argv[1], Path(sys.argv[2]))
