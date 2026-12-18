#!/usr/bin/env sh
set -e

# shellcheck source=scripts/common.sh
. ./scripts/common.sh

# Use SWA_DEPLOYMENT_TOKEN when set, otherwise read it from the Static Web App
if [ -z "$SWA_DEPLOYMENT_TOKEN" ]; then
  SWA_DEPLOYMENT_TOKEN=$(az staticwebapp secrets list --name "$app_name" \
    --resource-group "$app_resource_group" --subscription "$TF_VAR_subscription_id" \
    --query properties.apiKey -o tsv)
fi

if [ -z "$SWA_DEPLOYMENT_TOKEN" ]; then
  echo "Error: no deployment token for $app_name (has it been provisioned?)" >&2
  exit 1
fi

# Keep the token out of the logs of GitHub Actions, whatever a later step prints
if [ "$GITHUB_ACTIONS" = "true" ]; then
  echo "::add-mask::$SWA_DEPLOYMENT_TOKEN"
fi

# Build web/ if it has a build step, otherwise deploy it as plain static files
if [ -f web/package.json ]; then
  npm --prefix web ci
  npm --prefix web run build
  app_dir=./web/dist
  # The site defaults (headers, 404 page) are deployed with the build output. A file the
  # build already produces is left alone, so the project's own version wins
  for default_file in staticwebapp.config.json 404.html styles.css; do
    if [ -f "web/$default_file" ] && [ ! -e "web/dist/$default_file" ]; then
      cp "web/$default_file" "web/dist/$default_file"
    fi
  done
else
  app_dir=./web
fi

# SWA_ENVIRONMENT is production unless preview.sh sets it to a preview environment's name
swa deploy "$app_dir" \
  --deployment-token "$SWA_DEPLOYMENT_TOKEN" \
  --env "${SWA_ENVIRONMENT:-production}"
