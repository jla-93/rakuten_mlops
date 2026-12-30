# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project

MLOps setup around a BERT text classifier that sorts Rakuten France products into 27 categories (`prdtypecode`). The focus is the architecture (microservices, versioning, tracking, monitoring), not model quality. Product images are deliberately out of scope.

## Commands

Python 3.11, managed with `uv`.

```bash
uv sync --all-packages --all-groups   # install root, all services and test packages

# Full stack: regenerates lockfiles, builds and starts everything, including the test containers
make run_apis
make stop_apis

# After changing dependencies in any pyproject.toml
make lockfiles

# Lint and format (CI checks only the .py files changed against main; streamlit/ and notebooks/ are excluded)
uv run ruff check src tests scripts
uv run ruff format src tests scripts

# DVC (needs DagsHub credentials, see README)
uv run dvc pull
uv run dvc repro            # preprocess -> train -> evaluate
DVC_FAST_TRAIN=1 DVC_FAST_EVAL=1 uv run dvc repro   # smoke test, see warning below

# Presentation
uv run streamlit run streamlit/1_Project_Overview.py
```

Run a single service locally from its own directory (`src/data`, `src/train_model`, `src/evaluate_model`, `src/predict`), because imports are relative to it:

```bash
uv run uvicorn api:app --port 8000 --reload
uv run python -m services.predict_text --text "..." --probabilities --top_k 3
```

### Tests

The tests are HTTP integration tests against running containers; there are no unit tests of the service code. In Compose they run as `test_api_predict` and `test_nginx`, writing to `logs/`. The containers pipe pytest through `tee`, so their exit code does not reflect failures: read the logs.

With the stack running, from the repository root:

```bash
uv run --package test-api-predict pytest tests/test_api_predict
uv run --package test-api-predict pytest tests/test_api_predict/test_api_predict.py::TestRoot::test_root_status_code

# nginx: the certificate is only valid for "localhost" and "nginx_reverse_proxy", not the default 127.0.0.1
NGINX_ADDRESS=localhost REQUESTS_CA_BUNDLE=deployments/nginx/certs/nginx.crt \
  uv run --package test-nginx pytest tests/test_nginx
```

## Architecture

### Services

Each directory in `src/` is an independent uv workspace member and its own Docker build context. Services share no code: they communicate only through files on mounted volumes (`data/`, `models/`, `results/`, `config/`). Each has `api.py` (FastAPI), `services/` (logic) and `core/config.py` (path and YAML loading).

| Service | Host port | Reads | Writes |
|---|---|---|---|
| data | 8001 | `data/raw` | `data/preprocessed/*.parquet`, `models/label_encoder.pkl`, `models/label_mappings.json` |
| train_model | 8002 | preprocessed parquet, label encoder and mappings | `models/<model_name>`, `results/<model_name>`, MLflow run |
| evaluate_model | 8004 | test split, model | `results/<model_name>` |
| predict | 8000 | `models/bert-rakuten-final`, label encoder | nothing |

The data service tokenizes, so training consumes `input_ids`/`attention_mask` directly. The holdout split is separated before cleaning and stays raw text.

Import, preprocessing, training and evaluation endpoints start background jobs and return immediately. Poll `/status` (train, evaluate) or `/preprocessing/status` (data), then `/results/latest`.

The evaluate and predict services load their model once at startup, so restart them after training. In `POST /evaluate_model`, `model_name` only selects the output directory; the model actually evaluated is the one loaded at startup (`MODEL_NAME` environment variable, default `bert-rakuten-final`).

### Duplicated code that must stay in sync

- `text_cleaning.py` and `text_outliers.py` exist in both `src/data/services/preprocess/` and `src/predict/services/`. Any difference in behaviour causes training/serving skew. The rule for combining `designation` and `description` is also implemented in both.
- `core/config.py` is copied into every service. The `train_model` copy additionally has the MLflow helpers.

### Configuration

`config/paths.yaml` and `config/params.yaml` hold paths and parameters for all services. `core/config.py` finds the project root by walking up to the first directory containing `config/`, so the same code works locally and under `/app` in Docker. Use `get_path("models.save_dir")` and `load_config("params")` rather than hard-coded paths.

### Two ways to run the pipeline

- **APIs**, through Docker Compose.
- **DVC**, through `src/*/run_*.py`. These scripts add their own directory to `sys.path` so the service-relative imports resolve from the root. Only this route writes `metrics/metrics.json`.

`DVC_FAST_TRAIN=1` and `DVC_FAST_EVAL=1` skip the real work and write dummy outputs. `dvc repro` removes a stage's outputs before running it, so a fast run replaces the real `models/bert-rakuten-final`; restore it with `dvc checkout` or `dvc pull` after reverting `dvc.lock`. Real evaluation refuses to run on a dummy model.

### Startup and data

`dvc_init` runs `dvc pull --force` on the mounted repository, which overwrites local changes to DVC-tracked files each time the stack starts. The data, train and evaluate services wait for it; `api_predict` does not, so on a fresh clone it can fail for lack of a model. Run `dvc pull` first.

### Networking and monitoring

nginx is the entry point (`https://localhost:8443`). It handles TLS, basic auth and rate limiting, and strips the `/data`, `/train`, `/evaluate` or `/predict` prefix. Each API therefore sets a matching `root_path` and has an `openapi.json` redirect so that its docs work both behind the proxy and directly. Adding a service means updating `docker-compose.yml`, `nginx.conf` and `prometheus.yaml` (under `deployments/`).

Credentials are per role, in the `deployments/nginx/*.htpasswd` files: users for predict, devs for the other APIs, admins for Grafana and Prometheus.

### MLflow

Only training logs to MLflow. Compose sets the tracking URI to `http://mlflow:5000`, overriding `.env`. That is also the code's default and does not resolve outside Docker, so set `MLFLOW_TRACKING_URI=http://localhost:5000` when training locally.

The defaults of `scripts/register_best_model.py` (experiment `rakuten-evaluation`, metric `accuracy`) match nothing the code logs. Use `--experiment rakuten-training --metric test_accuracy` for runs from the train API.

## Dependencies

Root `uv.lock` covers the workspace; each service and test package has a `pylock.toml` exported from it, which is what its Docker image installs. Commit both. Exception: the `train_model` image installs `mlflow<3` separately in its Dockerfile, while the root project uses `mlflow>=3.8.1`.

## README.md

See @README.md for the project overview.