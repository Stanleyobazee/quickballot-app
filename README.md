# QuickBallot

A polyglot microservices voting application built with a three-tier architecture, containerised with Docker, orchestrated on Kubernetes, and deployed to AWS via Terraform-managed infrastructure.

- **vote-ui** — Next.js frontend (cast vote, view live results)
- **vote-api** — Java Spring Boot (accepts and records votes)
- **results-api** — Python FastAPI (reads and aggregates results)
- **PostgreSQL on Amazon RDS** — shared datastore for vote-api and results-api

---

## Status

**Implemented**

- Three services (vote-ui, vote-api, results-api) with Dockerfiles, and a Docker Compose setup with healthchecks
- Terraform state bucket: versioned, encrypted, TLS-only, with a lifecycle rule
- VPC with public, private and database subnets across three availability zones, an optional NAT gateway and an S3 gateway endpoint
- Private ECR repositories with immutable tags, scan on push and lifecycle policies
- Route 53 delegated zone and ACM certificate
- Optional EKS cluster and RDS PostgreSQL, each behind a Terraform switch that is off by default
- Kubernetes manifests, a database migration Job and an ALB Ingress with HTTPS
- Blue-green releases: a blue and a green Deployment for each service, tested through preview Services before traffic moves
- Scripts for bring-up, the DNS record and teardown, including installation of the AWS Load Balancer Controller
- GitHub Actions workflows for Terraform checks and plans, application CI, image release and manual deployment
- Three GitHub OIDC roles for CI (plan, push, deploy). The workflows use no stored AWS access keys

**Planned**

- Monitoring with Prometheus, Grafana and Alertmanager
- API-level tests and versioned database migrations
- Dependency upgrades, after which library findings gate CI

The cloud environment is short-lived, so "implemented" does not mean that it is running now.

---

## Architecture

```
                   GitHub Actions ── images ──► Amazon ECR
                         │ approved deploy
                         ▼
  Browser ── HTTPS ──► ALB
                         │
        ┌────────────────▼──────────── Amazon EKS ───┐
        │              vote-ui (Next.js)             │
        │              │                 │           │
        │              ▼                 ▼           │
        │     vote-api (Spring Boot)  results-api    │
        │              │               (FastAPI)     │
        └──────────────┼─────────────────┼───────────┘
                       ▼                 ▼
                Amazon RDS PostgreSQL (database subnets)
```

The browser talks only to vote-ui. Its server forwards `/api/polls` to vote-api and `/api/results` to results-api.

---

## Tech Stack

| Layer | Technology |
|-------|-----------|
| Frontend | Next.js |
| Vote API | Java Spring Boot |
| Results API | Python FastAPI |
| Database | PostgreSQL (Amazon RDS) |
| Containerisation | Docker (multi-stage builds) |
| Orchestration | Kubernetes (AWS EKS) |
| Infrastructure | Terraform |
| CI/CD | GitHub Actions |
| Observability | Prometheus + Grafana (planned) |

---

## Project Structure

```
quickballot-app/
├── vote-ui/          # Next.js frontend
├── vote-api/         # Spring Boot vote ingestion API
├── results-api/      # FastAPI results aggregation service
├── terraform/        # IaC: bootstrap (state), main (network, ECR, EKS, RDS), dns, ci (roles)
├── k8s/              # Kubernetes manifests, Ingress and migration Job
├── scripts/          # Provisioning and ops scripts
├── .github/          # CI, release and deploy workflows
└── docs/             # Infrastructure setup and network design notes
```

---

## Development Environment

Development runs on a local Ubuntu Server 24.04 VM hosted on a Proxmox hypervisor. The VM is provisioned via an idempotent setup script and accessed via VS Code Remote SSH.

See [docs/infrastructure-setup.md](docs/infrastructure-setup.md) for the full environment spec and setup steps.

---

## Getting Started

### Prerequisites

- Docker & Docker Compose
- Node.js 20+
- Java 21+
- Python 3.12+

### Run locally

```bash
git clone https://github.com/Stanleyobazee/quickballot-app.git
cd quickballot-app
cp .env.example .env    # then set DB_PASSWORD
docker compose up --build
```

Services:

| Service | Port |
|---------|------|
| vote-ui | 3000 |
| vote-api | 8080 |
| results-api | 8000 |

PostgreSQL is reachable only inside the Compose network.

---

## CI/CD Pipeline

| Workflow | Runs on | What it does |
|----------|---------|--------------|
| `terraform-checks` | every pull request, or manually | Format check, validate for all four stacks, tflint and a Trivy misconfiguration scan (HIGH and CRITICAL). |
| `terraform-plan` | pull requests that change `terraform/` or the workflow | Plans all four stacks with the plan role. It never applies. It passes no values for the optional switches, so they take their defaults (off). |
| `app-ci` | pull requests into `main` that change a service or the workflow | For all three services: language checks, an image build and image scans. vote-api runs `mvnw verify` against a temporary PostgreSQL. vote-ui is linted and built. results-api has no tests, so it gets a syntax and import check. Nothing is pushed. |
| `release` | pushes to `main` that change a service or the workflow, or manually | Builds the changed services, runs the scan gate and pushes to ECR. A manual run builds all three. A change to the workflow file alone builds nothing. |
| `deploy` | manually | Releases image tags to the running cluster with a blue-green switch, after approval. |

### Image scans

- **Gate:** fixable HIGH and CRITICAL findings in OS packages fail the job. `release` runs the gate before it gets AWS credentials. Accepted findings are listed in `.trivyignore.yaml` with an expiry date.
- **Library report:** `app-ci` also prints fixable HIGH and CRITICAL library findings. They do not fail the job. `release` does not run this report.

### Image tags

`release` tags each image with the first 12 characters of the commit SHA. It pushes no `latest` tag. ECR tags are immutable. If the tag already exists, the push is skipped.

### Deployment

The `deploy` workflow takes an optional tag for each service and needs at least one. It uses the `production` environment. That environment has a required reviewer. The environment and its protection rule exist only in the GitHub settings, not in this repository.

Each service has a `blue` and a `green` Deployment. The Service named after the service selects the live colour, and the Ingress keeps pointing at the same Service names. At first bring-up blue runs two pods and green runs none. The other colour is called idle. A `<service>-preview` Service is used to reach it.

After approval, the workflow checks that the cluster is running and that the tags exist. It adds the runner address to the cluster endpoint allow-list. A service with a blank tag is left as it is. So is a service whose live colour already runs the tag. For each remaining service:

1. It sets the image on the idle Deployment, scales it to two pods and waits for the rollout.
2. It points the preview Service at the idle colour and checks the health path through a port-forward: `/api/health` (vote-ui), `/actuator/health` (vote-api) or `/health` (results-api). The port-forward reaches one pod.

Traffic moves only after all of these checks pass. The workflow changes the Service selectors, backends first and vote-ui last. It waits 30 seconds. Then `/api/health` and `/api/polls` on the public URL must both return 200 three times in a row.

- **Failure or cancellation before the switch:** traffic does not move. The idle Deployments that the run changed are scaled to zero.
- **Failure or cancellation after the switch:** the workflow switches the selectors back automatically. The new pods keep running for inspection.

After a successful release, the old colour keeps running as the rollback target until the next release reuses it. That next release replaces its image. If it then fails before the switch, the idle colour is scaled to zero, so the earlier rollback target is no longer running.

A final step restores the allow-list.

It does not apply manifests, run the migration or change Secrets. `scripts/deploy-k8s.sh` does that.

#### Rolling back

The previous colour keeps running after a release. To go back, set `COLOUR` to the previous colour and patch the Service selectors: vote-api and results-api first, then vote-ui. The last two commands show the colour of each Service and the status of the public health check.

```bash
COLOUR=green    # or blue
for service in vote-api results-api vote-ui; do
  kubectl -n quickballot patch "service/$service" -p "{\"spec\":{\"selector\":{\"color\":\"$COLOUR\"}}}"
done
kubectl -n quickballot get service vote-api results-api vote-ui -o custom-columns=NAME:.metadata.name,COLOUR:.spec.selector.color
curl -s -o /dev/null -w '%{http_code}\n' https://vote.cloud-itgen.de/api/health
```

The operator's address must be in the cluster endpoint allow-list. This procedure was tested by hand.

### AWS roles

All three roles are defined in `terraform/ci` and use GitHub OIDC. Each trust policy matches the numeric owner and repository IDs.

| Role | Who can assume it | What it may do |
|------|-------------------|----------------|
| `quickballot-ci-plan` | pull request runs | Read the infrastructure that the stacks manage, including IAM. Read the state bucket and all state files. Write and delete only state lock files. |
| `quickballot-ci-push` | runs on `main` | Log in to ECR. Push and read images in the three application repositories, and start and read their scans. |
| `quickballot-ci-deploy` | jobs in the `production` environment | Describe the cluster, update its configuration and follow the update. Describe images in the three repositories. In the cluster, `AmazonEKSEditPolicy` in the `quickballot` namespace only. |

---

## Infrastructure (Terraform)

AWS resources are defined in `terraform/`, split into four stacks with separate state:

| Stack | Contents | Status |
|-------|----------|--------|
| `bootstrap` | S3 state bucket | Implemented |
| `main` | VPC, public/private/database subnets across three AZs, S3 gateway endpoint, ECR repositories | Implemented |
| `main`, switchable | NAT gateway (`enable_nat_gateway`); RDS PostgreSQL (`enable_database`); EKS cluster, managed node group, add-ons, access entries, and the load balancer controller's IAM role and Pod Identity association (`enable_eks`) | Implemented, off by default |
| `dns` | Route 53 zone for the delegated subdomain and wildcard ACM certificate | Implemented |
| `ci` | GitHub OIDC provider and the plan, push and deploy roles | Implemented |

The AWS Load Balancer Controller itself is installed by `scripts/deploy-k8s.sh` with Helm. CI never runs `terraform apply`; applies are run by hand.

Remote state lives in S3 and uses S3 native locking (`use_lockfile`); there is no DynamoDB table.

### Initialising Terraform

The state bucket name is not in the code. Copy `terraform/backend.hcl.example` to `terraform/backend.hcl`, set the bucket name, then run this inside each stack folder:

```bash
terraform init -backend-config=../backend.hcl
```

Add `-reconfigure` if the stack was initialised before. The `dns` and `ci` stacks also need `terraform.tfvars` copied from `terraform.tfvars.example`. Enabling EKS needs `eks_admin_role_arn` and `eks_public_access_cidrs`, and `enable_nat_gateway = true`. Apply `ci` before enabling EKS, because the cluster creates an access entry for the deploy role.

Running `init` without the file makes Terraform prompt for a bucket, and entering a different name points at a different, possibly empty, state.

---

## Observability (planned)

- Prometheus scrapes metrics from all three services
- Grafana dashboards: request latency, error rate, CPU/memory per pod
- Alertmanager routes alerts to Slack/email

---

## Decisions & Trade-offs

- **Cost-controlled, short-lived environment:** the NAT gateway, EKS and RDS exist only while needed and are destroyed afterwards. Each sits behind a switch (`enable_nat_gateway`, `enable_eks`, `enable_database`) that is off by default.
- **One NAT gateway instead of one per AZ:** lower hourly cost, but private subnets lose outbound access if its AZ fails. `single_nat_gateway = false` gives one per AZ.
- **State bucket encryption:** SSE-S3 rather than a customer-managed KMS key, so there is no key cost or key policy to manage. A KMS key adds key-policy control and an audit trail, and is the upgrade for a long-lived environment or if state ever holds secrets. The scanner exception is recorded in `.trivyignore.yaml`.
- **State locking:** S3 native locking instead of a DynamoDB table, one resource less to run and pay for.
- **Backend configuration:** the bucket name is supplied through a git-ignored `backend.hcl`, so it is not repeated in each stack or published in the repository.
- **Database:** an optional RDS PostgreSQL instance (`enable_database`, off by default, so there is no hourly cost while it is unused). It runs in a single AZ with no deletion protection and no final snapshot, which suits a disposable environment and is not a production configuration. Production would add Multi-AZ, deletion protection and a final snapshot. The master password is generated by RDS and stored in Secrets Manager (`manage_master_user_password`), so no password appears in code or state files. The database security group allows PostgreSQL (5432) only from the EKS cluster security group, and only when both `enable_database` and `enable_eks` are true.
- **EKS cluster:** optional (`enable_eks`, off by default) and billed by the hour while enabled, for the control plane, the nodes and the NAT gateway it depends on. A precondition requires `enable_nat_gateway`, an admin role (`eks_admin_role_arn`) and a non-empty `eks_public_access_cidrs`, so a misconfigured combination fails at plan time.
- **EKS access:** access entries (authentication mode `API`) instead of the `aws-auth` ConfigMap, so access is managed through the AWS API and the cluster creator receives no implicit admin rights. The public API endpoint is enabled but limited to `eks_public_access_cidrs`; `0.0.0.0/0` is rejected. The private endpoint is enabled for in-VPC access. Access entries require the full role ARN including the SSO path (`.../role/aws-reserved/sso.amazonaws.com/<region>/AWSReservedSSO_...`), unlike the older `aws-auth` ConfigMap.
- **EKS nodes:** x86 nodes (`AL2023_x86_64_STANDARD`) because the images are built for amd64; Graviton would need multi-arch builds. Two `t3.medium` nodes by default, because the pod limit per node on small instances is low. The count (`eks_node_count`) and type are variables.
- **EKS logging:** control plane logs (api, audit, authenticator) go to a log group managed in Terraform with 7-day retention, to bound storage cost.
- **EKS scanner exceptions:** Trivy findings AWS-0039, AWS-0040 and AWS-0041 are suppressed for `eks.tf` only, with the reasons recorded in `.trivyignore.yaml`. AWS-0039 (no customer-managed key for secrets): EKS envelope-encrypts all Kubernetes API data by default with an AWS-owned key (Kubernetes 1.28 and later), and a customer-managed key is the upgrade for a long-lived environment. AWS-0040 and AWS-0041 (public endpoint): the API endpoint must be reachable from the operator's workstation, which is outside the VPC. Public access is limited to explicit CIDR ranges and `0.0.0.0/0` is rejected. A private-only endpoint would need a VPN or bastion host.
- **Load balancer controller:** the AWS Load Balancer Controller gets its AWS permissions through EKS Pod Identity (`pods.eks.amazonaws.com` trust and an `aws_eks_pod_identity_association`) instead of IRSA, so no OIDC trust conditions or service account annotations are needed. Its IAM policy is the project's official `iam_policy.json`, vendored unchanged in `terraform/main/policies/` and pinned to controller v3.6.3 together with the Helm chart version in `scripts/deploy-k8s.sh`, so a change in the upstream policy is a reviewed update and not a surprise.
- **Secrets handling:** `scripts/deploy-k8s.sh` creates the `db-config` ConfigMap and the `db-credentials` Secret at deploy time from the RDS-managed secret in Secrets Manager. Nothing is stored in Git, and the password is passed to `kubectl` through a process substitution, not on a command line. The Kubernetes Secret is a copy of the Secrets Manager value. It is refreshed when the script runs, not on rotation. External Secrets Operator is the production alternative, syncing the secret continuously.
- **HTTPS:** TLS is terminated at the ALB with an ACM certificate (apex and wildcard) issued and DNS-validated by the `dns` stack. The Ingress redirects HTTP to HTTPS and uses the `ELBSecurityPolicy-TLS13-1-2-2021-06` policy. The certificate ARN is read from Terraform at deploy time and substituted into the manifest, so it is not stored in Git. Traffic inside the cluster is plain HTTP behind the load balancer.
- **DNS record:** the alias record at the zone apex is created by `scripts/dns-record.sh` and not by Terraform, because the ALB belongs to the AWS Load Balancer Controller and does not exist in Terraform state. ExternalDNS is the alternative: it would manage the record from the Ingress continuously, at the cost of another controller and its IAM permissions.
- **Teardown order:** `scripts/teardown-k8s.sh` removes the DNS record and the Ingress first and waits until the ALB and the controller's security groups are gone, and only then is Terraform run to switch the environment off. A load balancer created by the controller is not in Terraform state, so an orphaned one keeps network interfaces and security groups in the VPC and blocks its deletion. The script prints the Terraform commands and never applies them.
- **One environment, no staging:** there is only `production`, to avoid the cost of a second cluster and database. Changes are checked in pull requests, but they are not tried in a staging cluster before deployment.
- **Temporary endpoint allow-list during deploys:** the cluster's public endpoint accepts only listed CIDRs, and a GitHub-hosted runner has no fixed address. The `deploy` workflow adds the runner's `/32` and restores the saved list at the end, also after a failure or cancellation. If the runner is lost before that step, check the list by hand. A Terraform apply or another change made during a deploy can be overwritten by the restore. `eks:UpdateClusterConfig` also permits other cluster configuration changes, so the protected environment is the main control. A self-hosted runner inside the VPC would avoid this.
- **Allow-list update can collide with another cluster update:** the `deploy` workflow does not wait for or retry an endpoint update that EKS is already processing, so a run can fail at that step. Re-running the failed job worked.
- **Deploy role permissions in the cluster:** the role has `AmazonEKSEditPolicy`, limited to the `quickballot` namespace. This is broader than a deployment needs. It can read Secrets in that namespace, including `db-credentials`. A custom Kubernetes Role would narrow it.
- **Library findings do not gate yet:** CI reports them without failing, because current dependency versions have known fixable findings. The report becomes a gate after the upgrades. Until then, an image with these findings can be released and deployed.
- **Blue-green switching is not atomic:** the Services are switched one after another, backends before the UI. A live test on 2026-11-30 used a request loop with one request per second. The switch from blue to green showed no failed requests. The switch back showed three failing samples within about four seconds. A manual rollback showed three failing samples in a row and one stray 503. The cause is probably the load balancer moving its targets. This was not inspected. The improvement is to select both colours first, then narrow the selector to the new colour. Old and new versions can also serve together for a short time, so database and API changes must be backward compatible.
- **Manifests are applied at first bring-up:** `scripts/deploy-k8s.sh` applies the full set only when no app Deployments exist, so a re-run never resets the deployed tags or colours. When all blue and green Deployments exist, it re-applies only the Ingress. If only some exist, or the old single Deployments are present, it stops. Other manifest changes therefore need a separate, planned apply.
- **Final image stage is not cached:** the `app-ci` and `release` workflows build with `no-cache-filters: runtime`, so the final stage of each image is rebuilt on every run. Its `apk upgrade` and `apt-get --only-upgrade` steps would otherwise come from the GitHub Actions cache for as long as the base image digest stays the same, and newer OS fixes would never arrive. The builder stages (Maven, npm, pip) stay cached. The cost is a longer build: in a local test, vote-api took about 13 seconds instead of one to three with a warm cache.
- **Vote integrity:** the voter token is created and stored in the browser, and a database uniqueness constraint rejects repeat submissions for the same token. This is friction against accidental duplicates, not verified one-person-one-vote, because clearing the token allows another vote. A stronger guarantee would need a voter identity or eligibility mechanism.

### Container image findings

Images are scanned with ECR basic scanning on push and rebuilt with `--pull`, so base-image patches are picked up. A finding with a fix available is fixed. A finding without a fix, or one that does not apply to how the image is used, is recorded here with the reason and a trigger for re-checking. ECR tags are immutable, so every rebuild gets a new tag. The `release` workflow uses the commit hash. The ECR scan covers OS packages only, while CI also reports library findings from Trivy.

| Recorded | Image | Finding | Reason | Re-check when |
|---|---|---|---|---|
| 2026-11-17 | vote-ui 0.1.1 | 1 CRITICAL, CVE-2026-4738, reported against the Alpine package zlib 1.3.2-r1 | The CVE concerns the infback9 module in the zlib copy bundled with GDAL. The image does not contain GDAL, and the Alpine zlib package contains no infback9 files. Alpine already has zlib 1.4-r0, but the `node:24-alpine` base has not picked it up yet. | Rebuild with `--pull` when the base image is refreshed, push as 0.1.2, re-scan. |
| 2026-11-17 | results-api 0.1.1 | 4 HIGH in the Debian base packages zlib and glibc (`python:3.12-slim`); also 9 MEDIUM and 3 LOW, not acted on individually | The glibc findings have no patched package yet. zlib1g now has a Debian fix and clears on a rebuild with `--pull`. | At the next rebuild with `--pull`. |
| 2026-11-23 | vote-api 0.1.1 | 1 CRITICAL (CVE-2026-4738, zlib); 4 HIGH in openssl (CVE-2026-95691, CVE-2026-88823, CVE-2026-95692, CVE-2026-107496); 1 HIGH in libfontenc (CVE-2026-109908); 4 MEDIUM | All are Alpine base-image packages; none are in application dependencies. | Rebuild with `--pull` on a refreshed base image. |

CVE-2026-124851 (libzstd1 in the results-api base image) was fixed on 2026-11-25 by a package upgrade in the Dockerfile.

### Dependency findings

CI reports fixable HIGH and CRITICAL library findings from Trivy without failing the build. They come from these versions: Spring Boot 4.0.0 (vote-api), Next.js 14.2.35 (vote-ui), and fastapi 0.115.0 with starlette 0.38.6 (results-api). Upgrades are planned as separate changes; the CI step becomes a gate once they land.

---

## Author

**Stanley Obazee** — Cloud & DevOps Engineer
- GitHub: [@Stanleyobazee](https://github.com/Stanleyobazee)
- LinkedIn: [linkedin.com/in/stanley-obazee-505673259](https://www.linkedin.com/in/stanley-obazee-505673259)

---

## Licence

MIT, see [LICENSE](LICENSE).