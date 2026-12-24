# Runbook

What to do when an alert fires. Each alert's `runbook_url` links to its section here. The rules
are in [`infra/prometheus/rules/airsight.yml`](../infra/prometheus/rules/airsight.yml), the
decisions behind them in [ADR 0013](adr/0013-observability.md).

Where to look:

- **Grafana** (<http://localhost:3000>): the Pipeline dashboard shows firing alerts at the top
  and in the Alerts row.
- **Alertmanager** (<http://localhost:9093>): every firing alert, with its labels.
- **Prometheus** (<http://localhost:9090/alerts>): every rule, and whether it is pending or
  firing.

Every command below runs in the repo root and uses the development stack. **In production**,
replace `docker compose` with `prod` (the shell function from the
[deployment guide](DEPLOYMENT.md)), and use Grafana at <http://localhost:3001>, Prometheus at
<http://localhost:9091> and Alertmanager at <http://localhost:9094>. Production alerts arrive in
Telegram, and resolve there with an all-clear.

| Alert | Severity | Fires when |
|---|---|---|
| [DataStale](#datastale) | warning | a source's newest row is over 6 hours old (day-ahead weather: 27 hours) |
| [JobFailing](#jobfailing) | warning | a scheduled job hasn't succeeded for two of its periods |
| [TargetDown](#targetdown) | critical | Prometheus can't scrape the API or the exporter for 3 minutes |
| [ExporterFailing](#exporterfailing) | warning | the exporter can't read all of its sources for 15 minutes |
| [ApiErrors](#apierrors) | critical | over 1% of API requests (and at least 3) fail with a 5xx over 10 minutes |
| [CorrectionWorseThanRaw](#correctionworsethanraw) | warning | the correction's 14-day live MAE is above raw for 6 hours |
| [MonitorsOnRaw](#monitorsonraw) | warning | 3 or more monitors have been on raw all week |

## DataStale

**What it means:** no new rows from one source for longer than its schedule allows. Hourly
sources (PurpleAir, AirNow, weather, corrected readings, forecasts) arrive every 3 hours and are
normally at most about 4.5 hours old. Day-ahead weather loads once a day at 04:45 UTC.

**Why it matters:** this is the alert we didn't have on 12 November, when AirNow's Bay Area feed
stopped and every run still reported success. On 26 November it fired, but Alertmanager had no
receiver, so nobody heard it; that is why production now sends alerts to Telegram.

**Check:**

1. Is it one source or all of them? The "How old the newest data is" panel on Pipeline shows it.
   - **All of them:** the worker or beat is down, or the laptop was asleep. Go to
     [JobFailing](#jobfailing).
   - **Only `corrected` or `forecast`:** their job failed, or their input (PurpleAir, AirNow,
     weather) is stale too. A forecast that finds no readings retries for an hour before it
     fails (`NoReadingsYetError`), so right after the laptop wakes, give it that hour.
   - **Only one outside source:** that provider has a problem. Keep reading.
2. See what live ingestion says about that source:

   ~~~bash
   docker compose logs worker --since 6h | grep -iE "airnow|purpleair|open-meteo|error"
   ~~~

3. For AirNow, check whether the problem is ours or theirs. If Los Angeles is fresh and the Bay
   Area isn't, it's their regional feed, as on 12 November:

   ~~~bash
   docker compose exec db psql -U airsight -d airsight -c "SELECT max(time) FROM reference_readings"
   ~~~

**Fix:**

- If our side failed (a bad key, a code error), fix it and run live ingestion now:
  `docker compose exec worker celery -A airsight.worker.celery_app call airsight.ingest_live`.
- If the provider is down, there's nothing to fix. Every live run fetches from the newest stored
  hour (at most 3 days back), so it catches up by itself once the provider is back. Forecasts
  issued meanwhile are flagged `monitor_offline`.
- If the laptop was asleep, the next run catches up. The alert clears within an hour of it.
- If the server's network dropped, live ingestion and the day-ahead weather load retry every 10
  minutes for 50 minutes. If the drop lasted longer, run them by hand once the network is back,
  instead of waiting for the next slot. Live ingestion is above; the weather load is
  `docker compose exec worker celery -A airsight.worker.celery_app call airsight.load_day_ahead_weather`.

## JobFailing

**What it means:** a scheduled job hasn't finished successfully for two of its periods: 6.5 hours
for `live`, `correct_readings` and `issue_forecast`, 48.5 hours for `quality`,
`load_day_ahead_weather` and `check_drift`. A single failed run doesn't fire, because the next run catches up; the
Pipeline dashboard shows it in red.

**Check:**

1. Did the job run and fail, or not run at all? Look at "Latest run of each job" on Pipeline.
   - **Last start is recent, Latest run is Failed:** it runs but fails. See its error:

     ~~~bash
     docker compose exec db psql -U airsight -d airsight -c "SELECT task, started_at, status, error FROM ingestion_runs WHERE status = 'failed' ORDER BY started_at DESC LIMIT 5"
     docker compose logs worker --since 12h | grep -A 20 Traceback | tail -60
     ~~~

   - **Last start is old too:** nothing runs it. Check that `worker` and `beat` are up and
     healthy:

     ~~~bash
     docker compose ps worker beat
     docker compose logs beat --since 6h | tail -20
     ~~~

2. A growing "Tasks waiting" queue means the worker is stuck on one task.

**Fix:**

- Fix the error, deploy, and run the job by hand. Its task name is `airsight.` plus the job name,
  for example `docker compose exec worker celery -A airsight.worker.celery_app call airsight.issue_forecast`.
- A worker or beat that is down: `docker compose up -d --wait worker beat`.
- A stuck worker: `docker compose restart worker`.

If you change a job's schedule in `worker/celery_app.py`, change its threshold in the rule too.

## TargetDown

**What it means:** Prometheus couldn't scrape the API (port 8000) or the exporter (port 9108) for
3 minutes. While the exporter is down, DataStale, JobFailing and the model alerts can't see
anything, so this alert stands in for them.

**Check:**

~~~bash
docker compose ps api exporter
docker compose logs exporter --since 15m | tail -30
curl -s localhost:9108/metrics | head -5
~~~

**Fix:** start or restart the service (`docker compose up -d --wait api exporter`). If it keeps
crashing, its logs say why: most often the database isn't reachable.

## ExporterFailing

**What it means:** the exporter answers, but one of its queries failed for 15 minutes in a row.
`airsight_exporter_up` is 0. The metrics it could still read keep coming.

**Check:** the exporter logs name the failing query.

~~~bash
docker compose logs exporter --since 30m | grep -iE "failed|error" | tail -20
~~~

- **"Could not read the champion from MLflow":** MLflow is down. The model accuracy gauges are
  missing until it's back. Run `docker compose ps mlflow`.
- **"Pipeline metrics failed" or "Queue length failed":** the database or Redis isn't reachable.
  Run `docker compose ps db redis`.

**Fix:** bring the failing service back (`docker compose up -d --wait <service>`). The exporter
retries on every scrape and clears by itself.

## ApiErrors

**What it means:** over 1% of API requests, and at least 3 of them, got a 5xx response in the
last 10 minutes. Requests to `/metrics` aren't counted.

**Check:**

1. On the API dashboard, "Responses by status" shows when it started, and "Requests per second by
   route" shows which route.
2. Every 500 response carries an `X-Request-ID` header, and every log line of that request
   carries the same ID. Find the errors in the API logs:

   ~~~bash
   docker compose logs api --since 15m | grep '"level": "ERROR"' | tail -20
   ~~~

3. Take one `request_id` from there and see that request's whole story:

   ~~~bash
   docker compose logs api --since 15m | grep '<request_id>'
   ~~~

**Fix:** most often the database or Redis is unreachable (`docker compose ps db redis`), or a
deploy broke a route. Roll back with `git revert` and redeploy if a deploy caused it.

## CorrectionWorseThanRaw

**What it means:** over the last 14 days, the champion correction model's live error is above
the raw sensors' error, on at least 200 scored hours, and has been for 6 hours. The correction is
making readings worse. ADR 0011 says this calls for a retrain.

**Users are already protected:** each monitor area switches to raw readings by itself when the
correction loses there (ADR 0010). This alert says it happened across the whole network.

**Check:** the Model dashboard shows when the lines crossed. The public accuracy page
(`/v1/accuracy`) gives the per-station numbers.

**Fix:** retrain as ADR 0011 describes, then promote only if the new model passes the final test.
Run it in production's worker, so it uses production's data and MLflow (the dev stack has an
older copy of the data). `train` prints the run id that `promote` needs:

~~~bash
DS=/Users/Professional_Projects/AirSight_Project/airsight-prod/data/datasets
mkdir -p "${DS}"
prod run --rm -v "${DS}:/data/datasets" worker python -m airsight.ml.dataset
prod run --rm -v "${DS}:/data/datasets" worker python -m airsight.ml.train
prod run --rm -v "${DS}:/data/datasets" worker python -m airsight.ml.registry promote <run_id>
~~~

Promotion takes effect at the next hourly correction run; no deploy is needed.

Write a new model card for the new version.

## MonitorsOnRaw

**What it means:** 3 or more official monitors have had the correction switched off (raw
readings shown instead) for the whole last week. The alert needs a full week of data before it
can fire.

**Check:** which monitors, and by how much the correction loses there: the accuracy page lists
each station's corrected and raw MAE. One station with a known bias (San Rafael, model card v1)
is expected; three for a week is a pattern.

**Fix:** the same retrain as [CorrectionWorseThanRaw](#correctionworsethanraw). If the same
stations keep losing after a retrain, the cause is probably local (a sensor problem, a site
change). Check those sensors in the data quality report before training again.

## Backups

Production backs itself up (issue #167). The `backup` service in `docker-compose.prod.yml`
checks every 10 minutes and makes a new `pg_dump` once the newest one is 24 hours old, so a Mac
that slept through the night backs up soon after it wakes. Each dump is checked with
`pg_restore --list` before it counts. The dumps go to `BACKUP_DIR` from `.env.prod`, a folder
in iCloud Drive, so they leave the Mac. The newest 14 are kept.

The same service backs up MLflow (the registered models and their runs) as
`mlflow-<time>.tar.gz`, but only after something in it changed, which in practice means after a
training run. The newest 5 are kept.

**Check:** the service turns unhealthy when the newest backup is over 26 hours old.

~~~bash
prod ps backup
prod logs --tail 20 backup
~~~

The `pg_dump: warning: there are circular foreign-key constraints` lines in the log come from
TimescaleDB's own catalog tables and are expected. A full dump restores them correctly.

**Prove a backup works** (do this after any change to the database or the backup, and once a
month): restore the newest one into a separate database and compare row counts with live.

~~~bash
prod exec backup restore.sh
prod exec backup dropdb airsight_restore_check
~~~

It ends with `restore check passed`. Live may be a few rows ahead, because ingestion kept
running after the dump.

**Prove an MLflow backup works** (after every training run): unpack the newest one, check the
database's integrity and that every registered model version has its files.

~~~bash
prod exec backup check-mlflow.sh
~~~

It lists each model version with its alias and ends with `mlflow backup check passed`.

## Restore the database

For when production data is lost or broken. Everything written after the backup you restore is
lost; the live ingestion job then fills in the recent hours it can still fetch.

1. Stop everything that writes, so nothing changes under the restore (the site goes down):

   ~~~bash
   prod stop web api worker beat exporter
   ~~~

2. Restore the newest backup into a new database, `airsight_restored` (name a file as the
   last argument to use an older one). The live column shows `-` if the old database is gone.

   ~~~bash
   prod exec -e RESTORE_DB=airsight_restored backup restore.sh
   ~~~

3. Swap it in, keeping the broken one until you're sure:

   ~~~bash
   prod exec backup psql -d postgres -c "ALTER DATABASE airsight RENAME TO airsight_broken" -c "ALTER DATABASE airsight_restored RENAME TO airsight"
   ~~~

4. Start everything again and check the site:

   ~~~bash
   prod up -d --wait
   curl -s https://airsight.tailbcc5c4.ts.net/v1/health; echo
   ~~~

5. Once the site looks right, drop the old copy:
   `prod exec backup dropdb airsight_broken`.

If the whole Docker volume was lost, `prod up -d --wait db` first creates a new, empty
`airsight` database; then follow the same steps.

## Restore MLflow

When MLflow's volume is lost or broken, the API and the jobs can't load the champion models.
This puts the newest MLflow backup back. The backup service streams the archive out, and a
throwaway container unpacks it into the volume:

~~~bash
prod stop mlflow
prod exec -T backup sh -c 'cat "$(find /backups -maxdepth 1 -name "mlflow-*.tar.gz" | sort | tail -n 1)"' | docker run --rm -i -v airsight-prod_mlflow-data:/mlflow alpine sh -c 'rm -rf /mlflow/mlflow.db /mlflow/artifacts && tar -xzf - -C /mlflow'
prod up -d --wait
prod restart api worker exporter
prod up -d --wait api worker exporter
curl -s https://airsight.tailbcc5c4.ts.net/v1/model; echo
~~~

`/v1/model` names the champion again. The restart makes the API, the jobs and the exporter load
the models afresh instead of keeping a failed lookup.

## After the Mac restarts

Production runs only while Docker Desktop and Tailscale are running, and Docker Desktop only runs
inside a signed-in session. Both are set to start at login (Docker Desktop: Settings, General,
"Start Docker Desktop when you sign in"; Tailscale: Settings, "Launch at login"), so after a
restart, sign in and check that everything came back:

~~~bash
tailscale status | head -3
tailscale funnel status
prod ps --format '{{.Service}} {{.Status}}'
curl -s -o /dev/null -w '%{http_code}\n' https://airsight.tailbcc5c4.ts.net/
~~~

The Mac should be online, Funnel should send `https://airsight.tailbcc5c4.ts.net` to
`http://127.0.0.1:8080`, every service should be healthy, and the site should answer `200`.

- **Funnel says `No serve config`:** `tailscale funnel --bg 8080`.
- **Docker isn't running:** `open -a Docker`, wait for it, then `prod up -d --wait`.
- **A deploy failed while the Mac was down:** re-run only the failed job,
  `gh run rerun <run id> --failed`. The deploy can't reach the Mac until Tailscale is up.

Celery beat starts the jobs it missed as soon as the worker is back, so the data catches up by
itself within an hour or so.
