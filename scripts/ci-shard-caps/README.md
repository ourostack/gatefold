# How long each UI shard's tests really take

One file per shard, named for it. Each lowers the shard's limit to what its tests have taken on main, with room to
spare, when that is less than the formula in `scripts/ci-shards/README.md`. The formula gives the test step twice
the sum of its tests' slowest passes, plus 5. That is generous for a shard of many tests, since they are rarely all
slow in the same run: it gave ipad-taps-rest 254 min, and its slowest green test step in 55 runs took 107. A hang
should fail once no green run could still be going, not two hours later.

A file reads:

```
# where it was measured
max 106.9 runs 55
FineTuneTapUITests/testFineTuneShowsEveryWordWhole	150
```

- `max`: the slowest green run, in minutes, of the step "This shard's tests" (not the whole job) in main's App runs
  (push, merge group and schedule). Retries count.
- `runs`: how many green steps that is. Under 10, the cap is ignored and the formula stands.
- One line per test that slowest step ran, with the test's slowest pass in `scripts/ci-shards/` when the file was
  written, in seconds.

The shard's tests' budget is then the lower of the formula's and `1.5 x max`, plus:

- for each test the shard runs now that the line list doesn't have, twice its slowest pass (a new test brings its
  allowance with it, as in the formula);
- for each listed test whose slowest pass in `scripts/ci-shards/` has grown since, twice the growth.

Setup keeps its whole 30 min and the logs their 12, so a slow boot never eats the tests' time. `python3 -I
scripts/ci-shards.py timeouts` prints each limit and how it was reached. `check` fails on a file it can't read, or one
for a shard app.yml no longer has.

Measured on 2026-12-07 from main's runs 2026-12-02 21:28Z to 12-07 01:26Z (52 to 59 green steps per shard). The 1.5
is half again on the slowest of those runs. Each shard's slowest green step ran 1.1 to 1.9 times its median.

To measure again: for each green shard job in that window, take the duration of its step "This shard's tests" and
the list of tests the job's commit planned for that shard and tier (`main`). Write the slowest duration, rounded up to
a tenth, the number of green steps, and the slowest run's list, each test with its current slowest pass. A shard
that is renamed or split needs its file renamed or rewritten in the same change.
