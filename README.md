# shortgate

[![CI](https://github.com/EmineHatunGur/shortgate/actions/workflows/ci.yml/badge.svg)](https://github.com/EmineHatunGur/shortgate/actions/workflows/ci.yml)

A small URL shortener (Django + DRF + PostgreSQL) used as a vehicle for a **security-gated CI/CD pipeline** on GitHub Actions. The app is deliberately simple; the pipeline is the point.

Every change goes through a pull request. Nothing reaches `main` unless lint, tests, secret scanning, dependency audit, SAST, container build, smoke test, DAST and image scanning all pass. Every merge to `main` is published as an immutable image and deployed to a throwaway Kubernetes cluster with automatic rollback.

## The app

| Endpoint | Description |
|---|---|
| `POST /api/shorten` | Body `{"url": "https://..."}` → `201 {"code": "...", "short_url": "..."}`. Only `http`/`https` URLs are accepted. |
| `GET /<code>` | `302` redirect to the original URL; click counter incremented atomically (`F()` expression). |
| `GET /health` | Liveness/readiness endpoint. |

Short codes come from `secrets` (not `random`); collisions are handled by the database `UNIQUE` constraint plus retry, not by "check then insert".

## Pipeline

```mermaid
flowchart LR
    subgraph gates["Gates (run in parallel on every PR)"]
        lint["lint<br/>ruff · zizmor · hadolint"]
        secrets["secrets-scan<br/>gitleaks, full history"]
        deps["dependency-audit<br/>pip-audit --strict"]
        semgrep["semgrep<br/>custom rule + rule tests"]
        test["test<br/>pytest on Postgres · migrations · check --deploy"]
        codeql["codeql<br/>python + actions"]
    end

    subgraph build["build"]
        img["docker build<br/>(gha cache)"] --> smoke["smoke test<br/>app + Postgres"] --> zap["ZAP baseline<br/>(DAST)"] --> trivy["Trivy<br/>HIGH/CRITICAL"]
    end

    lint & secrets & deps & semgrep & test --> img
    trivy --> publish["publish<br/>GHCR sha-&lt;commit&gt;<br/>(main only)"]
    publish --> deploy["deploy<br/>kind cluster · rolling update<br/>auto-rollback"]
    codeql -. "ruleset: code scanning results<br/>(High+ blocks merge)" .-> publish
```

| Job | What it does |
|---|---|
| `lint` | `ruff check`, `ruff format --check`, **zizmor** (audits the workflow itself), **hadolint** (Dockerfile). |
| `secrets-scan` | **gitleaks** over the full git history (`fetch-depth: 0`), not just the diff. |
| `dependency-audit` | **pip-audit** against the hash-pinned lock file (`--require-hashes --disable-pip --strict`). |
| `semgrep` | Project-specific rule for unvalidated redirects, with its own test suite (`semgrep --test`). |
| `test` | 29 pytest tests against a real Postgres service, DB vendor assertion, `makemigrations --check`, `check --deploy --fail-level WARNING` with production-like settings. |
| `codeql` | CodeQL `security-extended` for Python and for the GitHub Actions workflows. |
| `build` | Builds the image, starts it with Postgres, smoke-tests it, runs a passive **OWASP ZAP** scan against the running container, then scans the image with **Trivy**. |
| `publish` | `main` only: pushes `ghcr.io/eminehatungur/shortgate:sha-<commit>` and outputs the image digest. |
| `deploy` | `main` only: creates a **kind** cluster on the runner, deploys the previous release, rolls out the new one **by digest**, smoke-tests it, rolls back automatically if it fails. |

A weekly scheduled run (`17 3 * * 1`) rebuilds without cache so new CVEs in base packages and dependencies are caught even when nobody pushes.

## Five questions this project answers

### 1. Why does secret scanning gate the build?

`secrets-scan` runs in parallel with the tests, but `build` (and therefore `publish`) depends on it. A leaked credential must be stopped **before an image is built**: once it is copied into an image layer and pushed to a registry, deleting it from the repository no longer removes it.

It scans the whole history, because a secret removed in a later commit is still readable in the old one. The correct response to a finding is to rotate the secret; rewriting history comes second.

It is the last of three layers:

1. `gitleaks` in **pre-commit** (stops it on the laptop),
2. GitHub **push protection** (stops it at the remote),
3. the CI gate (catches whatever got past the first two).

### 2. Which findings block, and which are only reported?

| Check | Blocks the merge when | Reported only |
|---|---|---|
| ruff | any lint or format issue | – |
| zizmor | any workflow finding (template injection, unpinned actions, credential persistence, …) | – |
| hadolint | any Dockerfile finding | – |
| gitleaks | any secret, anywhere in history | – |
| pip-audit | any known vulnerability in a runtime dependency | – |
| Semgrep | the custom redirect rule matches | – |
| CodeQL | **High/Critical security** alerts or **errors** (ruleset "Require code scanning results") | lower severities, in the Security tab |
| tests / `check --deploy` | any failure; any deploy-checklist **warning** | – |
| smoke test | the container does not serve `/health` | – |
| ZAP baseline | any WARN or FAIL | accepted risks in `.zap/rules.tsv` (IGNORE with a written justification and date) |
| Trivy | HIGH/CRITICAL **with a fix available** | unfixed CVEs are ignored (no action possible) and re-checked by the weekly run |
| Dependabot | – | alerts + PRs; PRs are **never auto-merged**, major versions get a human review |

**Supply-chain policy:** everything the pipeline executes is immutable.

- Every action is pinned to a full commit SHA, with a `# vX.Y.Z` comment for readability. The `trivy-action` tag hijack (CVE-2026-33634, March 2026) showed that tags can be moved to malicious code.
- Container images used in CI (hadolint, ZAP) are pinned by digest.
- Python dependencies are pinned by hash (pip-tools).
- Checkouts use `persist-credentials: false`, and every job gets only the permissions it needs.
- zizmor keeps all of this from regressing.

### 3. How was the pipeline made faster?

The image build went from **51 s to 13 s** with the BuildKit GitHub Actions cache (`cache-from/to: type=gha, mode=max`). That speed-up comes with a known trap: the cache also freezes the `apt-get upgrade` layer, so OS security fixes stop arriving. This actually happened: Trivy flagged an OpenSSL CVE that a fresh build would not have had.

It is handled two ways:

- a daily `APT_REFRESH` build argument invalidates that layer once a day,
- the scheduled run uses `no-cache`.

Other choices that keep feedback fast:

- the six gates run in parallel,
- PR runs on the same branch cancel each other (`main` runs never do),
- the smoke test polls for readiness instead of sleeping for a fixed time.

### 4. What happens if a deploy breaks?

The `deploy` job is a full release rehearsal on an ephemeral **kind** cluster:

1. Deploy the **previous** `main` image (resolved by digest from GHCR). This tests the upgrade path, not only a fresh install.
2. Roll out the new image **by digest**, in a fixed order:
   1. database,
   2. migration `Job`,
   3. web `Deployment`, only after migrations succeed.

   With `maxUnavailable: 0`, old pods keep serving until new pods pass readiness.
3. Smoke-test the new release: every pod runs the expected digest, then `/health`, then create a link, then follow the `302`.
4. If the rollout misses its progress deadline or the smoke test fails, the job runs `kubectl rollout undo` and smoke-tests the **previous** digest again. It then fails the job: a successful rollback is still a failed release.

You can run it on demand: **Actions → CI → Run workflow** with *Deploy a deliberately broken config* ticked. This ships a release whose config makes Django reject every request. The run shows readiness failing, the deadline being exceeded, the rollback, and the old digest serving again.

The same scripts work against a local cluster:

```bash
ALLOW_MUTABLE_TAG=1 scripts/k8s-deploy.sh shortgate:local                    # deploy
ALLOW_MUTABLE_TAG=1 scripts/k8s-deploy.sh shortgate:local --broken-config    # break it
kubectl rollout undo deployment/shortgate                                    # roll back
scripts/k8s-smoke.sh
```

### 5. Where is the deploy key?

There isn't one. The pipeline stores no long-lived credentials.

- GHCR access uses the per-job `GITHUB_TOKEN`. It is issued for a single job, expires when the job ends, and is scoped by job-level permissions: `publish` has `packages: write`, `deploy` only `packages: read`, and every other job only `contents: read`.
- Inside the kind cluster, that token becomes an image pull secret and disappears with the cluster.
- Application secrets in the cluster (Django secret key, database password) are generated per run and masked in the logs.

For a real cloud target, the next step would be **OIDC federation** (short-lived cloud credentials per run) rather than storing a cloud key as a repository secret.

## Evidence: every gate has been seen failing

Each gate was broken on purpose in a pull request that was then closed without merging:

| Demo | Change | Result |
|---|---|---|
| Vulnerable dependency | `Django==5.2.0` | `dependency-audit` red with ~40 advisories, `build` skipped, merge blocked. Tests stayed green. |
| Broken entrypoint | `application` → `app` in `core/wsgi.py` | ruff, pytest and `manage.py check` all green; **smoke test** red: gunicorn cannot find `core.wsgi:application`. |
| SQL injection | raw SQL built from `request.GET`, linter silenced with `# noqa: S608` | lint green; **CodeQL** `py/sql-injection` (High), code scanning check red, merge blocked. GitHub also proposed the fix: a parameterized query (`LIKE %s` with `[pattern]`). |
| Missing headers | security-headers middleware removed | tests green; **ZAP** reports missing CSP / Permissions-Policy / CORP, `build` red. |
| Bad release | `workflow_dispatch` with the broken-config option | rollout deadline exceeded → automatic `rollout undo` → previous digest verified serving → job red. |

Screenshots:

**Dependency audit:** pip-audit lists the advisories and the fixed versions for each release line; the job fails, so `build` never starts.

![dependency-audit](docs/img/demo-dependency-audit.png)

**Smoke test:** the image builds fine, but the container never serves `/health`. ZAP and Trivy are skipped, and the container logs step runs to show why.

![smoke test](docs/img/demo-smoke-test.png)

**CodeQL:** the injection that the linter was told to ignore is reported as High on the exact line, together with a suggested parameterized fix.

![codeql](docs/img/demo-codeql.png)

<!-- TODO: ZAP demo, automatic rollback run, successful deploy, current pipeline graph -->

## How it started

The first version of the pipeline (27 November 2026) had three gates (lint, secret scanning, tests), a build and a publish step:

![first pipeline](docs/img/history-first-pipeline.png)

On pull requests `publish` was already skipped. Only `main` produces images:

![publish skipped on PR](docs/img/history-publish-skipped-on-pr.png)

Since then the pipeline has gained:

- dependency audit, Semgrep and CodeQL,
- the smoke test, DAST (ZAP) and image scanning (Trivy),
- workflow and Dockerfile auditing (zizmor, hadolint),
- SHA-pinned actions,
- the Kubernetes deploy with automatic rollback.

## Measured results

| | Before | After |
|---|---|---|
| Image build time (cached) | 51 s | 13 s |
| Trivy HIGH/CRITICAL | 6 | 0 (pip removed from the runtime image, OS packages upgraded) |
| CodeQL alerts | 7 | 0 (all actions SHA-pinned) |
| Semgrep findings | 1 | 0 (`safe_redirect` with scheme + host validation) |
| ZAP warnings | 4 | 0 (security headers, browsable API disabled, `never_cache` on redirects) |
| `check --deploy` warnings | 4 (W004, W008, W012, W016) | 0 (secure-by-default HTTPS settings) |
| zizmor findings | 23 | 0 |

## Running locally

Requirements: Docker, Python 3.13.

```bash
# .env (never committed)
DJANGO_SECRET_KEY=<python -c 'import secrets; print(secrets.token_urlsafe(64))'>
DJANGO_DEBUG=true
DJANGO_ALLOWED_HOSTS=localhost,127.0.0.1
DJANGO_SECURE_HTTPS=false
POSTGRES_DB=shortgate
POSTGRES_USER=shortgate
POSTGRES_PASSWORD=<anything>
POSTGRES_HOST=db
POSTGRES_PORT=5432
```

```bash
docker compose up -d --build
curl -X POST localhost:8000/api/shorten -H 'Content-Type: application/json' -d '{"url": "https://example.com"}'
```

Development setup:

```bash
python3.13 -m venv .venv && source .venv/bin/activate
python -m piptools sync requirements-dev.txt
python -m pre_commit install
python -m pytest
```

Dependencies are edited in the `.in` files and locked with hashes:

```bash
python -m piptools compile --generate-hashes --strip-extras -o requirements.txt requirements.in
```

## Repository layout

```
.github/workflows/ci.yml   the whole pipeline
.github/dependabot.yml     pip, github-actions and docker updates
.semgrep/rules/            custom rule + its test file
.zap/rules.tsv             ZAP accepted risks (with justification)
k8s/base/                  Postgres, migration Job, web Deployment (labelled by component)
k8s/local/                 overlay for a local kind cluster
scripts/k8s-deploy.sh      ordered deploy: database → migrations → web
scripts/k8s-smoke.sh       end-to-end check of a running release
core/                      settings, security-headers middleware, WSGI
shortener/                 model, views, serializer, safe_redirect
```

## Known limitations

- **No permanent environment.** The deploy target is a cluster that lives for one CI job. It proves the release process, not uptime.
- **Rollback does not roll back the database.** Migrations have to be backward compatible (expand/contract) for `rollout undo` to be safe.
- **`kubectl rollout undo` leaves the last-applied annotation stale.** That is harmless on a throwaway cluster. With GitOps (Argo CD, Flux), a rollback would be a `git revert` instead.
- **Build once, promote is not implemented yet.** `publish` rebuilds the image instead of pushing the exact image that `build` scanned (the cache makes them near-identical, but not provably identical).
- **The kind version and node image come from the runner image** and are not pinned.
- **ZAP runs a passive baseline scan only.** An API scan needs an OpenAPI schema (planned with drf-spectacular).
- **The Semgrep tool's own dependencies** carry advisories that are accepted and documented in an issue. They run only in CI, never in the application image.
