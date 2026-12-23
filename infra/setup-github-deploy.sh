#!/usr/bin/env bash
# One-time setup that lets GitHub Actions deploy the generator, the Airflow workflow and the Grafana dashboards.
# For dbt, also run sql/setup_github.sql in Snowflake.
# Reads .env. Safe to run again. Needs the GitHub CLI, logged in (gh auth login), and everything else already deployed.
#
# GitHub gets no Google Cloud key. It proves who it is with a token that only lasts for the run, and Google only accepts
# that token from this repository, on the main branch, in the "production" environment.
#
# Before the first run: in Grafana, add a second token to your service account (only for GitHub, so that you can revoke it
# on its own) and save it as secrets/grafana_github_token.
#
#   infra/setup-github-deploy.sh
set -euo pipefail
cd "$(dirname "$0")/.."

[[ -f .env ]] || { echo "No .env file. Run: cp .env.example .env, then fill it in." >&2; exit 1; }
set -a; source .env; set +a
for name in GCP_PROJECT GCP_REGION SNOWFLAKE_ACCOUNT GRAFANA_URL ALERT_EMAIL; do
  [[ -n "${!name:-}" ]] || { echo "$name is empty in .env" >&2; exit 1; }
done
[[ -s secrets/grafana_github_token ]] || { echo "Save a Grafana token as secrets/grafana_github_token first." >&2; exit 1; }
command -v gh >/dev/null || { echo "Install the GitHub CLI: https://cli.github.com" >&2; exit 1; }

JOB=event-generator
REGISTRY_REPO=ecommerce-platform
AIRFLOW_VM=airflow-winnipeg-datafan
AIRFLOW_IP=10.10.0.12
ZONE=$GCP_REGION-b
POOL=github
PROVIDER=ecommerce-platform
VM_ROLE=githubAirflowFiles
DEPLOYER=github-deployer@$GCP_PROJECT.iam.gserviceaccount.com
MEMBER=serviceAccount:$DEPLOYER

gc() { gcloud --project "$GCP_PROJECT" --quiet "$@"; }
exists() { gc "$@" >/dev/null 2>&1; }
step() { printf '\n==> %s\n' "$*"; }
# New accounts and pools take a while to become visible to IAM.
retry() { for _ in {1..12}; do "$@" >/dev/null && return; sleep 5; done; "$@" >/dev/null; }

GITHUB_REPO=$(gh repo view --json nameWithOwner --jq .nameWithOwner)
REPO_ID=$(gh api "repos/$GITHUB_REPO" --jq .id)   # unlike the name, nobody else can ever get this number
echo "GitHub repository: $GITHUB_REPO ($REPO_ID)"

step "Google Cloud: account that GitHub acts as"
gc services enable iam.googleapis.com iamcredentials.googleapis.com sts.googleapis.com iap.googleapis.com
exists iam service-accounts describe "$DEPLOYER" ||
  gc iam service-accounts create "${DEPLOYER%%@*}" --display-name "GitHub Actions (deploys)"

step "Google Cloud: trust GitHub, for this repository's main branch only"
exists iam workload-identity-pools describe "$POOL" --location global ||
  gc iam workload-identity-pools create "$POOL" --location global --display-name "GitHub Actions"
action=create-oidc
exists iam workload-identity-pools providers describe "$PROVIDER" --location global --workload-identity-pool "$POOL" &&
  action=update-oidc
retry gc iam workload-identity-pools providers "$action" "$PROVIDER" --location global --workload-identity-pool "$POOL" \
  --issuer-uri https://token.actions.githubusercontent.com \
  --attribute-mapping "google.subject=assertion.sub,attribute.repository_id=assertion.repository_id" \
  --attribute-condition "assertion.repository_id == '$REPO_ID' && assertion.ref == 'refs/heads/main' && assertion.environment == 'production'"
POOL_NAME=$(gc iam workload-identity-pools describe "$POOL" --location global --format 'value(name)')
retry gc iam service-accounts add-iam-policy-binding "$DEPLOYER" --role roles/iam.workloadIdentityUser \
  --member "principalSet://iam.googleapis.com/$POOL_NAME/attribute.repository_id/$REPO_ID"

step "Google Cloud: what it may do"
echo "Generator: push images, and update and start the job"
retry gc artifacts repositories add-iam-policy-binding "$REGISTRY_REPO" --location "$GCP_REGION" \
  --member "$MEMBER" --role roles/artifactregistry.writer
retry gc run jobs add-iam-policy-binding "$JOB" --region "$GCP_REGION" --member "$MEMBER" --role roles/run.developer
retry gc iam service-accounts add-iam-policy-binding "event-generator@$GCP_PROJECT.iam.gserviceaccount.com" \
  --member "$MEMBER" --role roles/iam.serviceAccountUser

echo "Airflow: send files to its VM and log in there, through Google's tunnel"
exists iam roles describe "$VM_ROLE" ||
  gc iam roles create "$VM_ROLE" --title "Send files to the Airflow VM" --permissions compute.instances.setMetadata >/dev/null
for role in "projects/$GCP_PROJECT/roles/$VM_ROLE" roles/compute.osAdminLogin; do
  retry gc compute instances add-iam-policy-binding "$AIRFLOW_VM" --zone "$ZONE" --member "$MEMBER" --role "$role"
done
retry gc iam service-accounts add-iam-policy-binding "airflow-vm@$GCP_PROJECT.iam.gserviceaccount.com" \
  --member "$MEMBER" --role roles/iam.serviceAccountUser
retry gc projects add-iam-policy-binding "$GCP_PROJECT" --member "$MEMBER" --role roles/iap.tunnelResourceAccessor \
  --condition "expression=destination.ip == '$AIRFLOW_IP' && destination.port == 22,title=airflow-vm-only"

echo "Both: see the project's jobs and VMs, but not change them"
for role in roles/run.viewer roles/compute.viewer; do
  retry gc projects add-iam-policy-binding "$GCP_PROJECT" --member "$MEMBER" --role "$role" --condition None
done

step "GitHub: environment \"production\", for the main branch only"
gh api -X PUT "repos/$GITHUB_REPO/environments/production" --silent --input - <<< \
  '{"deployment_branch_policy": {"protected_branches": false, "custom_branch_policies": true}}'
BRANCHES=repos/$GITHUB_REPO/environments/production/deployment-branch-policies
[[ "$(gh api "$BRANCHES" --jq 'any(.branch_policies[]; .name == "main")')" == true ]] ||
  gh api -X POST "$BRANCHES" --silent -f name=main

# Not all of these are secret, but GitHub hides secrets in its logs, and the logs of a public repository are public.
save() { gh secret set "$1" --repo "$GITHUB_REPO" --env production; }   # name; the value comes from stdin
printf %s "$GCP_PROJECT" | save GCP_PROJECT
printf %s "$POOL_NAME/providers/$PROVIDER" | save GCP_IDENTITY_PROVIDER
printf %s "$SNOWFLAKE_ACCOUNT" | save SNOWFLAKE_ACCOUNT
printf %s "$GRAFANA_URL" | save GRAFANA_URL
printf %s "$ALERT_EMAIL" | save ALERT_EMAIL
tr -d '[:space:]' < secrets/grafana_github_token | save GRAFANA_TOKEN

step "Done. New permissions can take a few minutes to work. After that, a push to main deploys."
