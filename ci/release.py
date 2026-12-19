"""核验事件、来源、产物身份及标签命名。"""
import re

LIMIT = 160 * 1024 * 1024
WORKFLOW = ".github/workflows/Docker-Image-CI.yml"
DIGEST = r"sha256:[0-9a-f]{64}"


def require(ok, reason):
    """对无法核实的输入拒绝放行，不打印不可信内容。"""
    if not ok:
        raise ValueError(reason)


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


def artifact(items, run):
    """拒绝旧轮次、重复、过期、体积异常和缺失平台摘要的产物。"""
    name = f"candidate-{run['id']}-{run['run_attempt']}"
    found = [a for a in items if a["name"] == name]
    require(len(found) == 1, "本轮候选产物不唯一")
    item = found[0]
    require(item["expired"] is False and 0 < item["size_in_bytes"] <= LIMIT and item["id"] > 0
            and re.fullmatch(DIGEST, item.get("digest") or ""), "平台产物无效")
    require(item["workflow_run"]["id"] == run["id"] and item["workflow_run"]["head_sha"] == run["head_sha"],
            "产物与运行记录不符")
    return item
