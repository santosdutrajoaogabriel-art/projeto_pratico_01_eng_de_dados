# Airline delay warehouse

A local data warehouse for US airline delay causes. A CSV is loaded into PostgreSQL, modeled with dbt in three layers, and scheduled with Apache Airflow through Astronomer Cosmos.

The warehouse answers four questions: how delays change by month, which carriers and airports concentrate them, and how the delay minutes split across carrier, weather, NAS, security, and late aircraft.

## Architecture

```text
Airline_Delay_Cause.csv
        |
        |  dbt seed
        v
   PostgreSQL 17          Docker Compose, host port 5433
        |
        |  dbt run
        v
 staging (views) -> intermediate (tables) -> marts (tables)
        |
        |  Cosmos builds one Airflow task per model
        v
 Apache Airflow             Astro CLI, daily DAG
```

Each tool owns one job:

| Tool | Where | Why it is here |
| --- | --- | --- |
| Docker Compose | `1_local_setup` | Runs PostgreSQL 17 without installing it on the machine. |
| uv | `1_local_setup` | Installs Python 3.15 and the dbt packages into a project virtualenv. |
| dbt | `2_data_warehouse/dw_bootcamp` | Turns the CSV into tested, layered SQL models. |
| dbt_utils, dbt_expectations, dbt_date | `packages.yml` | Shared macros, data tests, and timezone-aware dates. |
| Astro CLI | `3_airflow` | Runs Airflow and its own metadata database in Docker. |
| Cosmos | `3_airflow/dags/dag.py` | Reads the dbt project and creates the DAG. Airflow does not rewrite the SQL. |
| GitHub Actions | `.github/workflows/ci.yml` | Checks that the warehouse model used by CI is present. |

PostgreSQL on the host stays on port 5432. The warehouse uses **5433**. Airflow's metadata database uses **5435**. The three services can run at the same time.

## Warehouse layers

`dbt_project.yml` materializes staging as views, and intermediate and mart models as tables.

| Layer | Model | Grain |
| --- | --- | --- |
| Seed | `Airline_Delay_Cause` | One row from the source CSV. |
| Staging | `stg_airline_delay_cause` | Same grain, with typed columns and `year_month_key`. |
| Intermediate | `int_fct_flight_delays` | Month, carrier, and airport. |
| Intermediate | `int_dim_carrier` | One row per carrier. |
| Intermediate | `int_dim_airport` | One row per airport. |
| Intermediate | `int_dim_month` | One row per month. |
| Mart | `mart_monthly_kpis` | Flights, delays, cancellations, and delay minutes by month. |
| Mart | `mart_carrier_performance` | The same measures by carrier. |
| Mart | `mart_airport_performance` | The same measures by airport. |
| Mart | `mart_delay_causes_long` | One row per delay cause. |
| Mart | `mart_delay_causes_share_month` | Share of delay minutes by cause and month. |

`mart_delay_teste` is a small model kept for the CI check. It selects the monthly KPI columns.

## Repository layout

```text
1_local_setup/                 Postgres service, Python project, .env
2_data_warehouse/dw_bootcamp/  dbt project that you edit
3_airflow/                     Astro project, DAG, and Dockerfile
3_airflow/dbt/dw_bootcamp/     Copy of the dbt project mounted into Airflow
```

Airflow reads the copy under `3_airflow/dbt`. After changing a model in `2_data_warehouse`, copy that change into `3_airflow/dbt/dw_bootcamp` before the DAG runs.

## Run it locally

Install [Docker Desktop](https://www.docker.com/products/docker-desktop/), [uv](https://docs.astral.sh/uv/), and the [Astro CLI](https://www.astronomer.io/docs/astro/cli/install-cli).

### 1. Start PostgreSQL

From `1_local_setup`, create `.env`. This file is gitignored.

```bash
DBT_USER=warehouse_user
DBT_PASSWORD=choose_a_password
```

```bash
docker compose up -d
```

Compose starts `postgres:17` as `dbt_postgres`, creates the database `dbt_db`, and publishes it on `localhost:5433`. The named volume `postgres_data` keeps the data across restarts.

### 2. Install dbt

From `1_local_setup`:

```bash
uv sync
source .venv/bin/activate
```

The project pins Python above 3.14. `uv sync` installs `dbt-core`, `dbt-postgres`, plus `pandas`, `numpy`, `duckdb`, and `faker` for local exploration.

### 3. Point dbt at the database

`profiles.yml` is gitignored because it holds the database password. Create `2_data_warehouse/dw_bootcamp/profiles.yml`:

```yaml
dw_bootcamp:
  target: dev
  outputs:
    dev:
      type: postgres
      host: localhost
      port: 5433
      user: "{{ env_var('DBT_USER') }}"
      password: "{{ env_var('DBT_PASSWORD') }}"
      dbname: dbt_db
      schema: public
      threads: 4
```

Load the same variables into the shell, then build the warehouse from `2_data_warehouse/dw_bootcamp`:

```bash
export DBT_USER=warehouse_user
export DBT_PASSWORD=choose_a_password
dbt deps
dbt seed
dbt run
```

`dbt deps` installs the packages listed in `packages.yml`. `dbt seed` loads the CSV. `dbt run` builds the views and tables. `dbt clean` removes `target/` and `dbt_packages/`.

### 4. Schedule it with Airflow

The image in `3_airflow/dockerfile` is Astronomer Runtime 3.1. It installs `dbt-postgres` 1.9.0 in `/usr/local/airflow/dbt_venv`, separate from the Python environment that runs Airflow. Cosmos calls that executable.

From `3_airflow`, with Docker already running:

```bash
astro dev start
```

In the Airflow UI, create the connection the DAG expects:

| Field | Dev value |
| --- | --- |
| Connection Id | `docker_postgres_db` |
| Type | Postgres |
| Host | `host.docker.internal` |
| Port | `5433` |
| Database | `dbt_db` |
| Login / Password | the same values as `.env` |
| Schema, passed by the DAG | `public` |

`host.docker.internal` is required because the dbt task runs inside the Airflow container. `localhost` inside that container is not the PostgreSQL container.

Set the Airflow Variable `dbt_env` to `dev` or `prod`. The default is `dev`. `dev` uses `docker_postgres_db`. `prod` uses a second connection, `railway_postgres_db`, aimed at a remote PostgreSQL database. The DAG id becomes `dag_dw_bootcamp_dev` or `dag_dw_bootcamp_prod`. It runs daily, does not backfill, retries twice, and runs `dbt deps` before the models.

## Continuous integration

`.github/workflows/ci.yml` runs on pull requests and on pushes to `feature_test`. The job checks out the repository and verifies that `mart_delay_teste.sql` exists. It does not start PostgreSQL or execute `dbt run`.

## What stays off GitHub

`.gitignore` keeps local secrets and generated files out of the repository: `.env`, `profiles.yml`, `.venv/`, `dbt_packages/`, `target/`, `logs/`, and `.user.yml`. Clone the repo, then create `.env` and `profiles.yml` on your machine.
