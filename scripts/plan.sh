#!/usr/bin/env sh
set -e

# Shows what provision.sh would change, without changing anything: it reads the real state
# and the Azure resources and prints the Terraform plan. Nothing is created and nothing is
# applied. The state lock is not taken, so a plan never blocks a deploy or another plan.
# It needs read access only (Reader on the resource groups and Storage Blob Data Reader on the
# state), which is all the identity the pull request checks sign in as has.
# Locally it signs in with your `az login` session, like the other scripts

# shellcheck source=scripts/common.sh
. ./scripts/common.sh

# A project that has not been provisioned yet has no state to read. Only a definite "no"
# counts as not provisioned: every az call is captured with a plain assignment, so an Azure
# error (a missing role, the wrong identity) stops the script instead of passing as "no"
app_group_exists=$(az group exists --name "$app_resource_group" --subscription "$TF_VAR_subscription_id")
state_group_exists=$(az group exists --name "$state_rg" --subscription "$TF_VAR_subscription_id")
state_account_found=""
if [ "$state_group_exists" = true ]; then
  state_account_found=$(az storage account list --resource-group "$state_rg" \
    --subscription "$TF_VAR_subscription_id" --query "[?name=='$state_account'].name" -o tsv)
fi
if [ "$app_group_exists" != true ] || [ -z "$state_account_found" ]; then
  echo "Not provisioned yet: the resource group or the state storage does not exist, so there is nothing to plan against. Run provision.sh first."
  exit 0
fi

state_container_exists=$(az storage container exists --name "$state_container" \
  --account-name "$state_account" --subscription "$TF_VAR_subscription_id" \
  --auth-mode login --query exists -o tsv)
if [ "$state_container_exists" != "true" ]; then
  echo "Not provisioned yet: the state container $state_container does not exist, so there is nothing to plan against. Run provision.sh first."
  exit 0
fi

terraform -chdir=infra init -input=false -reconfigure \
  -backend-config="resource_group_name=$state_rg" \
  -backend-config="storage_account_name=$state_account" \
  -backend-config="container_name=$state_container" \
  -backend-config="key=$state_key" \
  -backend-config="subscription_id=$TF_VAR_subscription_id"

# The plan compares the configuration with the recorded state and does not refresh it from
# Azure: reading the Static Web App needs more than read access, and the pull request plan
# runs with read-only access
terraform -chdir=infra plan -input=false -lock=false -refresh=false -no-color
