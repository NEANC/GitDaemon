"""从 GitHub 服务端复核本轮构建、源码、标签和不可变产物。"""
import json
import re
import subprocess
from datetime import datetime
from release import LIMIT, WORKFLOW, artifact, check_run, pr_tag, release_tag, require, unpack


def api_reader(repo):
    """限制所有请求在目标仓库的只读 REST 接口。"""
    require(re.fullmatch(r"[\w.-]+/[\w.-]+", repo), "仓库身份异常")

    def read(path):
        """使用平台身份读取一个明确的 JSON 对象。"""
        return json.loads(subprocess.check_output(["gh", "api", "repos/" + repo + path]))

    return read


def current_tag(read, run, repo, branch):
    """重新确认标签指向或 PR 的当前状态，手动触发只获短哈希。"""
    sha = run["head_sha"]
    if run["event"] == "pull_request":
        prs = read(f"/commits/{sha}/pulls?per_page=100")
        require(len(prs) == 1, "无法唯一关联提交和 PR")
        number = prs[0]["number"]
        require(type(number) is int and number > 0, "无效 PR 编号")
        linked = [p["number"] for p in run.get("pull_requests", [])]
        require(not linked or linked == [number], "运行关联 PR 不符")
        pr = read(f"/pulls/{number}")
        require(pr["number"] == number and pr["head"]["ref"] == run["head_branch"], "PR 分支已变化")
        return pr_tag(run, [pr], repo, branch), False, number
    require(run["head_repository"]["full_name"] == repo, "来源仓库不符")
    tag, latest = release_tag(run["event"], run["head_branch"], sha)
    if latest:
        obj = read("/git/ref/tags/" + tag)["object"]
        for _ in range(8):
            if obj["type"] != "tag":
                break
            require(re.fullmatch("[0-9a-f]{40}", obj["sha"]), "附注标签异常")
            obj = read("/git/tags/" + obj["sha"])["object"]
        require(obj["type"] == "commit" and obj["sha"] == sha, "标签已移动")
    return tag, latest, None


def authorize(read, repo, run_id, attempt, sha):
    """同时检查工作流身份、本轮唯一构建的结果及实时发布目标。"""
    target = read("")
    flow = read("/actions/workflows/Docker-Image-CI.yml")
    require(target["full_name"] == repo and flow["path"] == WORKFLOW, "目标仓库或工作流错误")
    run = read(f"/actions/runs/{run_id}")
    check_run(run, repo, flow["id"], run_id, attempt, sha)
    jobs = read(f"/actions/runs/{run_id}/attempts/{attempt}/jobs")
    require(jobs["total_count"] == len(jobs["jobs"]) == 1, "构建作业不唯一")
    job = jobs["jobs"][0]
    require(job["name"] == "build-amd64" and job["head_sha"] == sha and job["run_attempt"] == attempt
            and job["status"] == "completed" and job["conclusion"] == "success", "缺少本轮成功构建")
    return job, *current_tag(read, run, repo, target["default_branch"])


def check_tree(trusted, source):
    """比较 Git 树对象，禁止用候选版本替换校验器、夹具和构建命令。"""
    required = (WORKFLOW, "tests", "ci", "docker", "Dockerfile", ".dockerignore", "compose.yml", ".gitattributes")

    def entries(tree):
        """树对象绑定其下的全部文件，路径模式纳入比较。"""
        require(tree["truncated"] is False, "源码清单被截断")
        return {e["path"]: (e["mode"], e["sha"]) for e in tree["tree"]}

    base, head = entries(trusted), entries(source)
    for name in required:
        require(name in base and head.get(name) == base[name], "候选更改了受信任文件 " + name)
    for name, (mode, _) in head.items():
        if name == "scripts" or name.startswith("scripts/"):
            require(mode in ("100644", "100755", "040000"), "脚本目录禁止链接或子模块")


def get_image(read, run, job, role):
    """固定产物 ID 和作业时间窗，拒绝无法完整列举的本轮清单。"""
    result = read(f"/actions/runs/{run['id']}/artifacts?per_page=100")
    require(result["total_count"] == len(result["artifacts"]), "产物列表不完整")
    item = artifact(result["artifacts"], run, role)
    require(datetime.fromisoformat(job["started_at"]) <= datetime.fromisoformat(item["created_at"])
            <= datetime.fromisoformat(job["completed_at"]), "产物不在本轮作业时间内")
    return item


def download(repo, item, role):
    """由平台客户端处理签名重定向，流式限制下载长度并复核外层摘要。"""
    path = f"repos/{repo}/actions/artifacts/{item['id']}/zip"
    with subprocess.Popen(["gh", "api", path], stdout=subprocess.PIPE) as proc:
        data = proc.stdout.read(LIMIT + 1)
        if len(data) > LIMIT:
            proc.kill()
        require(proc.wait() == 0 and len(data) == item["size_in_bytes"], "下载失败或体积不符")
    return unpack(data, item["digest"], role)
