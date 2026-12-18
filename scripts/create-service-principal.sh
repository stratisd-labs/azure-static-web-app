#!/usr/bin/env sh
set -e

# Creates the service principal GitHub Actions signs in as, and trusts the production
# environment of this repository via OIDC, and a read-only second identity that the pull
# request plan signs in as. It limits the identity to this
# project's resource groups. Safe to re-run: existing pieces are reused, not duplicated, and
# a project set up by an earlier version of the template is moved to this setup

# shellcheck source=scripts/common.sh
. ./scripts/common.sh

# owner/repo from GITHUB_REPOSITORY, or from the origin remote
repo="$GITHUB_REPOSITORY"
if [ -z "$repo" ]; then
  repo=$(git remote get-url origin 2>/dev/null | sed -n 's#.*github\.com[:/]\(.*\)$#\1#p' | sed 's#\.git$##')
fi
if [ -z "$repo" ]; then
  echo "Error: could not determine the GitHub repository; set GITHUB_REPOSITORY=<owner>/<repo>" >&2
  exit 1
fi

sp_name="sp-$project-github"
plan_sp_name="sp-$project-github-plan"
scope="/subscriptions/$TF_VAR_subscription_id"
tenant_id=$(az account show --subscription "$TF_VAR_subscription_id" --query tenantId -o tsv)

# ensure_identity <name>: creates the app registration and service principal when missing and
# sets identity_app_id and identity_sp_object_id
ensure_identity() {
  identity_app_id=$(az ad app list --display-name "$1" --query "[0].appId" -o tsv)
  if [ -z "$identity_app_id" ]; then
    echo "Creating app registration $1"
    identity_app_id=$(az ad app create --display-name "$1" --query appId -o tsv)
  fi

  identity_sp_object_id=$(az ad sp show --id "$identity_app_id" --query id -o tsv 2>/dev/null || true)
  if [ -z "$identity_sp_object_id" ]; then
    echo "Creating service principal for $1"
    identity_sp_object_id=$(az ad sp create --id "$identity_app_id" --query id -o tsv)
  fi
}

# Two identities. The first provisions and deploys. The second only reads, for the Terraform
# plan on pull requests: pull request code is not trusted with write access to anything
ensure_identity "$sp_name"
app_id=$identity_app_id
sp_object_id=$identity_sp_object_id
ensure_identity "$plan_sp_name"
plan_app_id=$identity_app_id
plan_sp_object_id=$identity_sp_object_id

# The identity can only touch this project's two resource groups, and the state storage
# account with a data-plane role. The groups and the account are created here because the
# identity itself can't create them
echo "Registering the resource providers the template uses"
az provider register --subscription "$TF_VAR_subscription_id" --namespace Microsoft.Web --wait
az provider register --subscription "$TF_VAR_subscription_id" --namespace Microsoft.Storage --wait

ensure_app_resource_group
ensure_state_storage

app_rg_scope="/subscriptions/$TF_VAR_subscription_id/resourceGroups/$app_resource_group"
state_rg_scope="/subscriptions/$TF_VAR_subscription_id/resourceGroups/$state_rg"

# A new service principal can take a moment to replicate, which ensure_role retries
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
preview_role="swa-preview-deployer-$project-$environment-$location_short-$state_suffix"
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
  --scope "$app_rg_scope" --query "[0].roleName" -o tsv)
if [ -z "$preview_role_found" ]; then
  echo "Creating the custom role $preview_role"
  az role definition create --output none --role-definition "$preview_role_json"
else
  # Keeps the role's actions in step with this version of the template on every re-run
  echo "Updating the custom role $preview_role"
  az role definition update --output none --role-definition "$preview_role_json"
fi
ensure_role "$plan_sp_object_id" ServicePrincipal "$preview_role" "$app_rg_scope"

# The person running the script needs the data role to run provision.sh locally
signed_in_user=$(az ad signed-in-user show --query id -o tsv 2>/dev/null || true)
if [ -n "$signed_in_user" ]; then
  ensure_role "$signed_in_user" User "$state_data_role" "$state_account_scope"
fi

# Earlier versions of the template made the identity Contributor on the whole
# subscription. Remove it now that the roles above are in place
old_role_ids=$(role_assignment_ids "$sp_object_id" Contributor "$scope")
for old_role_id in $old_role_ids; do
  echo "Removing Contributor on $scope"
  az role assignment delete --ids "$old_role_id"
done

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

# ensure_federated_credential <app id> <name> <subject>: adds the credential, or updates its
# subject
ensure_federated_credential() {
  credential="{
  \"name\": \"$2\",
  \"issuer\": \"https://token.actions.githubusercontent.com\",
  \"subject\": \"$3\",
  \"audiences\": [\"api://AzureADTokenExchange\"]
}"
  current_subject=$(az ad app federated-credential list --id "$1" \
    --query "[?name=='$2'] | [0].subject" -o tsv)
  if [ -z "$current_subject" ]; then
    echo "Adding federated credential $2 for $3"
    az ad app federated-credential create --id "$1" --output none --parameters "$credential"
  elif [ "$current_subject" != "$3" ]; then
    echo "Updating federated credential $2 to $3"
    az ad app federated-credential update --id "$1" --federated-credential-id "$2" \
      --output none --parameters "$credential"
  fi
}

# Provision and deploy run in the production environment. The pull request checks sign in
# as the read-only plan identity, only for pull requests from this repository (the workflow
# never runs the plan for forks). The identity that can write has no pull request credential
ensure_federated_credential "$app_id" github-production "$subject_prefix:environment:production"
ensure_federated_credential "$plan_app_id" github-pull-request "$subject_prefix:pull_request"

# Earlier versions trusted runs on main, and one intermediate version trusted pull requests
# with the identity that can write. Nothing may use those credentials now
for old_credential in github-main github-pull-request; do
  if [ -n "$(az ad app federated-credential list --id "$app_id" \
    --query "[?name=='$old_credential'] | [0].name" -o tsv)" ]; then
    echo "Removing the federated credential $old_credential"
    az ad app federated-credential delete --id "$app_id" --federated-credential-id "$old_credential"
  fi
done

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

# Set the repository variables with the GitHub CLI when it is signed in
if [ "$gh_ready" = true ]; then
  echo "Setting repository variables on $repo"
  gh variable set ARM_CLIENT_ID --repo "$repo" --body "$app_id"
  gh variable set ARM_PLAN_CLIENT_ID --repo "$repo" --body "$plan_app_id"
  gh variable set ARM_TENANT_ID --repo "$repo" --body "$tenant_id"
  gh variable set ARM_SUBSCRIPTION_ID --repo "$repo" --body "$TF_VAR_subscription_id"
else
  echo
  echo "Add these repository variables on $repo (Settings > Secrets and variables > Actions > Variables):"
  echo "  ARM_CLIENT_ID=$app_id"
  echo "  ARM_PLAN_CLIENT_ID=$plan_app_id"
  echo "  ARM_TENANT_ID=$tenant_id"
  echo "  ARM_SUBSCRIPTION_ID=$TF_VAR_subscription_id"
fi
