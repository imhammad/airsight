# Model card: airsight-correction v2

| | |
|---|---|
| **Status** | Champion since 2026-12-24, replacing [v1](airsight-correction-v1.md) |
| **Registry** | MLflow model `airsight-correction`, version 2, alias `@champion` |
| **Training run** | `9c07979889cf408e90aff9ced35ccd97` (candidate `all-data`) |
| **Dataset** | `pairs-094a3a47f432`: 78,583 sensor-hours, 31 sensors, 10 official monitors, 2026-08-07 to 2026-12-23 |
| **Final test period** | 2026-12-10 to 2026-12-23 (14 days, scored once) |

## Why there is a v2

v1 was trained on August to early November. In December it fell behind. Over the 14 days to
2026-12-24 the live accuracy page showed v1 at 4.83 µg/m³ against 4.63 for the EPA correction,
having been at 2.77 against 4.60 a month earlier. It still beat raw readings (11.57) at all 10
stations, so neither retrain trigger in [ADR 0011](../adr/0011-retraining-policy.md) had fired. We
retrained anyway, because the promotion gate makes a retrain safe: a new model replaces the
champion only if it wins on 14 days neither has seen.

December air was different. On the final test, raw PurpleAir readings ran 11.2 µg/m³ high on
average and 19 µg/m³ high on moderate hours, far more than in the autumn. v1 overcorrected:
it read moderate hours 7.1 µg/m³ low. v2 learned from December's first nine days and the
weeks before them, and cuts that to 2.9.

## What it does

The same job as v1. It takes one hour of readings from a PurpleAir sensor plus the weather for
that hour, and estimates what an official monitor would measure for PM2.5 in the same place, in
µg/m³.

**Intended use:** correcting PurpleAir sensors in the San Francisco Bay Area for AirSight's map
and API.

**Not intended for:** regulatory or legal decisions; regions it was not evaluated in; smoke events
above 35.4 µg/m³, where it has too little test data (see Limitations).

## Model

The same model setup as v1: LightGBM trained on absolute error, 400 rounds, learning rate 0.05,
31 leaves, at least 50 hours per leaf, 80% bagging, 90% feature sampling, seed 42. The model in
the registry is fitted on all development data, never on the final test period.

| Feature | Meaning |
|---|---|
| `raw` | average of the sensor's two counters (`pm2.5_cf_1`) |
| `channel_difference` | how much the two counters disagree |
| `temperature`, `relative_humidity`, `wind_speed`, `precipitation` | Open-Meteo weather for the sensor's area |
| `local_hour`, `day_of_week` | California local time |

The sensor's own humidity reading, a v1 feature, was dropped in #100.

## Evaluation

As in [ADR 0007](../adr/0007-model-evaluation.md): every monitor is scored by a model trained
without any of that monitor's sensors (leave one station out), and the headline number is the
average of the per-station MAEs. All values are in µg/m³.

### Choosing the candidate (validation, 2026-11-26 to 2026-12-09)

| Candidate | Headline MAE |
|---|---|
| Raw PurpleAir | 10.69 |
| EPA correction | 6.27 |
| **all-data** (chosen) | **4.06** |
| last-60-days | 4.08 |
| recent-weighted (30-day half-life) | 4.10 |

As in November, the three candidates are within 0.04 of each other. Recent data did not need
extra weight; what v2 needed was to have seen December at all.

### Final test (14 unseen days)

7,109 hours at 9 stations. Berkeley Aquatic Park had no clean paired hours in these two weeks.

| | Headline MAE | All hours MAE | Moderate hours MAE (3,666 h) | Bias |
|---|---|---|---|---|
| Raw PurpleAir | 11.79 | 13.13 | 20.05 | +11.20 |
| EPA correction | 4.79 | 4.85 | 6.36 | +1.34 |
| **v2, station held out** | **3.40** | **3.56** | **4.52** | −1.68 |

Good hours (up to 9): 3,362. Above 35.4: 81, too few to claim anything.

| Station | Hours | Raw | EPA | v2 |
|---|---|---|---|---|
| Concord | 241 | 14.99 | 6.77 | **3.71** |
| Laney College | 272 | 9.91 | 3.72 | **3.32** |
| Oakland | 303 | 10.37 | 3.88 | **2.74** |
| Oakland West | 1,401 | 11.56 | 4.60 | **3.60** |
| Redwood City | 307 | 5.80 | 4.41 | **2.49** |
| San Francisco | 2,130 | 10.58 | 3.58 | **2.76** |
| San Pablo - Rumrill | 294 | 11.19 | 4.73 | **3.53** |
| San Rafael | 527 | 10.65 | 4.33 | **3.43** |
| Vallejo | 1,634 | 21.09 | 7.07 | **5.00** |

### Ship rules (ADR 0007)

1. Headline MAE below EPA's: 3.40 < 4.79. **Pass.**
2. Moderate hours not worse than raw: 4.52 ≤ 20.05. **Pass.**
3. Better than EPA at more than half the stations: 9 of 9. **Pass.**

### Against the champion (ADR 0011)

The stored v2 model and v1, scored on the same final-test hours:

| Station | v1 (champion) | v2 |
|---|---|---|
| Concord | 4.62 | **3.37** |
| Laney College | 5.18 | **3.35** |
| Oakland | 3.55 | **2.70** |
| Oakland West | 5.36 | **3.30** |
| Redwood City | 3.42 | **2.50** |
| San Francisco | 4.68 | **2.70** |
| San Pablo - Rumrill | 5.24 | **3.44** |
| San Rafael | 3.72 | **3.00** |
| Vallejo | 7.65 | **4.21** |
| **Headline** | 4.82 | **3.18** |
| Moderate hours (bias) | 7.34 (−7.09) | 4.02 (−2.89) |

v2 is better at every station. 3.18 is below 4.82, so v2 was promoted.

### Development period (2026-08-07 to 2026-12-09)

71,474 hours at 10 stations, station held out: v2 2.67, EPA 4.14, raw 4.92. Better than raw
at all 10 stations and than EPA at 9. San Rafael is the exception again (EPA 2.43, v2 2.52).

## Live performance

The live accuracy page (`GET /v1/accuracy`) scores only hours that v2 itself corrected, from
2026-12-24 on. Its numbers start thin and fill a 14-day window by early January. This section
gets the 30-day results then.

## Limitations

- **Still reads low on moderate hours** (bias −2.89 µg/m³ on the final test, down from −7.09
  for v1). Under-reading is the wrong direction for health warnings.
- **Vallejo is the weakest station** (5.00 held out, bias −3.62), where raw sensors read
  21 µg/m³ off.
- **San Rafael** is the one station where EPA beat v2 in development, as it beat v1.
- **Smoke.** 81 hours above 35.4 µg/m³ in the final test: not enough to claim accuracy on smoke
  days.
- **Seasons.** Five months of data, August to December. The next winter months and a wildfire
  season are unseen, and December showed how much a new season can move the sensors.
- **One region.** Only evaluated in the San Francisco Bay Area.
- **Sensor ageing** is not modelled.

## Reproduce

v2 was trained in production's own worker container, against production's database and MLflow
(the dev stack holds a different, older copy of the data):

~~~bash
DS=/Users/Professional_Projects/AirSight_Project/airsight-prod/data/datasets
mkdir -p "${DS}"
prod run --rm -v "${DS}:/data/datasets" worker python -m airsight.ml.dataset
prod run --rm -v "${DS}:/data/datasets" worker python -m airsight.ml.train
prod run --rm -v "${DS}:/data/datasets" worker python -m airsight.ml.registry promote <run_id>
~~~

A rebuilt dataset includes newer data, so it gets a new hash and slightly different numbers.
