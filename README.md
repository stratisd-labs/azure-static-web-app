# Azure Static Web App template

This is a template to be used for creating static web apps, hosted on Azure.

It provisions an [Azure Static Web App](https://learn.microsoft.com/azure/static-web-apps/) with Terraform and deploys the contents of `web/` to it with the SWA CLI. Both run automatically from GitHub Actions, and can also be run locally.

## Repository layout

```text
infra/              Terraform for the Static Web App (it reads the resource group, which the scripts create)
scripts/            provision.sh - runs Terraform; deploy.sh - builds (if needed) and deploys web/;
                    plan.sh - shows what provision.sh would change, without changing anything;
                    preview.sh - deploys or deletes the preview environment of a pull request;
                    create-service-principal.sh - sets up the identity GitHub Actions uses;
                    common.sh - settings shared by all of them
web/                The site itself (a placeholder page, a 404 page and staticwebapp.config.json to start with)
.github/workflows/  provision-and-deploy.yml - provisions and deploys on push to main;
                    pr-checks.yml - checks every pull request and shows the Terraform plan;
                    pr-preview.yml - gives each pull request a preview environment
.vscode/tasks.json  A task for each script
```

## Prerequisites

- [Terraform](https://developer.hashicorp.com/terraform/install) >= 1.7
- [Azure CLI](https://learn.microsoft.com/cli/azure/install-azure-cli), logged in with `az login`
- [SWA CLI](https://azure.github.io/static-web-apps-cli/): `npm install -g @azure/static-web-apps-cli`
- Node.js and npm, only if `web/` has a build step

## Using this template

### 1. Set the project name

Resource names are derived from the `project`, `environment` and `location_short` variables:

| Resource       | Name                                             |
| -------------- | ------------------------------------------------ |
| Resource group | `rg-<project>-<environment>-<location_short>`    |
| Static Web App | `stapp-<project>-<environment>-<location_short>` |

Change the `default` of `project` in [infra/variables.tf](infra/variables.tf). It is `web-app` out of the box, so **change it for every new project**, otherwise resources will clash with other projects created from this template. The scripts refuse to run until it is changed. Use lowercase letters, numbers and hyphens.

Set it in `variables.tf` rather than `terraform.tfvars`: `.tfvars` files are git-ignored, so the GitHub workflow would never see them.

The other variables can be changed the same way:

| Variable          | Default      | Description                                      |
| ----------------- | ------------ | ------------------------------------------------ |
| `subscription_id` |              | Azure subscription to deploy into (see below)    |
| `project`         | `web-app`    | Project name used in resource names and tags     |
| `environment`     | `prod`       | Environment name used in resource names and tags |
| `location`        | `westeurope` | Azure region for all resources                   |
| `location_short`  | `weu`        | Short region code used in resource names         |
| `sku_tier`        | `Free`       | Static Web App SKU (`Free` or `Standard`)        |
| `custom_domain`   |              | Optional custom domain, such as `www.example.com` (see below) |
| `custom_domain_validation` | `cname-delegation` | `cname-delegation` for a subdomain, `dns-txt-token` for an apex domain |
| `owner`           |              | Owner tag on the resources (see below)           |
| `tags`            | `{}`         | Extra tags merged onto the default tags          |

> If you change `location`, also update `location_short` to match the new region.

`sku_tier` accepts only `Free` or `Standard`. Terraform rejects anything else (for example `Basic`) with a clear message at `plan` and `apply`, before it calls Azure. `terraform validate` does not check variable values, so it passes either way.

#### Custom domain

Set `custom_domain` (in `variables.tf`, like `project`) to attach your own domain. It is empty by default, and then nothing changes. With it set, Terraform adds the domain to the Static Web App, and the `custom_domain_dns_records` output lists the DNS record to create at your DNS provider:

- **A subdomain** such as `www.example.com` (`custom_domain_validation = "cname-delegation"`, the default): a `CNAME` from the domain to the app's default host name. Azure checks it when the domain is added, so create the record first, then apply.
- **An apex domain** such as `example.com` (`custom_domain_validation = "dns-txt-token"`): a `TXT` record with the validation token, and an `ALIAS` (also called `ANAME`) record to the default host name. Which record types you can create depends on your DNS provider. The token appears in the output after the first apply.

The custom domain needs no role beyond Contributor on the app resource group, which the identity that provisions already has. Previews do not use the custom domain. The Free plan allows 2 custom domains, the Standard plan 6.

`owner` is taken from `RESOURCE_OWNER` (in `.env` or as a GitHub variable). The tag is left out when it is empty.

`subscription_id` is not committed. It is taken from, in order: `infra/terraform.tfvars` (copy `terraform.tfvars.example`), `ARM_SUBSCRIPTION_ID`, or locally the subscription currently selected in the Azure CLI (`az account show`).

### 2. Replace the site content

Put your site in `web/`. The included `web/index.html` is only a placeholder.

- **Plain static site:** put the HTML, CSS, JS and assets directly in `web/`. They are deployed as-is.
- **Site with a build step** (Vite, React, etc.): add a `web/package.json` with a `build` script that outputs to `web/dist/`. The deploy script runs `npm ci` and `npm run build`, then deploys `web/dist/`.

With a build step, the deploy script also copies `staticwebapp.config.json`, `404.html` and `styles.css` from `web/` into `web/dist/` unless the build already produced a file with that name, so the defaults below are deployed either way and your own version wins. A framework with a `public/` folder (Vite, for example) can keep its own copies there.

#### Site defaults

`web/staticwebapp.config.json` is the [Static Web Apps configuration](https://learn.microsoft.com/azure/static-web-apps/configuration). It ships with:

| Header                      | Value                                                       |
| --------------------------- | ----------------------------------------------------------- |
| `Strict-Transport-Security` | `max-age=31536000`                                          |
| `Content-Security-Policy`   | Only the site's own files; no inline scripts or styles; no framing |
| `X-Content-Type-Options`    | `nosniff`                                                   |
| `Referrer-Policy`           | `strict-origin-when-cross-origin`                           |
| `X-Frame-Options`           | `DENY` (and `frame-ancestors 'none'` in the policy)         |
| `Permissions-Policy`        | Camera, microphone, geolocation and other sensors off       |

HSTS leaves out `includeSubDomains` on purpose: on a custom apex domain it would force HTTPS on every subdomain of it. Add it to the header once you know all of them support HTTPS.

An unknown path returns `web/404.html` with status 404.

The content security policy is strict on purpose, which is why the placeholder page keeps its CSS in `styles.css` and not in a `<style>` block. When your site needs more (a font or script from a CDN, an inline script), widen the matching directive in `Content-Security-Policy` instead of removing the header, for example `script-src 'self' https://cdn.example.com`.

**Single-page apps.** A single-page app handles its own routes, so every path that is not a file should serve `index.html`. That is off by default, because it would hide the 404 page. To turn it on, add this to `staticwebapp.config.json`:

```json
"navigationFallback": {
  "rewrite": "/index.html",
  "exclude": ["/assets/*", "/*.{css,js,png,jpg,gif,svg,ico,json,webmanifest}"]
}
```

Adjust `exclude` to the folders your build writes assets to, so that a missing asset still returns a 404 and not the app.

### 3. Terraform state storage

Terraform state is kept in an Azure Storage account so that local runs and GitHub Actions share it. Each project gets its own, which `provision.sh` (or `create-service-principal.sh`, whichever runs first) creates:

| Resource         | Name                                              |
| ---------------- | ------------------------------------------------- |
| Resource group   | `rg-<project>-tfstate-<location_short>`           |
| Storage account  | `st<project>tf<suffix>` (letters and digits only) |
| Container / blob | `tfstate` / `terraform.tfstate`                   |

Storage account names must be globally unique, so `<suffix>` is derived from the subscription ID and project name. It is the same on every run and every machine. 
The state is read and written with Entra ID sign-in, not with a storage key:

- **Shared-key access is off** on the account, so a leaked account key opens nothing.
- **Data access is a role.** An identity needs `Storage Blob Data Contributor` on the account. `create-service-principal.sh` gives it to the GitHub identity and to the person who runs the script.
- **Deleted state is recoverable.** Blob versioning is on, and soft delete is on for blobs and containers for 14 days, so earlier and deleted versions of the state can be restored.

`provision.sh` applies these settings on every run, so a storage account made by an earlier version of the template gets them on its next run.

The state lives outside the app's resource group on purpose: `terraform destroy` must not delete its own state.

To use an existing account instead, set `TFSTATE_RESOURCE_GROUP`, `TFSTATE_STORAGE_ACCOUNT`, `TFSTATE_CONTAINER` and `TFSTATE_KEY` (in `.env` and as GitHub variables). The script still creates them if they don't exist, and it applies the settings above to the account, shared-key access off included. Anything else that reads that account with a key stops working.

### 4. Configure local settings

```sh
cp .env.example .env
```

Nothing in it is required. It only holds optional overrides. `.env` is git-ignored.

Locally, Terraform authenticates with your `az login` session, so the `ARM_*` service principal variables are optional. Set them only if you want to run as the service principal. Because the state uses Entra ID sign-in, your user needs the `Storage Blob Data Contributor` role on the state account. `create-service-principal.sh` and `provision.sh` assign it to you when you are allowed to assign roles; otherwise ask an owner of the subscription to.

### 5. Provision the infrastructure

Run from the repository root, or use the **Provision Azure infrastructure** VS Code task (`Tasks: Run Task`):

```sh
sh scripts/provision.sh
```

The script registers the `Microsoft.Web` and `Microsoft.Storage` resource providers when you run it locally (it needs the right to, otherwise ask an owner), creates the resource groups and the state storage if needed, runs `terraform init` against the state and then `terraform apply`. The app resource group is created by the script, not by Terraform: Terraform only reads it. The script keeps the `project`, `environment`, `managed_by` and `owner` tags on it. The `tags` variable applies to the Static Web App. Locally it asks for confirmation before applying. After `apply`, the site URL is shown in the `default_hostname` output.

### 6. Deploy the site

Run from the repository root, or use the **Deploy to Azure** VS Code task:

```sh
sh scripts/deploy.sh
```

The script reads the deployment token from the Static Web App with the Azure CLI, so no token needs to be stored. To use a specific token instead, set `SWA_DEPLOYMENT_TOKEN` in the environment or in `.env`.

## GitHub Actions

One workflow, `provision-and-deploy.yml`, runs on push to `main`. It only runs the jobs whose files changed, and deploy always waits for provision, so a push that changes both never deploys to an app that doesn't exist yet:

| Job       | Runs when the push changes                                                                            |
| --------- | ----------------------------------------------------------------------------------------------------- |
| Provision | `infra/**`, `scripts/provision.sh`, `scripts/common.sh`, `.github/workflows/provision-and-deploy.yml` |
| Deploy    | `web/**`, `scripts/deploy.sh`, `scripts/common.sh`, `.github/workflows/provision-and-deploy.yml`      |

Running it manually (**Actions → Provision and deploy → Run workflow**) runs both jobs.

Both jobs run in the GitHub `production` environment. `create-service-principal.sh` creates it when the GitHub CLI is signed in, and the workflow creates it on its first run otherwise. The script restricts it to deployments from `main` (a branch rule), because the credential trusts the environment, not a branch: without the rule, a workflow on any pushed branch that names `production` could sign in to Azure. Re-running the script applies the rule to an environment that already exists and keeps the reviewers, wait timer, self-review and administrator-bypass settings you added (an environment restricted to protected branches is switched to the `main` rule). To require a reviewer before a push to `main` provisions or deploys, add them under **Settings → Environments → production**. The workflow does not need to change.

### Service principal

Both jobs sign in to Azure as a service principal using [OpenID Connect](https://learn.microsoft.com/azure/developer/github/connect-from-azure-openid-connect): GitHub issues a short-lived token for each run, so there is no client secret to store or rotate.

Create one per project from the repository root, or use the **Create GitHub service principal** VS Code task:

```sh
sh scripts/create-service-principal.sh
```

You need rights to create app registrations in Entra ID and to assign roles on the subscription. The script:

- creates two app registrations and service principals: `sp-<project>-github`, which provisions and deploys, and `sp-<project>-github-plan`, the pull request identity, which reads and manages previews but can't change anything else
- registers the `Microsoft.Web` and `Microsoft.Storage` resource providers, which the identity can't do itself
- creates the app and state resource groups and the state storage account
- gives `sp-<project>-github` Contributor on those two resource groups **only**, and `Storage Blob Data Contributor` on the state account. It gives `sp-<project>-github-plan` Reader on the two groups, `Storage Blob Data Reader` on the state account, and a custom role `swa-preview-deployer-<project>-<environment>-<location_short>-<suffix>` on the app resource group (the name is unique in the tenant) (it can read the Static Web App and its deployment token and delete preview environments, nothing more). It has no role on the subscription, so a leaked workflow can't touch anything else in it
- adds a federated credential for the `production` environment to `sp-<project>-github`, and one for pull requests of this repository to `sp-<project>-github-plan` only (the plan in the pull request checks, below). The identity that can write has no pull request credential, and a re-run removes one from it if an earlier version added it. The repository is taken from the `origin` remote (set `GITHUB_REPOSITORY=<owner>/<repo>` in the environment or `.env` to override). When the GitHub CLI is signed in, the subject format is read from GitHub, so repositories whose tokens use immutable IDs (`repo:<owner>@<id>/<repo>@<id>`) work too, and an existing credential with the wrong subject is updated
- creates the `production` environment if it is missing and the GitHub CLI is signed in, and restricts it to deployments from `main`. It applies the same rule to an existing environment and keeps its reviewers
- sets `ARM_CLIENT_ID`, `ARM_PLAN_CLIENT_ID`, `ARM_TENANT_ID` and `ARM_SUBSCRIPTION_ID` as repository variables if the [GitHub CLI](https://cli.github.com/) is installed and signed in, otherwise prints them to add by hand

It reuses whatever already exists, so it is safe to run again.

### Moving an existing project

A project made from an earlier version of the template had the identity as Contributor on the whole subscription, a credential for `main`, and Terraform creating the resource group. To move it:

1. Merge the template's changes into the project, but **don't push them to `main` yet**: the workflow would run in the `production` environment before its credential exists.
2. Run `sh scripts/create-service-principal.sh` with an account that may assign roles. It adds everything listed above (including the `main`-only rule on the `production` environment), then removes the subscription-wide Contributor role and the `main` credential. Nothing else is deleted.
3. Run `sh scripts/provision.sh` once, locally (the workflow on `main` is still the old one, and its credential is gone after step 2). It turns shared-key access off on the state account and soft delete on, and Terraform stops managing the resource group. It does this **without deleting it**: the state forgets the group, and the group and the Static Web App stay as they are.
4. Push to `main`. Step 2 also created the pull request identity and set `ARM_PLAN_CLIENT_ID`, so pull requests get the plan and a preview from then on.

If the project also uses other resource groups with this service principal, give it a role on them before step 2, because step 2 removes its access to the rest of the subscription.

### Repository variables

These live in **Settings → Secrets and variables → Actions → Variables**. None of them are secrets. Until `ARM_CLIENT_ID` is set, the workflow is skipped instead of failing:

| Name                      | Value                                                 |
| ------------------------- | ----------------------------------------------------- |
| `ARM_CLIENT_ID`           | Application (client) ID of the service principal      |
| `ARM_PLAN_CLIENT_ID`      | Application (client) ID of the pull request identity |
| `ARM_TENANT_ID`           | Tenant ID (`az account show --query tenantId -o tsv`) |
| `ARM_SUBSCRIPTION_ID`     | Subscription to deploy into                           |
| `RESOURCE_OWNER`          | Optional, value of the `owner` tag                    |
| `TFSTATE_RESOURCE_GROUP`  | Optional, overrides the state resource group          |
| `TFSTATE_STORAGE_ACCOUNT` | Optional, overrides the state storage account         |
| `TFSTATE_CONTAINER`       | Optional, defaults to `tfstate`                       |
| `TFSTATE_KEY`             | Optional, defaults to `terraform.tfstate`             |

On a new project, the first push after setting the variables runs both jobs only if it changes files for both. To provision and deploy everything at once, run the workflow manually.

### Pull request checks

`pr-checks.yml` runs on every pull request to `main`:

| Check                       | Runs for                    | Needs Azure |
| --------------------------- | --------------------------- | ----------- |
| `terraform fmt -check`      | every pull request          | no          |
| `terraform validate`        | every pull request          | no          |
| `shellcheck scripts/*.sh`   | every pull request          | no          |
| `terraform plan`            | pull requests from this repository only | yes |

A badly formatted Terraform file, an invalid configuration or a shellcheck error fails the run.

The plan reads the real state and is shown as one comment on the pull request, which is updated on each push (it is also in the run's summary). It never applies anything and takes no state lock, so it never blocks a deploy. The same plan runs locally with `sh scripts/plan.sh`. Until the project has been provisioned there is no state to read, and the comment says so instead of failing. An Azure error (for example a missing role) is not mistaken for that: the plan fails and says why. The plan job is skipped until the repository variables are set, like the deploy workflow.

**Pull requests from forks never sign in to Azure** and never run the plan: their code gets only the checks above.

**Pull requests sign in as a separate identity** (`sp-<project>-github-plan`), not as the one that provisions and deploys. For the plan it only reads: Reader on the two resource groups and `Storage Blob Data Reader` on the state. Pull request code can run during a plan (a Terraform `external` data source or `local-exec` runs commands), so the identity cannot change your infrastructure. Because it only reads, the plan compares your change with the state recorded by the last provision and does **not** refresh it from Azure: it shows what your change would do, and does not show drift made outside Terraform. The plan job is skipped until `ARM_PLAN_CLIENT_ID` is set.

What this identity can still reach, so know it before you give anyone write access: the state, which holds the Static Web App's deployment token, and, for previews (below), the token itself through a custom role. The token is a secret that can publish to the site, production included. A pull request's code can use it, so only give write access to people you would trust with that, and review changes to `.github/workflows/` and `infra/` before relying on a plan or a preview. For stronger isolation, run these jobs in a GitHub environment that needs a reviewer's approval, and trust that environment's credential instead of the pull request one.

The comment and the run summary are public on a public repository, so the plan is cleaned before it is shown: every GUID (subscription, tenant and client IDs) and the `owner` tag value are replaced. Resource names and the plan's changes are shown. The raw log is not printed in the run.

### Previews

`pr-preview.yml` gives every pull request from this repository its own preview of the site, in a [Static Web Apps preview environment](https://learn.microsoft.com/azure/static-web-apps/preview-environments) named `pr<number>`:

- **Opening the pull request** deploys the preview and posts its URL on the pull request, once.
- **Each push** deploys to the same preview, at the same URL, and posts nothing again.
- **Closing or merging** deletes the preview environment, and the comment is changed to say so.

Pull requests from forks get no preview and no Azure sign-in. The production site is never touched: the preview script refuses the production environment, and a preview is a separate environment with its own URL. The workflow is skipped until `ARM_PLAN_CLIENT_ID` is set, and it is skipped in the template repository itself, which is never provisioned.

The same scripts run locally: `sh scripts/preview.sh deploy pr12` prints the preview URL, and `sh scripts/preview.sh delete pr12` removes it. The name is letters and digits only, 16 characters at most.

Previews count against a limit: the **Free plan allows 3 preview environments at once**, the Standard plan 10 ([quotas](https://learn.microsoft.com/azure/static-web-apps/quotas)). With more open pull requests than that, the next preview fails to deploy until one is closed. The pull request identity can deploy to previews because it has a custom role that reads the deployment token. That adds no access it did not already have, because the same token is in the state, which the identity reads for the plan; see above for what it means. If you do not want previews, leave the workflow out or set no `ARM_PLAN_CLIENT_ID` (which also turns the plan off). Custom domains do not work with preview environments.

## Tearing down

```sh
terraform -chdir=infra destroy
```

Run `provision.sh` first on a fresh clone so Terraform is initialised against the remote state.

This removes the Static Web App but leaves both resource groups in place, because the scripts created them. Once you no longer need them, remove them too, together with the state:

```sh
az group delete --name rg-<project>-<environment>-<location_short>
az group delete --name rg-<project>-tfstate-<location_short>
```
