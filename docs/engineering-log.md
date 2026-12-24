# Engineering Log

Every problem we hit and how we solved it. Newest first.

Format: symptom, cause, fix, lesson.

---

### 2026-12-24: The correction model fell behind the EPA correction in December

- **Problem:** the live accuracy page showed the correction at 4.83 µg/m³ over 14 days,
  against 4.63 for the EPA correction. A month earlier it had been 2.77 against 4.60.
- **Cause:** seasonal drift. December raw readings ran 11 µg/m³ high, far more than anything
  in the August to November training data, and v1 read moderate hours 7 µg/m³ low. Neither
  retrain trigger fired, because both compare against raw readings, and v1 still beat raw at
  every station.
- **Fix:** retrained on data through 9 December and promoted v2, which scored 3.18 against
  v1's 4.82 on the 14 days after. The runbook's retrain steps also pointed at the dev
  database, which stopped getting new data when production moved to its own stack; they now
  run in production's worker.
- **Lesson:** an alert that compares a model only with the raw sensors misses it falling
  behind the other correction people could use. Check the accuracy page against both
  baselines, not only the alerts.

### 2026-12-22: The daily weather load failed on 9 days out of 31

- **Problem:** Telegram reported `DataStale` for `day_ahead_weather`, the weather forecasts the
  air quality forecast uses. `ingestion_runs` showed 9 of the last 31 daily loads had failed
  with `ConnectError`, some days in a row (2 to 4 December).
- **Cause:** the load runs once a day and had no retries. Many runs started hours after their
  04:45 UTC slot, because the laptop had been asleep or off and Celery beat starts missed jobs as
  soon as it wakes, often before Wi-Fi is back. One network error then lost the whole day. The
  26 November retries covered live ingestion and the forecast, but not this job.
- **Fix:** the load retries network errors every 10 minutes for 50 minutes, like live
  ingestion. A test covers a load that succeeds on its third try.
- **Lesson:** a job that runs once a day needs retries more than one that runs every 3 hours,
  not less: there is no next run soon to cover for it. When adding a fix like a retry, check
  every job with the same weakness.

### 2026-12-02: The v1.0.0 deploy failed after the Mac restarted

- **Problem:** the deploy job failed at its first step: GitHub's runner joined the tailnet, but
  pinging the Mac got no reply. The public site was down too.
- **Cause:** the Mac had been restarted an hour earlier, and neither Docker Desktop nor
  Tailscale started again. The containers restart by themselves, but only once Docker runs.
- **Fix:** started both, turned on start-at-login for each, and re-ran only the failed job
  (`gh run rerun --failed`). The runbook now has an "After the Mac restarts" checklist.
- **Lesson:** a laptop as a server is only as reliable as what starts at login. Check what comes
  back after a reboot before you need it.

### 2026-11-30: A deploy hung for 20 minutes on an image pull

- **Problem:** deploying `main` ran for 20 minutes and GitHub cancelled it. The deploy log on the
  Mac ended right after `airsight-web ... Pulled`; the backend image never finished.
- **Cause:** the pull retry from 26 November only acts when `docker compose pull` fails. This time
  GHCR stopped answering without an error, so the pull waited until GitHub's 20-minute job limit
  cut the SSH session. Production was untouched, because nothing had been restarted yet, but the
  rollback never ran either: a cut-off deploy can't clean up after itself.
- **Fix:** each pull try gets 3 minutes (a `within` helper in `deploy.sh`, since macOS has no
  `timeout`), then counts as failed and is retried. The job limit is now 30 minutes, enough for
  three pulls, the health wait and a rollback. Tested under bash 3.2: a hung command stops on
  time, a quick one is untouched, a failing one keeps its exit status.
- **Lesson:** a retry only covers failures that end. Anything that waits on the network needs a
  time limit too, and the outer limit must leave room for the inner ones.

### 2026-11-29: The map was empty although new readings had arrived

- **Problem:** at 13:45 MYT the live map said "No sensors are reporting right now", while
  `ingestion_runs` showed live ingestion had succeeded at 13:08 and 13:17.
- **Cause:** the three 3-hourly jobs ran on fixed slots, 15 minutes apart. Live ingestion hit
  a network error at 11:29, and its retries only got through after the correction's slot had
  passed, so the correction ran at 12:47 on the old readings. The map shows corrected values, so
  it stayed empty until the next correction slot at 14:30. The retries added on 26 November made
  this likelier: a late success is now normal, and fixed slots assumed live always finished on
  time.
- **Fix:** live ingestion starts the correction and the forecast itself when it succeeds, and
  they no longer have slots of their own. A test covers the exact case: a run that succeeds on a
  retry still starts both.
- **Lesson:** when one job needs another's output, start it from that job's success, not from
  a clock that assumes how long the first one takes.

### 2026-11-27: A failed database backup was saved as an empty backup

- **Problem:** while adding MLflow backups, a test with no database reachable logged
  `backup written: airsight-....dump (0)`: a zero-byte file, saved as the newest backup.
- **Cause:** the loop calls `backup || log error ...`. Bash ignores `set -e` inside any command
  on the left of `||`, including the functions it calls, so after `pg_dump` and
  `pg_restore --list` failed the function carried on, copied the empty file and logged success.
  The empty file reset the 24-hour timer and kept the service healthy, and after 14 such days
  the pruning would have deleted every real backup.
- **Fix:** every step in the backup functions ends in `|| return 1`, and a comment says why.
  Tested both ways: with no database the run logs `backup failed` and writes nothing; with one
  it writes a dump that restores.
- **Lesson:** `set -e` is not error handling. Any function called from an `if`, `&&` or `||`
  needs its own explicit checks, and a backup is only proven by testing the failure path too.

### 2026-11-27: Setting up the Telegram bot failed three times

- **Problem:** the step that saves the bot token and chat id printed `KeyError: 'result'` twice,
  then `IndexError`, and wrote an empty chat id to `.env.prod`.
- **Cause:** three separate slips. Pasted as one block, `read -rs` took the next pasted line as
  the token. Then only the part after the colon was pasted, and the token includes the bot id
  before it, so Telegram answered `Not Found`. Last, the bot had no message yet, so `getUpdates`
  returned an empty list.
- **Fix:** the guide now runs the `read` line on its own, checks the token with `getMe` before
  anything else (it prints the bot's username), and says to press Start in the bot's chat first.
- **Lesson:** a setup step that takes a secret should check it straight away and say what was
  wrong, instead of failing two commands later with a stack trace.

### 2026-11-26: One network drop left every reading 6 hours old, and no alert came

- **Symptom:** a README screenshot of the live map said "No sensors are reporting right now."
  The 03:15 UTC live run had failed with `AirNowError('AirNow request failed: ConnectError')`
  and the forecast with `Name or service not known`. The 06:15 run worked again by itself.
- **Cause:** the Mac lost its internet connection for a while, so DNS failed inside Docker.
  The HTTP client's own retries wait seconds, not minutes, and a failed live run waited for its
  next slot 3 hours later. Two missed hours of data made every reading more than 6 hours old,
  which the site treats as stale. No one was told because Alertmanager still sent every alert
  to a receiver named `nobody`: the real receiver promised for Phase 10 was never added.
- **Fix:** live ingestion retries network errors every 10 minutes for 50 minutes, and the
  forecast every 15 minutes for an hour. A rejected request (a bad key) still fails at once,
  since retrying it would only spend points. Production alerts now go to Telegram.
- **Lesson:** a laptop server will drop off the network, so every scheduled network job needs
  a retry measured in minutes. And a TODO in a config file is not a plan: check it off in the
  phase that promised it.

### 2026-11-26: v0.8.0 release deploy timed out pulling an image

- **Symptom:** the tag push built both images, but "Deploy to production" failed. The deploy log
  on the Mac showed `failed to resolve reference "ghcr.io/imhammad/airsight-web:sha-7c59941..."`
  with `context deadline exceeded`, then `v0.8.0 is not healthy; going back to main`.
- **Cause:** the Mac's request to GHCR for the web image timed out. The image existed: the
  rollback pulled from the same registry a minute later without trouble. It was a network blip,
  and one failed pull was enough to fail the whole release.
- **Fix:** the rollback kept the site up on the previous version. Re-ran the deploy with
  `gh workflow run deploy.yml --ref v0.8.0`, which went green. `deploy.sh` now retries the
  image pull three times, 20 seconds apart, before it gives up.
- **Lesson:** anything that crosses the network during a deploy needs a retry. The rollback
  worked exactly as designed, which is why a failed deploy cost nothing.

### 2026-11-24: First SSH deploy setup on the Mac (#166)

- **Symptom:** three snags while setting up deploys over SSH. In zsh, a check loop printed
  `zsh: bad substitution`. `sudo sshd -T` exited with `sshd: no hostkeys available -- exiting`.
  After the first deploy, `prod ps` still looked for `.env.prod` in the development folder.
- **Cause:** in zsh, `$i:s...` is a modifier (`:s` substitutes), so `"$i:sha-..."` is not
  `$i` followed by text. macOS creates the SSH host keys on the first incoming connection, and
  nobody had connected yet. `source ~/.zshrc` doesn't remove an alias the open shell already
  has, so the old `prod` alias kept running instead of the new function.
- **Fix:** wrote `${i}:sha-...`. Ran `sudo ssh-keygen -A` to create the host keys. Opened a new
  terminal.
- **Lesson:** brace every variable that is followed by a colon in zsh. Check that host keys exist
  before relying on sshd. When replacing an alias with a function, start a fresh shell (or
  `unalias` first).

### 2026-11-21: Evidently can't be imported with pandas 3

- **Symptom:** after `uv add evidently` (0.7.23, the newest release), `import evidently` failed
  with `ImportError: cannot import name 'infer_dtype_from_object' from
  'pandas.core.dtypes.common'`.
- **Cause:** Evidently still imports a pandas internal that pandas 3 removed. Its package
  metadata allows any pandas from 1.3.5, so uv installed it without complaint.
- **Fix:** removed Evidently and computed its default drift test for numeric columns ourselves
  with scipy (`observability/drift.py`), about 40 lines with tests. This also kept about 50
  packages (Litestar, NLTK, OpenTelemetry and more) out of the worker image. ADR 0013 amended.
- **Lesson:** a dependency's version range says what it allows, not what it was tested with.
  Import it and run one call before building on it.

### 2026-11-20: Forecasts stopped after the laptop slept, and every run said "succeeded"

- **Symptom:** the Pipeline dashboard showed forecasts 11.8 hours old while every other source
  was under 2 hours, and Failed jobs was 0. `ingestion_runs` had `issue_forecast` runs marked
  `succeeded` with 0 rows, and the log said `Forecast 0 hours issued at 2026-11-20 14:00`.
- **Cause:** the Mac slept from 06:45 to 16:30 UTC. On waking, Celery beat started every overdue
  job at once, and the forecast ran before live ingestion had loaded the hour it forecasts from.
  With no readings at the issue hour, it stored nothing, and an empty run counted as a success.
- **Fix:** when the forecast stores no hours, the task retries 15 minutes later, up to 4 times,
  then fails with `NoReadingsYetError`. Retried attempts are recorded with that reason. Missed
  issue hours are not filled in afterwards: a forecast "issued" at 08:00 with weather fetched at
  16:30 would score better than a real one.
- **Lesson:** a job that can legitimately find nothing needs to say so. "Succeeded, 0 rows" is
  how the 12 November AirNow outage hid too. This time the DataStale alert caught it.

### 2026-11-17: Alert rule tests failed although the rules were right

- **Symptom:** `promtool test rules` said DataStale and CorrectionWorseThanRaw never fired, at
  times when the input series were clearly over the threshold.
- **Cause:** the test inputs had one sample every 10 minutes or every hour. Prometheus only looks
  back 5 minutes for the latest sample, so between samples the series didn't exist and the
  rule's `for` timer restarted each time.
- **Fix:** gave the series that rules read directly one sample a minute (`interval: 1m`, values
  like `0x420`), as Prometheus would have from a real scrape.
- **Lesson:** test inputs must be as dense as real data. A gap longer than 5 minutes is a missing
  series, not a flat line.

### 2026-11-17: Two columns of the jobs table stayed empty in Grafana

- **Symptom:** in the Pipeline dashboard's "Latest run of each job" table, the "Took" and "Rows
  written" columns were blank, while the other columns showed values.
- **Cause:** the table merges five Prometheus queries on their labels. A query that is only a
  metric name keeps the `__name__` label in table format; one with arithmetic
  (`time() - ...`) drops it. The rows didn't share the same labels, so the merge couldn't line
  them up.
- **Fix:** wrapped every query in `max by (task) (...)`, so each returns only the `task` label.
- **Lesson:** when joining queries in Grafana, make their label sets identical on purpose. Don't
  count on them happening to match.

### 2026-11-17: The quality check was recorded twice

- **Symptom:** after the exporter went live, `/metrics` showed two jobs for one task:
  `quality` (41 rows) and `check_quality` (8 rows), started a millisecond apart.
- **Cause:** the new Celery signal records every task's run, but `run_quality_check` already
  recorded its own run as "quality". Only live ingestion had been marked as self-recorded.
- **Fix:** added `airsight.check_quality` to `SELF_RECORDED` in `worker/runs.py`, kept the old
  "quality" name so its history stays in one series, and deleted the `check_quality` rows.
- **Lesson:** before adding a generic hook, list every place that already does the same job by
  hand (`grep -rn start_run`). A test of the hook alone can't see the duplicate.

### 2026-11-13: Official readings stopped, and a gap in them never filled

- **Symptom:** the live forecast score showed 0 hours. The newest official reading was
  2026-11-12 14:00 UTC, though every live run since had succeeded, with `reference_rows=0`.
- **Cause:** two things. AirNow's Bay Area feed stopped at 19:00 UTC (Los Angeles and New York
  stayed current, so it was regional and on their side). And no live run happened between
  15:15 and 23:24 (the laptop was off), while each run only asked AirNow for the last 6 hours,
  so 15:00 to 19:00, which AirNow did have, was never fetched. PurpleAir already caught up after a gap; AirNow didn't.
- **Fix:** `reference_window` starts the AirNow request right after the newest stored hour, at
  least 6 hours back (late and revised hours) and at most 3 days back.
- **Lesson:** every source needs the same catch-up rule. A "last N hours" window is only safe
  if the job never misses a run, and a laptop always does.

### 2026-11-13: Web checks failed after a backend-only API change

- **Symptom:** on the forecast endpoint PR, every check passed except CI/Web checks. Backend
  tests, including the openapi.json contract test, were green.
- **Cause:** the web app's TypeScript types (`web/src/api/schema.d.ts`) are generated from
  `docs/openapi.json`, and `npm run lint` runs `api:check`, which fails when they differ. We
  regenerated openapi.json but not the types.
- **Fix:** ran `npm run api:types` in `web/` and committed the regenerated `schema.d.ts`.
- **Lesson:** an API change has two generated files: `docs/openapi.json` (backend) and
  `web/src/api/schema.d.ts` (web). Regenerate both, and run `npm run lint` in `web/` before pushing.

### 2026-11-12: The first real forecast dataset build failed on two kinds of UTC

- **Symptom:** `python -m airsight.ml.forecast_dataset` stopped with `TypeError: Start and end
  cannot both be tz-aware with different timezones`, though both times were UTC.
- **Cause:** the start came from the database, which returns times in `Etc/UTC`; the end came
  from Python's `datetime.UTC`, named `UTC`. They are the same zone, but `pd.date_range` refuses
  two different timezone objects. Every test built both times with `datetime.UTC`, so none hit it.
- **Fix:** `forecast_rows` converts start and end to pandas' `UTC` before building the hours, and
  a test now passes an `Etc/UTC` start.
- **Lesson:** a test only proves what its inputs look like. When a value comes from the database
  in real runs, the test should use the same type the database returns.

### 2026-11-12: The architecture document was in the repo twice

- **Symptom:** docs/ARCHITECTURE.md had 415 lines: the whole document, a line reading
  `EOFcat > docs/ARCHITECTURE.md <<'EOF'`, then the whole document again.
- **Cause:** a heredoc's closing `EOF` was pasted together with the next copy of the command, so
  the shell kept reading and wrote both copies, joined by that line, into the file.
- **Fix:** kept the first copy (the two were identical) and added the new day_ahead_weather table.
- **Lesson:** after writing a file with a heredoc, check its last lines (`tail -3 file`) before
  committing. A rendered page hides a duplicate far down.

### 2026-11-12: A sensor we thought had disagreeing channels had a dead one

- **Symptom:** 310 Carolina St (PurpleAir 73109) never got a corrected reading, and #99 said its
  channels disagreed. Yet its 30-day disagree share was 0% and its health was `ok`.
- **Cause:** channel A had sent nothing for at least 21 days. Hours with a missing channel are
  flagged `MISSING_CHANNEL`, which the correction skips, but no health rule looked at that flag.
  We had read "every hour flagged" as disagreement without checking which flag.
- **Fix:** exclude a sensor when a channel is missing in more than 50% of hours, and, as #99
  asked, when its channels disagree in more than 30% (healthy sensors: at most 4.2%).
- **Lesson:** check which flag fires before naming the cause. A bit field hides the difference.

### 2026-11-10: Lighthouse SEO scored 82 on every page

- **Symptom:** the first `npm run lighthouse` failed: SEO 0.82 on all four pages.
- **Cause:** `index.html` had no meta description, and `/robots.txt` returned the app's HTML,
  because a single-page app answers every unknown path with `index.html`.
- **Fix:** a description and theme-color in `index.html`, and a real `web/public/robots.txt`.
- **Lesson:** files that crawlers ask for must exist for real; the app's fallback hides their absence.

### 2026-11-10: The accuracy page shifted as it loaded

- **Symptom:** Lighthouse measured a layout shift of 0.135 on `/accuracy` (good is 0.1 or less).
- **Cause:** the note under the scores rendered right under the short "Loading" line, then jumped
  down when the scores arrived.
- **Fix:** the note renders once the request has finished.
- **Lesson:** content below something that loads should wait for it, or have its space reserved.

### 2026-11-10: The e2e test couldn't tap a sensor on a phone

- **Symptom:** "tap a sensor on the map" passed on the laptop but timed out on the phone.
- **Cause:** the sensor it tapped, 7.5 km north of downtown Oakland, sat under the header on a
  phone's narrower map. Playwright only clicks what a person could click, so it waited.
- **Fix:** the stand-in API has a sensor near downtown ("West Oakland") for that test.
- **Lesson:** a browser test that taps must pick something visible at that screen size.

### 2026-11-09: MapLibre's worker failed to load under Vite

**Problem:** With MapLibre GL 6 the map stayed blank and the console said `Worker failed to load. Check that the worker URL is correct.`
**Cause:** MapLibre finds its web worker next to its own file (`new URL(name, import.meta.url)` with a computed name). Vite pre-bundles dependencies in development and renames chunks in production, so that file isn't where MapLibre looks, and Vite can't see the computed URL to copy it.
**Fix:** Import the worker with Vite's `?url` suffix (`maplibre-gl/dist/maplibre-gl-worker.mjs?url`) and pass it to `setWorkerUrl()` before creating the map. Vite then emits the file and hands back its final URL.
**Lesson:** A library that loads extra files at runtime needs its URLs handed over explicitly when a bundler moves things around.

### 2026-11-09: Tests saw elements from earlier tests

**Problem:** New map tests failed with "Found multiple elements" for a button that appears once on the page.
**Cause:** Testing Library unmounts each test's components automatically only when Vitest's globals are on. Ours are off (we import `test` and `expect`), so every render stayed in the document.
**Fix:** `src/test/setup.ts` now calls `cleanup()` in an `afterEach`.
**Lesson:** "Automatic" test helpers often depend on a config switch. Check what turns them on.

### 2026-11-09: Web tests passed locally but CI could not find src/lib/time

**Problem:** On the #89 PR, CI/Web checks failed with `Failed to resolve import "../lib/time"`, although every test passed on the Mac.
**Cause:** The root `.gitignore` comes from GitHub's Python template, which ignores every `lib/` folder (Python build output). `git add -A` silently skipped `web/src/lib/`, so the files existed only on the laptop.
**Fix:** Added `!web/src/lib/` to `.gitignore` and committed the folder.
**Lesson:** "Works on my machine, fails in CI" often means a file was never committed. `git check-ignore -v <file>` names the rule that hides it. CI building from a clean checkout is what caught it.

### 2026-11-09: openapi-typescript refuses TypeScript 6
- **Symptom:** `npm install --save-dev openapi-typescript` fails with `ERESOLVE`: it declares the peer `typescript@^5.x`, and the web app uses TypeScript 6.0.
- **Cause:** the package hasn't widened its peer range yet. It only uses the TypeScript compiler API to print types, which is unchanged in 6.0.
- **Fix:** an npm `overrides` entry in `web/package.json` makes that one package use our TypeScript (`"openapi-typescript": {"typescript": "$typescript"}`). The generated types were checked, and `npm run api:check` would fail if they ever came out wrong.
- **Lesson:** fix a peer conflict for the one package that has it. `--force` and `--legacy-peer-deps` disable the check for the whole tree.

### 2026-11-09: git checkout undid more than the experiment
- **Symptom:** after testing the OpenAPI contract with a temporary rename, the API container exited on startup with `ImportError: cannot import name 'Problem' from 'airsight.api.schemas'`.
- **Cause:** the rename was undone with `git checkout <file>`, which resets the whole file to its last commit. That also removed the `Problem` class added earlier on the same branch and not yet committed.
- **Fix:** added `Problem` back and reran the checks.
- **Lesson:** to undo one experimental edit, reverse that edit (or commit or stash first). `git checkout <file>` and `git restore <file>` throw away every uncommitted change in it.

### 2026-11-06: Test run left MLflow model files in backend/mlruns
- **Symptom:** the pre-commit hook `check-added-large-files` blocked the commit: `backend/mlruns/.../model.lgb (670 KB) exceeds 500 KB`.
- **Cause:** the training test uses a temporary SQLite tracking database, but MLflow stores model files in `./mlruns` relative to the current folder, so pytest wrote them into `backend/`.
- **Fix:** the test fixture changes into its temp folder (`monkeypatch.chdir(tmp_path)`), and `mlruns/` is git-ignored.
- **Lesson:** tests must write only to `tmp_path`; check `git status` for new folders after adding a library that writes files.

### 2026-11-06: LightGBM can't load inside the slim Docker image
- **Symptom:** `import lightgbm` fails in the container with `OSError: libgomp.so.1: cannot open shared object file`.
- **Cause:** LightGBM uses OpenMP for threads. The Linux wheel expects the system library `libgomp1`, which `python:3.12-slim` doesn't include. On macOS the same library comes from `brew install libomp`.
- **Fix:** install `libgomp1` with apt in the runtime stage of `backend/Dockerfile`.
- **Lesson:** a Python wheel can still depend on system libraries; import every heavy dependency inside the built image before relying on it.

### 2026-11-04: Compose smoke test failed on beat with no health check
- **Symptom:** `docker compose up --wait` passed on the Mac but failed in CI with "container airsight-beat-1 has no healthcheck configured".
- **Cause:** beat's health check was disabled (the image's default check calls the API, which beat doesn't run). The Compose version in CI treats a service without a health check as a failure under `--wait`; the newer local version doesn't.
- **Fix:** beat now has its own check: it is healthy while it can ping Redis, where it puts each scheduled task.
- **Lesson:** local and CI tool versions differ. Give every long-running service a real health check rather than relying on how one version treats "none".

### 2026-11-04: Re-running an old step printed the AirNow key again
- **Symptom:** a 7-day backfill printed full AirNow URLs, API key included, and the output was pasted into the project chat.
- **Cause:** commands from an earlier step were re-run by mistake. They overwrote `backfill.py` with the version from before the logging fix, so httpx2 logged request URLs again.
- **Fix:** rotated the AirNow key, restored the files with `git restore .`, deleted the stray branch. The Celery worker re-applies the same protection after Celery sets up its own logging, with a test.
- **Lesson:** a fix that lives in one call site can be undone by old code. Check `git status` before running pasted commands, and treat any key that reaches a chat or log as exposed: rotate it, don't just delete the message.

### 2026-11-04: Backfill output printed the AirNow API key
- **Symptom:** the backfill's INFO output included full request URLs, and AirNow's URLs carry the API key.
- **Cause:** the httpx2 library logs every request URL at INFO level. AirNow only accepts its key as a URL parameter. The client already hid the key in error messages, but not in the library's own logs.
- **Fix:** one shared `configure_logging()` sets the httpx2 and httpcore loggers to WARNING. A test makes a request with logging at INFO and checks the key is absent; with the fix disabled, the test fails.
- **Lesson:** secrets in URLs leak through every layer that records URLs (logs, proxies, error trackers). Prefer headers, and when an API forces URL keys, test the logs, not only the error messages.

### 2026-11-03: Test cleanup fails with "database is being accessed by other users"
- **Symptom:** all tests passed, but the teardown of the test database failed: `DROP DATABASE airsight_test WITH (FORCE)` raised `ObjectInUse`, "There is 1 other session using the database". It happened only sometimes.
- **Cause:** TimescaleDB starts a background scheduler in every database that has the extension, checking for new databases about once a minute. When that check overlapped the end of a test run, the scheduler connected while the database was being dropped.
- **Fix:** the test fixture calls `_timescaledb_functions.stop_background_workers()` in the test database before dropping it, and retries the drop up to 5 times. Verified with a deliberately slow test, so the scheduler was connected.
- **Lesson:** extensions can run their own background processes. Intermittent failures are usually timing, so reproduce the timing, not just the command.

### 2026-11-02: `npm install` reports 12 moderate vulnerabilities

- **Symptom:** `npm install` in `web/` reported 12 moderate severity vulnerabilities.
- **Cause:** one advisory (GHSA-g3hv-75wg-m249) in `minimatch` < 11.0.1, used internally by the ESLint
  toolchain. The other 11 entries are ESLint packages that depend on it.
- **Fix:** none applied. It affects dev tooling only (`npm audit --omit=dev` finds 0), and the only
  input is our own lint config. `npm audit fix --force` would have downgraded `typescript-eslint`
  to 8.14. Added `npm audit --omit=dev` to CI so production dependencies must stay clean.
- **Lesson:** read the audit before "fixing" it. Separate what ships to users from what only runs
  on developer machines.

### 2026-11-02: `npm install` fails with `ERESOLVE` in a fresh Vite app

- **Symptom:** `npm install` in `web/` failed: `peer typescript@">=4.8.4 <6.1.0" from typescript-eslint@8.72.1`.
- **Cause:** the `create-vite` 9.3.3 React TS template pins TypeScript `~7.0.2`, but the latest
  `typescript-eslint` (8.72.1) only supports TypeScript below 6.1.
- **Fix:** pinned TypeScript to `~6.0.3`, the newest version both support. Did not use
  `--force` / `--legacy-peer-deps`, which would hide the conflict instead of solving it.
- **Lesson:** a new major version of a core tool often ships before its ecosystem catches up.
  Let Dependabot + CI propose the upgrade once the ecosystem supports it.

### 2026-11-02: Starlette TestClient deprecation warning

- **Symptom:** `StarletteDeprecationWarning: Using httpx with starlette.testclient is deprecated`.
- **Cause:** Starlette 1.2+ supports `httpx2` in its test client and warns when the old `httpx` is used.
- **Fix:** replaced the dev dependency `httpx` with `httpx2`.
- **Lesson:** treat warnings as future errors. Fix them while they're cheap.

### 2026-11-02: `ModuleNotFoundError: No module named 'airsight'` in pytest

- **Symptom:** `ruff` and `mypy` passed, but `uv run pytest` failed to import `airsight`.
- **Cause:** `uv add` installed the project in editable mode while `src/airsight/` was still
  empty, so no `.pth` file pointing at `src/` was created. Ruff and mypy read files from disk
  and don't need the package installed, which is why they passed.
- **Fix:** `uv sync --reinstall-package airsight` once the code existed.
- **Lesson:** create the package files before the first `uv add` / `uv sync`. CI installs from
  a clean checkout, so it will catch this kind of problem automatically.
