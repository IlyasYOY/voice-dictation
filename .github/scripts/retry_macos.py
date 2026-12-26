"""Handle only GitHub metadata. Never load PR code, artifacts, logs or caches."""
import json
import os
from pathlib import Path
import subprocess
import time

REPO = "IlyasYOY/voice-dictation"
REPO_ID = 1438924211
WORKFLOW = 452021273
PATH = ".github/workflows/macos.yml"
BUILD = "macOS build and tests"
NO_RUNNER = "The job was not acquired by Runner of type hosted even after multiple attempts"


def api(path):
    return json.loads(subprocess.check_output(["gh", "api", f"repos/{REPO}/{path}"], timeout=30))


def unassigned(job, annotations):
    return (job["status"] == "completed" and job["conclusion"] == "cancelled"
            and job["runner_id"] == 0 and job["steps"] == []
            and any(a["message"].strip() == NO_RUNNER for a in annotations))


def eligible(run):
    return (run["repository"]["id"] == REPO_ID and run["workflow_id"] == WORKFLOW
            and run["path"] == PATH and run["event"] == "pull_request"
            and run["status"] == "completed" and run["conclusion"] == "failure"
            and run["run_attempt"] == 1 and len(run["pull_requests"]) == 1)


def current(run):
    link = run["pull_requests"][0]
    pr = api(f"pulls/{int(link['number'])}")
    if not (pr["state"] == "open" and not pr["merged"]
            and pr["base"]["ref"] == "main" and pr["base"]["repo"]["id"] == REPO_ID
            and pr["base"]["sha"] == link["base"]["sha"]
            and pr["head"]["sha"] == link["head"]["sha"] == run["head_sha"]
            and pr["head"]["repo"]["id"] == run["head_repository"]["id"]
            and pr["head"]["ref"] == run["head_branch"]):
        return False
    runs = api(f"actions/workflows/{WORKFLOW}/runs?event=pull_request&head_sha={run['head_sha']}&per_page=100")
    if runs["total_count"] != len(runs["workflow_runs"]):
        return False
    if not any(r["id"] == run["id"] for r in runs["workflow_runs"]):
        return False
    if any(r["run_number"] > run["run_number"] for r in runs["workflow_runs"]):
        return False
    latest = api(f"actions/runs/{int(run['id'])}")
    return (eligible(latest) and latest["id"] == run["id"] and latest["head_sha"] == run["head_sha"]
            and latest["pull_requests"][0]["number"] == link["number"])


def candidate(run):
    if not eligible(run):
        return None
    jobs = api(f"actions/runs/{int(run['id'])}/attempts/1/jobs?per_page=100")
    if jobs["total_count"] != len(jobs["jobs"]):
        return None
    failed = [j for j in jobs["jobs"] if j["conclusion"] not in ("success", "skipped")]
    if len(failed) != 1:
        return None
    job = failed[0]
    if (job["name"] != BUILD or job["labels"] != ["macos-26"] or job["run_id"] != run["id"]
            or job["run_attempt"] != 1 or job["head_sha"] != run["head_sha"]):
        return None
    job_id = int(job["id"])
    if not unassigned(job, api(f"check-runs/{job_id}/annotations?per_page=100")):
        return None
    return job_id


def retry(run):
    job_id = candidate(run)
    if not job_id or not current(run):
        print("No confirmed runner shortage on a current first PR attempt.")
        return
    time.sleep(90)
    if not current(run):
        print("PR or run has changed.")
        return
    # Never retry an ambiguous POST. A new attempt also fails the event filter.
    subprocess.run(["gh", "api", "--method", "POST", f"repos/{REPO}/actions/jobs/{job_id}/rerun"],
                   check=True, timeout=30)


if __name__ == "__main__":
    retry(json.loads(Path(os.environ["GITHUB_EVENT_PATH"]).read_text())["workflow_run"])
