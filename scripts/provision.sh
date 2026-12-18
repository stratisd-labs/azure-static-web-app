#!/usr/bin/env sh
set -e

# shellcheck source=scripts/common.sh
. ./scripts/common.sh

# Resource groups and state storage are created when missing (create-service-principal.sh
# does the same, because the GitHub identity can only change the groups it was given).
# Terraform reads the app resource group, it does not create it
ensure_app_resource_group
ensure_state_storage

# The provider doesn't register resource providers (the GitHub identity may not do it), so
# register them locally, where the signed-in user usually can. In CI,
# create-service-principal.sh has already done it
if [ "$CI" != "true" ]; then
  for namespace in Microsoft.Web Microsoft.Storage; do
    az provider register --subscription "$TF_VAR_subscription_id" --namespace "$namespace" --wait ||
      echo "Warning: could not register $namespace; ask an owner of the subscription to run: az provider register --namespace $namespace" >&2
  done
fi

# Locally, the signed-in user needs the data role too, because the state is read and
# written with Entra ID sign-in and not with a storage key. Assigning it needs the rights
# to assign roles; without them, ask an owner to assign it
if [ "$CI" != "true" ]; then
  signed_in_user=$(az ad signed-in-user show --query id -o tsv 2>/dev/null || true)
  if [ -n "$signed_in_user" ]; then
    ensure_role "$signed_in_user" User "$state_data_role" "$state_account_scope" ||
      echo "Warning: could not assign '$state_data_role' on $state_account to you; the next step fails until someone does" >&2
  fi
fi

# A new role assignment can take a few minutes to apply
retry 20 15 az storage container create --name "$state_container" \
  --account-name "$state_account" --subscription "$TF_VAR_subscription_id" \
  --auth-mode login --output none

terraform -chdir=infra init -input=false -reconfigure \
  -backend-config="resource_group_name=$state_rg" \
  -backend-config="storage_account_name=$state_account" \
  -backend-config="container_name=$state_container" \
  -backend-config="key=$state_key" \
  -backend-config="subscription_id=$TF_VAR_subscription_id"

# Ask for confirmation locally, apply straight away in CI
if [ "$CI" = "true" ]; then
  terraform -chdir=infra apply -input=false -auto-approve
else
  terraform -chdir=infra apply
fi
