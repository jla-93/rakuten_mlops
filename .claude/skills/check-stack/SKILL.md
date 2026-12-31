---
name: check-stack
description: Start the Docker stack, wait for the API and nginx tests, and report in plain words what passed or failed.
disable-model-invocation: true
---

# Check the stack

Start all services, read the results of the two test containers and explain them. Diagnose only: do not change code or configuration unless the user asks.

Never print the contents of `.env`. `docker compose config` shows its values, so use only `docker compose config --quiet`.

## 1. Check that it is safe to start

Run:

```bash
docker info --format '{{.ServerVersion}}'
docker compose config --quiet
docker compose ps
uv run --no-sync dvc data status
```

- Docker not running, or the Compose configuration invalid: stop and tell the user what to fix.
- Services already running: ask whether to restart them. A training or preprocessing job may be in progress.
- DVC reports uncommitted changes (modified, added or deleted): stop, list them and ask before continuing. The `dvc_init` container runs `dvc pull --force`, which can overwrite them. Files that are only "not in cache" are simply not downloaded yet and are fine.
- The DVC command fails: say so and ask before continuing, because local changes could not be ruled out.

## 2. Start the services

Note the start time (`date '+%Y-%m-%d %H:%M:%S%z'`), then run this in the background, since building can take longer than a foreground command allows:

```bash
make lockfiles && docker compose up --build -d
```

`up -d` waits for the health checks that other services depend on. If it fails, continue with step 4 to find out why.

## 3. Wait for the tests and read the results

Run in the background:

```bash
docker compose wait test_api_predict test_nginx
```

The tests are short, so they may finish before this command starts and it may then report an error. In that case check `docker compose ps -a`: if both test containers have exited, carry on.

Then read `logs/test_api_predict.log` and `logs/test_nginx.log`.

- **Do not use the exit codes of the test containers.** They pipe pytest through `tee`, so they report success even when tests fail. Only the pytest summary in the log counts.
- **Check that each log is from this run.** Its `Session start:` line must be later than the start time from step 2 (compare time zones: containers usually use UTC). An older log, or one without a final summary, means the tests did not run or did not finish. Never report that as passed.

## 4. Find the cause of any failure

Look at `docker compose ps -a` and `docker compose logs --tail 80 <service>` for the affected service. Common causes in this project:

- `dvc_init` unhealthy: DagsHub credentials missing or wrong, or the download took longer than its health check allows (about two minutes).
- `api_predict` unhealthy: it does not wait for `dvc_init`, so the model may not have been downloaded yet. Once `dvc_init` is healthy, running `docker compose up -d` again usually solves it.
- SSL errors in `test_nginx`: the certificate may have expired. Check with `openssl x509 -in deployments/nginx/certs/nginx.crt -noout -enddate`; `scripts/generate_nginx_certs.sh` creates a new one.

Name a cause only if the logs support it; otherwise say what is still unclear.

## 5. Report

Keep it short and in plain words:

1. One sentence with the overall result.
2. For each of the two test suites: how many tests passed and failed, or that it did not run.
3. For each failure: what is broken, the likely cause and the suggested fix.
4. Any files that `make lockfiles` changed (`git status --short`).

Finally, ask whether to stop the services with `make stop_apis`. Leave them running until the user answers.
