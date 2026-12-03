"""Checks that macOS jobs wait in the shared lanes: every pull request's, and main pushes' in App (gatefold#286).

    python3 -I scripts/ci-lanes.py check
    python3 -I scripts/ci-lanes.py --selftest

The Ouro Labs enterprise has 50 macOS slots, and every org in it draws on them, spoonjoy included. GitHub's queue has
no priority, so main gets its Macs by reservation: every laned macOS job waits in a lane (`concurrency` with
`queue: max`, one job at a time, first come first served), and main's lanes and pull requests' lanes are two pools
that never share one. See "macOS lanes" at the top of app.yml. This fails when
  - a job that runs on macOS (`runs-on` names macos or xcode-) has no lane and isn't exempt below,
  - a lane can cancel a job (`cancel-in-progress`), or doesn't queue (`queue: max`),
  - a lane applies to dispatch or any other event: those runs need a group of their own, from `github.run_id`,
  - one of App's laned jobs, its shards' or Real unfold's places' (MAIN_LANED), lets main pushes skip the lanes, or a main push waits
    anywhere but this job's own main lane (`gatefold-macos-main-lane-<name>`; the shards' MAIN_SHARD_POOL by
    `inputs.lane`, the places' MAIN_PLACE_LANES by `inputs.main_lane`),
  - App's run-level group doesn't have main's pushes share one group that never cancels its run in progress,
  - two jobs share a lane name, so one would wait on the other's lanes, unless SHARED lists them (they count once),
  - a pull request's shard doesn't wait in the one shared pool of SHARD_POOL lanes, or its caller doesn't pass the
    lane `changes` picked (PICKED, scripts/ci-lane-pick.py, falling back to `matrix.lane`; RETRY_LANE in a later
    attempt than `changes`', which needs `changes` to output `attempt`), or a retry caller doesn't
    pass the retries' lane on a pull request (RETRY_PICKED), or the picker's POOL or RETRY_LANE differs,
  - a shard has no `lane` between 1 and SHARD_LANES (its fallback, and what balances the lanes when nothing is busy),
  - one shard lane's limits (scripts/ci-shards.py `timeouts`, from the store) add up to more than LANE_SHARE times
    the mean lane's,
  - main's lanes add up to more than MAIN_POOL, the pull requests' to more than PR_POOL, or the two and HEADROOM to
    more than SLOTS.
Reads only; no dependencies beyond python3. It runs in the job `CI scripts, offline`, which `GatefoldCore tests` (a
required check) stands for.
"""
import importlib.util
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
WORKFLOWS = os.path.join(ROOT, ".github", "workflows")
# The matrix lanes, each shard's fallback when the picker writes nothing: within both shard pools.
SHARD_LANES = 15
# The lanes the picker gives a pull request's first tries (scripts/ci-lane-pick.py, POOL). From 2026-11-30 to 12-01
# 08:20 pull requests' 16 shard lanes were full 70% of the time and a first try waited a median of 101 min from
# `changes` to its start, while main ran a mean of 11.4 of its 19. Main's shard phase (a run's first shard to its
# last, laid out longest first) is a median of 57 min on 19 lanes and 66 on 16; a pooled replay of the pull
# requests' shards (inference) puts their median wait at 96 min on 16 lanes and 45 on 19. So 3 of main's lanes are
# the pull requests' now: about 9 min more for a main run, about 50 min less for a pull request's shards.
PICK_LANES = 18
# The pool's last lane is its retries': a pull request's shard retry waits there, behind other retries only
# (scripts/ci-lane-pick.py, RETRY_LANE). #632's run 46579994536 retried duo-place-finetune (job 142473294616) in its
# first try's lane 3, where it waited from 07:27 behind every shard other pull requests had queued there since 06:55.
RETRY_LANE = PICK_LANES + 1
# Pull requests' shards share one pool of lanes, and `changes` picks each shard's lane from the ones free now
# (scripts/ci-lane-pick.py, POOL). Until 2026-11-28 odd and even pull requests each had 18 fixed lanes: on 11-28 about
# 35 shards waited in lane 2 of each set while the other 34 lanes, and about 40 Macs, sat idle.
SHARD_POOL = RETRY_LANE  # PICK_LANES and the retries'
# Main pushes' shards: main's own lanes, `changes` laying them out longest first (scripts/ci-lane-pick.py, MAIN_POOL).
MAIN_SHARD_POOL = 16
# What every shard caller passes as `lane`: the lane `changes` picked for it, or its matrix lane (1 to SHARD_LANES)
# when the picker wrote nothing (a main push, dispatch, the merge queue, or a picker that failed).
# A shard in a later attempt than `changes` ran in (a pull request's "Re-run failed jobs", which reuses attempt 1's
# picks) waits in RETRY_LANE: in its first try's lane it queued behind every shard put there since (#932's run
# 46916889141, ipad-reviewer-controls in lane 15 from 20:52 behind #795's 56 shards from 18:35). "Re-run all jobs"
# runs `changes` again, so its shards take the new picks.
PICKED = ("${{ github.event_name == 'pull_request' && needs.changes.outputs.attempt"
          " && needs.changes.outputs.attempt != github.run_attempt && " + str(RETRY_LANE)
          + " || fromJSON(needs.changes.outputs.lanes || '{}')[matrix.shard] || matrix.lane }}")
# What a retry caller (retry-<group>) passes: RETRY_LANE on a pull request; on a main push the lane its first try was
# laid out in, which no other run uses; elsewhere a group of its own.
RETRY_PICKED = ("${{ github.event_name == 'pull_request' && " + str(RETRY_LANE)
                + " || fromJSON(needs.changes.outputs.lanes || '{}')[matrix.shard] || matrix.lane }}")
PICKER = os.path.join(ROOT, "scripts", "ci-lane-pick.py")


def _shards():
    spec = importlib.util.spec_from_file_location("ci_shards", os.path.join(ROOT, "scripts", "ci-shards.py"))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module
# A full-list run takes as long as its busiest shard lane, so no lane's shard limits may add up to more than this
# times the mean lane's (each limit is 2x measured time plus a fixed margin, derived from scripts/ci-shards/). On 2026-11-27 lane 2 summed 475 min
# of timeouts against a mean of 227 (2.1x), and 113 min of main's measured shard time against 53; after moving six
# shards the busiest is 285 (1.26x), 60 min measured.
LANE_SHARE = 1.4
# Real unfold's five places: `lane` 1 on a pull request (unused: no pull request unfolds; it had 2 until the CI-only
# unit lane took one) and `main_lane` 1 to 3 on a main push, from its caller's
# matrix (app.yml's `unfold`; real-unfold-place.yml waits in them).
PLACE_LANES = 1
MAIN_PLACE_LANES = 3
# The 50 slots, split so main never waits behind pull requests for a Mac. GitHub's hosted queue has no priority and
# never takes a Mac back, so from 2026-11-27 17:30 to 11-28 18:02 main's shards waited a median of 32 min for one,
# behind pull-request shards that held them, while pull requests' 51 lanes alone could fill all 50 and main's (one per
# job) were uncapped. Main's App run is in flight 95% of the day, so a fixed split costs little: main's pool is
# MAIN_POOL lanes (16 shards, Release build, Unit tests, Real unfold's 3), the pull requests' PR_POOL (19 shards, 1 of
# them retries', 3 Unit tests: 2 by number and 1 for CI-only pull requests, Release build, the shared misc lane, Real
# unfold's 1), and HEADROOM is for what isn't laned: Builds for testing
# (EXEMPT; one per run being pushed), main's warm-sim and App Intents jobs, merge-queue and dispatch runs, and the
# other ourostack repos (a median of 5 Macs that day). If spoonjoy rejoins the enterprise, shrink PR_POOL first.
SLOTS = 50
MAIN_POOL = 21
PR_POOL = 25
HEADROOM = 4
# Lanes that several jobs wait in on purpose, counted once: a retry of the unit tests runs only after its first try
# ended, and Duo tour, the cloud package and the screenshots run seldom (their paths) and briefly.
SHARED = {
    "unit": {("app.yml", "unit"), ("app.yml", "unit-retry")},
    "misc": {("duo-tour.yml", "duo-tour"), ("cloud-package.yml", "test"), ("screenshots.yml", "build"),
             ("screenshots.yml", "shots")},
}
EXEMPT = {
    # The shards and Unit tests wait for this run's build inside their own jobs, so a laned build would spend their
    # setup budget. One runs per pull request being pushed.
    ("app.yml", "build"): None,
    # Pushes to main and dispatch only (its `on` and `if`): it saves the warm devices the UI shards boot from
    # (gatefold#533).
    ("warm-sim.yml", "warm-sim"): "github.event_name != 'pull_request'",
    # The cloud canary signs in to the live cloud, so it runs from schedule and dispatch only, one at a time in its
    # own group; never on a pull request.
    ("cloud-canary.yml", "canary"): "github.event_name != 'pull_request'",
    # The live gate on a cloud fix: a dispatched run (its `if`), in the canary's own group; never a pull_request run.
    ("cloud-fix-gate.yml", "live"): "github.event_name != 'pull_request'",
    # The review panel's screenshots: dispatch only (its `on` and `if`), at most two legs at once; never a pull request.
    ("panel.yml", "capture"): "github.event_name != 'pull_request'",
    # The App Intents X-ray for the adoption ledger: pushes to main and dispatch only (its `if`); never a pull request.
    ("actions.yml", "app-intents-xray"): "github.event_name != 'pull_request'",
    # Publishing has its own group and runs from main; the check holds testflight.yml to having no pull_request trigger.
    ("testflight.yml", "publish"): None,
}
MACOS = re.compile(r"^\s{4}runs-on:.*\b(macos|xcode-)", re.I | re.M)
MATRIX_RUNS_ON = re.compile(r"^\s{4}runs-on:.*\bmatrix\.", re.M)
PR_NUMBER = r"endsWith\(format\('\{0\}', github\.event\.pull_request\.number\), '(\d)'\)"
# One link of the last-digit chain: (endsWith(..., 'd') || endsWith(..., 'd')) && 'k' ||
LINK = re.compile(r"\(" + PR_NUMBER + r"(?: \|\| " + PR_NUMBER.replace("(\\d)", "\\d") + r")*\) && '(\d)' \|\| ")
CI_LANE = re.compile(r"needs\.changes\.outputs\.ci-only == 'true' && '(\d)' \|\| ")
GROUP = re.compile(r"^\$\{\{ github\.event_name == 'pull_request' && (?P<pr>.+) \|\| (?P<off>format\('[^']*', .+\)) \}\}$")
PUSH = " || github.event_name == 'push' && "
# Workflows whose laned jobs must lane main pushes too: main's runs share one group per workflow, and a lane per job
# still lines up each job behind the one before it, as it did when each main commit had a run of its own.
MAIN_LANED = {"app.yml", "ui-tests.yml", "real-unfold-place.yml"}
# The run-level groups main's pushes share, one per workflow, never cancelling the run in progress: one runs, one
# waits, and a newer push replaces the waiting one. A group per commit (2026-11-22 to 11-27) queued one full run per
# merge, 13 App runs of about 430 Mac minutes each on 2026-11-27, and TestFlight, which publishes only the newest green
# commit, waited from build 67 on 2026-11-23. A replaced commit is covered by the newer one's verdict; auto-revert
# reads a red range of commits (ourostack/.github tools/red-main). Real unfold is part of App's run (its `unfold`), so
# a main commit's every required check comes from one run; see scripts/ci-green-gate.py's one_run_per_commit.
PER_COMMIT = {"app.yml": "app-"}


def _gate():
    import importlib.util
    path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "ci-green-gate.py")
    spec = importlib.util.spec_from_file_location("ci_green_gate", path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


GATE = _gate()
# A main push's lane: this job's own name, one lane; the shards' and places' are a pool of main's own (MAIN_POOLS).
# Never a pull request's lane.
MAIN_LANE = re.compile(r"'gatefold-macos-main-lane-(?P<a>[a-z0-9-]+)'")
MAIN_POOLS = {
    "shard": ("format('gatefold-macos-main-lane-shard-{0}', inputs.lane)", MAIN_SHARD_POOL),
    "unfold": ("format('gatefold-macos-main-lane-unfold-{0}', inputs.main_lane)", MAIN_PLACE_LANES),
}


def jobs(text):
    """[(name, block)] for each job under `jobs:`."""
    out, name, block, inside = [], None, [], False
    for line in text.splitlines():
        if re.match(r"^jobs:\s*$", line):
            inside = True
            continue
        if inside and re.match(r"^\S", line):
            inside = False
        if not inside:
            continue
        m = re.match(r"^  ([A-Za-z0-9_-]+):\s*$", line)
        if m:
            if name:
                out.append((name, "\n".join(block)))
            name, block = m.group(1), []
        elif name:
            block.append(line)
    if name:
        out.append((name, "\n".join(block)))
    return out


def concurrency(block):
    """The job's `concurrency:` block (4-space key), without its 6-space comment lines, or None. Lines inside the
    `group: >-` block scalar are kept as they are: there a `#` or a blank line is part of the value."""
    lines = block.splitlines()
    for i, line in enumerate(lines):
        if re.match(r"^    concurrency:", line):
            body = [line]
            for more in lines[i + 1:]:
                if re.match(r"^      ", more) or not more.strip():
                    if not re.match(r"^ {4,6}#", more):
                        body.append(more)
                else:
                    break
            return "\n".join(body).rstrip("\n")
    return None


def group_of(conc):
    """The `group: >-` expression, folded onto one line as YAML folds it; None unless every line of the block is plain
    text at 8 spaces (a blank, deeper or `#` line would put text into the name that a check here can't see)."""
    lines = conc.splitlines()
    for i, line in enumerate(lines):
        if line == "      group: >-":
            block = []
            for more in lines[i + 1:]:
                if more.strip() and not re.match(r"^ {7}", more):
                    break
                block.append(more)
            while block and not block[-1].strip():
                block.pop()
            if not block or any(not re.match(r"^ {8}[^ #]", l) for l in block):
                return None
            return " ".join(l.strip() for l in block)
    return None


def lane(pr, block=None):
    """(name, lanes) for a pull-request branch, or (None, why) when it isn't a bounded lane."""
    m = re.fullmatch(r"'gatefold-macos-pr-lane-([a-z0-9-]+)-0'", pr)
    if m:
        return m.group(1), 1
    if pr == "format('gatefold-macos-pr-lane-shard-{0}', inputs.lane)":
        return "shard", SHARD_POOL
    if pr.startswith("format('gatefold-macos-pr-lane-shard-"):
        return None, (f"pull requests' shards share one pool of {SHARD_POOL} lanes, "
                      "format('gatefold-macos-pr-lane-shard-{0}', inputs.lane), picked at run time (scripts/ci-lane-pick.py)")
    # Real unfold's place workflow: one lane per place, 1 to PLACE_LANES (the caller's matrix names them).
    m = re.fullmatch(r"'gatefold-macos-pr-lane-unfold-\{0\}', inputs\.lane", pr.removeprefix("format(").removesuffix(")"))
    if m:
        return "unfold", PLACE_LANES
    # A matrix whose legs each wait in their own lane, shared by every pull request: one lane per distinct `lane:`.
    m = re.fullmatch(r"format\('gatefold-macos-pr-lane-([a-z0-9-]+)-\{0\}', matrix\.lane\)", pr)
    if m:
        entries = re.split(r"^          - ", block or "", flags=re.M)[1:]
        legs = [re.search(r"^(?:            )?lane: (\d+)\s*$", e, re.M) for e in entries]
        if not entries or not all(legs):
            return None, "a lane by matrix.lane needs a literal `lane:` in each matrix entry"
        return m.group(1), len({l.group(1) for l in legs})
    m = re.fullmatch(r"format\('gatefold-macos-pr-lane-([a-z0-9-]+)-\{0\}', (.+)\)", pr)
    if not m:
        return None, "the pull-request branch must be a lane name: 'gatefold-macos-pr-lane-<name>-0', or a format of one"
    rest, picked = m.group(2), {"0"}
    # A CI-only pull request's own lane, ahead of the number's (see product_first).
    ci = CI_LANE.match(rest)
    if ci:
        picked.add(ci.group(1))
        rest = rest[ci.end():]
    while True:
        link = LINK.match(rest)
        if not link:
            break
        picked.add(link.groups()[-1])
        rest = rest[link.end():]
    if rest != "'0'" or len(picked) < 2:
        return None, ("a lane's {0} must be the last-digit chain of endsWith(...pull_request.number...) && 'k', ending "
                      "|| '0'; anything else (the number itself, a matrix value, a run id) is a lane per pull request")
    return m.group(1), len(picked)


def check(files, limits, totals=None):
    """files: {filename: text}; limits: {shard: its job limit in minutes} (scripts/ci-shards.py `timeouts`). Returns a
    list of errors, and fills `totals` with {"main": lanes, "pr": lanes}."""
    errors, names, total, mains, main_total = [], {}, 0, {}, 0
    for fname in sorted(files):
        text = files[fname]
        on = re.search(r"^on:(.*?)(?=^\S)", text + "\nend:", re.M | re.S)
        if fname == "testflight.yml" and on and re.search(r"\bpull_request(_target)?\b", on.group(1)):
            errors.append("testflight.yml runs on pull requests, so its exempt publish job needs a lane")
        for job, block in jobs(text):
            if not (MACOS.search(block) or (MATRIX_RUNS_ON.search(block) and re.search(r"\b(macos|xcode)-", block))):
                continue
            where = f"{fname}: {job}"
            if (fname, job) in EXEMPT:
                need = EXEMPT[(fname, job)]
                job_if = re.search(r"^    if: (.*)$", block, re.M)
                if need and not (job_if and need in job_if.group(1)):
                    errors.append(f"{where} is exempt only while its `if` holds `{need}`; give it a lane")
                continue
            conc = concurrency(block)
            if conc is None:
                errors.append(f"{where} runs on macOS with no lane; give it one (see \"macOS lanes\" in app.yml)")
                continue
            if "cancel-in-progress" in conc:
                errors.append(f"{where}: a lane must never cancel-in-progress")
            if not re.search(r"^\s+queue:\s*max\s*$", conc, re.M):
                errors.append(f"{where}: a lane needs `queue: max`, or a third waiting job cancels the second")
            g = GROUP.match(group_of(conc) or "")
            if not g:
                errors.append(f"{where}: the group must read ${{{{ github.event_name == 'pull_request' && <lane> || "
                              "format(<own group>) }}, so only pull requests share a lane")
                continue
            off, pr = g.group("off"), g.group("pr")
            push = None
            if PUSH in pr:
                pr, push = pr.split(PUSH, 1)
            elif fname in MAIN_LANED:
                errors.append(f"{where}: main pushes must wait in a main lane too (`|| github.event_name == 'push' && "
                              "'gatefold-macos-main-lane-<name>'`): each main commit has its own run")
            per_leg = ("strategy:" in block or job == "run" and fname == "ui-tests.yml"
                       or job == "place" and fname == "real-unfold-place.yml")
            if ("github.run_id, github.run_attempt" not in off or "gatefold-macos-pr-lane" in off
                    or not re.match(r"format\('[^']*\{0\}[^']*\{1\}", off) or (per_leg and not re.search(
                    r"github\.run_attempt, (strategy\.job-index|inputs\.shard|inputs\.place, inputs\.try)\)$", off))):
                errors.append(f"{where}: push and dispatch need a group of their own: format(..., github.run_id, "
                              "github.run_attempt" + (", strategy.job-index, inputs.shard or inputs.place, inputs.try" if per_leg else "") + ")")
            name, lanes = lane(pr, block)
            if name is None:
                errors.append(f"{where}: {lanes}")
                continue
            sharers = SHARED.get(name, set())
            if push is not None:
                m = MAIN_LANE.fullmatch(push)
                if name in MAIN_POOLS:
                    want, count = MAIN_POOLS[name]
                    if push != want:
                        errors.append(f"{where}: on main pushes it waits in main's own {count} {name} lanes, {want}, "
                                      f"laid out when the run begins, not {push}")
                        count = 0
                elif not m or m.group("a") != name:
                    errors.append(f"{where}: a main push must wait in this job's own main lane, "
                                  f"'gatefold-macos-main-lane-{name}', not {push}")
                    count = 0
                else:
                    count = 1
                if name not in mains:
                    main_total += count
                mains.setdefault(name, where)
            if name in names and (fname, job) not in sharers:
                errors.append(f"{where}: lane {name} is also {names[name][0]}'s")
            elif name in names and names[name][1] != lanes:
                errors.append(f"{where}: shares lane {name} with {names[name][0]} but names {lanes} lanes to its {names[name][1]}")
            if name not in names:
                total += lanes
                names[name] = (where, lanes)
    for fname, prefix in PER_COMMIT.items():
        text = files.get(fname)
        if text is None:
            continue
        # The group as GitHub evaluates it (scripts/ci-green-gate.py's evaluator): a main push's first attempt waits
        # in '<prefix>main' and a pull request in its ref's group; a main push's rerun waits in a group of its own run,
        # so a newer push can't replace it before it starts (2026-12-01, c402c9b5's rerun).
        try:
            ctx = {"github.ref": "refs/pull/7/merge", "github.sha": "abc123", "github.run_id": "42"}
            group = lambda event, attempt: GATE.run_group(text, {**ctx, "github.event_name": event, "github.run_attempt": attempt})
            shared = group("push", "1") == f"{prefix}main" and group("pull_request", "1") == f"{prefix}refs/pull/7/merge"
            rerun = group("push", "2") not in (f"{prefix}main", None)
        except Exception:  # noqa: BLE001 - a group the evaluator can't read is no group
            shared = rerun = False
        if not shared:
            errors.append(f"{fname}: the run's group must have main's pushes share one group, 'main', so one runs, "
                          "one waits and a newer push replaces the waiting one")
        elif not rerun:
            errors.append(f"{fname}: a rerun of a main push must wait in a group of its own run, or a newer push "
                          "replaces it before it starts")
        # cancel-in-progress as GitHub evaluates it: a pull request's newer push cancels its run in progress, a rerun
        # never does (2026-12-02: a rerun of #928's replaced run 46903976244 cancelled its current run 46995324466),
        # and main's run is never cancelled.
        cancel = re.search(r"^  cancel-in-progress: (.+)$", text, re.M)

        def cancels(event, attempt):
            expr = cancel.group(1).strip()
            m = re.fullmatch(r"\$\{\{(.*)\}\}", expr)
            ctx = {"github.event_name": event, "github.run_attempt": attempt}
            return bool(GATE.evaluate(m.group(1), ctx)) if m else expr == "true"
        try:
            got = {k: cancels(*k) for k in (("push", "1"), ("push", "2"), ("pull_request", "1"), ("pull_request", "2"))}
        except Exception:  # noqa: BLE001 - an expression the evaluator can't read proves nothing
            got = None
        if not cancel or got is None or got[("push", "1")] or got[("push", "2")]:
            errors.append(f"{fname}: cancel-in-progress must be ${{{{ github.event_name == 'pull_request' && "
                          "github.run_attempt == '1' }}}}, so a newer push never cancels main's run in progress")
        elif not got[("pull_request", "1")]:
            errors.append(f"{fname}: cancel-in-progress must be true for a pull request's first attempt, or a newer push "
                          "to a pull request cancels nothing and both run")
        elif got[("pull_request", "2")]:
            errors.append(f"{fname}: cancel-in-progress must be false on a rerun (run_attempt > 1), so a rerun never "
                          "cancels the pull request's run in progress")
    errors += product_first(files.get("app.yml", ""))
    errors += check_shards(files.get("app.yml", ""), files.get("ui-tests.yml", ""), limits)
    errors += check_places(files.get("app.yml", ""), files.get("real-unfold-place.yml", ""))
    for fname in ("app.yml", "real-unfold-place.yml"):
        for job, block in jobs(files.get(fname, "")):
            limit = re.search(r"^      LIMIT: (\"?[^\s\"#]+\"?)", block, re.M)
            timeout = re.search(r"^    timeout-minutes: (\S+)", block, re.M)
            if limit and (not timeout or timeout.group(1) != limit.group(1).strip('"')):
                errors.append(f"{fname}: {job}: env LIMIT must equal timeout-minutes, or the unfolds stop by the wrong clock")
    if totals is not None:
        totals.update(main=main_total, pr=total)
    if total > PR_POOL:
        errors.append(f"the pull requests' lanes add up to {total}, over their pool of {PR_POOL} (PR_POOL in scripts/ci-lanes.py)")
    if main_total > MAIN_POOL:
        errors.append(f"main's lanes add up to {main_total}, over its pool of {MAIN_POOL} (MAIN_POOL in scripts/ci-lanes.py)")
    if SHARD_LANES > MAIN_SHARD_POOL:
        errors.append(f"main's {MAIN_SHARD_POOL} shard lanes don't hold the matrix lanes, 1 to {SHARD_LANES}: a main push "
                      "whose layout failed would put a shard in a main lane outside main's pool")
    if MAIN_POOL + PR_POOL + HEADROOM > SLOTS:
        errors.append(f"main's {MAIN_POOL} lanes, the pull requests' {PR_POOL} and {HEADROOM} to spare add up to "
                      f"{MAIN_POOL + PR_POOL + HEADROOM}, over the {SLOTS} slots: main would wait behind pull requests")
    return errors


# Product pull requests' unit tests come first (2026-12-02: CI pull requests #792 and #840 waited ahead of product
# #898 and #896 in unit lane 0, and only cancelling their runs by hand moved the product tests up, until the next push).
# A lane is first come, first served, so a CI-only pull request (`changes` output `ci-only`: every file it changes is
# one the app's build never reads) waits in a unit lane of its own, never one of the product lanes.
UNIT_JOBS = ("unit", "unit-retry")


def unit_group(app, job, number, ci_only):
    """The lane a pull request's `job` waits in, as GitHub evaluates app.yml's group; None when there is no such job."""
    block = dict(jobs(app)).get(job)
    conc = concurrency(block) if block else None
    expr = group_of(conc) if conc else None
    if not expr:
        return None
    ctx = {"github.event_name": "pull_request", "github.event.pull_request.number": number,
           "needs.changes.outputs.ci-only": "true" if ci_only else ""}
    return re.sub(r"\$\{\{(.*?)\}\}", lambda m: str(GATE.evaluate(m.group(1), ctx)), expr)


def first_come(queue):
    """When each job in `queue` [(name, lane, queued at, minutes)] starts, one job at a time per lane, in queue order."""
    free, starts = {}, {}
    for name, lane_name, at, minutes in sorted(queue, key=lambda q: q[2]):
        starts[name] = max(at, free.get(lane_name, at))
        free[lane_name] = starts[name] + minutes
    return starts


def product_first(app):
    """[problems]: a product pull request's unit tests, queued a minute after a CI-only pull request's, must start at
    once (the CI job holds no lane of theirs), whichever lane either's number gives it."""
    errors = []
    for job in UNIT_JOBS:
        for ci, product in ((c, 890 + d) for c in range(840, 850) for d in range(10)):
            try:
                ci_lane, product_lane = unit_group(app, job, ci, True), unit_group(app, job, product, False)
            except Exception as e:  # noqa: BLE001 - a group the evaluator can't read can't be judged
                errors.append(f"app.yml: {job}: its lane can't be read ({e})")
                break
            if ci_lane is None or product_lane is None:
                break
            starts = first_come([("ci", ci_lane, 0, 25), ("product", product_lane, 1, 25)])
            if starts["product"] != 1:
                errors.append(f"app.yml: {job}: CI-only #{ci}'s unit tests, queued first in {ci_lane}, hold product "
                              f"#{product}'s until minute {starts['product']}: a CI-only pull request needs a unit lane "
                              "of its own (`needs.changes.outputs.ci-only`)")
                break
    return errors


def check_shards(app, ui, limits):
    errors, lanes = [], {}
    if not re.search(r"^      lane:\n(?:        .*\n)*?        required: true", ui, re.M):
        errors.append("ui-tests.yml: the `lane` input must be required, so a caller can't drop it")
    if any("uses: ./.github/workflows/ui-tests.yml" in b for _, b in jobs(app)):
        changes = dict(jobs(app)).get("changes", "")
        step = re.search(r"^      - id: lanes\n((?:        .*\n)+)", changes + "\n", re.M)
        if not re.search(r"^      lanes: \$\{\{ steps\.lanes\.outputs\.lanes \}\}\s*$", changes, re.M) or not step \
                or "run: python3 -I scripts/ci-lane-pick.py pick" not in step.group(1):
            errors.append("app.yml: changes must pick the shards' lanes (`python3 -I scripts/ci-lane-pick.py pick` in "
                          "step `lanes`) and output them as `lanes: ${{ steps.lanes.outputs.lanes }}`")
        elif not all(f"github.event_name == '{e}'" in (re.search(r"^        if: (.*)$", step.group(1), re.M) or [""])[0]
                     for e in ("pull_request", "push")):
            errors.append("app.yml: changes' step `lanes` must run on pull requests and main pushes "
                          "(`if: (github.event_name == 'pull_request' || github.event_name == 'push') ...`)")
        elif not re.search(r"^          EVENT: \$\{\{ github\.event_name \}\}\s*$", step.group(1), re.M):
            errors.append("app.yml: changes' step `lanes` needs `EVENT: ${{ github.event_name }}`, or a main push picks "
                          "from the pull requests' lanes")
        # The picker finds each run's picks on its job of this name, as annotations it reads with `checks: read`.
        if not re.search(r"^    name: What this change touches\s*$", changes, re.M):
            errors.append("app.yml: changes must keep its name, 'What this change touches': scripts/ci-lane-pick.py "
                          "reads the other runs' picks from the job of that name")
        if not re.search(r"^      attempt: \$\{\{ github\.run_attempt \}\}\s*$", changes, re.M):
            errors.append("app.yml: changes must output `attempt: ${{ github.run_attempt }}`, so a shard rerun by hand "
                          "in a later attempt waits in the retries' lane")
        if not re.search(r"^      checks: read\s*$", changes, re.M):
            errors.append("app.yml: changes needs `checks: read`, or it can't read the other runs' picks (annotations)")
    for job, block in jobs(app):
        if "uses: ./.github/workflows/ui-tests.yml" not in block:
            continue
        want = RETRY_PICKED if job.startswith("retry") else PICKED
        if not re.search(r"^      lane: " + re.escape(want) + r"\s*$", block, re.M):
            errors.append(f"app.yml: {job} must pass `lane: {want}` to ui-tests.yml")
        needs = re.search(r"^    needs: (\[.*\]|\S+)\s*$", block, re.M)
        if not needs or "changes" not in re.split(r"[\[\],\s]+", needs.group(1)):
            errors.append(f"app.yml: {job} must need `changes`, which picks its lanes")
        for entry in re.split(r"^          - ", block, flags=re.M)[1:]:
            shard = re.match(r"shard: (\S+)", entry)
            if not shard:
                continue
            lane = re.search(r"^            lane: (\d+)\s*$", entry, re.M)
            if not lane or not 1 <= int(lane.group(1)) <= SHARD_LANES:
                errors.append(f"app.yml: {job} shard {shard.group(1)} needs `lane:` from 1 to {SHARD_LANES}")
                continue
            if shard.group(1) not in limits:
                errors.append(f"app.yml: {job} shard {shard.group(1)} has no limit from `python3 -I scripts/ci-shards.py "
                              "timeouts`, which weighs its lane")
                continue
            lanes.setdefault(int(lane.group(1)), []).append((limits[shard.group(1)], shard.group(1)))
    # Fewer shards than lanes can't be balanced; the real matrix has three per lane.
    if sum(len(v) for v in lanes.values()) >= SHARD_LANES:
        mean = sum(t for v in lanes.values() for t, _ in v) / SHARD_LANES
        for n, v in sorted(lanes.items()):
            if sum(t for t, _ in v) > LANE_SHARE * mean:
                errors.append(f"app.yml: shard lane {n}'s limits add up to {sum(t for t, _ in v)} min, over "
                              f"{LANE_SHARE} x the mean lane's {mean:.0f} ({', '.join(s for _, s in v)}): a full-list run "
                              "waits on its busiest lane, so move a shard to the lightest one")
    return errors


def check_places(real, place):
    """App's Real unfold callers, `unfold` and `retry-unfold`, pass every input the place workflow needs, its `lane` and `main_lane`
    are required, and the places fill each pool's lanes."""
    if not place:
        return []
    errors = []
    for key, count in (("lane", PLACE_LANES), ("main_lane", MAIN_PLACE_LANES)):
        if not re.search(r"^      " + key + r":\n(?:        .*\n)*?        required: true", place, re.M):
            errors.append(f"real-unfold-place.yml: the `{key}` input must be required, so a caller can't drop it")
        for job, block in jobs(real):
            if "uses: ./.github/workflows/real-unfold-place.yml" not in block:
                continue
            if not re.search(r"^      " + key + r": \$\{\{ matrix\." + key + r" \}\}\s*$", block, re.M):
                errors.append(f"app.yml: {job} must pass `{key}: ${{{{ matrix.{key} }}}}` to real-unfold-place.yml")
            if job == "unfold":
                lanes = re.findall(r"^            " + key + r": (\d+)\s*$", block, re.M)
                if len(lanes) != 5 or {int(n) for n in lanes} != set(range(1, count + 1)):
                    errors.append(f"app.yml: unfold's five places each need a `{key}:` from 1 to {count}, "
                                  f"every one of them used: {lanes}")
    return errors


def read():
    return {n: open(os.path.join(WORKFLOWS, n), encoding="utf-8").read()
            for n in os.listdir(WORKFLOWS) if n.endswith((".yml", ".yaml"))}


def top(prefix):
    """A run-level group that main's pushes share, never cancelling the one in progress."""
    return (f"concurrency:\n  group: >-\n    {prefix}${{{{ github.event_name == 'pull_request' && github.ref\n"
            "    || github.event_name == 'push' && github.run_attempt != '1' && format('main-rerun-{0}', github.run_id)\n"
            "    || github.event_name == 'push' && 'main' || github.sha }}\n"
            "  cancel-in-progress: ${{ github.event_name == 'pull_request' && github.run_attempt == '1' }}\n")


CI_LINK = "needs.changes.outputs.ci-only == 'true' && '2' || "
GOOD_JOB = """jobs:
  unit:
    runs-on: xcode-27
    concurrency:
      group: >-
        ${{ github.event_name == 'pull_request'
        && format('gatefold-macos-pr-lane-unit-{0}', needs.changes.outputs.ci-only == 'true' && '2' || (endsWith(format('{0}', github.event.pull_request.number), '1') || endsWith(format('{0}', github.event.pull_request.number), '4')) && '1' || '0')
        || github.event_name == 'push' && 'gatefold-macos-main-lane-unit'
        || format('app-unit-{0}-{1}', github.run_id, github.run_attempt) }}
      queue: max
    steps: []
"""
GOOD_UI = """on:
  workflow_call:
    inputs:
      lane:
        description: x
        type: number
        required: true
jobs:
  run:
    runs-on: xcode-27
    concurrency:
      group: >-
        ${{ github.event_name == 'pull_request'
        && format('gatefold-macos-pr-lane-shard-{0}', inputs.lane)
        || github.event_name == 'push' && format('gatefold-macos-main-lane-shard-{0}', inputs.lane)
        || format('ui-tests-{0}-{1}-{2}', github.run_id, github.run_attempt, inputs.shard) }}
      queue: max
"""
GOOD_LEGS = """jobs:
  unfold:
    strategy:
      matrix:
        include:
          - place: "a"
            lane: 1
          - place: "b"
            lane: 2
    runs-on: xcode-27
    concurrency:
      group: >-
        ${{ github.event_name == 'pull_request'
        && format('gatefold-macos-pr-lane-unfold-{0}', matrix.lane)
        || format('real-unfold-{0}-{1}-{2}', github.run_id, github.run_attempt, strategy.job-index) }}
      queue: max
"""
GOOD_PLACE = """on:
  workflow_call:
    inputs:
      lane:
        description: x
        type: number
        required: true
      main_lane:
        description: x
        type: number
        required: true
jobs:
  place:
    runs-on: xcode-27
    concurrency:
      group: >-
        ${{ github.event_name == 'pull_request'
        && format('gatefold-macos-pr-lane-unfold-{0}', inputs.lane)
        || github.event_name == 'push' && format('gatefold-macos-main-lane-unfold-{0}', inputs.main_lane)
        || format('real-unfold-{0}-{1}-{2}{3}', github.run_id, github.run_attempt, inputs.place, inputs.try) }}
      queue: max
    timeout-minutes: ${{ inputs.timeout }}
    env:
      LIMIT: ${{ inputs.timeout }} # the timeout
"""
GOOD_PLACES = "jobs:\n  unfold:\n    strategy:\n      matrix:\n        include:\n" + "".join(
    f'          - place: "p{i}"\n            lane: 1\n            main_lane: {1 + i % 3}\n' for i in range(1, 6)) + (
    "    uses: ./.github/workflows/real-unfold-place.yml\n    with:\n      lane: ${{ matrix.lane }}\n"
    "      main_lane: ${{ matrix.main_lane }}\n")
NEW_PICKED_FIXTURE = "${{ github.event_name == 'pull_request' && needs.changes.outputs.attempt && needs.changes.outputs.attempt != github.run_attempt && 19 || fromJSON(needs.changes.outputs.lanes || '{}')[matrix.shard] || matrix.lane }}"
OLD_PICKED_FIXTURE = "${{ fromJSON(needs.changes.outputs.lanes || '{}')[matrix.shard] || matrix.lane }}"
GOOD_CALLER = """
  changes:
    name: What this change touches
    runs-on: ubuntu-latest
    outputs:
      lanes: ${{ steps.lanes.outputs.lanes }}
      attempt: ${{ github.run_attempt }}
    permissions:
      checks: read
    steps:
      - id: lanes
        if: (github.event_name == 'pull_request' || github.event_name == 'push')
        env:
          EVENT: ${{ github.event_name }}
        run: python3 -I scripts/ci-lane-pick.py pick
  duo:
    needs: changes
    strategy:
      matrix:
        include:
          - shard: duo-a
            lane: 3
    uses: ./.github/workflows/ui-tests.yml
    with:
      shard: ${{ matrix.shard }}
      lane: ${{ github.event_name == 'pull_request' && needs.changes.outputs.attempt && needs.changes.outputs.attempt != github.run_attempt && 19 || fromJSON(needs.changes.outputs.lanes || '{}')[matrix.shard] || matrix.lane }}
"""
# A shard's retry in the same run (app.yml's retry-<group>): its matrix is the retry plan's.
RETRY_CALLER = """
  retry-duo:
    needs: [changes, retry-plan-duo]
    strategy:
      matrix: ${{ fromJSON(needs.retry-plan-duo.outputs.matrix) }}
    uses: ./.github/workflows/ui-tests.yml
    with:
      shard: ${{ matrix.shard }}
      lane: """ + RETRY_PICKED + "\n"


def spread():
    """A shard caller with one 30-minute shard in each of the 18 lanes."""
    return GOOD_CALLER.replace("          - shard: duo-a\n            lane: 3\n", "".join(
        f"          - shard: duo-{i}\n            lane: {i}\n" for i in range(1, SHARD_LANES + 1)))


# Every selftest shard's limit: 30 min each.
LIMITS = {"duo-a": 30, **{f"duo-{i}": 30 for i in range(1, SHARD_LANES + 1)}}


def selftest():
    global PR_POOL, MAIN_SHARD_POOL
    app = top("app-")
    good = {"app.yml": app + GOOD_JOB + GOOD_CALLER, "ui-tests.yml": GOOD_UI}
    places = lambda legs: good["app.yml"] + legs.replace("jobs:\n", "", 1)  # Real unfold's places, in App's run
    unit_push = "        || github.event_name == 'push' && 'gatefold-macos-main-lane-unit'\n"
    cases = {
        "good": (good, None),
        "no lane": ({**good, "app.yml": app + GOOD_JOB.replace("    concurrency:", "    x:") + GOOD_CALLER}, "no lane"),
        "cancels": ({**good, "app.yml": app + GOOD_JOB.replace("queue: max", "queue: max\n      cancel-in-progress: true") + GOOD_CALLER},
                    "cancel-in-progress"),
        "no queue": ({**good, "app.yml": app + GOOD_JOB.replace("queue: max", "queue: single") + GOOD_CALLER}, "queue: max"),
        "laned off PRs": ({**good, "app.yml": app + GOOD_JOB.replace("github.run_id", "github.sha") + GOOD_CALLER},
                          "group of their own"),
        "shared name": ({**good, "app.yml": app + GOOD_JOB + GOOD_JOB.replace("jobs:\n  unit:", "  release:") + GOOD_CALLER},
                        "also"),
        "caller drops lane": ({**good, "app.yml": app + GOOD_JOB + GOOD_CALLER.replace(f"      lane: {PICKED}\n", "")},
                              "must pass"),
        # 2026-11-28: lanes fixed in the matrix queued about 35 shards in lane 2 while 34 lanes sat empty.
        "caller ignores the pick": ({**good, "app.yml": app + GOOD_JOB + GOOD_CALLER.replace(f"      lane: {PICKED}\n", "      lane: ${{ matrix.lane }}\n")},
                                    "must pass"),
        # Pull request #632's run 46579994536: duo-place-finetune's retry (job 142473294616) waited from 07:27 in its
        # first try's lane 3, behind every shard other pull requests had queued there since 06:55.
        "a pull request's retry waits in the retries' lane": ({**good, "app.yml": app + GOOD_JOB + GOOD_CALLER + RETRY_CALLER}, None),
        "a retry waits in its first try's lane": ({**good, "app.yml": app + GOOD_JOB + GOOD_CALLER + RETRY_CALLER.replace(RETRY_PICKED, PICKED)},
                                                  "retry-duo must pass"),
        "a first try waits in the retries' lane": ({**good, "app.yml": app + GOOD_JOB + GOOD_CALLER.replace(PICKED, RETRY_PICKED)},
                                                   "duo must pass"),
        "a matrix lane is the retries'": ({**good, "app.yml": app + GOOD_JOB + GOOD_CALLER.replace("lane: 3\n", f"lane: {RETRY_LANE}\n")},
                                          "needs `lane:`"),
        # #932's run 46916889141: "Re-run failed jobs" reused attempt 1's `changes`, so ipad-reviewer-controls waited
        # in its first try's lane 15 from 20:52 behind the 56 shards #795's run had queued there at 18:35.
        "a shard rerun by hand waits in its first try's lane": (
            {**good, "app.yml": app + GOOD_JOB + GOOD_CALLER.replace(NEW_PICKED_FIXTURE, OLD_PICKED_FIXTURE)}, "duo must pass"),
        "changes doesn't say which attempt picked": (
            {**good, "app.yml": app + GOOD_JOB + GOOD_CALLER.replace("      attempt: ${{ github.run_attempt }}\n", "")},
            "attempt: ${{ github.run_attempt }}"),
        "caller doesn't need changes": ({**good, "app.yml": app + GOOD_JOB + GOOD_CALLER.replace("    needs: changes\n", "")},
                                        "must need `changes`"),
        "nothing picks": ({**good, "app.yml": app + GOOD_JOB + GOOD_CALLER.replace("python3 -I scripts/ci-lane-pick.py pick", "true")},
                          "changes must pick"),
        "pick in another step": ({**good, "app.yml": app + GOOD_JOB + GOOD_CALLER.replace("      - id: lanes\n", "      - id: other\n")},
                                 "changes must pick"),
        "pick never on pull requests": ({**good, "app.yml": app + GOOD_JOB + GOOD_CALLER.replace("if: (github.event_name == 'pull_request' || github.event_name == 'push')", "if: false")},
                                        "must run on pull requests"),
        # Main's shards fall back to the matrix lanes, 15 of main's 16, when nothing lays them out.
        "pick never on main pushes": ({**good, "app.yml": app + GOOD_JOB + GOOD_CALLER.replace(" || github.event_name == 'push')", ")")},
                                      "and main pushes"),
        "main push picks from the pull requests' pool": ({**good, "app.yml": app + GOOD_JOB + GOOD_CALLER.replace("        env:\n          EVENT: ${{ github.event_name }}\n", "")},
                                                         "EVENT"),
        "picks unreadable": ({**good, "app.yml": app + GOOD_JOB + GOOD_CALLER.replace("      checks: read\n", "      contents: read\n")},
                             "checks: read"),
        "changes renamed": ({**good, "app.yml": app + GOOD_JOB + GOOD_CALLER.replace("name: What this change touches", "name: Changes")},
                            "keep its name"),
        "shard has no lane": ({**good, "app.yml": app + GOOD_JOB + GOOD_CALLER.replace("            lane: 3\n", "")}, "needs `lane:`"),
        "balanced lanes": ({**good, "app.yml": app + GOOD_JOB + spread()}, None),
        "a lane carries double": ({**good, "app.yml": app + GOOD_JOB + spread().replace("lane: 2\n", "lane: 1\n")}, "shard lane 1's limits"),
        # The weights are the limits scripts/ci-shards.py derives from the store, not a number in app.yml.
        "a long shard weighs its lane": ({**good, "app.yml": app + GOOD_JOB + spread()}, "shard lane 1's limits", {**LIMITS, "duo-1": 90}),
        "shard has no limit": ({**good, "app.yml": app + GOOD_JOB + GOOD_CALLER}, "has no limit", {}),
        "lane out of range": ({**good, "app.yml": app + GOOD_JOB + GOOD_CALLER.replace("lane: 3", "lane: 19")}, "needs `lane:`"),
        "optional input": ({**good, "ui-tests.yml": GOOD_UI.replace("required: true", "required: false")}, "must be required"),
        "unbounded lane": ({**good, "app.yml": app + GOOD_JOB.replace("(endsWith(format('{0}', github.event.pull_request.number), '1') || endsWith(format('{0}', github.event.pull_request.number), '4')) && '1' || '0'", "github.event.pull_request.number") + GOOD_CALLER}, "last-digit chain"),
        "swapped": ({**good, "app.yml": app + GOOD_JOB.replace("github.event_name == 'pull_request'", "github.event_name != 'pull_request'") + GOOD_CALLER}, "the group must read"),
        "comment only": ({**good, "app.yml": app + GOOD_JOB.replace("      queue: max", "      # queue: max") + GOOD_CALLER}, "queue: max"),
        "unlaned unfold": ({**good, "app.yml": good["app.yml"] + "  unfold:\n    if: always()\n    runs-on: xcode-27\n"}, "no lane"),
        "matrix lanes": ({**good, "other.yml": GOOD_LEGS}, None),
        "matrix lanes without a lane": ({**good, "other.yml": GOOD_LEGS.replace("            lane: 2\n", "")}, "literal `lane:`"),
        "unfold limit drifts": ({**good, "app.yml": good["app.yml"] + "  unfold:\n    timeout-minutes: 70\n    env:\n      LIMIT: \"60\"\n"}, "must equal"),
        "testflight on PRs": ({**good, "testflight.yml": "on:\n  pull_request:\njobs:\n  publish:\n    runs-on: xcode-27\n"}, "testflight.yml runs on pull requests"),
        "matrix os": ({**good, "app.yml": app + GOOD_JOB + "  m:\n    runs-on: ${{ matrix.os }}\n    strategy:\n      matrix:\n        os: [macos-26]\n" + GOOD_CALLER}, "no lane"),
        "leg group": ({**good, "app.yml": app + GOOD_JOB.replace("    runs-on: xcode-27\n", "    runs-on: xcode-27\n    strategy:\n      matrix: {}\n") + GOOD_CALLER}, "group of their own"),
        "hash in group": ({**good, "app.yml": app + GOOD_JOB.replace("        || format('app-unit", "        #${{ github.event.pull_request.number }}\n        || format('app-unit") + GOOD_CALLER}, "the group must read"),
        "blank in group": ({**good, "app.yml": app + GOOD_JOB.replace("        || format('app-unit", "\n        || format('app-unit") + GOOD_CALLER}, "the group must read"),
        "off-PR joins a lane": ({**good, "app.yml": app + GOOD_JOB.replace("format('app-unit-{0}-{1}'", "format('gatefold-macos-pr-lane-unit-0'") + GOOD_CALLER}, "group of their own"),
        "condition in a step": ({**good, "cloud-canary.yml": "jobs:\n  canary:\n    if: always()\n    runs-on: xcode-27\n    steps:\n      - if: github.event_name != 'pull_request'\n"}, "exempt only while"),
        "testflight inline on": ({**good, "testflight.yml": "on: [workflow_run, pull_request]\njobs:\n  publish:\n    runs-on: xcode-27\n"}, "testflight.yml runs on pull requests"),
        "exempt build": ({**good, "app.yml": app + GOOD_JOB + "  build:\n    runs-on: xcode-27\n" + GOOD_CALLER}, None),
        "fixed sets by parity": ({**good, "ui-tests.yml": GOOD_UI.replace("format('gatefold-macos-pr-lane-shard-{0}', inputs.lane)", "format('gatefold-macos-pr-lane-shard-{0}-{1}', inputs.lane, (endsWith(format('{0}', github.event.pull_request.number), '1')) && '1' || '0')")}, "one pool"),
        "place workflow": ({**good, "app.yml": places(GOOD_PLACES), "real-unfold-place.yml": GOOD_PLACE}, None),
        # 2026-11-27: one run per main commit queued 13 App runs of about 430 Mac minutes each, and TestFlight, which
        # publishes the newest green commit, waited from build 67 on 2026-11-23.
        "a rerun waits in main's group": ({**good, "app.yml": good["app.yml"].replace("format('main-rerun-{0}', github.run_id)", "'main'")}, "a rerun of a main push must wait in a group of its own run"),
        "main gets a run per commit": ({**good, "app.yml": good["app.yml"].replace("&& 'main' ||", "&& format('main-{0}', github.sha) ||")}, "share one group, 'main'"),
        "main cancels in progress": ({**good, "app.yml": good["app.yml"].replace("cancel-in-progress: ${{ github.event_name == 'pull_request' && github.run_attempt == '1' }}", "cancel-in-progress: true")}, "never cancels main's run in progress"),
        # 2026-12-02 23:32:55Z: a rerun of #928's run 46903976244, which 6c13adb8 had replaced, joined the pull
        # request's group and cancelled its current run 46995324466.
        "a rerun cancels the pull request's run in progress": ({**good, "app.yml": good["app.yml"].replace(" && github.run_attempt == '1' }}", " }}")}, "a rerun never cancels"),
        "a pull request's newer push doesn't cancel": ({**good, "app.yml": good["app.yml"].replace("cancel-in-progress: ${{ github.event_name == 'pull_request' && github.run_attempt == '1' }}", "cancel-in-progress: false")}, "a newer push to a pull request cancels"),
        "main skips the lanes": ({**good, "app.yml": good["app.yml"].replace(unit_push, "")}, "must wait in a main lane too"),
        "main shard skips the lanes": ({**good, "ui-tests.yml": GOOD_UI.replace("        || github.event_name == 'push' && format('gatefold-macos-main-lane-shard-{0}', inputs.lane)\n", "")}, "must wait in a main lane too"),
        "main in a pull request's lane": ({**good, "app.yml": good["app.yml"].replace("'gatefold-macos-main-lane-unit'\n", "'gatefold-macos-pr-lane-unit-0'\n")}, "own main lane"),
        "main in another job's lane": ({**good, "app.yml": good["app.yml"].replace("'gatefold-macos-main-lane-unit'\n", "'gatefold-macos-main-lane-release'\n")}, "own main lane"),
        # Until this split a main push's shards each had a lane of their own, 56 of them, uncapped, so main and pull
        # requests together asked for over 100 of the 50 slots.
        "a main lane per shard": ({**good, "ui-tests.yml": GOOD_UI.replace("format('gatefold-macos-main-lane-shard-{0}', inputs.lane)", "format('gatefold-macos-main-lane-shard-{0}', inputs.shard)")}, f"main's own {MAIN_SHARD_POOL} shard lanes"),
        "a main lane per place": ({**good, "app.yml": places(GOOD_PLACES), "real-unfold-place.yml": GOOD_PLACE.replace("inputs.main_lane)", "inputs.lane)")}, "main's own 3 unfold lanes"),
        "place drops main_lane": ({**good, "app.yml": places(GOOD_PLACES.replace("      main_lane: ${{ matrix.main_lane }}\n", "")), "real-unfold-place.yml": GOOD_PLACE}, "must pass `main_lane"),
        "places leave a main lane empty": ({**good, "app.yml": places(GOOD_PLACES.replace("main_lane: 3", "main_lane: 2")), "real-unfold-place.yml": GOOD_PLACE}, "every one of them used"),
        "unit retry shares unit's lanes": ({**good, "app.yml": app + GOOD_JOB + GOOD_JOB.replace("jobs:\n  unit:", "  unit-retry:") + GOOD_CALLER}, None),
        "misc shared": ({**good, **{f: "jobs:\n  " + j + ":\n    runs-on: xcode-27\n    concurrency:\n      group: >-\n        ${{ github.event_name == 'pull_request'\n        && 'gatefold-macos-pr-lane-misc-0'\n        || format('x-{0}-{1}', github.run_id, github.run_attempt) }}\n      queue: max\n" for f, j in (("duo-tour.yml", "duo-tour"), ("cloud-package.yml", "test"))}}, None),
        "main lane per run is no lane": ({**good, "app.yml": good["app.yml"].replace("'gatefold-macos-main-lane-unit'\n", "format('gatefold-macos-main-lane-unit-{0}', github.sha)\n")}, "own main lane"),
        "other workflows need no main lane": ({**good, "duo-tour.yml": "jobs:\n  tour:\n    runs-on: xcode-27\n    concurrency:\n      group: >-\n        ${{ github.event_name == 'pull_request'\n        && 'gatefold-macos-pr-lane-duo-tour-0'\n        || format('duo-tour-{0}-{1}', github.run_id, github.run_attempt) }}\n      queue: max\n"}, None),
        "place drops lane": ({**good, "app.yml": places(GOOD_PLACES.replace("      lane: ${{ matrix.lane }}\n", "")), "real-unfold-place.yml": GOOD_PLACE}, "must pass"),
        "place lane out of range": ({**good, "app.yml": places(GOOD_PLACES.replace("            lane: 1\n", "            lane: 2\n", 1)), "real-unfold-place.yml": GOOD_PLACE}, "every one of them used"),
        "place retries share a group": ({**good, "app.yml": places(GOOD_PLACES), "real-unfold-place.yml": GOOD_PLACE.replace("{2}{3}', github.run_id, github.run_attempt, inputs.place, inputs.try", "{2}', github.run_id, github.run_attempt, inputs.place")}, "group of their own"),
        "place limit drifts": ({**good, "app.yml": places(GOOD_PLACES), "real-unfold-place.yml": GOOD_PLACE.replace("LIMIT: ${{ inputs.timeout }}", "LIMIT: 60")}, "must equal"),
        "linux": ({**good, "app.yml": app + GOOD_JOB + "  core:\n    runs-on: ubuntu-latest\n" + GOOD_CALLER}, None),
        # A CI-only pull request queued a minute before a product one: the product's unit tests must start at once.
        "CI-only in the product lanes": ({**good, "app.yml": app + GOOD_JOB.replace(CI_LINK, "") + GOOD_CALLER}, "hold product"),
        "CI-only in a product lane by number": ({**good, "app.yml": app + GOOD_JOB.replace(CI_LINK, CI_LINK.replace("'2'", "'1'")) + GOOD_CALLER},
                                                "hold product"),
        "CI-only lane must not be a product lane": ({**good, "app.yml": app + GOOD_JOB.replace(CI_LINK, CI_LINK.replace("'2'", "'0'")) + GOOD_CALLER},
                                                    "hold product"),
    }
    failed = 0
    for name, (files, want, *limits) in cases.items():
        errs = check(files, limits[0] if limits else LIMITS)
        ok = (not errs) if want is None else any(want in e for e in errs)
        print(("ok   " if ok else "FAIL ") + name + ("" if ok else f": {errs}"))
        failed += not ok
    def many(n, main):
        return "".join(
            f"  r{i}:\n    runs-on: xcode-27\n    concurrency:\n      group: >-\n"
            f"        ${{{{ github.event_name == 'pull_request'\n        && 'gatefold-macos-pr-lane-r{i}-0'\n"
            + (f"        || github.event_name == 'push' && 'gatefold-macos-main-lane-r{i}'\n" if main else "")
            + f"        || format('r-{{0}}-{{1}}', github.run_id, github.run_attempt) }}}}\n      queue: max\n"
            for i in range(n))
    totals = {}
    errs = check(good, LIMITS, totals)
    ok = not errs and totals == {"main": 1 + MAIN_SHARD_POOL, "pr": 3 + SHARD_POOL}
    print(("ok   " if ok else "FAIL ") + f"each pool counts its lanes once: {totals}")
    failed += not ok
    # The fixture's shard pool, unit's 3 (two by number, one for CI-only pull requests) and r0.. fill the pull requests'
    # pool; one more is over it.
    over = check({**good, "other.yml": "jobs:\n" + many(PR_POOL - SHARD_POOL - 2, False)}, LIMITS)
    under = check({**good, "other.yml": "jobs:\n" + many(PR_POOL - SHARD_POOL - 3, False)}, LIMITS)
    ok = not under and any("over their pool" in e for e in over)
    print(("ok   " if ok else "FAIL ") + f"the pull requests' pool holds {PR_POOL}, not one more: {over}")
    failed += not ok
    under = check({**good, "app.yml": app + GOOD_JOB + many(MAIN_POOL - MAIN_SHARD_POOL - 1, True) + GOOD_CALLER}, LIMITS)
    over = check({**good, "app.yml": app + GOOD_JOB + many(MAIN_POOL - MAIN_SHARD_POOL, True) + GOOD_CALLER}, LIMITS)
    ok = not [e for e in under if "main's lanes" in e] and any("over its pool" in e for e in over)
    print(("ok   " if ok else "FAIL ") + f"main's pool holds {MAIN_POOL}, not one more: {over}")
    failed += not ok
    # Main's shards fall back to the matrix lanes when nothing lays them out, so main's shard pool must hold them all.
    saved, MAIN_SHARD_POOL = MAIN_SHARD_POOL, SHARD_LANES - 1
    try:
        errs = check(good, LIMITS)
    finally:
        MAIN_SHARD_POOL = saved
    ok = any("don't hold the matrix lanes" in e for e in errs)
    print(("ok   " if ok else "FAIL ") + f"main's shard pool holds every matrix lane: {errs}")
    failed += not ok
    # The split itself: main, pull requests and the spare must fit the 50 slots, or main waits behind pull requests.
    saved, PR_POOL = PR_POOL, SLOTS - MAIN_POOL - HEADROOM + 1
    try:
        errs = check(good, LIMITS)
    finally:
        PR_POOL = saved
    ok = any("over the 50 slots" in e for e in errs)
    print(("ok   " if ok else "FAIL ") + f"main, pull requests and the spare must fit the slots: {errs}")
    failed += not ok
    print(f"{failed} failed")
    return 1 if failed else 0


def main(argv):
    if argv[1:] == ["--selftest"]:
        return selftest()
    if argv[1:] == ["check"]:
        totals = {}
        errors = check(read(), {s: v[0] for s, v in _shards().timeouts().items()}, totals)
        picker = open(PICKER, encoding="utf-8").read()
        for key, want in (("POOL", PICK_LANES), ("RETRY_LANE", RETRY_LANE), ("MAIN_POOL", MAIN_SHARD_POOL)):
            pool = re.search(rf"^{key} = (\d+)$", picker, re.M)
            if not pool or int(pool.group(1)) != want:
                errors.append(f"scripts/ci-lane-pick.py's {key} must be {want}, as here: the picked shard lanes, "
                              "the retries' lane after them, and main's shard lanes")
        if '\nCHANGES = "What this change touches"\n' not in picker:
            errors.append("scripts/ci-lane-pick.py's CHANGES must be app.yml's changes job name, 'What this change touches'")
        for e in errors:
            print(f"::error::{e}")
        if not errors:
            print(f"Every pull-request macOS job waits in a lane, App's in main's own on main pushes, main's "
                  f"pushes share one group that never cancels its run in progress, and the lanes fit: main {totals['main']} "
                  f"of {MAIN_POOL}, pull requests {totals['pr']} of {PR_POOL}, {HEADROOM} to spare, {SLOTS} slots")
        return 1 if errors else 0
    print(__doc__)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
