# Go URL Shortener

Run locally with [Docker + Terraform](#quick-start-local-docker--terraform) or
[Kubernetes with kind](#quick-start-local-kubernetes-with-kind).

## Quick Start (Local Docker + Terraform)

### Prerequisites

- Docker Engine or Docker Desktop, running and accessible to Terraform
- Terraform CLI (1.5.0 or newer)
- Git
- curl for the API checks

### 1. Clone the repository

```sh
git clone https://github.com/kongyim/go-url-shortener.git
cd go-url-shortener
```

### 2. Configure local environment

Create `infrastructure/local/terraform.tfvars`, using the variables declared in
`infrastructure/local/variables.tf`:

```hcl
postgres_password = "choose-a-local-development-password"
```

Do not commit `terraform.tfvars`, `.env`, or Terraform state files. Terraform
passes the API configuration into the container; a local `.env` file is not
required for this Docker workflow.

Create the local PostgreSQL data directory from the project root:

```sh
mkdir -p .local/postgres
```

### 3. Start the infrastructure

From the Terraform configuration directory:

```sh
cd infrastructure/local
terraform init
terraform plan
terraform apply
```

Review the plan before confirming the apply. Terraform builds the API image and
provisions the local Docker network, PostgreSQL, Redis, and the Go API container.
Published ports bind to `127.0.0.1`; ensure ports 8080, 5432, and 6379 are available.

Return to the project root and apply the database schema once PostgreSQL is ready:

```sh
cd ../..
docker exec go-url-shortener-postgres pg_isready -U app -d urlshortener
docker exec -i go-url-shortener-postgres \
  psql -v ON_ERROR_STOP=1 -U app -d urlshortener \
  < migrations/001_create_urls.up.sql
```

If `pg_isready` does not yet report that it is accepting connections, wait and
retry before applying the migration. Terraform does not run migrations
automatically; creating short URLs requires the `urls` table.

### 4. Verify the API

```sh
curl -i http://127.0.0.1:8080/health
```

Expected HTTP status: `200 OK`.

Create a short URL:

```sh
curl -i -X POST http://127.0.0.1:8080/shorten \
  -H "Content-Type: application/json" \
  -d '{"url":"https://example.com"}'
```

Expected HTTP status: `201 Created`.

### 5. Run Go tests

If Go is installed locally, run these checks from the project root:

```sh
go test ./...
go test -race ./...
go vet ./...
```

These checks also run through GitHub Actions on pushes to `main` and pull
requests targeting `main`.

### 6. Stop the local environment

From the project root:

```sh
cd infrastructure/local
terraform plan -destroy
terraform destroy
```

**Warning:** Terraform destroy can remove containers, networks, and
Terraform-managed storage resources. Back up any database data you want to keep
before destroying the infrastructure. The current PostgreSQL bind mount uses
`.local/postgres/` in the project root; Terraform destroy leaves that directory
and its database files on disk.

## Quick Start (Local Kubernetes with kind)

The Helm chart in `infrastructure/helm/url-shortener` deploys two API replicas,
PostgreSQL 17 with a 1 GiB persistent volume, Redis, and a schema migration Job.
Edit `values.yaml` instead of copying Kubernetes manifests for each environment.
Docker + Terraform remains a separate workflow.

### 1. Prerequisites

Install Docker, kind, kubectl, Helm 3.17+ (or Helm 4), and OpenSSL, then start Docker.
Run all commands from the repository root:

```sh
docker info
kind version
kubectl version --client
helm version
openssl version
make help
```

The defaults are cluster `url-shortener`, context `kind-url-shortener`, namespace
`url-shortener-helm`, and Helm release `shortener`. Every Kubernetes Make target
explicitly selects that context; it does not change your current context.
The chart requires kind's `standard` StorageClass.

**Existing raw-YAML deployments:** the new namespace deliberately creates a separate
database. It does not adopt or delete resources in `url-shortener`, or transfer
their data. Keep the old deployment until you have backed up and restored any data
you need. The old numbered manifests have been replaced by the chart;
`infrastructure/k8s/kind-config.yaml` remains input to kind, not kubectl.

### 2. Preview and deploy

```sh
make helm-lint
make -s helm-template > /tmp/url-shortener.yaml
make k8s-up
make k8s-status
make k8s-port-forward
```

`k8s-up` runs these steps in order, and can be run again:

1. Create the named kind cluster if absent and wait for its node.
2. Build `go-url-shortener:k8s-v1` and load it into kind.
3. Create the namespace and a database Secret if absent.
4. Run `helm upgrade --install --wait --wait-for-jobs`.

Use a **new image tag** after changing application code; rebuilding the same tag
does not change the Deployment template or restart existing Pods.

The Secret `url-shortener-db` contains `POSTGRES_PASSWORD` and `DATABASE_URL`.
The helper generates a random password without storing it in values or Helm release
history, and reuses existing credentials. Never replace the password for an existing
PostgreSQL volume without also changing the database user's password.
Keep the Secret when retaining the PVC. If the Secret is lost, restore the original
credentials before running setup again.

PostgreSQL and Redis start alongside the migration Job. The Job waits for PostgreSQL
and applies migration 001 with `ON_ERROR_STOP=1`. The API init container waits for
the `urls` table before starting HTTP. Helm waits up to five minutes for workloads
and the Job; a failed migration fails deployment. Each upgrade gets a new Job name
using the release revision, avoiding immutable Job updates. The previous Job is
removed on upgrade.

Migration 001 uses `CREATE TABLE IF NOT EXISTS`; rerunning it is safe, but it is
not a migration-version tracking system. Future schema changes need versioned
migrations and an upgrade-order strategy. `make helm-prepare` (also run by lint,
template, and deploy) copies the canonical SQL from `migrations/` into the chart's
`files/` directory so packaged charts are self-contained. Run it before packaging
and commit both files when changing the SQL.

### 3. Verify the API

Keep port-forward running, then in another terminal:

```sh
curl -i http://127.0.0.1:18080/health
curl -i http://127.0.0.1:18080/readyz
curl -i -X POST http://127.0.0.1:18080/shorten \
  -H 'Content-Type: application/json' \
  -d '{"url":"https://example.com"}'
curl -i http://127.0.0.1:18080/YOUR_SHORT_CODE
```

Expect health responses of 200, creation of 201, and a 302 redirect when replacing
`YOUR_SHORT_CODE` with the returned code. Startup/liveness use `/health`;
readiness uses `/readyz` to check PostgreSQL. Redis failures can fall back to
PostgreSQL. Port-forward connects to one Pod, not a load-balancing demonstration.
`/metrics` contains per-process JSON counters.

### 4. Configure, scale, and update

The chart layout is:

```text
infrastructure/helm/url-shortener/
├── Chart.yaml
├── values.yaml           # replicas, images, database settings, storage
├── files/                # packaged migration SQL
└── templates/            # Kubernetes resources and shared helpers
```

For example, save an override file at `/tmp/shortener-values.yaml`:

```yaml
api:
  replicaCount: 3
  image: go-url-shortener:k8s-v2
```

Then build/load that image, preview, and deploy:

```sh
make k8s-image IMAGE=go-url-shortener:k8s-v2
make helm-lint helm-template VALUES=/tmp/shortener-values.yaml
make helm-deploy VALUES=/tmp/shortener-values.yaml
```

For an image-only update:

```sh
make k8s-image IMAGE=go-url-shortener:k8s-v2
make helm-deploy IMAGE=go-url-shortener:k8s-v2
```

An explicit `IMAGE` overrides `api.image`. Otherwise the values file controls the
deployed image. Keep accepted settings in your values file and supply it on subsequent
deployments; omitted overrides return to chart defaults. Each API replica can open
up to 10 database connections. Rolling updates allow one extra Pod and zero unavailable
replicas.

Other Make variables include `KIND_CLUSTER`, `KUBE_CONTEXT`, `NAMESPACE`,
`RELEASE`, `TIMEOUT`, and `LOCAL_PORT`. Supply the same overrides for subsequent
commands. When using `k8s-up VALUES=...` with a different API image, also pass
`IMAGE=...` so the build/load step uses that same image. Use release names of at most 40 characters for the convenience targets.
Use a separate namespace and Secret for each independent database deployment.

The Secret helper assumes the default database `urlshortener`, user `app`, and
Secret `url-shortener-db`. If overriding those chart values, create your own Secret
with both required keys and a `DATABASE_URL` pointing at
`<release>-postgres:5432` in the target namespace, then use `helm-deploy`.
Database names/users/storage settings are first-install settings; changing values
does not migrate existing databases or resize StatefulSet claim templates.

For a registry deployment, publish the image and change `api.imagePullPolicy`
from `Never` to `IfNotPresent`. This chart is for local learning; production also
needs backups, TLS, access controls, and database availability planning.

### 5. History, rollback, and troubleshooting

```sh
make helm-history
make helm-rollback REVISION=1
make k8s-status
kubectl --context kind-url-shortener -n url-shortener-helm logs -l app=shortener-api -c api --tail=100
kubectl --context kind-url-shortener -n url-shortener-helm logs -l app=shortener-db-migrate --tail=100
kubectl --context kind-url-shortener -n url-shortener-helm get events --sort-by=.metadata.creationTimestamp
```

Rollback restores a release's Kubernetes configuration, not its database contents.
Keep the previous image loaded in kind. Update your values file to match the
intended rollback version before the next deploy. The current migration is
idempotent and may run again on rollback.

| Symptom | Check |
| --- | --- |
| `ErrImageNeverPull` | Build/load the exact image tag into the selected kind cluster. |
| API stuck in Init | Inspect migration logs, database credentials, and PostgreSQL readiness. |
| PVC `Pending` | Check the `standard` StorageClass and Pod/PVC events. |
| Secret errors | Check both required keys and `postgres.existingSecret`. |
| Helm timeout | Inspect Pods and Job logs; fix the cause and rerun `helm-deploy`. |
| Port-forward stops | Restart after its selected Pod is replaced. |

The migration Job has a four-minute deadline. Increasing Helm's `TIMEOUT` does not
extend that Job deadline. Failed deployments remain available for diagnosis;
there is no automatic rollback.

### 6. Cleanup and persistence

```sh
make helm-uninstall
```

This removes the release's workloads, Services, ConfigMaps, and Job.
The StatefulSet's PVC `pgdata-shortener-postgres-0` and the separately created
Secret remain. Reinstall with the same release, namespace, and credentials to
reuse the database. Redis is an ephemeral cache.

**Destructive:** delete the namespace only when you no longer need its database:

```sh
kubectl --context kind-url-shortener delete namespace url-shortener-helm
```

**Destructive:** `kind delete cluster --name url-shortener` removes the whole cluster,
including both old and new namespaces and their local database storage.
Neither command removes the separate Terraform `.local/postgres/` directory.

Helm references: [values files](https://helm.sh/docs/chart_template_guide/values_files/)
and [upgrade / waiting for Jobs](https://helm.sh/docs/helm/helm_upgrade/).


## Architecture

The application is built with Go and Gin, using PostgreSQL for persistent URL
storage and Redis as a cache-aside layer for redirects.

```mermaid
flowchart TD
    Client["HTTP Client"]
    API["Go API (Gin)"]
    Redis[("Redis Cache")]
    DB[("PostgreSQL")]
    Metrics["In-Memory Metrics (inside API)"]

    Client -->|"POST /shorten"| API
    Client -->|"GET /:shortCode"| API
    Client -->|"GET /metrics"| API

    API -->|"Redis GET / SET"| Redis
    API -->|"Insert URL / lookup on cache miss or error"| DB
    API -->|"Record hits, misses, errors and latency"| Metrics

    subgraph LocalInfrastructure["Local Docker Infrastructure (Terraform)"]
        API
        Redis
        DB
        Metrics
    end
```

### Redirect Flow (Cache-Aside)

1. A client requests `GET /:shortCode`.
2. The API checks Redis for the original URL.
3. On a **cache hit**, the API returns an HTTP 302 redirect.
4. On a **cache miss or Redis GET error**, the API queries PostgreSQL. If the URL
   exists, it attempts to populate Redis with a one-hour TTL and returns HTTP 302,
   even if the cache write fails. A missing URL returns HTTP 404; a database error
   returns HTTP 500.
5. Cache hits, misses, Redis GET errors, and Redis/PostgreSQL lookup latencies are
   recorded in thread-safe, in-memory metrics. Cache write failures are logged.

## Technical Highlights

| Area | Implementation |
| --- | --- |
| Backend | Go, Gin, RESTful API |
| Persistent Storage | PostgreSQL with repository abstraction |
| Caching | Redis cache-aside, 1-hour TTL |
| Reliability | Graceful shutdown with SIGINT/SIGTERM and a 10-second timeout |
| Concurrency | Atomic metrics and Go race-detector checks in CI |
| Observability | `GET /metrics` with cache hit rate and average lookup latency |
| Performance | Reproducible cache-hit/cache-miss benchmarks reporting average, p50 and p95 HTTP latency |
| Infrastructure | Multi-stage Docker build, Terraform-managed local containers/network, and a Helm chart for kind |
| CI | GitHub Actions: Go tests, race detector, `go vet`, and Docker image build |

### Engineering Decisions

**Redis cache-aside:** PostgreSQL remains the source of truth. Cache misses fall
back to PostgreSQL and repopulate Redis, so Redis is not required to hold the
complete URL dataset. Redis errors also fall back to PostgreSQL.

**Graceful shutdown:** The HTTP server handles termination signals and allows
in-flight requests to finish within a bounded shutdown timeout before falling
back to connection closure.

**Concurrency-safe metrics:** Atomic counters support concurrent HTTP requests
without data races. Metrics are process-local and reset when the API restarts.

**Reproducible benchmarking:** Scripts compare end-to-end HTTP latency for
cache-hit and cache-miss paths. Results are workload-specific and should not be
interpreted as isolated Redis-versus-PostgreSQL performance.

**Local-first infrastructure:** Docker and Terraform provide a reproducible local
development environment without requiring a paid cloud account.

## Development commands

Copy `.env.example` to `.env` for local configuration and update the database
credentials to match your PostgreSQL container. The API uses `godotenv.Load()` at
startup to load `.env` from the current working directory, with both `make run`
and `go run ./cmd/api`. Existing environment variables take precedence over values
in `.env`. A missing `.env` is allowed; other loading errors stop startup.
Use `KEY='value'` assignments. `.env` is ignored by Git.

The API uses Redis at `REDIS_ADDR` (default `localhost:6379`) to cache short-code
lookups for one hour. Successful URL creation also populates the cache. Redirects
fall back to PostgreSQL on a cache miss or Redis error; cache write failures do
not fail requests. Each cache operation has a 200 ms timeout with retries disabled.
PostgreSQL remains the source of truth. Tests use a mock cache and do not require
a running Redis server.

- `make help` lists the Docker and Helm workflows.
- `make k8s-up` builds and deploys the Helm chart to kind (see the Kubernetes quick start).
- `make run` starts the API.
- `make test` runs all Go tests.
- `make terraform-init` initializes Terraform in `infrastructure/local`.
- `make terraform-plan` previews infrastructure changes.
- `make terraform-apply` creates the local PostgreSQL data directory and applies infrastructure changes.
- `make migrate-up` creates the `urls` table using migration 001.
- `make migrate-down` drops the `urls` table and its data using migration 001.

Migration commands require the `go-url-shortener-postgres` Docker container to be
running. They execute the specified SQL files directly and do not track migration
history; running `make migrate-up` again skips creation if the table already exists.

PostgreSQL stores its data in `.local/postgres/`, which is
ignored by Git and mounted at `/var/lib/postgresql/data` in the container.
When running Terraform directly, create this directory before applying.
The database files persist across container recreation and `terraform destroy`;
removing `.local/postgres/` deletes that local database.

## Performance Benchmark

Measured on **16 November 2026 at 15:31 UTC** using `cmd/lookupbench` on
macOS ARM64 with Go 1.27.3. PostgreSQL 16.16 and Redis 7.4.12 ran in local Docker
containers accessed through their published localhost ports. The `urls` table
contained **2 rows**.

### Method

The benchmark selects one existing URL and compares
`URLRepository.GetByShortCode` with a Redis cache hit returning the same original
URL. Redis uses a unique temporary key, removed when the benchmark finishes and
given a 10-minute fallback TTL. PostgreSQL data is not modified.

Each backend receives **100 unmeasured warm-up lookups**, then **5,000 measured
lookups**, with one operation in flight at a time. Each iteration measures both
backends, alternating which runs first. Connection setup and Redis seeding are
excluded; each sample includes the client call, response decoding, and a returned
URL check. Redis samples also include creation and cancellation of its 200 ms
timeout context. A failed lookup aborts the run rather than being omitted.

Average is the arithmetic mean. p50 and p95 use the nearest-rank method over each
backend's 5,000 samples. These are client-side lookup durations, not HTTP response
times or server-only query execution times.

### Results

| Lookup | Average (ms) | p50 (ms) | p95 (ms) |
| --- | ---: | ---: | ---: |
| PostgreSQL SELECT | 0.118301 | 0.117625 | 0.131709 |
| Redis GET (cache hit) | 0.120851 | 0.119917 | 0.132833 |
| Speedup: PostgreSQL / Redis | 0.979× | 0.981× | 0.992× |

Speedup ratios are dimensionless and computed from unrounded measurements.
A ratio above 1 means Redis was faster; below 1 means Redis was slower.

### Interpretation

Redis did **not** improve lookup latency in this run: its average was about 2.2%
higher than PostgreSQL's, with slightly higher p50 and p95 as well. Both backends
averaged roughly 0.12 ms. This result does not establish a meaningful performance
difference across repeated runs.

A cache hit still avoids a PostgreSQL lookup in the application. That can reduce
database read traffic, but this benchmark does not measure throughput or prove
an improvement under load. The PostgreSQL measurement is a direct repository
lookup; it does not include the Redis GET miss or subsequent SET that the API's
cache-miss path performs.

### Limitations

- This is one local run with concurrency 1, a two-row table, and repeated reads of
  one URL. It does not represent a large dataset, mixed traffic, or contention.
- Connections are warmed and reused. PostgreSQL's repeated lookup can benefit
  from its own buffers and OS caching; this is not a cold-disk comparison.
- Local Docker networking, client overhead, and host scheduling contribute to
  the measurements. No confidence intervals or repeated-run analysis were used.
- The Redis key is benchmark-specific and longer than a normal short-code key.
  PostgreSQL returns a full URL row, while Redis returns only the original URL.
- HTTP routing, middleware, redirects, cache misses, cache writes, failures, and
  URL creation are excluded. These results are not end-to-end API latency or a
  load test.
- `/metrics` exposes cumulative counts and average lookup latency, not p50 or
  p95. The percentiles above come from individual benchmark samples.

### Reproduce

Start PostgreSQL and Redis, apply the schema with `make migrate-up` if needed,
and ensure the database contains at least one URL. Set `DATABASE_URL` and
`REDIS_ADDR` in `.env` (Redis defaults to `localhost:6379`), then run:

```sh
go run ./cmd/lookupbench -samples 5000 -warmup 100
```

The command prints JSON measurements and speedup ratios. It connects directly to
the backends, so the HTTP API does not need to be running. Results will vary by
environment and run.

### Running Both HTTP Benchmarks Automatically

Start the API at `http://localhost:8080`, PostgreSQL (with the `urls` table), and
the `go-url-shortener-redis` container. The command requires Bash, curl, jq, Docker,
and awk; Redis CLI must be available inside the Redis container.

```sh
./scripts/benchmark.sh
```

This creates a short URL for `https://example.com` using `POST /shorten`, requires
HTTP 201 and a valid `shortCode`, then runs the cache-hit and cache-miss benchmarks
with that same code. It prints the report only after both benchmarks succeed.
Results are staged in a temporary directory; the project-root `cache-hit.txt` and
`cache-miss.txt` files are replaced only after both benchmarks and report validation
succeed. An earlier failure stops the workflow and preserves previous results.

The wrapper validates `/metrics` before and after each phase. Cache Hit must add
101 hits and no misses or PostgreSQL lookups (including warm-up). Cache Miss must
add one hit for preflight, 100 misses, and 100 PostgreSQL lookups. Both phases must
add 101 Redis GETs and zero cache errors. Missing or invalid metrics, or unexpected
counter changes, stop the workflow before publishing results. Run against one API
process with no other traffic or restarts: these are global counters, not per-URL
traces. The standalone collection scripts do not automatically verify counters.
Both collectors reject zero, negative, and malformed latency samples.

Each run creates one PostgreSQL URL record, which is retained even if a later step
fails. Successful creation also populates Redis. Redirect destinations are not
visited. The individual scripts below remain available for manual runs.

### Reproducing the Cache Hit Benchmark

Start the API, PostgreSQL, and Redis services, then create a short URL using
`POST /shorten`.

Run the benchmark from the project root using the returned short code:

```sh
./scripts/benchmark-hit.sh YOUR_SHORT_CODE
```

The script warms up the cache, performs 100 sequential HTTP GET requests, verifies
HTTP 302 responses, and saves the observed request durations (in seconds) to
`cache-hit.txt`. The output file is replaced only after all 100 requests succeed. A failed run
removes its temporary samples and preserves any previous output. Redirects are
not followed.

Check `GET /metrics` before and after running the script to confirm the requests
were served from Redis without additional PostgreSQL lookups. With an already
cached URL and no other traffic, `hits` and `redisGetCount` should each increase
by 101 (one warm-up plus 100 measured requests), while `postgresLookupCount`
stays unchanged. A 302 response alone does not prove a cache hit because the API
can fall back to PostgreSQL.

This script measures HTTP request latency using a separate curl invocation for
each request. It is a separate benchmark from the direct backend lookups reported
above; the results table was not generated by this script.

### Reproducing the Cache Miss Benchmark

**Prerequisites:** Docker, the Redis container (`go-url-shortener-redis`) with
Redis CLI available inside it, PostgreSQL, and the Go API must be running.

Run the benchmark from the project root using an existing short code:

```sh
./scripts/benchmark-miss.sh YOUR_SHORT_CODE
```

The script first verifies the short URL with an unmeasured preflight request,
then performs 100 sequential HTTP GET requests. Before each measured request,
it removes the corresponding Redis key and verifies that the key is absent.

Only successful HTTP 302 responses are recorded; the script stops on a failed
request. Request durations are saved in seconds to `cache-miss.txt`. The output
file is replaced only after all 100 requests succeed; a failed run removes its
temporary samples and preserves any previous output. Redirects are not followed. Redis key deletion and absence
checks are outside the measured HTTP request duration.

Verify the cache miss and PostgreSQL lookup counter increments using
`GET /metrics` before and after running the script. With healthy services and no
other traffic, the measured requests should add 100 to both `misses` and
`postgresLookupCount`. The preflight request adds one more cache lookup and may
also add one miss and PostgreSQL lookup if the URL was not already cached.

This method is intended for local, sequential benchmarking. It does not
guarantee cache misses if other requests concurrently repopulate the same Redis
key. It measures the cache-miss HTTP path, including Redis GET, PostgreSQL lookup,
and Redis SET, rather than a PostgreSQL-only baseline.

### Generating the Benchmark Report

After running both benchmark scripts, generate the summary report from the
project root:

```sh
./scripts/benchmark-report.sh
```

The script requires exactly 100 positive numeric samples in each of
`cache-hit.txt` and `cache-miss.txt`, with one value per line and a positive cache
hit average. Invalid or incomplete inputs fail without printing a report. Since
failed benchmark runs preserve previous results, confirm both runs completed
successfully before generating a new comparison.

The script calculates:

- Average HTTP response latency
- Median latency (p50)
- p95 latency using the nearest-rank method
- Average latency ratio between uncached and cached redirects (Cache Miss / Cache Hit)

All latency values are reported in milliseconds. The latency ratio is
dimensionless.

The comparison measures the application-level redirect paths under local,
sequential HTTP requests. It does not represent a standalone Redis versus
PostgreSQL benchmark.

## Formatting

Format Go files with `gofmt` and Terraform files with
`terraform -chdir=infrastructure/local fmt`. In VS Code, install the recommended
extensions listed in `.vscode/extensions.json` for editor formatting support.
