# What CI knows about each UI test

One file per UI test, `<Class>/<test>`, so two pull requests that each add a test add two files and never conflict.
`scripts/ci-shards.py check` (in `CI scripts, offline`, which the required `GatefoldCore tests` stands for) reads them all.

A test's file has:

- `tier|device|shard` for each tier (`main`, or `pr` for a pull request's lists) and device a shard runs it in, and
  which shard (gatefold#39). Older lines read `tier|device`: the shard lists in `.github/workflows/app.yml` say where
  that test runs. `check --expect` fails unless these lines match where the tests run.
- `device<TAB>seconds` for its slowest pass in CI on that device, then any notes (gatefold#260). A new test needs one
  for each device it runs on: its slowest pass so far, or an estimate until CI has run it.

To add a test to a shard, add its file here and nothing else. For a test that runs on main in `duo-turnback`:

```
main|iPhone Duo|duo-turnback
iPhone Duo	120	# an estimate until CI has run it
```

A `pr|device|shard` line puts it on that shard's pull-request list too; a shard that had `pr_tests: none` then needs
a `pr_when`. A shard with no `pr_tests` runs its main list on a pull request, so there give it both lines. Each shard
runs app.yml's lists merged with these (`python3 -I scripts/ci-shards.py lists` prints them, and App's `changes` job
passes them to each shard). app.yml's lists are deprecated; a pull request made before this change that adds a test to
one still merges and still counts. `check` fails when this file and app.yml's lists put one test in two shards on the
same device and tier. To move a test that app.yml's lists still name, change the list there:
`python3 -I scripts/ci-shards.py write` follows app.yml and rewrites the shard here. A later `write --fold` moves
app.yml's lists into these files and deletes them.

A shard's limit is 30 min of setup, twice what its tests' slowest passes add up to, 5 for the test run's start and
stop, and 12 for the logs. `python3 -I scripts/ci-shards.py timeouts` derives it from these files, and App's `changes`
job passes it to each shard: changing a test's slowest pass here changes its shard's limit (and, until the fold
below, the `timeout:` line app.yml keeps for it must be changed to match). "Slowest" is the 95th percentile of the test's passing or skipped times in the App runs of pull requests and
main from 42938568336 to 43280151381 (2026-11-08 to 11-12, 176 runs, runner load up to 800), so one freak run doesn't
set it; the slowest single pass is noted after it. A shard measured on main gets a lower limit when its measured test
step says so: `scripts/ci-shard-caps/README.md`.

`python3 -I scripts/ci-shards.py write --fold` retired the old one-file lists (scripts/ci-shards.expect and
scripts/ci-shards.times) and each shard's `timeout:` line in app.yml on 2026-11-29, when no open pull request added a
test that way. A pull request made before this store that still adds lines there brings the overlay back; check reads
it in and fails on any line that disagrees with the files here, and `write --fold` retires it again.
