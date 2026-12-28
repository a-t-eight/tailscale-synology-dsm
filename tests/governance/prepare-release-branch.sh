#!/usr/bin/env bash
set -euo pipefail

CONTROL="$(cd "$(dirname -- "$0")/../.." && pwd -P)"
python3 -I - "$CONTROL" << 'PY'
from copy import deepcopy
from hashlib import sha256
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
from tempfile import TemporaryDirectory


BASE = "a" * 40
HEAD = "b" * 40
TREE = "c" * 40
SLUG = "v9.9.9-r1-synology"
TARGET = f"refs/heads/release/{SLUG}"
WORK = f"refs/heads/work/{SLUG}"
CONTROL = Path(sys.argv[1])

# The local rehearsal has its own real-Git regression suite. This fixture
# isolates the preparation command's GitHub API and rollback flow.
FAKE_GIT = """#!/usr/bin/env python3
import os
import sys

args = sys.argv[1:]
if args == ["rev-parse", "--local-env-vars"]:
    pass
elif args[-2:] == ["rev-parse", "HEAD"]:
    print(os.environ["FIXTURE_HEAD"])
elif args[-2:] == ["rev-parse", "HEAD^{tree}"]:
    print(os.environ["FIXTURE_TREE"])
elif args[-2:] == ["symbolic-ref", "HEAD"]:
    print(os.environ["FIXTURE_WORK"])
elif args[-1] == "--ignore-submodules=none":
    pass
elif args[-2] == "--parents":
    print(os.environ["FIXTURE_HEAD"], os.environ["FIXTURE_BASE"])
elif args[-2] == "--merges":
    if os.environ["FIXTURE_CASE"] != "no-upstream-merge":
        print("d" * 40)
else:
    raise SystemExit(f"unexpected git command: {args}")
"""

FAKE_GH = """#!/usr/bin/env python3
from copy import deepcopy
from datetime import datetime, timezone
from email.utils import format_datetime
import json
import os
from pathlib import Path
import sys
from urllib.parse import parse_qs, unquote, urlsplit

REPO = "a-t-eight/tailscale-synology-dsm"
REPO_ID = 1308962209
OWNER = "a-t-eight"
OWNER_ID = 169643290
MANDATORY = 21244761
WORKFLOW = 21299880
LOCK = 9000
TARGET = os.environ["FIXTURE_TARGET"]
WORK = os.environ["FIXTURE_WORK"]
BASE = os.environ["FIXTURE_BASE"]
HEAD = os.environ["FIXTURE_HEAD"]
TREE = os.environ["FIXTURE_TREE"]
CASE = os.environ["FIXTURE_CASE"]
fixture = Path(os.environ["FIXTURE_STATE"])
state = json.loads(fixture.read_text())
args = sys.argv[1:]
assert args[:4] == ["api", "--hostname", "github.com", "--method"], args
method = args[4]
endpoint = urlsplit(args[12])
path = unquote(endpoint.path).removeprefix(f"repos/{REPO}")
body = json.load(sys.stdin) if args[-2:] == ["--input", "-"] else None
mandatory = state["mandatory"]
workflow = state["workflow"]
state["calls"].append([method, path])

def respond(status, data=None):
    fixture.write_text(json.dumps(state))
    print(f"HTTP/2.0 {status} fixture")
    print("Date:", format_datetime(datetime.now(timezone.utc), usegmt=True))
    print()
    if data is not None:
        print(json.dumps(data))
    raise SystemExit(int(status >= 400))

def active():
    rows = [workflow]
    if TARGET not in mandatory["conditions"]["ref_name"]["exclude"]:
        rows.append(mandatory)
    if state["lock"] is not None:
        rows.append(state["lock"])
    return rows

def ref(refname, sha):
    return {"ref": refname, "object": {"type": "commit", "sha": sha}}

def suite(result):
    evaluations = []
    for ruleset in active():
        for rule in ruleset["rules"]:
            verdict = "pass"
            if result == "fail" and (rule["type"] == "required_linear_history"
                                     or CASE == "two-failures" and rule["type"] == "required_signatures"):
                verdict = "fail"
            if CASE == "unverified-exception" and result == "pass" and rule["type"] == "update":
                verdict = "bypass"
            evaluations.append({
                "rule_type": rule["type"], "rule_source": {"type": "ruleset", "id": ruleset["id"]},
                "enforcement": "active", "result": verdict,
            })
    state["suites"].append({
        "id": 100 + len(state["suites"]), "actor_id": OWNER_ID, "actor_name": OWNER,
        "repository_id": REPO_ID, "ref": TARGET, "before_sha": "0" * 40, "after_sha": BASE,
        "pushed_at": datetime.now(timezone.utc).replace(microsecond=0).isoformat(),
        "result": result, "rule_evaluations": evaluations,
    })

if method == "GET" and path == "user":
    respond(200, {"login": OWNER, "id": 123 if CASE == "wrong-owner" else OWNER_ID})
if method == "GET" and path == "":
    respond(200, {
        "id": REPO_ID, "full_name": REPO, "owner": {"login": OWNER, "id": OWNER_ID},
        "permissions": {"admin": True},
    })
if method == "GET" and path.startswith("/git/ref/"):
    refname = path.removeprefix("/git/ref/")
    if refname == WORK.removeprefix("refs/"):
        observed = BASE if CASE == "moved-work" or CASE == "late-work" and state["excluded"] else HEAD
        respond(200, ref(WORK, observed))
    assert refname == TARGET.removeprefix("refs/"), path
    respond(200, ref(TARGET, state["ref"])) if state["ref"] else respond(404, {"message": "Not Found"})
if method == "GET" and path.startswith("/compare/"):
    assert path == f"/compare/{BASE}...{HEAD}", path
    respond(200, {
        "status": "ahead", "base_commit": {"sha": BASE}, "merge_base_commit": {"sha": BASE},
        "ahead_by": 1, "total_commits": 1, "behind_by": 0, "commits": [{
            "sha": HEAD, "parents": [{"sha": BASE}], "commit": {
                "tree": {"sha": TREE}, "verification": {"verified": CASE != "unverified", "reason": "valid"},
            },
        }],
    })
if method == "GET" and path.startswith("/rules/branches/"):
    assert path == "/rules/branches/" + TARGET.removeprefix("refs/heads/"), path
    rules = [{
        **rule, "ruleset_source": REPO, "ruleset_source_type": "Repository", "ruleset_id": ruleset["id"],
    } for ruleset in active() for rule in ruleset["rules"]]
    if CASE == "lock-not-effective":
        rules = [rule for rule in rules if rule["type"] != "update"]
    if CASE == "unexpected-rule":
        rules.append({"type": "update", "ruleset_source": REPO, "ruleset_source_type": "Repository", "ruleset_id": 42})
    state["effective_read"] = sorted(row["id"] for row in active())
    respond(200, rules)
if method == "GET" and path.startswith("/branches/"):
    assert path == "/branches/" + TARGET.removeprefix("refs/heads/") + "/protection"
    message = "Branch not protected" if state["ref"] else "Branch not found"
    respond(200, {}) if CASE == "classic-protection" else respond(404, {"message": message})
if method == "GET" and path == "/rulesets/rule-suites":
    assert parse_qs(endpoint.query)["ref"] == [TARGET]
    if CASE == "ordinary-policy-drift" and not state["posts"]:
        mandatory["name"] = "concurrent edit before creation"
    respond(200, [{k: v for k, v in item.items() if k != "rule_evaluations"} for item in state["suites"]])
if method == "GET" and path.startswith("/rulesets/rule-suites/"):
    identifier = int(path.rsplit("/", 1)[1])
    respond(200, next(item for item in state["suites"] if item["id"] == identifier))
if method == "GET" and path.startswith("/rulesets/"):
    identifier = int(path.rsplit("/", 1)[1])
    if identifier == LOCK and state["lock"] is None:
        if CASE == "lock-delete-unknown":
            respond(404, {"message": "Could not verify"})
        respond(404, {"message": "Not Found"})
    settings = deepcopy({MANDATORY: mandatory, WORKFLOW: workflow, LOCK: state["lock"]}[identifier])
    if identifier == LOCK and CASE == "reordered-lock":
        settings["rules"].reverse()
    respond(200, settings)
if method == "POST" and path == "/git/refs":
    assert body == {"ref": TARGET, "sha": BASE}, body
    state["posts"] += 1
    if CASE == "other-http-error":
        respond(403, {"message": "Forbidden"})
    if CASE not in {"normal", "ordinary-approval"} and not state["excluded"]:
        if CASE == "concurrent-ref":
            state["ref"] = BASE
        suite("fail")
        if CASE == "ambiguous-suite":
            suite("fail")
        if CASE == "prior-policy-drift":
            mandatory["name"] = "concurrent edit"
        respond(422, {"message": "Reference update failed"})
    if state["excluded"]:
        assert state["effective_read"] == sorted([WORKFLOW, LOCK]), state
        if CASE == "rejected-after-exclusion":
            respond(422, {"message": "Reference update failed"})
        if CASE == "restore-fails":
            respond(500, {"message": "Unknown result"})
    state["ref"] = BASE
    suite("pass")
    respond(201, ref(TARGET, BASE))
if method == "POST" and path == "/rulesets":
    assert state["posts"] == 1 and state["lock"] is None
    assert body["name"].startswith("Source release preparation ")
    assert body["target"] == "branch" and body["enforcement"] == "active" and body["bypass_actors"] == []
    assert body["conditions"] == {"ref_name": {"include": [TARGET], "exclude": []}}
    assert {rule["type"] for rule in body["rules"]} == {"deletion", "required_signatures", "non_fast_forward", "update"}
    assert next(rule for rule in body["rules"] if rule["type"] == "update")["parameters"] == {
        "update_allows_fetch_and_merge": False,
    }
    state["lock"] = {**body, "id": LOCK, "source": REPO, "source_type": "Repository",
                     "current_user_can_bypass": "never", "updated_at": "lock"}
    respond(201, state["lock"])
if method == "PUT" and path == f"/rulesets/{MANDATORY}":
    prior = state["prior_conditions"]
    excluded = deepcopy(prior)
    excluded["ref_name"]["exclude"].append(TARGET)
    conditions = body["conditions"]
    assert body == {"conditions": conditions} and state["lock"]
    if state["excluded"]:
        assert conditions == prior
        assert CASE != "concurrent-drift", "must preserve concurrent edits"
        if CASE == "restore-fails":
            respond(500, {"message": "Unknown result"})
        mandatory["conditions"] = conditions
        mandatory["updated_at"] = "restored"
        state["excluded"] = False
        respond(200, mandatory)
    assert conditions == excluded and state["effective_read"] == sorted([MANDATORY, WORKFLOW, LOCK])
    if CASE == "exclude-rejected":
        respond(403, {"message": "Forbidden"})
    if CASE == "exclude-unknown":
        respond(500, {"message": "Unknown result"})
    mandatory["conditions"] = conditions
    mandatory["updated_at"] = "excluded"
    state["excluded"] = True
    if CASE == "concurrent-drift":
        mandatory["conditions"]["ref_name"]["exclude"].append("refs/heads/release/concurrent-synology")
        mandatory["updated_at"] = "concurrent"
    if CASE == "workflow-drift":
        workflow["updated_at"] = "concurrent"
    if CASE == "exclude-response-lost":
        respond(500, {"message": "Unknown result"})
    respond(200, mandatory)
if method == "DELETE" and path == f"/rulesets/{LOCK}":
    assert not state["excluded"] and state["effective_read"] == sorted([MANDATORY, WORKFLOW, LOCK])
    assert mandatory["conditions"] == state["prior_conditions"]
    if CASE != "lock-delete-misleading":
        state["lock"] = None
    respond(204)
raise SystemExit(f"unexpected call: {method} {path}")
"""


def write_executable(path, content):
    path.write_text(content)
    path.chmod(0o755)


def ruleset(identifier, bypass, rules, excludes):
    return {
        "id": identifier, "source": "a-t-eight/tailscale-synology-dsm", "source_type": "Repository",
        "name": str(identifier), "target": "branch", "enforcement": "active",
        "conditions": {"ref_name": {"include": ["refs/heads/release/*-synology"], "exclude": excludes}},
        "bypass_actors": bypass, "current_user_can_bypass": "always" if bypass else "never",
        "updated_at": "initial", "rules": rules,
    }


def run(root, case, *, success=False, writes=(), events=(), retained=False, excluded=False, flags=None, exits=None):
    state_path = root / "state.json"
    prior_conditions = {"ref_name": {
        "include": ["refs/heads/release/*-synology"], "exclude": ["refs/heads/release/prior-synology"],
    }}
    state = {
        "calls": [], "effective_read": [], "ref": BASE if case == "exists" else None,
        "suites": [], "posts": 0, "lock": None, "excluded": False, "prior_conditions": prior_conditions,
        "mandatory": ruleset(21244761, [], [{"type": rule} for rule in (
            "deletion", "non_fast_forward", "required_linear_history", "required_signatures",
        )], deepcopy(prior_conditions["ref_name"]["exclude"])),
        "workflow": ruleset(21299880, [{"actor_id": 169643290, "actor_type": "User", "bypass_mode": "always"}], [
            {"type": "pull_request"},
            {"type": "required_status_checks", "parameters": {
                "required_status_checks": [{"context": "synology-product"}], "do_not_enforce_on_create": True,
            }},
        ], []),
    }
    state_path.write_text(json.dumps(state))
    env = dict(os.environ, PATH=f"{root / 'bin'}:{os.environ['PATH']}", FIXTURE_STATE=str(state_path),
               FIXTURE_CASE=case, FIXTURE_TARGET=TARGET, FIXTURE_WORK=WORK, FIXTURE_BASE=BASE,
               FIXTURE_HEAD=HEAD, FIXTURE_TREE=TREE)
    seal = sha256((root / "SHA256SUMS").read_bytes()).hexdigest()
    command = [
        "bash", str(root / "scripts/governance/prepare-release-branch.sh"),
        "--source-worktree", str(root), "--manifest", str(root / "release-identity.yaml"),
        "--expected-base", BASE, "--expected-head", HEAD, "--expected-evidence-sha256",
        seal if case != "wrong-evidence" else sha256(b"wrong").hexdigest(),
        *(flags if flags is not None else ("--confirm-create", "--approve-linear-history-exception", TARGET, BASE)),
    ]
    result = subprocess.run(command, cwd=root, env=env, text=True, capture_output=True, timeout=60, check=False)
    actual = json.loads(state_path.read_text())
    audit = [json.loads(line) for line in result.stdout.splitlines()]
    actual_writes = tuple(f"{method} {path}" for method, path in actual["calls"] if method != "GET")
    try:
        assert result.returncode == (exits if exits is not None else 0 if success else 1)
        assert actual_writes == writes, actual_writes
        observed_events = {entry["event"] for entry in audit}
        assert set(events) <= observed_events
        if "recovery-required" in events:
            assert not observed_events.intersection({"lock-removed", "prepared"})
        assert (actual["lock"] is not None) == retained
        assert actual["excluded"] == excluded
        if not excluded:
            assert actual["mandatory"]["conditions"] == state["prior_conditions"]
        if case != "workflow-drift":
            assert actual["workflow"] == state["workflow"]
    except AssertionError:
        print(f"FAIL: {case}\n{result.stderr}\n{result.stdout}\nWrites: {actual_writes}", file=sys.stderr)
        raise
    print(f"PASS: {case}")


with TemporaryDirectory(prefix="test-prepare-release-branch.") as tmp:
    root = Path(tmp)
    paths = root / "scripts/governance"
    paths.mkdir(parents=True)
    (root / "bin").mkdir()
    for suffix in ("sh", "py"):
        shutil.copy(CONTROL / f"scripts/governance/prepare-release-branch.{suffix}", paths)
    write_executable(paths / "rehearse-source-integration.sh", "#!/usr/bin/env bash\nexit 0\n")
    write_executable(root / "bin/git", FAKE_GIT)
    write_executable(root / "bin/gh", FAKE_GH)
    (root / "release-identity.yaml").write_text(json.dumps({
        "control": {"repository": "a-t-eight/tailscale-synology-dsm"}, "upstream": {"tag": "v9.9.9"},
        "downstream": {"revision": "r1", "release_tree": TREE},
        "branches": {"release": TARGET.removeprefix("refs/heads/"), "work": WORK.removeprefix("refs/heads/")},
    }))
    manifest = root / "release-identity.yaml"
    (root / "SHA256SUMS").write_text(f"{sha256(manifest.read_bytes()).hexdigest()}  {manifest.name}\n")
    post = ("POST /git/refs",)
    lock = (*post, "POST /rulesets")
    exclude = (*lock, "PUT /rulesets/21244761")
    branch = (*exclude, *post)
    restore = (*branch, "PUT /rulesets/21244761")
    remove = "DELETE /rulesets/9000"
    recovery = ("recovery-required",)
    run(root, "dry-run", flags=(), success=True, events=("dry-run-passed",))
    run(root, "normal", flags=("--confirm-create",), success=True, writes=post, events=("rule-suite", "prepared"))
    run(root, "ordinary-approval", success=True, writes=post, events=("rule-suite", "prepared"))
    for case in ("wrong-owner", "exists", "moved-work", "unverified", "wrong-evidence", "unexpected-rule", "classic-protection"):
        run(root, case)
    run(root, "bad-approval", flags=("--confirm-create", "--approve-linear-history-exception", TARGET, HEAD))
    run(root, "abbreviated-confirmation", flags=("--con",), exits=2)
    run(root, "abbreviated-exception", flags=("--confirm-create", "--app", TARGET, BASE), exits=2)
    run(root, "ordinary-policy-drift", flags=("--confirm-create",))
    run(root, "no-approval", flags=("--confirm-create",), writes=post, events=("rule-suite",))
    for case in ("other-http-error", "two-failures", "ambiguous-suite", "no-upstream-merge", "concurrent-ref", "prior-policy-drift"):
        run(root, case, writes=post)
    run(root, "exception", success=True, writes=(*restore, remove),
        events=("rule-suite", "lock-created", "exclusion-verified", "policy-restored", "lock-removed", "prepared"))
    run(root, "reordered-lock", success=True, writes=(*restore, remove), events=("prepared",))
    run(root, "lock-not-effective", writes=lock, retained=True, events=recovery)
    run(root, "exclude-rejected", writes=(*exclude, remove), events=("policy-restored", "lock-removed"))
    run(root, "exclude-unknown", writes=exclude, retained=True, events=recovery)
    run(root, "exclude-response-lost", writes=(*exclude, "PUT /rulesets/21244761", remove), events=("policy-restored",))
    run(root, "late-work", writes=(*exclude, "PUT /rulesets/21244761", remove), events=("policy-restored",))
    run(root, "rejected-after-exclusion", writes=(*restore, remove), events=("policy-restored", "lock-removed"))
    run(root, "workflow-drift", writes=(*exclude, "PUT /rulesets/21244761"), retained=True,
        events=("policy-restored", *recovery))
    run(root, "concurrent-drift", writes=exclude, retained=True, excluded=True, events=recovery)
    run(root, "restore-fails", writes=restore, retained=True, excluded=True, events=recovery)
    run(root, "unverified-exception", writes=restore, retained=True, events=("policy-restored", *recovery))
    run(root, "lock-delete-misleading", writes=(*restore, remove), retained=True, events=("policy-restored", *recovery))
    run(root, "lock-delete-unknown", writes=(*restore, remove), events=("policy-restored", *recovery))
PY
