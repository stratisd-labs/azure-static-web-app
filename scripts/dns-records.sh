#!/usr/bin/env sh
set -e

# Prints the DNS records to create at your DNS provider for the custom domain: type, name and
# value of each, including the ownership check. It reads the recorded Terraform output
# custom_domain_dns_records and changes nothing: no plan, no apply, no state write, and the
# state lock is not taken. It needs read access only (Reader on the resource groups and
# Storage Blob Data Reader on the state). Locally it signs in with your `az login` session,
# like the other scripts. The records are public DNS data, nothing secret is printed

# shellcheck source=scripts/common.sh
. ./scripts/common.sh

custom_domain="${TF_VAR_custom_domain-$(tf_default custom_domain)}"
if [ -z "$custom_domain" ]; then
  echo "No custom domain is set, so there are no DNS records to show. Set custom_domain in infra/variables.tf, run provision.sh to apply it, then run this again."
  exit 0
fi

# State storage does not exist yet: setup creates it
state_missing() {
  echo "State storage not found: run setup.sh (or provision.sh) to create it, then run this again."
  exit 0
}

apply_first() {
  echo "The custom domain $custom_domain is set but not applied yet, so its DNS records are not known. Run provision.sh to apply it, then run this again."
  exit 0
}

# Before setup has run there is no state storage. The state is read in steps, each announced
# with a line first, so a slow step never looks hung. The first check only asks Azure's
# management API whether the state resource group and storage account exist: a data call to a
# storage account that does not exist retries its name for about a minute and then fails with a
# DNS error. Every az call is a plain assignment, so an Azure error (a missing role, the wrong
# identity) stops the script instead of passing as "no"
echo "Looking for the state storage of $project..."
state_group_exists=$(az group exists --name "$state_rg" --subscription "$TF_VAR_subscription_id")
state_account_found=""
if [ "$state_group_exists" = true ]; then
  state_account_found=$(az storage account list --resource-group "$state_rg" \
    --subscription "$TF_VAR_subscription_id" --query "[?name=='$state_account'].name" -o tsv)
fi
if [ -z "$state_account_found" ]; then
  state_missing
fi
# Only provision.sh creates the container, so a missing one means apply first, not setup. This is
# a data call, which is safe now that the account is known to exist
state_container_exists=$(az storage container exists --name "$state_container" \
  --account-name "$state_account" --subscription "$TF_VAR_subscription_id" \
  --auth-mode login --query exists -o tsv)
if [ "$state_container_exists" != "true" ]; then
  apply_first
fi

# With the container but no state blob, terraform output would take a lease and write an empty
# state, which a read-only sign-in is not allowed to do. So only an existing blob goes on
echo "Reading the state of $project..."
state_blob_exists=$(az storage blob exists --auth-mode login --account-name "$state_account" \
  --container-name "$state_container" --name "$state_key" --subscription "$TF_VAR_subscription_id" \
  --query exists -o tsv)
if [ "$state_blob_exists" != "true" ]; then
  apply_first
fi

# init only reads the backend: it does not lock or write the state
echo "Preparing Terraform, this can take a moment..."
terraform -chdir=infra init -input=false -reconfigure \
  -backend-config="resource_group_name=$state_rg" \
  -backend-config="storage_account_name=$state_account" \
  -backend-config="container_name=$state_container" \
  -backend-config="key=$state_key" \
  -backend-config="subscription_id=$TF_VAR_subscription_id" >/dev/null

# All outputs are read first, so an error reading the state stops the script. A state that was
# never applied, or applied before the output existed, has no custom_domain_dns_records
all_outputs=$(terraform -chdir=infra output -json)
case "$all_outputs" in
  *'"custom_domain_dns_records"'*) ;;
  *) apply_first ;;
esac
records=$(terraform -chdir=infra output -json custom_domain_dns_records)

# The state must hold records for this domain: it is empty when the domain was added after the
# last apply, and it names the old domain when the domain was changed
case "$records" in
  *"\"$custom_domain\""*) ;;
  *) apply_first ;;
esac

# print_records <records JSON>: one line per record, type then name then value
# terraform output -json may print the list on one line or one key per line, in any key order, so
# this reads each {...} object and picks its name, type and value by key
print_records() {
  printf '%s' "$1" | tr '\n' ' ' | awk '
    function field(obj, key,   s) {
      if (!match(obj, "\"" key "\" *: *\"([^\"\\\\]|\\\\.)*\"")) return ""
      s = substr(obj, RSTART, RLENGTH)
      sub(/^[^:]*: *"/, "", s)
      sub(/"$/, "", s)
      gsub(/\\"/, "\"", s)
      return s
    }
    {
      n = split($0, objects, "}")
      for (i = 1; i <= n; i++) {
        name = field(objects[i], "name")
        if (name != "") printf "%-26s %s  %s\n", field(objects[i], "type"), name, field(objects[i], "value")
      }
    }
  '
}

echo "Create these DNS records at your DNS provider for $custom_domain:"
echo
print_records "$records"

# The redirect domains that are not managed in Cloudflare, when there are any. A state applied
# before redirect_domains existed has no such output, and an empty list means there are none
case "$all_outputs" in
  *'"redirect_domain_dns_records"'*)
    redirect_records=$(terraform -chdir=infra output -json redirect_domain_dns_records)
    case "$redirect_records" in
      *'"name"'*)
        echo
        echo "Create these DNS records for the redirect domains that are not managed in Cloudflare:"
        echo
        print_records "$redirect_records"
        ;;
    esac
    ;;
esac
