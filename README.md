# ci-blueprints

Reusable GitHub Actions pipelines for the Voidmails services. Each service repo keeps one short
`ci.yml` that calls these blueprints with `@v2`. Images go to GHCR. Deploys go over SSH to one
Hetzner server running Docker Compose behind Traefik.

```
pull request    ──► CI (lint/test/build) ──► ci-ok          dev and main require "ci-ok"
push to dev     ──► docker-publish ──► deploy staging       ghcr.io/voidmails/<service>:<sha>
tag v1.2.0      ──► docker-publish ──► deploy production    ghcr.io/voidmails/<service>:1.2.0
(on main)                                                   waits for a reviewer's approval
                                                            healthcheck or automatic rollback
```

There is no `latest` tag. Every deploy and every rollback names an exact, immutable tag.
Breaking change from `v1` (which deployed production on every push to `main` and pushed
`latest`); see [Versioning](#versioning).

A repo can hold one service or several (`examples/consumers/app-monorepo`: backend + frontend,
each built and deployed only when its folder changed).

## Contents

| Path | What |
|---|---|
| `.github/workflows/node-ci.yml` | CI for Node projects (NestJS backend, React landing page) |
| `.github/workflows/flutter-ci.yml` | CI for Flutter projects (frontend) |
| `.github/workflows/docker-publish.yml` | Build with buildx + GHA cache, push to GHCR |
| `.github/workflows/deploy.yml` | SSH deploy of one service to one environment |
| `.github/workflows/test-templates.yml` | Self-test of this repo |
| `servers/` | `docker-compose.yml` (services + Traefik labels), `traefik/dynamic.yml`, `deploy.sh`, env templates, [`SETUP.md`](servers/SETUP.md) |
| `examples/consumers/*/ci.yml` | Ready-to-copy workflows: `app-monorepo` (backend + frontend in one repo), `backend`, `frontend`, `landing`, `mailserver` |
| `examples/node-backend`, `static-web`, `flutter-web` | Tiny sample projects; their `Dockerfile`s are the templates for the real repos |
| `examples/deploy-test/` | End-to-end test of `deploy.sh`, including rollback and SOPS config |
| `examples/edge-test/` | End-to-end test of Traefik routing with both environments |
| `examples/release-test/` | Tests of the release-tag checks in `docker-publish.yml` |
| `servers/check-server.sh` | Read-only check of a server against `SETUP.md` (PASS / WARN / FAIL) |
| `examples/sops/.sops.yaml` | Template for the service repos: who can decrypt `deploy/*/secrets.yaml` |
| [`docs/secrets.md`](docs/secrets.md) | Developer guide: install sops/age, edit config and secrets, add/remove developers |
| [`docs/integrationspraktik.md`](docs/integrationspraktik.md) | Integration practice (German): branching, CI quality gates, team rules |
| [`docs/deployment-praktik.md`](docs/deployment-praktik.md) | Deployment practice (German): strategy, environments, rollback |

## Blueprints

### `node-ci.yml`

| Input | Default | |
|---|---|---|
| `node-version` | `24` | |
| `working-directory` | `.` | |
| `install-command` | `npm ci` | |
| `lint-command` | *(empty, skipped)* | |
| `test-command` | `npm test` | empty skips |
| `build-command` | `npm run build` | empty skips |
| `timeout-minutes` | `15` | |

### `flutter-ci.yml`

| Input | Default | |
|---|---|---|
| `flutter-version` | **required** | pin it, e.g. `3.47.8` |
| `working-directory` | `.` | |
| `format-check` / `analyze` | `true` | |
| `test-command` | `flutter test` | empty skips |
| `build-command` | `flutter build web --release` | empty skips |
| `timeout-minutes` | `20` | |

### `docker-publish.yml`

Needs `permissions: contents: read, packages: write` on the calling job. It logs in to GHCR with
`GITHUB_TOKEN`.

| Input | Default | |
|---|---|---|
| `image-name` | **required** | pushed as `ghcr.io/<owner>/<image-name>` |
| `context` | `.` | |
| `dockerfile` | `<context>/Dockerfile` | |
| `build-args` | | newline-separated `KEY=VALUE`, no secrets |
| `platforms` | `linux/amd64` | |
| `push` | `true` | `false` only verifies the build |
| `release-branch` | `main` | a release tag must point to a commit on this branch |
| `timeout-minutes` | `30` | |

Tags: `<full commit sha>` always. On a git tag `vX.Y.Z` also `X.Y.Z` (same digest). Never `latest`.

On a release tag the build fails before pushing if the tag is not a plain `vMAJOR.MINOR.PATCH`,
if the tagged commit is not on `release-branch`, or if `package.json` / `pubspec.yaml` in
`context` carry a different version (for `pubspec.yaml` the part before `+`).

Outputs: `image`, `image-tag` (`X.Y.Z` on a release tag, otherwise the SHA), `version` (`X.Y.Z`
or empty), `digest`.

### `deploy.yml`

| Input | | |
|---|---|---|
| `service` | **required** | compose service name |
| `image-tag` | **required** | usually `needs.publish.outputs.image-tag` |
| `environment` | **required** | `staging` / `production` (GitHub Environment *and* server env) |
| `config-format` | `env` | how `<config-dir>/<env>/` is applied: `env` = container environment (values + secrets), `json` = public `/config.json` (values only, for frontends) |
| `config-dir` | `deploy` | folder with `<env>/values.yaml` and `secrets.yaml`; one per service in a monorepo, e.g. `backend/deploy` |
| `deploy-script` | `/opt/voidmails/deploy.sh` | |

The calling job needs `permissions: contents: read`, so the deploy can check out `deploy/<env>/`.

Secrets, declared explicitly (no `secrets: inherit`): `DEPLOY_SSH_KEY`, `DEPLOY_HOST`,
`DEPLOY_USER`, `DEPLOY_KNOWN_HOSTS`. The deploy job sets `environment:`, so GitHub resolves them
from that Environment of the calling repo. The consumer passes them through by name.

What it does:

1. Validates the inputs.
2. Checks out the commit's `deploy/<env>/` folder, if the repo has one. It checks that
   `secrets.yaml` is SOPS-encrypted and packs the folder, still encrypted.
3. Opens SSH with `StrictHostKeyChecking=yes` against the pinned `DEPLOY_KNOWN_HOSTS`
   (no `ssh-keyscan`).
4. Runs `deploy.sh <service> <tag> <env> [--config=env|json]` on the server, with the folder on
   stdin. `deploy.sh` then:
   1. decrypts `secrets.yaml` with the server's age key and writes
      `env/<env>/<service>.env` (mode 600) or `config/<env>/<service>.json` (public)
   2. sets `<SERVICE>_TAG=<tag>` in `<env>.env`
   3. runs `docker compose pull <service>`
   4. runs `docker compose up -d --no-deps --wait <service>`, so only that service is touched and
      the command waits for its healthcheck
   5. if the service is unhealthy, restores the previous tag **and the previous config**, restarts
      it and **fails the job**

Concurrency is `deploy-<environment>-<service>`, without cancelling, so deploys never overlap. On
the server, `flock` also serializes deploys of different services to the same environment.

## Add a new service in 3 steps

Conventions: service name = image name = compose service. Its tag variable is `<SERVICE>_TAG`
(uppercase, `-` becomes `_`). Its Traefik router and service are named `<env>-<service>`.

1. **In the new repo**: add a `Dockerfile` with a health endpoint (start from one in
   `examples/`). Copy the closest `examples/consumers/*/ci.yml` to `.github/workflows/ci.yml` and
   change `image-name` and `service`. Create the `staging` and `production` Environments with the
   four deploy secrets (see [Required secrets](#required-secrets)). If the service needs runtime
   config, add `.sops.yaml` and `deploy/<env>/` ([docs/secrets.md](docs/secrets.md#one-time-bootstrap)).
2. **In this repo**: copy an existing service block in `servers/docker-compose.yml`. Change the
   image (`ghcr.io/voidmails/<service>:${<SERVICE>_TAG:-unset}`), the healthcheck, and the
   `traefik.*` labels: replace the service name in the router/service names, set the hostname in
   `Host(...)` (built from `SITE_DOMAIN`, so it works in both environments) and the container
   port. A service without a public URL gets no labels. Open a PR; `test-templates` validates it.
3. **On the server**: copy the updated `docker-compose.yml` to `/opt/voidmails` and create the DNS
   record. Traefik picks up the labels when the service is first deployed; nothing to restart.
   Push to `dev` in the new repo to deploy staging; tag a release `vX.Y.Z` on `main` to deploy
   production.

No new pipeline is needed. If a new stack (say Go) needs its own CI, that is one new
`<stack>-ci.yml` here, released as a minor version.

## Versioning

- Releases are semver tags: `v1.0.0`, `v1.1.0`, ...
- Consumers pin the major tag `@v2`. **`v2` is moved only for non-breaking changes** (new optional
  input, bug fix, action bumps):

  ```bash
  git tag -a v2.1.0 -m "v2.1.0" && git push origin v2.1.0
  git tag -fa v2 -m "v2 -> v2.1.0" && git push -f origin v2
  ```

- **Breaking** changes get `v2.0.0` and a new `v2` tag, and consumers migrate one by one. Breaking
  means: removing or renaming an input, output or secret; making an input required; changing a
  default in a way that changes behavior; changing the image tag scheme; changing what `deploy.sh`
  expects on the server.
- Dependabot opens weekly grouped PRs for the actions used here. Merge them, then release a patch
  version and move `v2`.

## Required GitHub settings

**This repo (`ci-blueprints`)**

- Settings → Actions → General → **Access**: *"Accessible from repositories in the 'Voidmails'
  organization"*. Without it, private/internal repos cannot call these workflows.
- Settings → Actions → General → **Workflow permissions**: *Read repository contents*. Every
  workflow declares what it needs.

**Organization**

- If Actions are restricted to an allow-list, allow `actions/*`, `docker/*` and
  `subosito/flutter-action`.

**Each service repo**

- **Environments** (Settings → Environments):
  - `staging`: deployment branches limited to `dev`, with the four deploy secrets.
  - `production`: **required reviewers** and deployment branches limited to `main`, with the same
    four secrets. The `production` job waits for approval.
  - Mailserver repo: `production` only.
- **Branch rulesets on `dev` and `main`**: require a pull request and the status check **`ci-ok`**.
  Every example ends with this one gate job, so the rule is the same in every repo, and parts
  that were skipped (unchanged folder in a monorepo) don't block the merge.
- Workflow permissions: *Read repository contents* (the consumer grants `packages: write` only to
  the publish job).
- GHCR packages are created on the first push, private and linked to the repo. Give the server's
  pull account read access (package settings → Manage access) if it does not already get it from
  the repo.

## Required secrets

| Secret | Where | Value |
|---|---|---|
| `DEPLOY_SSH_KEY` | Environment `staging` and `production` of each service repo | private ed25519 key of the `deploy` user |
| `DEPLOY_HOST` | same | server IP or hostname |
| `DEPLOY_USER` | same | `deploy` |
| `DEPLOY_KNOWN_HOSTS` | same | `<DEPLOY_HOST> ssh-ed25519 AAAA...`, the server's pinned host key |
| `GITHUB_TOKEN` | automatic | GHCR push from `docker-publish.yml` |

On the server (never in GitHub): a GHCR **read-only** PAT used by `docker login`, and the
server's age private key that decrypts the app secrets. [SETUP.md](servers/SETUP.md) shows how to
create both.

## Configuration and secrets

Each service repo holds its runtime config in `deploy/<env>/`. Non-secret values go in
`values.yaml`, secrets go in `secrets.yaml`, encrypted with
[SOPS](https://github.com/getsops/sops) for the server's and every developer's age key. Images
are built once and promoted unchanged from staging to production. The config is added at deploy
time from the same commit, so code and config always roll out and roll back together.

```
backend/                                frontend/
├── .sops.yaml                          ├── web/config.json          local dev defaults
└── deploy/                             └── deploy/
    ├── staging/                            ├── staging/values.yaml  → public /config.json
    │   ├── values.yaml   plain                └── production/values.yaml
    │   └── secrets.yaml  SOPS-encrypted
    └── production/ (same)
```

| Value | Example | Lives in | Secret? |
|---|---|---|---|
| Deploy access | `DEPLOY_SSH_KEY`, ... | GitHub → service repo → Environments → secrets | yes |
| Backend secrets | `DATABASE_URL`, `JWT_SECRET` | backend repo: `deploy/<env>/secrets.yaml` (encrypted) | yes |
| Backend settings that differ per env | `CORS_ORIGIN`, `LOG_LEVEL` | backend repo: `deploy/<env>/values.yaml` | no |
| Backend settings equal in every env | `NODE_ENV`, `PORT` | `servers/docker-compose.yml` → `environment:` | no |
| Frontend settings | `apiBaseUrl`, `environment` | frontend repo: `deploy/<env>/values.yaml`, served as `/config.json` | **never**, browsers read it |
| Frontend local dev defaults | `apiBaseUrl: http://localhost:3000` | frontend repo: `web/config.json` (replaced on the server) | no |
| Domain, certificate email | `BASE_DOMAIN`, `ACME_EMAIL` | server: `/opt/voidmails/<env>.env` | no |
| Server's age key | decrypts `secrets.yaml` | server: `/home/deploy/.config/sops/age/keys.txt` | yes |

On the server, `deploy.sh` writes the decrypted result to `/opt/voidmails/env/<env>/<service>.env`
or `/opt/voidmails/config/<env>/<service>.json` on every deploy. Never edit those files by hand.
A repo without `deploy/<env>/` leaves the server's current file alone.

Never put secrets in `build-args`: they end up in the image, and anyone who can pull it can read
them. **[docs/secrets.md](docs/secrets.md)** is the developer guide: installing sops and age,
creating a key, editing secrets, and adding or removing developers.

## Rollback

**Automatic.** If the new container does not become healthy within 180 s, `deploy.sh` restores the
previous tag and the previous config, and restarts the service. The job then fails, so the bad
deploy is visible.

**Manual: redeploy an older tag.** Pick the version (production) or commit SHA (staging) you want
back.

- **From GitHub** (preferred): Actions → `ci` → open the run of that version tag (production) or
  of that commit on `dev` (staging) → *Re-run jobs* → pick the deploy job (`deploy`, or
  `backend-deploy` / `frontend-deploy` in the monorepo). A re-run reuses that run's `image-tag` and that commit's
  `deploy/<env>/` config, and production still asks for approval.
- **On the server** (if GitHub is unavailable). This only switches the image; the config stays as
  it is:

  ```bash
  ssh you@HOST
  sudo -iu deploy
  cd /opt/voidmails
  column -t deploy-history.log | tail -20     # previous tags with their result
  ./deploy.sh backend 1.1.0 production       # a version tag; on staging a commit SHA
  ```

Then fix forward with a patch release (`v1.2.1`). A version tag is never moved or reused, so
`1.2.0` always means the same image.

## Testing this repo

`test-templates.yml` runs on every PR and on `main`:

- **lint**: `actionlint` (workflows and consumer examples), `yamllint --strict`, `shellcheck`,
  `docker compose config` for both environments.
- **Release tag checks** (`examples/release-test/run-tests.sh`): a valid `vX.Y.Z` on `main` gives
  image tag `X.Y.Z`; malformed tags, tags off `main` and versions that differ from `package.json` /
  `pubspec.yaml` are rejected; branch builds keep the SHA.
- **Traefik end-to-end** (`examples/edge-test/run-tests.sh`): Traefik, the socket proxy and the
  sample apps for both environments; routing, redirects, staging headers, `config.json`, and that the
  socket proxy is read-only.
- **node-ci** against `examples/node-backend` and `examples/static-web`; **flutter-ci** against
  `examples/flutter-web`.
- **docker-publish** (`push: false`) for all three sample Dockerfiles.
- **deploy.sh end-to-end** against a local registry: first deploy, upgrade, unhealthy image with
  automatic rollback, missing tag, forced-command parsing, input validation, and SOPS config: the
  secrets reach the container exactly as written, a broken config rolls back together with the
  image, and undecryptable, plaintext, duplicate or unexpected config is rejected. The JSON config
  is public and refuses secrets.
  Run it locally with `examples/deploy-test/run-tests.sh`.

`deploy.yml` itself is only linted, because its SSH hop needs a real server. The script it runs
is tested end to end, and the first deploy to `staging` is the smoke test of the SSH connection.
