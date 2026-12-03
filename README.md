# Netflix Clone DevSecOps Pipeline on a Proxmox Homelab

### Reference: 
`https://github.com/NotHarshhaa/DevOps-Projects/tree/master/DevOps-Project-09`

A CI/CD pipeline with security scanning, built step by step on a single Proxmox node (about 7.5 GB RAM) instead of AWS. The original guide used one large EC2 instance; this version splits the roles across LXC containers and reuses an existing k3d cluster.

## Architecture

| Component | Where | Notes |
|---|---|---|
| Proxmox VE | `pve1` | Dual-core i3, about 7.6 GB RAM |
| Jenkins controller | CT 302 `jenkins-master`, 192.168.20.32:8080 | LTS, heap capped at 512 MB, builds run elsewhere |
| Jenkins agent | CT 303 `jenkins-agent` | Docker, Trivy, Dependency-Check cache, kubectl; `nesting` and `keyctl` enabled |
| SonarQube | CT 304 `sonarqube`, 192.168.20.31:9000 | Community Build in Docker Compose with PostgreSQL |
| Image registry | 192.168.20.90:5000 | Plain HTTP, no auth (acceptable on this LAN only) |
| Kubernetes | k3d cluster `k3s-default` inside `k3s-server`, 192.168.20.10 | API on 6443; app on NodePort 30080, reachable at host port 8082 |
| Monitoring | `monitoring` namespace | Prometheus scrapes Jenkins; Grafana dashboard |
| Notifications | Gmail SMTP | App password in a Jenkins credential |

## The pipeline

**Build job `netflix-pipeline`** (`Jenkinsfile`): checkout, set image tag (`BUILD_NUMBER-gitSha`), SonarQube analysis, **enforced quality gate**, Trivy filesystem scan, dependencies installed in a Node container for scanning, OWASP Dependency-Check (report only), Docker build (TMDB key as a BuildKit secret), Trivy image scan (**fails on fixable CRITICAL**, reports everything), push to the registry, Docker smoke test, result email.

**Deploy job `netflix-deploy`** (`Jenkinsfile.deploy`, parameter `IMAGE_TAG`): verify the tag exists in the registry, apply the manifests with a restricted ServiceAccount kubeconfig, wait for the rollout.

## How the original 14 steps map to this build

| Original step | What was done here | Details |
|---|---|---|
| 1. Launch EC2 | Three LXC containers, unprivileged | step-01 |
| 2. Jenkins, Docker, Trivy, SonarQube | Installed per role, versions pinned | step-02 |
| 3. TMDB API key | Jenkins Secret text credential | step-03 |
| 4-5. Prometheus and Grafana, plugin | Reused the cluster's Prometheus and Grafana, added a scrape job | step-09 |
| 6. Email | Gmail SMTP | step-09 |
| 7. Plugins and tools | SonarQube Scanner, Dependency-Check, others | step-04, step-06 |
| 8. Pipeline project | Declarative pipeline from SCM | step-05 |
| 9. OWASP Dependency-Check | NVD cache job plus a scan stage | step-06 |
| 10. Image build and push | BuildKit secret, local registry | step-03, step-06, step-07 |
| 11. Deploy with Docker | Smoke-test container on the agent | step-07 |
| 12. Kubernetes setup | Existing k3d cluster, restricted RBAC, manifests | step-08 |
| 13. Access the app | `http://192.168.20.10:8082` | step-08 |
| 14. Terminate instances | Wind-down procedure (below) | this file |

Step write-ups: `step-01-infrastructure-README.md` through `step-09-monitoring-notifications-and-recovery-README.md`.

## Running it (memory is the constraint)

| Mode | Running | Stopped |
|---|---|---|
| Build a new version | Jenkins, agent, SonarQube | k3d cluster |
| Deploy a version | Jenkins, agent, cluster | SonarQube |
| Idle | Nothing required | Everything |

## Security decisions

- All containers unprivileged; only the Docker host gets `nesting` and `keyctl`.
- Secrets live in the Jenkins credential store, never in the repo; the recipient address is a global variable.
- Tool versions pinned (Trivy held with `apt-mark hold` after the March 2026 supply-chain incident); no floating tags for security tools.
- The image runs as a non-root user (101) on port 8080; the Kubernetes pod drops all capabilities and disables privilege escalation.
- The pipeline's Kubernetes identity is limited to one namespace.
- Accepted risk, recorded in `.trivy-exceptions` with an expiry: four nginx CVEs in features the configuration does not enable. The report still lists them.

## Known limitations and dates to remember

- **2026-12-15:** the nginx exceptions expire; the gate will fail again by design.
- **About 30 days after the token was issued:** the Kubernetes ServiceAccount token expires; reissue it and update the `k8s-netflix` credential.
- The TMDB key is compiled into front-end JavaScript and is visible to anyone using the app.
- Dependency-Check reported nothing for a project where Trivy found 23 HIGH issues (its JavaScript audit analyzers are off); treat it as a second opinion only.
- Open dependency findings from Trivy (React Router, xmldom, others) are not yet upgraded.
- The registry has no authentication or TLS.
- The Prometheus scrape job was added by editing a Helm-managed ConfigMap.

## Lessons learned

1. Prove each component in isolation, then combine; the first full pipeline passed on the first run because of this.
2. Read the error text, then ask what it does not say. Several fixes started with "what is the last line of the log?"
3. Do not let a security gate become decoration: scan before publishing, fail on what you can fix, and record exceptions with a reason and an expiry.
4. Intermittent DNS failures on a hotspot link need retries, caches and lower concurrency, not bigger timeouts alone.
5. Never copy credentials through a terminal or screenshot them.
6. Keep pipeline definitions in the repo and back up the tool that runs them.
7. Tags must stay unique and trace to a commit.
8. A clean scan result means the tool could match nothing, not that nothing is wrong.

## Wind-down checklist (step 14)

- [ ] One full build and one deploy completed with the final Jenkinsfile; result email received; dashboard updated
- [ ] A Proxmox backup of CT 302, 303 and 304 completed
- [ ] Throwaway jobs and credentials removed (smoke tests, key tests, `kubeconfig-check`, `email-test`, old tokens)
- [ ] Stopped: SonarQube, the k3d cluster, the smoke-test container, the LXC containers
- [ ] Snapshots named `netflix-devsecops-complete`
