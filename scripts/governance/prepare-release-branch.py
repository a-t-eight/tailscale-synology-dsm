"""Prepare a protected Synology source release branch at its reviewed base."""

import argparse
from collections import Counter
from copy import deepcopy
from datetime import datetime, timezone
from email.utils import parsedate_to_datetime
from fcntl import LOCK_EX, LOCK_NB, flock
from hashlib import sha256
import json
import os
from pathlib import Path
import re
import shutil
import signal
import subprocess
import sys
import time
from urllib.parse import quote, urlencode
from uuid import uuid4


REPO = "a-t-eight/tailscale-synology-dsm"
REPO_ID = 1308962209
OWNER = "a-t-eight"
OWNER_ID = 169643290
MANDATORY = 21244761
WORKFLOW = 21299880
ZERO_SHA = "0" * 40
RELEASE_PATTERN = "refs/heads/release/*-synology"
LEGACY_RELEASE_REF = "refs/heads/release/v1.98.9-synology"
MANDATORY_RULES = {"deletion", "non_fast_forward", "required_linear_history", "required_signatures"}
WORKFLOW_RULES = {"pull_request", "required_status_checks"}
LOCK_RULES = (MANDATORY_RULES - {"required_linear_history"}) | {"update"}
OWNER_BYPASS = [{"actor_id": OWNER_ID, "actor_type": "User", "bypass_mode": "always"}]
LAYERED_WORKFLOW = [
    {"type": "pull_request", "parameters": {
        "allowed_merge_methods": ["squash", "rebase"],
        "dismiss_stale_reviews_on_push": False,
        "require_code_owner_review": False,
        "require_extra_approval_for_unattributed_changes": False,
        "require_last_push_approval": False,
        "required_approving_review_count": 0,
        "required_review_thread_resolution": True,
        "required_reviewers": [],
    }},
    {"type": "required_status_checks", "parameters": {
        "do_not_enforce_on_create": True,
        "required_status_checks": [{"context": "synology-product"}],
        "strict_required_status_checks_policy": False,
    }},
]
RULESET_FIELDS = ("name", "target", "enforcement", "conditions", "bypass_actors", "rules")
CONTROL = Path(__file__).resolve().parents[2]


class Stop(Exception):
    pass


class ApiError(Stop):
    def __init__(self, method, path, status=None, message=None):
        super().__init__(f"GitHub {method} {path} returned {status or 'no confirmed response'}")
        self.status = status
        self.message = message

    @property
    def rejected(self):
        return self.status in {400, 401, 403, 404, 409, 412, 422}


def require(condition, message):
    if not condition:
        raise Stop(message)


def receipt(event, **data):
    line = json.dumps({"event": event, "at": datetime.now(timezone.utc).isoformat(), **data}, sort_keys=True)
    try:
        print(line, flush=True)
    except OSError:
        # A failed receipt stream must never interrupt policy restoration.
        print(line, file=sys.stderr, flush=True)


def api(method, path, *, expected=200, body=None):
    endpoint = f"repos/{REPO}/{path}" if path else f"repos/{REPO}"
    if path == "/user":
        endpoint = "user"
    command = [
        "gh", "api", "--hostname", "github.com", "--method", method, "--include",
        "--header", "X-GitHub-Api-Version: 2022-11-28",
        "--header", "Accept: application/vnd.github+json",
        "--header", "Cache-Control: no-cache", endpoint,
    ]
    if body is not None:
        command += ["--input", "-"]
    environment = dict(os.environ, GH_DEBUG="", DEBUG="", GH_PROMPT_DISABLED="1", GH_NO_UPDATE_NOTIFIER="1")
    try:
        process = subprocess.run(
            command, input="" if body is None else json.dumps(body), capture_output=True,
            text=True, timeout=30, env=environment, check=False,
        )
    except subprocess.TimeoutExpired:
        raise ApiError(method, path) from None
    header, _, content = process.stdout.partition("\n\n")
    match = re.match(r"HTTP/\S+ (\d{3})(?:\s|$)", header)
    if not match:
        raise ApiError(method, path)
    status = int(match[1])
    try:
        result = json.loads(content) if content.strip() else None
    except ValueError:
        raise ApiError(method, path) from None
    if status != expected or process.returncode:
        raise ApiError(method, path, status, result.get("message") if isinstance(result, dict) else None)
    headers = dict(line.split(": ", 1) for line in header.splitlines()[1:] if ": " in line)
    return result, {name.lower(): value for name, value in headers.items()}


def read(path):
    return api("GET", path)[0]


def get_ref(ref):
    try:
        data = read("git/ref/" + quote(ref.removeprefix("refs/"), safe=""))
    except ApiError as error:
        if error.status == 404 and error.message == "Not Found":
            return None
        raise
    require(data["ref"] == ref and data["object"]["type"] == "commit", f"GitHub returned a different ref for {ref}")
    return data["object"]["sha"]


def rule_types(rules):
    return Counter(rule["type"] for rule in rules)


def ruleset_settings(data):
    settings = {key: data[key] for key in (*RULESET_FIELDS, "updated_at")}
    settings["rules"] = sorted(settings["rules"], key=lambda rule: rule["type"])
    return settings


def checked_ruleset(data, identifier, bypass):
    require(
        data["id"] == identifier and data["source_type"] == "Repository" and data["source"] == REPO
        and data["target"] == "branch" and data["enforcement"] == "active"
        and data["current_user_can_bypass"] == bypass and bool(data["updated_at"]),
        f"ruleset {identifier} identity, enforcement or bypass differs",
    )
    return ruleset_settings(data)


def get_ruleset(identifier, bypass):
    return checked_ruleset(read(f"rulesets/{identifier}"), identifier, bypass)


def policy(settings):
    return {key: settings[key] for key in RULESET_FIELDS}


def check_policy(mandatory, workflow):
    require(mandatory["bypass_actors"] == [] and rule_types(mandatory["rules"]) == Counter(MANDATORY_RULES),
            "mandatory ruleset must have the four integrity rules and no bypass")
    require(workflow["bypass_actors"] == OWNER_BYPASS and rule_types(workflow["rules"]) == Counter(WORKFLOW_RULES),
            "workflow ruleset must require PR and CI with sole owner bypass")
    status = next(rule["parameters"] for rule in workflow["rules"] if rule["type"] == "required_status_checks")
    require([check["context"] for check in status["required_status_checks"]] == ["synology-product"]
            and status["do_not_enforce_on_create"] is True,
            "workflow ruleset must require synology-product after creation")
    for settings in (mandatory, workflow):
        conditions = settings["conditions"]
        require(set(conditions) == {"ref_name"} and set(conditions["ref_name"]) == {"include", "exclude"}
                and RELEASE_PATTERN in conditions["ref_name"]["include"]
                and isinstance(conditions["ref_name"]["exclude"], list),
                "release ruleset conditions differ")


def literal_release_ref(ref):
    return ref == LEGACY_RELEASE_REF or (
        ".." not in ref and re.fullmatch(
            r"refs/heads/release/v[0-9]+\.[0-9]+\.[0-9]+(?:-[0-9A-Za-z.-]+)?-r[1-9][0-9]*-synology", ref
        ) is not None
    )


def normalize_conditions(settings):
    conditions = settings["conditions"]
    require(set(conditions) == {"ref_name"} and set(conditions["ref_name"]) == {"include", "exclude"},
            "layered ruleset must use only ref-name conditions")
    refs = conditions["ref_name"]
    for field in ("include", "exclude"):
        values = refs[field]
        require(isinstance(values, list) and all(isinstance(value, str) for value in values)
                and len(set(values)) == len(values), "layered ref membership must be an exact set")
        refs[field] = sorted(values)
    return refs


def get_layered_policy(ids):
    creation, lock, linear = ids
    settings = {
        MANDATORY: get_ruleset(MANDATORY, "never"),
        WORKFLOW: get_ruleset(WORKFLOW, "always"),
        creation: get_ruleset(creation, "always"),
        lock: get_ruleset(lock, "never"),
        linear: get_ruleset(linear, "never"),
    }
    refs = {identifier: normalize_conditions(row) for identifier, row in settings.items()}
    for identifier in (MANDATORY, WORKFLOW, creation):
        require(refs[identifier] == {"include": [RELEASE_PATTERN], "exclude": []},
                f"ruleset {identifier} must cover the exact release wildcard without exclusions")
    require(refs[lock]["include"] == [RELEASE_PATTERN] and not refs[linear]["exclude"]
            and all(literal_release_ref(ref) for ref in refs[lock]["exclude"] + refs[linear]["include"]),
            "layered update lock and linear enrollment must use exact release refs")
    require(set(refs[lock]["exclude"]) <= set(refs[linear]["include"]),
            "an update lock exclusion lacks linear enrollment")
    expected = {
        MANDATORY: [{"type": rule} for rule in sorted(MANDATORY_RULES - {"required_linear_history"})],
        WORKFLOW: LAYERED_WORKFLOW,
        creation: [{"type": "creation"}],
        lock: [{"type": "update", "parameters": {"update_allows_fetch_and_merge": False}}],
        linear: [{"type": "required_linear_history"}],
    }
    for identifier, rules in expected.items():
        require(json.dumps(settings[identifier]["rules"], sort_keys=True) == json.dumps(rules, sort_keys=True)
                and settings[identifier]["bypass_actors"] == (OWNER_BYPASS if identifier in {WORKFLOW, creation} else []),
                f"layered ruleset {identifier} rules or bypass differ")
    return settings


def release_refs():
    data, headers = api("GET", "git/matching-refs/" + quote("heads/release/", safe="") + "?per_page=100")
    require(isinstance(data, list) and 'rel="next"' not in headers.get("link", ""),
            "release ref inventory is incomplete")
    refs = {}
    for row in data:
        ref = row["ref"]
        require(isinstance(ref, str) and ref.startswith("refs/heads/release/") and ref not in refs
                and row["object"]["type"] == "commit" and re.fullmatch(r"[0-9a-f]{40}", row["object"]["sha"]),
                "release ref inventory has unexpected or duplicate entries")
        refs[ref] = row["object"]["sha"]
    return refs


class Preparation:
    def __init__(self, args):
        self.args = args
        self.base = args.expected_base
        self.head = args.expected_head
        self.source = args.source_worktree.resolve(strict=True)
        self.manifest = args.manifest.resolve(strict=True)
        self.manifest_bytes = self.manifest.read_bytes()
        candidate = json.loads(self.manifest_bytes)
        require(candidate["control"]["repository"] == REPO, "candidate control repository differs")
        upstream = candidate["upstream"]
        slug = f'{upstream["tag"]}-{candidate["downstream"]["revision"]}-synology'
        require(re.fullmatch(r"v\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?-r[1-9]\d*-synology", slug),
                "candidate release name is invalid")
        require(candidate["branches"] == {"release": f"release/{slug}", "work": f"work/{slug}"},
                "candidate does not name the expected work and release branches")
        self.branch = f"release/{slug}"
        self.target = f"refs/heads/{self.branch}"
        self.work_ref = f"refs/heads/work/{slug}"
        self.tree = candidate["downstream"]["release_tree"]
        self.git_env = os.environ.copy()
        git_env_vars = subprocess.check_output(["git", "rev-parse", "--local-env-vars"], text=True)
        for key in (*git_env_vars.split(), "BASH_ENV", "ENV"):
            self.git_env.pop(key, None)
        self.git_env.update(
            GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_GLOBAL="/dev/null", GIT_OPTIONAL_LOCKS="0",
            GIT_ALLOW_PROTOCOL="file", GIT_NO_LAZY_FETCH="1", GIT_TERMINAL_PROMPT="0",
        )
        self.control_head = self.git(CONTROL, "rev-parse", "HEAD")

    def git(self, directory, *args):
        return subprocess.check_output(
            ["git", "--no-replace-objects", "-c", "core.hooksPath=/dev/null",
             "-c", "core.fsmonitor=false", "-C", str(directory), *args],
            text=True, env=self.git_env,
        ).strip()

    def check_local(self):
        require(self.git(CONTROL, "rev-parse", "HEAD") == self.control_head
                and self.git(self.source, "symbolic-ref", "HEAD") == self.work_ref
                and self.git(self.source, "rev-parse", "HEAD") == self.head
                and self.manifest.read_bytes() == self.manifest_bytes
                and sha256((self.manifest.parent / "SHA256SUMS").read_bytes()).hexdigest()
                == self.args.expected_evidence_sha256,
                "local control, source or sealed evidence moved")
        for directory in (CONTROL, self.source):
            require(not self.git(directory, "status", "--porcelain=v1", "--untracked-files=all", "--ignore-submodules=none"),
                    f"worktree is not clean: {directory}")

    def rehearse(self):
        process = subprocess.run(
            ["bash", str(CONTROL / "scripts/governance/rehearse-source-integration.sh"),
             "--source-worktree", str(self.source), "--manifest", str(self.manifest),
             "--expected-base", self.base, "--expected-head", self.head,
             "--expected-evidence-sha256", self.args.expected_evidence_sha256],
            stdout=sys.stderr, env=self.git_env, check=False,
        )
        require(process.returncode == 0, "local source rehearsal failed")
        self.check_local()
        self.stack = [
            line.split() for line in self.git(self.source, "rev-list", "--reverse", "--parents",
                                              f"{self.base}..{self.head}").splitlines()
        ]
        require(bool(self.stack), "local source stack is empty")
        parent = self.base
        for commit, *parents in self.stack:
            require(parents == [parent], f"local source stack is nonlinear at {commit}")
            parent = commit
        require(parent == self.head and self.git(self.source, "rev-parse", "HEAD^{tree}") == self.tree,
                "local candidate tip or tree differs")

    def check_owner(self):
        actor = read("/user")
        repo = read("")
        require(actor["login"] == OWNER and actor["id"] == OWNER_ID
                and repo["full_name"] == REPO and repo["id"] == REPO_ID
                and repo["owner"]["login"] == OWNER and repo["owner"]["id"] == OWNER_ID
                and repo["permissions"]["admin"] is True,
                "authenticated actor must be the repository owner and administrator")

    def compare(self):
        commits = []
        # Each page's rev range is immutable. Read all pages for the exact SHAs.
        for offset in range(0, len(self.stack), 100):
            data = read(f"compare/{self.base}...{self.head}?per_page=100&page={offset // 100 + 1}")
            require(data["status"] == "ahead" and data["base_commit"]["sha"] == self.base
                    and data["merge_base_commit"]["sha"] == self.base and data["behind_by"] == 0
                    and data["ahead_by"] == data["total_commits"] == len(self.stack),
                    "GitHub comparison does not match the local base and stack length")
            commits.extend(data["commits"])
        require(len(commits) == len(self.stack), "GitHub comparison is incomplete")
        for observed, (commit, parent) in zip(commits, self.stack):
            verification = observed["commit"]["verification"]
            require(observed["sha"] == commit and [item["sha"] for item in observed["parents"]] == [parent]
                    and verification["verified"] is True and verification["reason"] == "valid",
                    f"GitHub comparison could not verify exact signed commit {commit}")
        require(commits[-1]["commit"]["tree"]["sha"] == self.tree, "GitHub candidate tree differs")

    def lookup_work(self):
        require(get_ref(self.work_ref) == self.head, "hosted work ref differs from the reviewed head")

    def absent_target(self):
        require(get_ref(self.target) is None, "target release ref already exists")

    def effective(self, rulesets, *, ref=None):
        branch = ref.removeprefix("refs/heads/") if ref is not None else self.branch
        path = quote(branch, safe="")
        rules, headers = api("GET", f"rules/branches/{path}?per_page=100")
        require('rel="next"' not in headers.get("link", ""), "effective protection list is incomplete")
        require(all(rule["ruleset_source"] == REPO and rule["ruleset_source_type"] == "Repository" for rule in rules),
                "unexpected inherited protection applies to the target")
        actual = Counter((rule["ruleset_id"], json.dumps(
            {key: rule[key] for key in ("type", "parameters") if key in rule}, sort_keys=True
        )) for rule in rules)
        expected = Counter((identifier, json.dumps(rule, sort_keys=True))
                           for identifier, group in rulesets.items() for rule in group)
        require(actual == expected, "effective rules differ from the expected protections")
        try:
            read(f"branches/{path}/protection")
        except ApiError as error:
            if error.status == 404 and error.message in {"Branch not found", "Branch not protected"}:
                return
            raise
        raise Stop("classic branch protection applies to the target")

    def suites(self):
        query = urlencode({"ref": self.target, "time_period": "hour", "per_page": 100})
        data, headers = api("GET", f"rulesets/rule-suites?{query}")
        require('rel="next"' not in headers.get("link", ""), "too many rule suites to attribute this request")
        return data, parsedate_to_datetime(headers["date"])

    def creation_suite(self, baseline, result, rule_sets, *, failure=None, owner_creation=None):
        previous, start = baseline
        previous_ids = {suite["id"] for suite in previous}
        identity = {
            "actor_id": OWNER_ID, "actor_name": OWNER, "repository_id": REPO_ID,
            "ref": self.target, "before_sha": ZERO_SHA, "after_sha": self.base,
        }
        expected = Counter((identifier, rule["type"],
                            "fail" if (identifier, rule["type"]) == failure else "pass")
                           for identifier, rules in rule_sets.items() for rule in rules)
        for attempt in range(8):
            if attempt:
                time.sleep(2)
            suites, now = self.suites()
            matches = [suite for suite in suites if suite["id"] not in previous_ids
                       and all(suite.get(key) == value for key, value in identity.items())
                       and start <= datetime.fromisoformat(suite["pushed_at"]) <= now]
            require(len(matches) <= 1, "multiple fresh rule suites match this exact creation")
            if matches:
                summary = matches[0]
                suite = read(f'rulesets/rule-suites/{summary["id"]}')
                require(all(suite.get(key) == summary[key] for key in ("id", "pushed_at", "result", *identity)),
                        "rule suite detail does not match its creation")
                evaluations = suite["rule_evaluations"]
                actual = Counter((rule["rule_source"].get("id"), rule["rule_type"], rule["result"])
                                 for rule in evaluations)
                receipt("rule-suite", id=suite["id"], pushed_at=suite["pushed_at"], **identity,
                        result=suite["result"], evaluations=[{"ruleset_id": identifier, "type": rule, "result": state}
                                                            for identifier, rule, state in actual])
                allowed = suite["result"] == result and actual == expected
                if owner_creation is not None and suite["result"] == "bypass":
                    bypassed = expected.copy()
                    del bypassed[(owner_creation, "creation", "pass")]
                    bypassed[(owner_creation, "creation", "fail")] = 1
                    allowed = actual == bypassed
                require(allowed and all(rule["enforcement"] == "active" and rule["rule_source"]["type"] == "ruleset"
                                        for rule in evaluations), "creation rule suite differs from the expected rule results")
                return suite["id"]
        raise Stop("no fresh, attributable rule suite for the exact creation")

    def post_ref(self):
        return api("POST", "git/refs", expected=201, body={"ref": self.target, "sha": self.base})[0]

    def verify_created_ref(self, response):
        require(response["ref"] == self.target and response["object"]["type"] == "commit"
                and response["object"]["sha"] == self.base, "GitHub creation response did not confirm the exact base")
        require(get_ref(self.target) == self.base, "created target did not read back at the exact base")
        receipt("ref-created", ref=self.target, sha=self.base)


    def exception(self, permanent, workflow):
        merge = self.git(self.source, "rev-list", "--max-count=1", "--merges", self.base)
        require(re.fullmatch(r"[0-9a-f]{40}", merge), "pinned upstream base contains no historical merge")
        receipt("exception-approved", ref=self.target, base=self.base, upstream_merge=merge)
        name = f"Source release preparation {uuid4()}"
        lock = {
            "name": name, "target": "branch", "enforcement": "active", "bypass_actors": [],
            "conditions": {"ref_name": {"include": [self.target], "exclude": []}},
            "rules": [{"type": rule} if rule != "update" else {
                "type": "update", "parameters": {"update_allows_fetch_and_merge": False},
            } for rule in sorted(LOCK_RULES)],
        }
        excluded = policy(deepcopy(permanent))
        excluded["conditions"]["ref_name"]["exclude"].append(self.target)
        require(get_ruleset(MANDATORY, "never") == permanent and get_ruleset(WORKFLOW, "always") == workflow,
                "release policy changed after the attempted creation")
        self.check_local()
        self.lookup_work()
        self.absent_target()
        receipt("lock-planned", ref=self.target, lock=lock)

        lock_id = None
        lock_now = None
        exclusion_started = False
        exclusion_reply = None
        exclusion_rejected = False
        target_uncertain = False
        expected_target = None
        try:
            response, _ = api("POST", "rulesets", expected=201, body=lock)
            identifier = response["id"]
            require(type(identifier) is int and identifier > 0 and identifier not in {MANDATORY, WORKFLOW},
                    "GitHub did not return an independent lock ruleset ID")
            lock_id = identifier
            receipt("lock-created", ref=self.target, ruleset_id=lock_id, name=name)
            lock_now = get_ruleset(lock_id, "never")
            require(policy(lock_now) == lock, "temporary lock differs from the exact requested protections")
            locked = {WORKFLOW: workflow["rules"], lock_id: lock["rules"]}
            self.effective({**locked, MANDATORY: permanent["rules"]})
            self.absent_target()
            require(get_ruleset(lock_id, "never") == lock_now and get_ruleset(WORKFLOW, "always") == workflow
                    and get_ruleset(MANDATORY, "never") == permanent, "ruleset settings changed before exclusion")
            receipt("exclusion-planned", ref=self.target, ruleset_id=MANDATORY, conditions=excluded["conditions"])
            exclusion_started = True
            try:
                response, _ = api("PUT", f"rulesets/{MANDATORY}", body={"conditions": excluded["conditions"]})
            except ApiError as error:
                exclusion_rejected = error.rejected
                raise
            exclusion_reply = ruleset_settings(response)
            require(policy(exclusion_reply) == excluded and get_ruleset(MANDATORY, "never") == exclusion_reply,
                    "temporary exclusion did not read back exactly")
            receipt("exclusion-verified", ref=self.target, ruleset_id=MANDATORY,
                    conditions=exclusion_reply["conditions"])
            self.check_local()
            self.lookup_work()
            baseline = self.suites()
            self.effective(locked)
            require(get_ruleset(lock_id, "never") == lock_now and get_ruleset(WORKFLOW, "always") == workflow
                    and get_ruleset(MANDATORY, "never") == exclusion_reply,
                    "release policy changed before the protected creation")
            self.absent_target()
            target_uncertain = True
            try:
                response = self.post_ref()
            except ApiError as error:
                if error.rejected and get_ref(self.target) is None:
                    target_uncertain = False
                raise
            self.verify_created_ref(response)
            self.creation_suite(baseline, "pass", locked)
            target_uncertain = False
            expected_target = self.base
        finally:
            preparation_error = sys.exc_info()[1]
            # Let restoration finish on a normal interrupt, hangup or termination.
            for sig in (signal.SIGINT, signal.SIGHUP, signal.SIGTERM):
                signal.signal(sig, signal.SIG_IGN)
            try:
                require(lock_id is not None and lock_now is not None and policy(lock_now) == lock,
                        "temporary lock creation is unconfirmed")
                current = get_ruleset(MANDATORY, "never")
                if policy(current) == excluded and exclusion_started:
                    require(exclusion_reply is None or current == exclusion_reply,
                            "temporary exclusion changed concurrently")
                    # Change only the conditions we changed. Never replay unrelated settings.
                    response, _ = api("PUT", f"rulesets/{MANDATORY}", body={"conditions": permanent["conditions"]})
                    restored = ruleset_settings(response)
                    require(policy(restored) == policy(permanent) and get_ruleset(MANDATORY, "never") == restored,
                            "restoration did not read back exactly")
                else:
                    require(current == permanent,
                            "mandatory policy changed concurrently; original exclusion cannot be restored automatically")
                    require(not exclusion_started or exclusion_rejected,
                            "exclusion outcome is uncertain; the request may still complete")
                    restored = current
                receipt("policy-restored", ref=self.target, ruleset_id=MANDATORY, conditions=restored["conditions"])
                require(get_ruleset(WORKFLOW, "always") == workflow and get_ruleset(lock_id, "never") == lock_now,
                        "workflow or temporary lock changed concurrently")
                self.effective({WORKFLOW: workflow["rules"], MANDATORY: permanent["rules"], lock_id: lock["rules"]})
                require(not target_uncertain and get_ref(self.target) == expected_target,
                        "target state or creation rule suite is uncertain")
                require(get_ruleset(MANDATORY, "never") == restored and get_ruleset(lock_id, "never") == lock_now,
                        "integrity rules or the temporary lock changed before removal")
                api("DELETE", f"rulesets/{lock_id}", expected=204)
                try:
                    read(f"rulesets/{lock_id}")
                except ApiError as error:
                    if error.status != 404 or error.message != "Not Found":
                        raise
                else:
                    raise Stop("temporary lock still exists after deletion")
                self.effective({WORKFLOW: workflow["rules"], MANDATORY: permanent["rules"]})
                require(get_ruleset(MANDATORY, "never") == restored and get_ruleset(WORKFLOW, "always") == workflow,
                        "permanent policy changed during temporary lock removal")
                receipt("lock-removed", ref=self.target, ruleset_id=lock_id)
            except (Stop, KeyError, TypeError, ValueError, OSError) as error:
                receipt("recovery-required", ref=self.target, temporary_ruleset_id=lock_id,
                        temporary_ruleset_name=name, mandatory_ruleset_id=MANDATORY)
                message = f"{error}. Inspect the recorded lock, exact ref and permanent rules before resuming."
                if preparation_error is not None:
                    message += f" Preparation stopped with: {preparation_error}"
                raise Stop(message) from None

    def layered_effective(self, settings, *, ref=None):
        creation, lock, linear = self.args.layered_rulesets
        target = ref or self.target
        ids = [MANDATORY, WORKFLOW, creation]
        if target not in settings[lock]["conditions"]["ref_name"]["exclude"]:
            ids.append(lock)
        if target in settings[linear]["conditions"]["ref_name"]["include"]:
            ids.append(linear)
        return {identifier: settings[identifier]["rules"] for identifier in ids}

    def layered_checkpoint(self, settings, refs, *, enrolled=False):
        self.check_owner()
        self.check_local()
        self.lookup_work()
        require(release_refs() == refs, "release ref inventory changed")
        if enrolled:
            _, _, linear = self.args.layered_rulesets
            for ref in settings[linear]["conditions"]["ref_name"]["include"]:
                if ref != self.target:
                    self.effective(self.layered_effective(settings, ref=ref), ref=ref)
        self.effective(self.layered_effective(settings))
        require(get_layered_policy(self.args.layered_rulesets) == settings,
                "layered ruleset settings changed concurrently")
        require(get_ref(self.target) == refs.get(self.target), "target release ref changed")

    def layered_membership(self, settings, identifier, field, refs):
        desired = deepcopy(settings[identifier])
        desired["conditions"]["ref_name"][field].append(self.target)
        normalize_conditions(desired)
        receipt("membership-planned", ref=self.target, ruleset_id=identifier,
                conditions=desired["conditions"])
        data, _ = api("PUT", f"rulesets/{identifier}", body={"conditions": desired["conditions"]})
        reply = checked_ruleset(data, identifier, "never")
        normalize_conditions(reply)
        require(policy(reply) == policy(desired), "layered membership write did not return the exact policy")
        updated = {**settings, identifier: reply}
        self.layered_checkpoint(updated, refs, enrolled=True)
        receipt("membership-verified", ref=self.target, ruleset_id=identifier, conditions=reply["conditions"])
        return updated

    def layered(self):
        if not self.args.confirm_create:
            return self.layered_run()
        common = self.git(CONTROL, "rev-parse", "--path-format=absolute", "--git-common-dir")
        descriptor = os.open(common, os.O_RDONLY | os.O_DIRECTORY)
        try:
            try:
                flock(descriptor, LOCK_EX | LOCK_NB)
            except BlockingIOError:
                raise Stop("another layered writer holds the local repository lock") from None
            self.layered_run()
        finally:
            os.close(descriptor)

    def layered_run(self):
        creation, lock, linear = self.args.layered_rulesets
        settings = get_layered_policy(self.args.layered_rulesets)
        refs = release_refs()
        if self.target in refs or get_ref(self.target) is not None:
            receipt("recovery-required", policy="layered", phase="existing-target", ref=self.target,
                    base=self.base, ruleset_ids=self.args.layered_rulesets)
            raise Stop("target release ref already exists; verify its exact creation suite and policy manually")
        covered = {ref for ref in refs if re.fullmatch(r"refs/heads/release/[^/]*-synology", ref)}
        roster = set(settings[linear]["conditions"]["ref_name"]["include"])
        require(covered == roster == set(settings[lock]["conditions"]["ref_name"]["exclude"]),
                "existing release refs, update lock exclusions and linear enrollments must match exactly")
        self.layered_checkpoint(settings, refs, enrolled=True)
        receipt("layered-policy-before", repository=REPO, repository_id=REPO_ID, owner=OWNER, owner_id=OWNER_ID,
                ref=self.target, base=self.base, work_ref=self.work_ref, head=self.head, tree=self.tree,
                evidence_sha256=self.args.expected_evidence_sha256, commit_ids=[line[0] for line in self.stack],
                rulesets=settings, creation_id=creation, update_lock_id=lock, linear_id=linear, release_refs=refs,
                mode="create" if self.args.confirm_create else "dry-run")
        if not self.args.confirm_create:
            receipt("dry-run-passed", ref=self.target, sha=self.base)
            return

        baseline = self.suites()
        self.layered_checkpoint(settings, refs)
        phase = "create"
        suite_id = None
        try:
            receipt("creation-planned", ref=self.target, after_sha=self.base, before_sha=ZERO_SHA)
            response = self.post_ref()
            self.verify_created_ref(response)
            suite_id = self.creation_suite(baseline, "pass", self.layered_effective(settings),
                                           owner_creation=creation)
            expected_refs = {**refs, self.target: self.base}
            self.layered_checkpoint(settings, expected_refs)
            phase = "enroll-linear"
            settings = self.layered_membership(settings, linear, "include", expected_refs)
            phase = "unlock"
            self.layered_membership(settings, lock, "exclude", expected_refs)
        except (Stop, KeyError, TypeError, ValueError, OSError, subprocess.CalledProcessError):
            receipt("recovery-required", policy="layered", phase=phase, ref=self.target, base=self.base,
                    ruleset_ids=self.args.layered_rulesets, creation_suite_id=suite_id)
            raise
        receipt("prepared", ref=self.target, sha=self.base, creation_suite_id=suite_id)

    def run(self):
        approval = self.args.approve_linear_history_exception
        require(not approval or (self.args.confirm_create and approval == [self.target, self.base]),
                "exception approval requires --confirm-create and the exact target ref and upstream base")
        require(shutil.which("gh"), "gh is required for the hosted preflight")
        self.check_owner()
        self.rehearse()
        self.lookup_work()
        self.compare()
        if self.args.layered_rulesets:
            self.layered()
            return
        self.absent_target()
        permanent = get_ruleset(MANDATORY, "never")
        workflow = get_ruleset(WORKFLOW, "always")
        check_policy(permanent, workflow)
        require(self.target not in permanent["conditions"]["ref_name"]["exclude"],
                "target is already excluded from integrity protections")
        rules = {MANDATORY: permanent["rules"], WORKFLOW: workflow["rules"]}
        self.effective(rules)
        receipt("policy-before", repository=REPO, repository_id=REPO_ID, owner=OWNER, owner_id=OWNER_ID,
                ref=self.target, base=self.base, work_ref=self.work_ref, head=self.head, tree=self.tree,
                evidence_sha256=self.args.expected_evidence_sha256, commit_ids=[line[0] for line in self.stack],
                mandatory_id=MANDATORY, mandatory=permanent, workflow_id=WORKFLOW, workflow=workflow,
                mode="create" if self.args.confirm_create else "dry-run")
        if not self.args.confirm_create:
            receipt("dry-run-passed", ref=self.target, sha=self.base)
            return
        self.check_local()
        baseline = self.suites()
        self.effective(rules)
        require(get_ruleset(MANDATORY, "never") == permanent and get_ruleset(WORKFLOW, "always") == workflow,
                "release policy changed before ordinary creation")
        self.lookup_work()
        self.absent_target()
        receipt("creation-planned", ref=self.target, after_sha=self.base, before_sha=ZERO_SHA)
        try:
            response = self.post_ref()
        except ApiError as error:
            if error.status != 422 or error.message != "Reference update failed":
                raise
            receipt("creation-rejected", ref=self.target, sha=self.base, http_status=error.status)
            self.absent_target()
            self.creation_suite(baseline, "fail", rules, failure=(MANDATORY, "required_linear_history"))
            require(approval, "sole linear-history failure requires a separate exact owner approval")
            self.exception(permanent, workflow)
        else:
            self.verify_created_ref(response)
            self.creation_suite(baseline, "pass", rules)
            require(get_ruleset(MANDATORY, "never") == permanent and get_ruleset(WORKFLOW, "always") == workflow,
                    "release policy changed during ordinary creation")
            self.effective(rules)
        require(get_ref(self.target) == self.base, "final target ref differs from the exact base")
        receipt("prepared", ref=self.target, sha=self.base)


def interrupt(signum, _frame):
    raise Stop(f"interrupted by {signal.Signals(signum).name}")


def main():
    parser = argparse.ArgumentParser(
        description="Check a sealed source candidate and optionally seed its release ref at the exact upstream base.",
        allow_abbrev=False,
    )
    parser.add_argument("--source-worktree", type=Path, required=True)
    parser.add_argument("--manifest", type=Path, required=True)
    parser.add_argument("--expected-base", required=True)
    parser.add_argument("--expected-head", required=True)
    parser.add_argument("--expected-evidence-sha256", required=True)
    parser.add_argument("--confirm-create", action="store_true", help="authorize exact owner GitHub branch creation")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--approve-linear-history-exception", nargs=2, metavar=("EXACT_REF", "EXACT_BASE"),
                      help="owner approval for the one-ref fallback after a verified sole linear-history rejection")
    mode.add_argument("--layered-rulesets", nargs=3, type=int, metavar=("CREATION_ID", "UPDATE_LOCK_ID", "LINEAR_ID"),
                      help="opt in to the migrated creation, update lock and linear history layers")
    parser.add_argument("--confirm-serialized-writer", action="store_true",
                        help="confirm exclusive release and ruleset administration for a layered creation")
    args = parser.parse_args()
    if args.layered_rulesets:
        if any(identifier <= 0 for identifier in args.layered_rulesets) or len(set(
                [MANDATORY, WORKFLOW, *args.layered_rulesets])) != 5:
            parser.error("layered mode requires three distinct new ruleset IDs")
        if args.confirm_create and not args.confirm_serialized_writer:
            parser.error("layered creation requires --confirm-serialized-writer")
    if args.confirm_serialized_writer and not (args.layered_rulesets and args.confirm_create):
        parser.error("--confirm-serialized-writer requires layered mode and --confirm-create")
    if not all(re.fullmatch(r"[0-9a-f]{40}", sha) for sha in (args.expected_base, args.expected_head)):
        parser.error("expected base and head must be full lowercase Git SHAs")
    if not re.fullmatch(r"[0-9a-f]{64}", args.expected_evidence_sha256):
        parser.error("expected evidence pin must be a lowercase SHA-256")
    for sig in (signal.SIGINT, signal.SIGHUP, signal.SIGTERM):
        signal.signal(sig, interrupt)
    try:
        Preparation(args).run()
    except (Stop, KeyError, TypeError, ValueError, OSError, subprocess.CalledProcessError) as error:
        print(f"STOP: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
