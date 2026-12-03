# DevSecOps : Netflix Clone CI-CD with Monitoring | Email

## Step 1: Prepare the Infrastructure

Part of the Netflix DevSecOps pipeline project, adapted from AWS to a Proxmox homelab.

### Goal

Replace "launch a T2.large EC2 instance" with right-sized, isolated LXC containers on a resource-constrained Proxmox node, with a restore point before anything is installed.

### Environment

| Item | Value |
|---|---|
| Node | `pve1`, Proxmox VE 9.2.11 |
| CPU | Intel i3-2375M, 4 threads at 1.5 GHz |
| RAM | ~7.6 GiB total |
| Disk | ~82 GiB (about 15 GiB used at start) |

### Design

One container per role instead of one large instance:

| CT | Role | RAM | Cores | Notes |
|---|---|---|---|---|
| 302 `jenkins-master` | Jenkins controller | 1 GB | 1 | Orchestrates only; executors will be set to 0 |
| 303 `jenkins-agent` | Docker, Trivy, Node.js, builds | 2 GB | 2 | Needs `nesting` + `keyctl` for Docker |
| 304 `sonarqube` | SonarQube | 2.5 GB | 1 | Embedded Elasticsearch needs the memory; can be stopped when not scanning |

Total is about 5.5 GB, so the full pipeline plus the k3d cluster cannot run at once. The k3d cluster is started only for the deploy stage.

### Key concepts

- **LXC vs VM:** a container shares the host kernel, so overhead is far lower than a VM. The trade-off is that kernel-level settings belong to the host.
- **Unprivileged containers:** root inside maps to a high, harmless UID on the host. A container escape does not yield root on Proxmox. All three containers stay unprivileged.
- **Docker inside LXC:** requires `nesting` (to create its own namespaces/cgroups) and `keyctl` (runc uses keyring syscalls that unprivileged LXC blocks by default).
- **Least privilege:** only the container that runs Docker gets nesting/keyctl.
- **Snapshots:** taken before installing anything so each container can be rolled back to a clean state.

### Steps taken (Proxmox web UI)

1. Reviewed node summary: RAM, CPU, disk headroom.
2. Checked CT 302 and CT 303 Options: both unprivileged, `nesting=1`.
3. Enabled `keyctl` on CT 303 (Options > Features).
4. Created CT 304 `sonarqube` with 2.5 GB RAM and 1 core.
5. Took a snapshot of each container as a clean baseline.

### Challenges and solutions

| Challenge | Solution |
|---|---|
| Only ~5.5 GB of RAM available for the whole pipeline | Split by role with hard memory limits; stop SonarQube and the k3d cluster when not needed |
| Docker fails in unprivileged LXC with permission errors | Enable `nesting` and `keyctl` on the Docker host container only |
| Slow, dual-core CPU | Avoid running scans, builds and backups at the same time |
| A running backup competes for disk I/O | Wait for backups to finish before heavy installs |


# Step 2: Install Jenkins, Docker, Trivy and SonarQube

Part of the Netflix DevSecOps pipeline project, adapted from AWS to a Proxmox homelab.

## Goal

Install the CI/CD and security tooling across the three LXC containers from Step 1, using vendor-supported methods and pinned versions.

## Result

| CT | Role | Installed |
|---|---|---|
| 302 `jenkins-master` | Controller | Jenkins LTS (OpenJDK 21), heap capped at 512 MB |
| 303 `jenkins-agent` | Build agent | Docker CE + Compose plugin, Trivy (pinned and held) |
| 304 `sonarqube` | Code quality | Docker CE, SonarQube Community Build + PostgreSQL 17 via Compose |

## What was done

1. **Host kernel setting.** SonarQube's Elasticsearch needs a high `vm.max_map_count`. This is a host-level setting shared by all LXC containers. The Proxmox host already reported 1048576, so no change was needed.
2. **Docker in CT 304 and CT 303** from Docker's official apt repository (signed key, `.sources` format). Both containers are unprivileged with `nesting` and `keyctl` enabled.
3. **SonarQube** from `docker-compose.yml`: PostgreSQL with a healthcheck, SonarQube waiting on it, named volumes, explicit JVM heap sizes, generated DB password kept in a `chmod 600` `.env` file. Version `26.11.0.134175-community` is the version to pin instead of the moving `community` tag.
4. **Jenkins LTS** from the official apt repository using the current 2026 signing key, with Java installed first. Heap capped via a systemd drop-in (`-Xmx512m`).
5. **Trivy** installed on the agent, version pinned and held with `apt-mark hold`. Verified with a scan of `alpine:3.20`.

## Concepts learned

- **LXC shares the host kernel.** Kernel tunables like `vm.max_map_count` belong to the host; Docker needs `nesting` and `keyctl` to work inside an unprivileged container.
- **Least privilege:** only the container that runs Docker gets those features. All containers stay unprivileged.
- **Pin and verify.** Floating tags (`latest`, `community`) and unpinned packages mean upgrades happen when you didn't choose them.
- **Controller vs agent.** The controller schedules and stores credentials; builds run elsewhere (executors on the built-in node set to 0).
- **Reading a Trivy report.** Each row gives the package, CVE, severity, installed version and fixed version. A fixed version means the remedy is to update the package or rebuild on a newer base image.

## Challenges and solutions

| Challenge | Cause | Solution |
|---|---|---|
| SonarQube native ZIP install was my first suggestion | SonarSource has deprecated ZIP installs; Docker or Helm are the supported routes | Switched to Docker Compose |
| 2.5 GB RAM is below SonarQube's recommended minimum | Three JVMs (web, compute engine, Elasticsearch) plus PostgreSQL | Explicit heap limits; raising CT 304 to 3 GB with swap recommended; keep the k3d cluster stopped while SonarQube runs |
| Embedded database unsuitable | SonarQube's default H2 database is for testing only | PostgreSQL in the same Compose project |
| `cd /opt/sonarqube` failed | Files were created as a non-root user in a different folder | `docker compose ls` shows the real project path |
| Old Jenkins tutorials fail on `apt update` | The 2023 signing key expired in March 2026 | Use `jenkins.io-2026.key` |
| Trivy supply-chain incident (March 2026, CVE-2026-33634) | Release v0.69.4 and Docker images 0.69.5/0.69.6 were malicious | Install a post-incident version, pin it, `apt-mark hold`; never use floating tags for security tools |
| `gpg: no valid OpenPGP data found` | `aquasecurity.github.io` refused connections from the container (likely IPv6/Pages blocking on the hotspot network), and `wget -q` hid the error | Diagnosed with `curl -sS` and exit codes; installed the `.deb` from GitHub Releases or forced IPv4 |
| Trivy DB download failed at 59% | ~139 MB at ~280 KiB/s exceeds the default 5-minute timeout | `trivy image --download-db-only --timeout 30m` in the background, then `--skip-db-update` for scans |

## Debugging habits worth keeping

- Don't use silent flags while diagnosing: `curl -sS`, and print `$?`.
- Use `-f` with curl so a 404 fails instead of saving an error page.
- Prefer checking the real state (`docker compose ls`, `systemctl status`, `trivy --version`) over assuming.

## First scan finding (alpine:3.20)

Trivy reported a HIGH vulnerability in `musl` (installed 1.2.5-r3, fixed in 1.2.5-r4). It is the intended DevSecOps loop: scan, see a fixed version exists, rebuild on an updated base image. A pipeline gate would use `--severity HIGH,CRITICAL --ignore-unfixed --exit-code 1`.


# Step 3: TMDB Key, Repo Hygiene and the First Image Build

Part of the Netflix DevSecOps pipeline project, adapted from AWS to a Proxmox homelab.

## Goal

Store the TMDB API key safely, get the application repo into a clean state, and build the app's Docker image on the Jenkins agent.

## Result

A Jenkins freestyle job (`netflix-docker-build-test`) runs on the agent (CT 303), checks out the fork, injects the TMDB key as a masked credential, builds the image with BuildKit and finishes `SUCCESS`. The image is about 107 MB on disk.

## What was done

1. **TMDB key** stored as a Jenkins credential (kind: Secret text, ID `tmdb-api-key`). Only the v3 API key is stored; the v4 read token is not needed.
2. **`tmdb-key-test` job** (restricted to the agent, key bound via "Use secret text(s)") proved three things: the binding works, Jenkins masks the value in logs, and the agent can reach `api.themoviedb.org`.
3. **Repo layout clarified.** The guide repo (`DevOps-Projects`, project 09) only holds a README and a sample Jenkinsfile. The application is a separate repo (Vite + TypeScript + MUI), forked to my own GitHub account.
4. **Dockerfile hardened** (multi-stage; Node 22; `yarn install --frozen-lockfile`; key supplied through a BuildKit secret mount; runtime image `nginx-unprivileged` on port 8080; `nginx.conf` with SPA fallback).
5. Added `.dockerignore` and `.gitignore`; removed stray files from the repo.
6. **Agent prepared:** `git` installed for checkouts; `docker-buildx-plugin` installed for BuildKit.

## Concepts learned

- **Secrets belong in the credential store, never in the repo or the Jenkinsfile.** Jenkins injects them at run time and masks them in logs.
- **Masking is string matching only.** If a script transforms the secret (base64, split), the masked form no longer matches and leaks.
- **A front-end key cannot stay secret.** The TMDB key is compiled into JavaScript every visitor downloads. Accepted for a free, revocable key; the production fix is a small backend proxy.
- **Multi-stage builds:** the final image holds only nginx and the compiled files, not Node, source or `node_modules`.
- **`--build-arg` vs BuildKit secrets.** In a multi-stage build the final image history does not contain the build stage's `ARG` (I initially overstated this). The remaining exposures are build logs, process lists and the build stage's cache on the agent. A secret mount is the correct mechanism and a modest hygiene gain.
- **Non-root runtime:** `nginx-unprivileged` runs as a normal user and listens on 8080, so later steps use `-p 8081:8080` and `targetPort: 8080`.
- **Controller vs agent:** checkout and build both run on the agent.

## Challenges and solutions

| Challenge | Cause | Solution |
|---|---|---|
| Guide's Jenkinsfile had a TMDB key typed into `docker build` | Hardcoded secret in a public repo | Never reuse it; use the Jenkins credential |
| Looked for a Dockerfile in the guide repo | The guide repo only holds instructions; the app is a separate repo | Fork the app repo and work there |
| SonarQube database password committed to the app repo (`.env`, `docker-compose.yml` copied in) | Files from the SonarQube host ended up in the repo | Rotated the password with `ALTER USER` (changing `.env` alone does not change an existing database), recreated the containers, deleted the files, added `.gitignore` |
| `service "db" is not running` | Compose commands were run in a folder where the stack was not up | `docker compose ls -a` to find the real project; start only `db` for the rotation |
| `unknown flag: --secret` | Legacy Docker builder; buildx plugin missing | `apt install docker-buildx-plugin` |
| `EAI_AGAIN registry.yarnpkg.com` during `yarn install` | Intermittent DNS lookup failures under parallel downloads on a hotspot link; CT 303 resolves through Tailscale MagicDNS (`100.100.100.100`) | Fewer parallel downloads (`--network-concurrency 2`), long `--network-timeout`, retry loop in the Dockerfile |
| `ENOENT ... .yarn-metadata.json` in the yarn cache | A half-written cache entry from an earlier failed attempt, trusted by a later retry | Cache mount for resumable downloads plus `yarn cache clean` between attempts; the loop still fails the build if all attempts fail |
| Typo: `docker build` with no path | Missing build context (`.`) | Always pass the context |

The root cause of the intermittent DNS failures is not fully proven; the mitigation targets the symptom.

## Debugging habits worth keeping

- Read the failing line, not the whole log: the real error is usually in the last 20 lines before `Finished: FAILURE`.
- Separate network errors (`EAI_AGAIN`) from filesystem errors (`ENOENT`); they need different fixes.
- Do not let a retry loop hide a final failure; exit non-zero when all attempts fail.
- Prefer `.dockerignore` and `.gitignore` early; a secret in git history is permanent.

# Step 4: SonarQube Integration with Jenkins

Part of the Netflix DevSecOps pipeline project, adapted from AWS to a Proxmox homelab.

## Goal

Run static code analysis (SonarQube) from a Jenkins job on the agent, and get the quality-gate result back to Jenkins through a webhook.

## Result

| Item | Value |
|---|---|
| SonarQube | Community Build v26.11.0.134175 (Docker, CT 304) |
| Jenkins server entry | `sonar-server`, `http://192.168.20.31:9000`, token credential `sonar-token` |
| Scanner tool | `sonar-scanner` (installed automatically from Maven Central onto the agent; CLI 8.5.0.16571) |
| Webhook | `jenkins` to `http://192.168.20.32:8080/sonarqube-webhook/`, no secret; last delivery succeeded |
| First analysis | `ANALYSIS SUCCESSFUL`, about 1 min 8 s on the agent |
| Dashboard | Quality gate **Passed**; about 3.1k lines; Security A (0 issues); Reliability C (2 issues); Maintainability 1 issue; Coverage 0.0%; Duplications 0.0% |

## What was done

1. Generated a SonarQube token and stored it in Jenkins as Secret text (`sonar-token`).
2. Installed the SonarQube Scanner plugin; configured the server (`sonar-server`) and the scanner tool (`sonar-scanner`). Names match what the guide's Jenkinsfile expects.
3. Created the `jenkins` webhook in SonarQube pointing at Jenkins' `/sonarqube-webhook/` endpoint.
4. Proved the integration with a standalone freestyle job (`sonar-analysis-test`) before writing any pipeline, using the properties `sonar.projectKey=Netflix`, `sonar.projectName=Netflix`, `sonar.sources=src`.

## Concepts learned

- **Analysis is asynchronous.** The scanner uploads a report and exits; SonarQube processes it afterwards. `ANALYSIS SUCCESSFUL` means the scanner finished, not that the quality gate is known.
- **The webhook closes the loop.** When processing finishes, SonarQube calls Jenkins so `waitForQualityGate` can return the result without polling.
- **Quality gate vs issues.** A gate can pass while issues remain (here 2 reliability and 1 maintainability issue). The gate judges specific conditions, mostly on new code.
- **Coverage is 0% because the project has no tests.** The default gate's coverage condition applies to new code, so a gate that passes today may fail once new code appears. Decide this deliberately rather than loosening the gate silently.
- **SonarQube blocks webhooks to private addresses by default** (an SSRF protection). Depending on version there is an allow-list setting or an on/off validation setting. Know which one you used.
- **Token handling:** tokens are shown once, have expiry dates, and live only in the Jenkins credential store.
- **Scanner JS/TS analysis runs a separate Node.js process** (the "bridge"); on a small agent this is the part that needs memory.

## Challenges and solutions

| Challenge | Cause | Solution |
|---|---|---|
| `HTTP 401 Unauthorized` from the scanner | SonarQube rejected the token the scanner sent, even though a direct `curl` test with the stored credential returned `{"valid":true}` and HTTP 200 | Generated a fresh token in SonarQube and updated the Jenkins credential (see note below) |
| `Failed to start the bridge server (300s timeout)` | The JS/TS analyzer's Node.js process did not start in time on a 2 GB, dual-core agent; memory/CPU starvation was the leading suspect | Raised CT 303's memory and swap in Proxmox; the analysis then completed (see note below) |
| `-Dsonar.organization=Netflix` in the command | That property belongs to SonarCloud and is ignored by a self-hosted server | Removed from the analysis properties |
| Webhook to a private address can be rejected ("Invalid URL ... site-local") | SonarQube validates webhook targets by default | Applied the fix in Administration > Configuration > General settings > Security > Webhooks (allow-list the Jenkins address, or turn validation off); delivery now succeeds |

### Notes on the fixes

- **401:** a fresh token fixed it. The earlier direct `curl` test had passed with the stored credential, so the exact cause (a stale or wrongly scoped token, or the server entry using a different credential) was not proven. The old token should be revoked.
- **Bridge timeout:** raising CT 303's memory and swap fixed it, which supports the memory-starvation explanation. Record the new values here: memory 3072MB, swap 1024MB.
- **Webhook setting:** which option was used matters for security. disabling validation removes the protection entirely.
## Debugging habits worth keeping

- Test a credential outside the tool that uses it (a standalone `curl` job) to split "bad token" from "token not being sent".
- Jenkins masks secrets as `****`, so a masked `-Dsonar.token=********` in the command line proves the token is being passed.
- A generic error message ("a supported version of Node.js is required") can hide a different cause; read the lines above it.

# Step 5: The First Real Pipeline (Jenkinsfile in the repo)

Part of the Netflix DevSecOps pipeline project, adapted from AWS to a Proxmox homelab.

## Goal

Combine the pieces proven separately (checkout, SonarQube analysis, quality gate, Trivy, Docker build) into one pipeline defined in a `Jenkinsfile` stored in the application repo.

## Result

Job `netflix-pipeline` (Pipeline script from SCM, branch `main`, script path `Jenkinsfile`) ran on the agent and finished **SUCCESS** on build #1. The SonarQube quality gate showed **Passed** with server-side processing **Success**, and the build archived `trivy-fs.txt` (about 27 KiB).

## Stages

| Stage | What it does |
|---|---|
| Checkout | `checkout scm`: builds the exact commit the pipeline definition came from |
| SonarQube Analysis | `withSonarQubeEnv('sonar-server')` runs the `sonar-scanner` tool with a capped Java heap and Node heap |
| Quality Gate | `waitForQualityGate abortPipeline: true` inside a 10-minute timeout; a failed gate stops the build |
| Trivy FS Scan | Scans the source tree and lockfile for HIGH/CRITICAL vulnerabilities using the cached database (`--skip-db-update`); report only (`--exit-code 0`) for now |
| Docker Build | Builds `netflix:<BUILD_NUMBER>` with the TMDB key injected as a BuildKit secret from the `tmdb-api-key` credential |

Pipeline options: label-restricted agent, one build at a time, 60-minute overall timeout, only the last 10 builds kept, `trivy-*.txt` archived after every run.

## Design decisions (and why)

- **Pipeline as code in the app repo:** one commit changes code and pipeline together; the guide's separate Jenkinsfile stays a reference.
- **Agent label instead of `agent any`:** builds must not run on the controller.
- **Enforced quality gate:** the gate can now actually stop a build. Coverage is 0% (no tests), so the gate may start failing once new code exists; decide that deliberately.
- **Trivy is report-only for now:** first learn the baseline, then enforce. This is temporary.
- **Cached Trivy DB:** a refresh costs about 8 minutes on this connection, so builds use `--skip-db-update` and the DB is refreshed separately.
- **Image tagged with the build number:** reproducible, unlike `latest`.
- **No Node installed on the agent:** the Dockerfile compiles the app inside its own build stage.

## Concepts learned

- A Jenkinsfile stored in the repo makes the pipeline reviewable and versioned.
- Quality gate stage: the scanner returns immediately, SonarQube finishes later, and the webhook lets Jenkins wait for the verdict.
- A filesystem scan (`trivy fs`) examines the dependency tree used to build the app, including build-time tools. An image scan examines what actually ships. They answer different questions.
- Report-only first, enforce later is a normal way to introduce a security gate without blocking everything on day one.

## Challenges

The pipeline passed on its first run, because each piece had been proven separately beforehand (smoke-test jobs for the agent, TMDB key, image build, and SonarQube analysis). That is the main lesson: debug components in isolation, then combine.

# Step 6: Image Scan, Registry Push and OWASP Dependency-Check

Part of the Netflix DevSecOps pipeline project, adapted from AWS to a Proxmox homelab.

## Goal

Scan what the pipeline builds, gate on fixable critical problems, publish the image to the local registry, and add OWASP Dependency-Check as a second opinion on dependencies.

## Result

- The pipeline scans the built image with Trivy, **fails on any fixable CRITICAL**, and only then pushes `192.168.20.90:5000/netflix:<build number>`.
- Dependency-Check runs against a cached NVD database and publishes its results in Jenkins (it reported no vulnerabilities; see "What Dependency-Check actually contributed").
- Pipeline stage order: Checkout, SonarQube Analysis, Quality Gate, Trivy FS Scan, Install Dependencies (for scanning), OWASP Dependency-Check, Docker Build, Trivy Image Scan, Push to Registry.

## Findings

| Scan | Target | Result |
|---|---|---|
| Trivy filesystem | `yarn.lock` | 23 HIGH, 0 CRITICAL, all with fixes. Seen in the report: `@remix-run/router` 1.4.0 (fixed in 1.23.2) and `@xmldom/xmldom` 0.8.6 (fixed in 0.8.12 and later) |
| Trivy image (first baseline) | `netflix:3`, alpine 3.24.2 | 20 fixable findings (15 HIGH, 5 CRITICAL), all in OS packages of the nginx base image: `brotli-libs`, `curl`/`libcurl`, `libexpat` and others |
| Dependency-Check | node_modules scan against the NVD cache | No vulnerabilities found (see below) |

## What was done

1. **Trivy filesystem scan** gained the secret scanner explicitly (`--scanners vuln,secret`).
2. **Trivy image scan** added after the build and before the push. It runs twice: a report pass (HIGH and CRITICAL, written to `trivy-image.txt`, never fails) and an enforcing pass (fixable CRITICAL only, `--exit-code 1`).
3. **`docker build --pull`** so every build checks for a fresh base image.
4. **Registry push** of a build-number tag to the plain-HTTP registry; the agent's `daemon.json` already trusted it via `insecure-registries`.
5. **Cleanup in `post`**: remove the build's image tags from the agent; archive the scan reports.
6. **Dependency-Check**: plugin and tool `DP-Check` (version 12.1.0 or newer is required), NVD API key stored as the `nvd-api-key` credential, a separate one-off job `dc-db-update` that filled `/home/jenkins/dc-data` (about 14 minutes), and a pipeline stage that scans with `--noupdate` against that cache. Dependencies are installed for scanning by running `yarn install --ignore-scripts` inside the `node:22-alpine` image, so no Node is installed on the agent.

## Concepts learned

- **Scan layers separately.** Source dependencies and the image's OS packages are different problems found by different scans.
- **`docker build` does not refresh a base image it already has.** A moving tag like `stable-alpine` goes stale on the agent unless you use `--pull`.
- **`--ignore-unfixed`** keeps a gate achievable: it only reports problems with an available fix.
- **Order stages so a failed gate prevents publishing.** The scan runs before the push.
- **Report first, then enforce.** Gate only on CRITICAL for now; HIGH is still too noisy.
- **Cache vulnerability databases and update them separately** (Trivy and Dependency-Check) to keep builds fast and avoid API rate limits on a slow link.
- **A clean result is not proof of safety.** A scanner that cannot match anything reports zero.

## What Dependency-Check actually contributed

Dependency-Check reported "No Vulnerabilities Found" for a project that Trivy found 23 HIGH issues in. It had scanned the installed packages (a large dependency count) but found no matches, because its useful JavaScript analyzers (npm and yarn audit) were disabled: there is no `yarn` on the agent, and the extra network calls suffer the same DNS flakiness as the rest of the setup. Without them it falls back to matching CPE names against the NVD, which fits npm packages poorly. Conclusion: in this project it adds little beyond Trivy, so it stays non-gating, and its result must not be read as "no vulnerable dependencies".

## Challenges and solutions

| Challenge | Cause | Solution |
|---|---|---|
| Jenkins showed the Dependency-Check HTML report as raw source | Jenkins serves archived HTML under a strict Content-Security-Policy that blocks inline scripts and styles | Use the native "Dependency-Check Results" page, or download the file and open it locally; do not weaken the policy |
| Image scan reported 20 fixable findings | The agent kept reusing an old copy of the moving `stable-alpine` base tag | `docker build --pull` |
| Dependency-Check could find nothing on a yarn project built in Docker | No `node_modules` in the agent workspace | Install dependencies in a throwaway Node container into the workspace, scan, then delete `node_modules` |
| Risk of NVD rate limits and very slow first updates | Dependency-Check uses the rate-limited NVD API; the agent's link is slow | NVD API key, a separate update job, scans with `--noupdate` |




# Step 7: Image Hardening, a Documented Exception and the Docker Smoke Test

Part of the Netflix DevSecOps pipeline project, adapted from AWS to a Proxmox homelab.

## Goal

Get the built image past the Trivy CRITICAL gate without weakening the gate, publish it, and prove it actually runs.

## Result

Build #12 finished **SUCCESS**: the enforcing Trivy scan reported 0 findings (with four documented exceptions suppressed), the image was pushed, the Docker smoke test passed, and the Netflix clone loaded in the browser at port 8081 on the agent, showing hero content fetched from TMDB.

## What happened

| Build | Outcome |
|---|---|
| #7 | Gate failed: 5 fixable CRITICAL in the alpine 3.24.2 base (`brotli-libs` 1.2.0-r1, and four nginx issues in 1.30.6-r1). Push correctly skipped |
| next | `RUN apk upgrade --no-cache` (as root, then back to `USER 101`) fixed `brotli-libs`; the four nginx findings remained |
| #12 | Dockerfile back to the working `apk upgrade`; the four nginx CVEs listed in `.trivy-exceptions`; gate passed; pushed; smoke test passed |

## Evidence behind the exception

- `apk policy nginx` inside the image: the installed nginx is `1.30.6-r1` (known only from the local package database, not from any repository). Alpine's `v3.24/main` repository offers `1.30.8-r1`.
- `nginx -T` showed a single `listen 8080;` line. No `http2`, `http3`, `quic`, `mail` or `stream` configuration is present (the `quic` hit on one line was the `video/quicktime` MIME type).
- The four CVEs concern the mail proxy, HTTP/3 and HTTP/2 code paths, none of which this configuration enables.
- `docker run --entrypoint id` on an earlier tag showed `uid=101(nginx)`.

## The exception file

Stored as `.trivy-exceptions` (not `.trivyignore`) with an expiry of **2026-12-15** and a plain statement of what is known and unknown. It is passed only to the **enforcing** Trivy command with `--ignorefile .trivy-exceptions`, so the report command still lists every finding.

Gotcha learned: Trivy automatically reads a file named `.trivyignore` from the working directory. Naming it `.trivyignore` would have hidden the accepted risks from the report too.

## Stages added or changed

- **Trivy Image Scan:** report pass (never fails, writes `trivy-image.txt`) followed by an enforcing pass (fixable CRITICAL only, with the exceptions file).
- **Deploy (Docker smoke test):** removes the previous container, runs the pushed image as `netflix` on port 8081 (container port 8080), then `curl -fsS` against it so a broken image fails the stage; removes the previous build's image.
- **Cleanup in `post`:** removes only the build's local tag (the registry-tagged image is in use by the running container) and deletes `node_modules`.

## Concepts learned

- A security gate works when a failure stops publishing. Here the scan runs before the push.
- A fix that cannot be applied immediately becomes a **recorded, time-boxed decision**, not a disabled check: a reason, evidence, an expiry date, and the findings still visible in the report.
- Be explicit about what you know versus what you suspect.
- `--pull` refreshes a base image; it cannot fetch fixes that have not been published.
- A smoke test with `curl -f` turns "the container started" into "the app serves a page".
- Non-root containers: `USER root` only for a package upgrade, then back to the numeric non-root user.

## Challenges and solutions

| Challenge | Cause | Solution |
|---|---|---|
| Gate failed on 5 CRITICAL | Stale or lagging base image packages | `apk upgrade` for `brotli-libs`; documented exception for nginx |
| `apk add --upgrade nginx` failed (exit 99) | Not investigated; suspected conflict with how the image's nginx is installed | Reverted to the working Dockerfile; recorded as an open item |
| Exceptions would be hidden from the report | Trivy auto-loads `.trivyignore` | Renamed to `.trivy-exceptions` and passed explicitly to the enforcing scan only |
| Running container blocked removal of the image | The container uses the registry-tagged image | Remove only the build tag in `post`; remove the previous build's image in the deploy stage |

# Step 8: Deploying to Kubernetes (k3d) with a Restricted Identity

Part of the Netflix DevSecOps pipeline project, adapted from AWS to a Proxmox homelab.

## Goal

Deploy the scanned, pushed image to the existing k3d cluster from Jenkins, without giving the pipeline cluster-admin rights, and without running the heavy build and the cluster at the same time on a 7.6 GB host.

## Result

Job `netflix-deploy` (parameterized with `IMAGE_TAG`, defined in `Jenkinsfile.deploy`) finished **SUCCESS** on build #3 after two failed attempts. The pipeline verified that the tag exists in the registry, applied the manifests with a restricted ServiceAccount kubeconfig, and waited for the rollout to complete.

## Design

### Build and deploy are separate jobs

| Job | Needs running | Stopped |
|---|---|---|
| `netflix-pipeline` (checkout, analysis, gate, scans, build, push, smoke test) | Jenkins, agent, SonarQube | k3d cluster |
| `netflix-deploy` (verify tag, deploy, rollout check) | Jenkins, agent, cluster | SonarQube |

Reason: with the k3d cluster running, the SonarQube scanner's JavaScript bridge timed out again in the full pipeline (300 s), the same symptom as before the agent got more memory. The leading explanation is memory pressure on the host with everything running; the `free -m` / `vmstat` check that would confirm it was not recorded. The split is also a normal CI/CD pattern. Only images that passed every gate are pushed to the registry, so deploying a tag from the registry means deploying a verified artifact.

### Least-privilege access

- Namespace `netflix`; ServiceAccount `jenkins-deployer`; a Role limited to that namespace (deployments, replicasets, services, pods, ingresses; read/create/update/patch).
- A kubeconfig built from a short-lived token (30 days; it must be renewed), stored in Jenkins as a Secret file credential `k8s-netflix`, then removed from the cluster host and the workstation.
- Permissions checked with `kubectl auth can-i` (expected: yes for deployments in `netflix`; no for secrets in `kube-system`, cluster role bindings, and deployments in `default`).
- Rationale: the agent runs code from a repository, so a compromised build must not be able to administer the whole cluster.

### Manifests (`Kubernetes/` folder in the app repo)

- **Deployment:** 2 replicas; rolling update with `maxUnavailable: 0` and `maxSurge: 1`; image injected at deploy time by replacing `IMAGE_PLACEHOLDER`; runs as non-root user 101 with no privilege escalation, all capabilities dropped and the runtime-default seccomp profile; CPU/memory requests and limits; readiness and liveness probes on `/` port 8080.
- **Service:** NodePort, port 80 to container port 8080, node port 30080. The k3d load balancer maps host port 8082 to 30080, so the app is reachable at `http://192.168.20.10:8082`.

### Deploy pipeline stages

1. Checkout.
2. Verify the image: `IMAGE_TAG` is required and must appear in the registry's tag list.
3. Deploy: substitute the image into the Deployment, apply it and the Service using the `k8s-netflix` credential, and `kubectl rollout status` with a 180 s timeout so a crash-looping rollout fails the build.

## Concepts learned

- CI (build, test, scan, publish) and CD (deploy) are separate concerns; a registry tag is the handoff.
- Never give a pipeline a cluster-admin kubeconfig; a Role bound to a ServiceAccount in one namespace limits the blast radius.
- A short-lived credential costs a rotation task but limits exposure.
- `kubectl rollout status` converts "applied" into "healthy".
- Rolling updates with `maxUnavailable: 0` keep the site up during a deploy.
- Readiness probes gate traffic; liveness probes restart unhealthy pods.
- Nodes pull images themselves, so they must trust the registry independently of the agent's Docker.

## Challenges and solutions

| Challenge | Cause | Solution |
|---|---|---|
| `kubectl get nodes` on the agent: "connection to localhost:8080 refused" | The agent's `jenkins` user had no kubeconfig, so kubectl used its default address | Build a dedicated kubeconfig for a restricted ServiceAccount; store it in Jenkins |
| `curl` to `192.168.20.10:8081` returned `404 page not found` | Port 8081 maps to the cluster's HTTP entry point (Traefik); the API is on 6443 | Use `https://192.168.20.10:6443`; the 404 still proved the agent could reach the host |
| SonarQube bridge timeout when the cluster was running | Suspected host memory pressure with everything up | Split the pipeline into build and deploy jobs; stop whichever side is not needed |
| `netflix-deploy` builds #1 and #2 failed | A typo in a file name | Corrected the name; build #3 passed |
| Could the cluster nodes pull from the plain-HTTP registry? | Nodes use their own registry configuration | A throwaway pod (`regtest`) pulled `netflix:12` and ran |

## Verification checklist

- [ ] App loads at `http://192.168.20.10:8082`, movie rows appear, and a reload on a deep link works
- [ ] `kubectl get deploy,pods,svc -n netflix` shows 2/2 pods ready
- [ ] The Deployment's image is `192.168.20.90:5000/netflix:12` (jsonpath on `.spec.template.spec.containers[0].image`)
- [ ] `kubectl exec -n netflix deploy/netflix -- id` shows `uid=101(nginx)`
- [ ] The four `kubectl auth can-i` checks gave yes / no / no / no
- [ ] The kubeconfig file is deleted from the cluster host and the workstation


# Step 9: Monitoring, Email Notifications and Recovery Lessons

Part of the Netflix DevSecOps pipeline project, adapted from AWS to a Proxmox homelab.

## Goal

Make the pipeline observable (Jenkins metrics in Prometheus and Grafana), get notified when builds finish, and record what we learned when things went wrong.

## Result

- Jenkins exposes metrics at `/prometheus/` and the cluster's existing Prometheus scrapes them (`up{job="jenkins"}` returned 1).
- A Grafana dashboard shows the last build result, build duration, build counts, Netflix pods ready, and available replicas.
- Jenkins sends email through Gmail SMTP; a test email and the pipeline's result email both arrived.

## What was done

### Monitoring

1. Installed the **Prometheus metrics** plugin in Jenkins and confirmed `http://192.168.20.32:8080/prometheus/` returns metrics text.
2. Proved the path from inside the cluster: `kubectl -n monitoring exec deploy/prometheus-server -c prometheus-server -- wget ...` returned Jenkins metrics (`jvm_info` and friends).
3. Added a `jenkins` job to the `prometheus-server` ConfigMap (`metrics_path: /prometheus/`, target `192.168.20.32:8080`, 30 s interval). The chart's reload helper picked it up without a restart.
4. Verified with the query `up{job="jenkins"}` through Prometheus' own API (value 1).
5. Reached Grafana through a temporary `kubectl port-forward` and built the dashboard.

### Email

1. Gmail app password (requires 2-Step Verification), stored as the Jenkins credential `gmail-smtp`.
2. **Manage Jenkins > System:** system admin address, Extended E-mail Notification (`smtp.gmail.com`, port 465, SSL, credential `gmail-smtp`).
3. The recipient lives in a global environment variable `NOTIFY_EMAIL`, so the address never appears in the public repo.
4. A tiny `email-test` job proved delivery before the Jenkinsfile was touched. The `post { always { emailext ... } }` block then sends a result summary with the Trivy reports attached (no console log).

## Concepts learned

- Observability chain: exporter (Jenkins plugin) to scraper (Prometheus) to dashboard (Grafana). Test each link separately.
- A scrape target can be reachable from your laptop and unreachable from the cluster; test from where the scraper runs.
- Helm-managed ConfigMaps: a hand edit works but is overwritten by the next `helm upgrade`; the durable fix is the chart values.
- `0 or vector(0)` style queries make a count panel read 0 instead of "No data".
- Keep addresses and secrets out of a public repo: credentials in Jenkins, the address in a global variable.
- Test notification plumbing with a minimal job before wiring it into the pipeline.

## Incidents and lessons

| Incident | What we know | Lesson |
|---|---|---|
| `netflix-deploy` failed: "server has asked for the client to provide credentials" | The `netflix` namespace had been recreated, so its ServiceAccount was a new object and the old token stopped working | A token is bound to a specific ServiceAccount identity, not its name |
| `kubectl`: "illegal base64 data" | The kubeconfig was copied through a terminal, which can insert line breaks into the long certificate and token lines | Check `wc -l` (should be 18) before upload; do not copy credentials through a terminal |
| The kubeconfig token (with the whole file) was visible in a screenshot shared in this chat | A `cat` of the file put it on screen | Treat as exposed: delete and recreate the ServiceAccount (invalidates old tokens), reissue, update the Jenkins credential, remove local copies, clear the terminal |
| Pipeline stopped after "Checking status of SonarQube task" with no verdict in the log | A later run finished with the quality gate Passed; the cause of the earlier stop was not established | When a log is incomplete, ask for the last lines and query the system of record directly (SonarQube's API) |
| Dashboard panels showed "No visualization configured" / "No data" | Panels created without a chosen visualization; a failed-builds counter had no series | Choose the panel type; use `or vector(0)` for counters |
| The `netflix-pipeline` job disappeared | Cause unknown | The pipeline is defined in the repo's `Jenkinsfile`, so recreating the job restored it in minutes. Jenkins state had no backup: schedule Proxmox backups |
| Build numbers restarted at 1 in the recreated job | Image tags used `BUILD_NUMBER`, which could overwrite older registry tags (for example the `12` the cluster runs) | Tag as `BUILD_NUMBER-shortGitSha` so tags stay unique and tie to a commit |

## Verification checklist

- [ ] Grafana panels all show data after one full build and one deploy
- [ ] `IMAGE_TAG` (`BUILD_NUMBER-shortGitSha`) is in the Jenkinsfile and the pushed tag looks like `N-abc1234`
- [ ] Proxmox backup job for CT 302, 303 and 304 exists, and a manual run succeeded
- [ ] The kubeconfig token that appeared in the screenshot was invalidated (ServiceAccount recreated) and the Jenkins credential updated
- [ ] A dedicated Gmail account (or a conscious decision to use a main one) is used for the app password
- [ ] Prometheus scrape job also recorded in the chart values (otherwise a Helm upgrade removes it)

## Open items

- [ ] Move the Prometheus scrape job into the Helm values
- [ ] Export the Grafana dashboard JSON and commit it to the repo (`monitoring/`)
- [ ] Confirm Grafana's storage persists across pod restarts
- [ ] Metrics endpoint is unauthenticated by default; acceptable on this LAN, note it

