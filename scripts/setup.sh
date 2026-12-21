#!/usr/bin/env sh
set -e

# One-time setup of a project, run with your own `az login` session (and `gh auth login`).
# It creates the project's resource groups and Terraform state storage, gives the two shared
# GitHub identities their roles on this project only, lets this repository sign in as them
# (OIDC, no secret), and creates the production environment. It creates no identity: the
# deploy identity (ARM_CLIENT_ID) and the pull request identity (ARM_PLAN_CLIENT_ID) are shared
# user-assigned managed identities that already exist, and their client IDs and the tenant
# come from GitHub variables (the repository's, otherwise the organization's). The only
# variable it writes is ARM_SUBSCRIPTION_ID. Safe to re-run: existing pieces are reused, not
# duplicated

# shellcheck source=scripts/common.sh
. ./scripts/common.sh

# owner/repo, found by common.sh from GITHUB_REPOSITORY or the origin remote
if [ -z "$repo" ]; then
  echo "Error: could not determine the GitHub repository; set GITHUB_REPOSITORY=<owner>/<repo>" >&2
  exit 1
fi

# Find both identities before changing anything: a variable that is not set, or an identity
# that can't be found, stops the script here
resolve_shared_identity "$repo"
subscription_tenant=$(az account show --subscription "$TF_VAR_subscription_id" --query tenantId -o tsv)
subscription_tenant=$(printf '%s' "$subscription_tenant" | tr '[:upper:]' '[:lower:]')
shared_tenant_lc=$(printf '%s' "$shared_tenant_id" | tr '[:upper:]' '[:lower:]')
if [ "$subscription_tenant" != "$shared_tenant_lc" ]; then
  echo "Error: ARM_TENANT_ID is not the tenant of subscription $TF_VAR_subscription_id. Nothing was changed." >&2
  exit 1
fi

# Two identities. The first provisions and deploys, and is trusted only from the production
# environment. The second only reads, for the Terraform plan on pull requests, and deploys
# previews: pull request code is not trusted with write access to anything else
find_identity "$shared_client_id"
identity_name=$found_identity_name
identity_rg=$found_identity_rg
identity_subscription=$found_identity_subscription
sp_object_id=$found_identity_principal_id
find_identity "$shared_plan_client_id"
plan_identity_name=$found_identity_name
plan_identity_rg=$found_identity_rg
plan_identity_subscription=$found_identity_subscription
plan_sp_object_id=$found_identity_principal_id
if [ "$plan_sp_object_id" = "$sp_object_id" ]; then
  echo "Error: ARM_CLIENT_ID and ARM_PLAN_CLIENT_ID are the same identity: pull requests must not sign in as the identity that writes. Nothing was changed." >&2
  exit 1
fi
check_deploy_identity "$identity_name" "$identity_rg" "$identity_subscription"

# The identities only get roles on this project's two resource groups, and on the state
# storage account with a data-plane role, never wider. The groups and the account are created
# here because the identities themselves can't create them
echo "Registering the resource providers the template uses"
az provider register --subscription "$TF_VAR_subscription_id" --namespace Microsoft.Web --wait
az provider register --subscription "$TF_VAR_subscription_id" --namespace Microsoft.Storage --wait

ensure_app_resource_group
ensure_state_storage

app_rg_scope="/subscriptions/$TF_VAR_subscription_id/resourceGroups/$app_resource_group"
state_rg_scope="/subscriptions/$TF_VAR_subscription_id/resourceGroups/$state_rg"

# The deploy identity can write this project's two resource groups and its state, and nothing
# else
ensure_role "$sp_object_id" ServicePrincipal Contributor "$app_rg_scope"
ensure_role "$sp_object_id" ServicePrincipal Contributor "$state_rg_scope"
ensure_role "$sp_object_id" ServicePrincipal "$state_data_role" "$state_account_scope"

# The plan identity can read the two resource groups and the state, nothing else
ensure_role "$plan_sp_object_id" ServicePrincipal Reader "$app_rg_scope"
ensure_role "$plan_sp_object_id" ServicePrincipal Reader "$state_rg_scope"
ensure_role "$plan_sp_object_id" ServicePrincipal "$state_read_role" "$state_account_scope"

# Previews: a pull request deploys to a preview environment with the Static Web App's
# deployment token, and deletes it when the pull request closes. Reading the token
# (listSecrets) is not in Reader, so the plan identity gets a custom role with only what the
# previews need, on the app resource group. The built-in Static Web App Contributor would
# also let it change the app itself
# Custom role names are unique in the whole tenant, and the role can only be assigned in this
# app resource group, so the name is as specific as the resources: the same project in another
# subscription (the suffix comes from it), environment or region gets its own role
preview_role="swa-preview-deployer-$project-$domain-$environment-$location_short-$state_suffix"
preview_role_json="{
  \"Name\": \"$preview_role\",
  \"IsCustom\": true,
  \"Description\": \"Deploy to and delete preview environments of the Static Web App of $project\",
  \"Actions\": [
    \"Microsoft.Web/staticSites/read\",
    \"Microsoft.Web/staticSites/listSecrets/action\",
    \"Microsoft.Web/staticSites/builds/read\",
    \"Microsoft.Web/staticSites/builds/delete\"
  ],
  \"AssignableScopes\": [\"$app_rg_scope\"]
}"
preview_role_found=$(az role definition list --custom-role-only true --name "$preview_role" \
  --scope "$app_rg_scope" --subscription "$TF_VAR_subscription_id" --query "[0].roleName" -o tsv)
if [ -z "$preview_role_found" ]; then
  echo "Creating the custom role $preview_role"
  az role definition create --subscription "$TF_VAR_subscription_id" --output none --role-definition "$preview_role_json"
else
  # Keeps the role's actions in step with this version of the template on every re-run
  echo "Updating the custom role $preview_role"
  az role definition update --subscription "$TF_VAR_subscription_id" --output none --role-definition "$preview_role_json"
fi
ensure_role "$plan_sp_object_id" ServicePrincipal "$preview_role" "$app_rg_scope"

# The person running the script needs the data role to run provision.sh locally
signed_in_user=$(az ad signed-in-user show --query id -o tsv 2>/dev/null || true)
if [ -n "$signed_in_user" ]; then
  ensure_role "$signed_in_user" User "$state_data_role" "$state_account_scope"
fi

# Repositories can use a different subject format (e.g. immutable IDs:
# repo:<owner>@<id>/<repo>@<id>), so ask GitHub for it when the GitHub CLI is signed in
gh_ready=false
if command -v gh >/dev/null 2>&1 && gh auth status >/dev/null 2>&1; then
  gh_ready=true
fi
sub_prefix=""
if [ "$gh_ready" = true ]; then
  sub_prefix=$(gh api "repos/$repo/actions/oidc/customization/sub" --jq '.sub_claim_prefix // empty' 2>/dev/null || true)
fi
subject_prefix="${sub_prefix:-repo:$repo}"

# Names are unique per repository, because every repository shares the identities. A
# managed identity takes 20 federated credentials, and this repository adds one to each of the
# two (see the README for starting a second pair). Azure rejects credentials written to one
# identity at the same time, so don't run this script for several repositories in parallel
# Azure takes letters, digits, - and _ in the name, up to 120 characters. Two repositories can
# still give the same name (a.b/c and a-b/c), which ensure_federated_credential catches
credential_prefix=$(printf 'gh-%s' "$repo" | tr -c 'A-Za-z0-9_\n-' '-' | cut -c1-100)

# ensure_federated_credential <identity> <identity resource group> <identity subscription>
# <name> <subject> <plain subject>: adds the credential to a shared identity. An existing one
# with another subject is updated only when it belongs to this repository, that is the same
# subject in the other format (<plain subject> is the format with the repository's name, and
# immutable IDs are the other). Anything else is another repository's credential: stop,
# because updating it would move that repository's trust here
ensure_federated_credential() {
  if current_subject=$(az identity federated-credential show --name "$4" --identity-name "$1" \
    --resource-group "$2" --subscription "$3" --query subject -o tsv 2>/dev/null); then
    if [ "$current_subject" != "$5" ]; then
      current_plain=$(printf '%s' "$current_subject" | sed 's/@[0-9][0-9]*//g' | tr '[:upper:]' '[:lower:]')
      own_plain=$(printf '%s' "$6" | tr '[:upper:]' '[:lower:]')
      if [ "$current_plain" != "$own_plain" ]; then
        echo "Error: the federated credential $4 on $1 trusts $current_subject, which is not this repository. Two repositories share this name, or the credential was changed by hand. Nothing more was changed; remove it or fix it by hand, then run this script again." >&2
        exit 1
      fi
      echo "Updating federated credential $4 to $5"
      az identity federated-credential update --name "$4" --identity-name "$1" \
        --resource-group "$2" --subscription "$3" \
        --issuer "https://token.actions.githubusercontent.com" --subject "$5" \
        --audiences "api://AzureADTokenExchange" --output none
    fi
  else
    echo "Adding federated credential $4 for $5 to $1"
    az identity federated-credential create --name "$4" --identity-name "$1" \
      --resource-group "$2" --subscription "$3" \
      --issuer "https://token.actions.githubusercontent.com" --subject "$5" \
      --audiences "api://AzureADTokenExchange" --output none
  fi
}

# Provision and deploy run in the production environment, as the identity that can write. The
# pull request checks sign in as the read-only plan identity, only for pull requests from this
# repository (the workflow never runs the plan for forks). The identity that can write has no
# pull request credential, and the pull request identity has no production one
ensure_federated_credential "$identity_name" "$identity_rg" "$identity_subscription" \
  "$credential_prefix-production" "$subject_prefix:environment:production" \
  "repo:$repo:environment:production"
ensure_federated_credential "$plan_identity_name" "$plan_identity_rg" "$plan_identity_subscription" \
  "$credential_prefix-pull-request" "$subject_prefix:pull_request" \
  "repo:$repo:pull_request"

# The production environment, which the credential above trusts. It only deploys from main:
# without a branch rule, a workflow on any pushed branch that names the environment could sign
# in with Contributor on the project's resource groups. Reviewers and a wait timer that
# someone added to an existing environment are kept
if [ "$gh_ready" = true ]; then
  env_url="repos/$repo/environments/production"
  env_policy='{"protected_branches":false,"custom_branch_policies":true}'
  if ! gh api "$env_url" >/dev/null 2>&1; then
    echo "Creating the production environment on $repo, restricted to main"
    printf '{"deployment_branch_policy":%s}' "$env_policy" |
      gh api --method PUT "$env_url" --input - --silent ||
      { echo "Error: could not create the production environment on $repo" >&2; exit 1; }
  elif [ "$(gh api "$env_url" --jq '.deployment_branch_policy.custom_branch_policies // false')" != true ]; then
    echo "Restricting the production environment on $repo to main"
    # Updating an environment replaces its settings, so send the current ones back with it
    env_body=$(gh api "$env_url" --jq '{
      can_admins_bypass: (if .can_admins_bypass == null then true else .can_admins_bypass end),
      wait_timer: ([.protection_rules[]? | select(.type == "wait_timer") | .wait_timer] | first // 0),
      prevent_self_review: ([.protection_rules[]? | select(.type == "required_reviewers") | .prevent_self_review] | first // false),
      reviewers: [.protection_rules[]? | select(.type == "required_reviewers") | .reviewers[]? | {type: .type, id: .reviewer.id}],
      deployment_branch_policy: {protected_branches: false, custom_branch_policies: true}
    }') || { echo "Error: could not read the production environment on $repo" >&2; exit 1; }
    printf '%s' "$env_body" | gh api --method PUT "$env_url" --input - --silent ||
      { echo "Error: could not restrict the production environment on $repo" >&2; exit 1; }
  fi
  env_branches=$(gh api "$env_url/deployment-branch-policies" --jq '.branch_policies[].name') ||
    { echo "Error: could not read the branch rules of the production environment" >&2; exit 1; }
  if ! printf '%s\n' "$env_branches" | grep -qx main; then
    echo "Allowing deployments from main"
    gh api --method POST "$env_url/deployment-branch-policies" -f name=main --silent ||
      { echo "Error: could not add the main branch rule to the production environment" >&2; exit 1; }
  fi
fi

# The subscription is the only variable that belongs to this project. The identity variables
# (ARM_CLIENT_ID, ARM_PLAN_CLIENT_ID and ARM_TENANT_ID) are never written here, so the
# organization's values stay in effect and a repository variable you set yourself is kept
if [ "$gh_ready" = true ]; then
  echo "Setting ARM_SUBSCRIPTION_ID on $repo"
  gh variable set ARM_SUBSCRIPTION_ID --repo "$repo" --body "$TF_VAR_subscription_id"
else
  echo
  echo "Add this repository variable on $repo (Settings > Secrets and variables > Actions > Variables):"
  echo "  ARM_SUBSCRIPTION_ID=$TF_VAR_subscription_id"
fi

# The optional Cloudflare token (cloudflare_dns in infra/variables.tf) is a secret, so it goes in as
# a repository secret, read from the environment of this script and never printed. It is a
# repository secret and not an environment one because the pull request plan job has no
# environment: an environment would change the sign-in subject its Azure credential trusts. It is
# only written when it is set, so a project that does not use Cloudflare never gets the secret
if [ -n "$CLOUDFLARE_API_TOKEN" ]; then
  if [ "$gh_ready" = true ]; then
    echo "Setting CLOUDFLARE_API_TOKEN on $repo"
    printf '%s' "$CLOUDFLARE_API_TOKEN" | gh secret set CLOUDFLARE_API_TOKEN --repo "$repo"
  else
    echo "Add the secret CLOUDFLARE_API_TOKEN on $repo (Settings > Secrets and variables > Actions > Secrets)"
  fi
fi
