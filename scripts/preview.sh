#!/usr/bin/env sh
set -e

# Preview environments of the Static Web App, one per pull request. The same script runs
# locally and in GitHub Actions:
#   sh scripts/preview.sh deploy <name>   deploys web/ to the preview environment <name> and
#                                         prints its URL on the last line
#   sh scripts/preview.sh delete <name>   deletes the preview environment <name>
# <name> is letters and digits only, 16 at most (a Static Web Apps rule), such as pr12.
# It never touches the production environment: the name production is refused

# shellcheck source=scripts/common.sh
. ./scripts/common.sh

action="$1"
name="$2"

case "$action" in
  deploy | delete) ;;
  *)
    echo "Usage: sh scripts/preview.sh deploy|delete <name>" >&2
    exit 1
    ;;
esac

if [ "$name" = "production" ] || [ "$name" = "default" ]; then
  echo "Error: $name is the production environment, which previews never touch" >&2
  exit 1
fi

case "$name" in
  "" | *[!0-9A-Za-z]*)
    echo "Error: the preview name must be letters and digits only, such as pr12" >&2
    exit 1
    ;;
esac
if [ "${#name}" -gt 16 ]; then
  echo "Error: the preview name can be 16 characters at most" >&2
  exit 1
fi

# The environment's name in Azure, and its host name. Empty when it does not exist.
# The list is captured with a plain assignment, so an Azure error stops the script
find_preview() {
  preview_list=$(az staticwebapp environment list --name "$app_name" \
    --resource-group "$app_resource_group" --subscription "$TF_VAR_subscription_id" \
    --query "[?name=='$name' || sourceBranch=='$name'] | [0:1].[name, hostname]" -o tsv)
  preview_azure_name=$(printf '%s\n' "$preview_list" | cut -f1)
  preview_host=$(printf '%s\n' "$preview_list" | cut -f2)
  # No match comes out as an empty line or as None, depending on the Azure CLI version
  case "$preview_azure_name" in None | null) preview_azure_name="" ;; esac
  case "$preview_host" in None | null) preview_host="" ;; esac
}

if [ "$action" = deploy ]; then
  SWA_ENVIRONMENT="$name"
  export SWA_ENVIRONMENT
  sh scripts/deploy.sh

  find_preview
  if [ -z "$preview_host" ]; then
    echo "Error: deployed, but could not find the host name of the preview $name" >&2
    exit 1
  fi
  echo "https://$preview_host"
else
  find_preview
  if [ -z "$preview_azure_name" ]; then
    echo "No preview environment $name: nothing to delete"
    exit 0
  fi
  echo "Deleting the preview environment $name"
  az staticwebapp environment delete --name "$app_name" \
    --resource-group "$app_resource_group" --subscription "$TF_VAR_subscription_id" \
    --environment-name "$preview_azure_name" --yes
fi
