# Azure Static Web App template

This is a template to be used for creating static web apps, hosted on Azure.

It provisions an [Azure Static Web App](https://learn.microsoft.com/azure/static-web-apps/) with Terraform and deploys the contents of `web/` to it with the SWA CLI. Both run automatically from GitHub Actions, and can also be run locally.

## Repository layout

```text
infra/              Terraform for the Static Web App (it reads the resource group, which the scripts create)
scripts/            provision.sh - runs Terraform; deploy.sh - builds (if needed) and deploys web/;
                    plan.sh - shows what provision.sh would change, without changing anything;
                    preview.sh - deploys or deletes the preview environment of a pull request;
                    setup.sh - one-time setup of a project: state storage, roles and sign-in for GitHub Actions;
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

Resource names follow `<type>-<project>-<domain>-<environment>-<location_short>`, the same rule as the Vercel template, and are derived from the `project`, `domain`, `environment` and `location_short` variables:

| Resource       | Name                                                      |
| -------------- | --------------------------------------------------------- |
| Resource group | `rg-<project>-<domain>-<environment>-<location_short>`    |
| Static Web App | `stapp-<project>-<domain>-<environment>-<location_short>` |

Change the `default` of `project` in [infra/variables.tf](infra/variables.tf). It is `web-app` out of the box, so **change it for every new project**, otherwise resources will clash with other projects created from this template. The scripts refuse to run until it is changed. Use lowercase letters, numbers and hyphens.

Set it in `variables.tf` rather than `terraform.tfvars`: `.tfvars` files are git-ignored, so the GitHub workflow would never see them.

The other variables can be changed the same way:

| Variable          | Default      | Description                                      |
| ----------------- | ------------ | ------------------------------------------------ |
| `subscription_id` |              | Azure subscription to deploy into (see below)    |
| `project`         | `web-app`    | Project name used in resource names and tags     |
| `domain`          | `web`        | The part of the app the project serves, `web` or `shared`; used in resource names and tags. A closed list: add yours in `variables.tf` first |
| `environment`     | `prod`       | Environment name used in resource names and tags |
| `location`        | `westeurope` | Azure region for all resources                   |
| `location_short`  | `weu`        | Short region code used in resource names         |
| `sku_tier`        | `Free`       | Static Web App SKU (`Free` or `Standard`)        |
| `custom_domain`   |              | Optional custom domain, such as `www.example.com` (see below) |
| `custom_domain_validation` | `cname-delegation` | `cname-delegation` for a subdomain, `dns-txt-token` for an apex domain |
| `redirect_domains` | `[]`        | Extra domains that redirect to `custom_domain` (see Redirect domains below) |
| `cloudflare_dns`  | `false`      | Create the custom domain's DNS records in Cloudflare (see Cloudflare DNS below) |
| `owner`           |              | Owner tag on the resources (see below)           |
| `tags`            | `{}`         | Extra tags merged onto the default tags          |

> If you change `location`, also update `location_short` to match the new region.

`sku_tier` accepts only `Free` or `Standard`. Terraform rejects anything else (for example `Basic`) with a clear message at `plan` and `apply`, before it calls Azure. `terraform validate` does not check variable values, so it passes either way.

#### Custom domain

Set `custom_domain` (in `variables.tf`, like `project`) to attach your own domain. It is empty by default, and then nothing changes. With it set, Terraform adds the domain to the Static Web App, and the `custom_domain_dns_records` output lists the DNS record to create at your DNS provider:

- **A subdomain** such as `www.example.com` (`custom_domain_validation = "cname-delegation"`, the default): a `CNAME` from the domain to the app's default host name. Azure checks it when the domain is added, so create the record first, then apply.
- **An apex domain** such as `example.com` (`custom_domain_validation = "dns-txt-token"`): a `TXT` record with the validation token, and an `ALIAS` (also called `ANAME`) record to the default host name. Which record types you can create depends on your DNS provider. The token appears in the output after the first apply.

After the apply, run the **Show DNS records** task in VS Code (or `sh scripts/dns-records.sh`) to print the records to create at your DNS provider: type, name and value of each, including the ownership check. It only reads the recorded state, with your `az login` and the read access you already have, and changes nothing. With no custom domain set, no state storage yet (run `setup.sh` or `provision.sh`), or a domain that is not applied yet, it says so.

#### Redirect domains (optional)

To answer on more than one domain, list the others in `redirect_domains` in `infra/variables.tf`, next to `custom_domain`:

```hcl
default = [
  { domain = "old.example.com" },
  { domain = "example.org", cloudflare_dns = true },
]
```

`custom_domain` serves the site. Each redirect domain is added to the Static Web App as a custom domain, and Azure answers it with a permanent **301** to the main domain, keeping the path and query string. The list is empty by default and then nothing changes. A redirect domain needs a `custom_domain`: with it empty, the plan stops.

- **Validation is derived from the domain.** An apex domain (`example.org`) is validated by a `TXT` token and a subdomain (`old.example.com`) by `CNAME` delegation, as for the main domain. There is no setting for it, and it counts labels: an apex domain under a multi-part suffix (`example.co.uk`) is treated as a subdomain, which Azure rejects, so such domains are not supported as redirect domains.
- **Plan limits.** An app has at most 2 custom domains on the **Free** plan and 5 on **Standard**, so `redirect_domains` takes at most **1** domain on Free and **4** on Standard (the main domain is one of them). A longer list stops the plan, with a message naming the plan and its limit.
- **Cloudflare, per domain.** Each redirect domain has its own `cloudflare_dns` flag, off by default, independent of the main domain's and of the other domains, for a project whose domains are not all in Cloudflare. **On:** the apply creates the domain's records in its own Cloudflare zone, the same ones as for the main domain (a `CNAME`, and for an apex domain the `TXT` token as well). **Off:** you create its records at its own DNS provider. For a **subdomain**, create the `CNAME` to the app's default host name **before** the apply, as for the main domain: Azure checks it when the domain is added, so the apply fails without it. The host name is the `default_hostname` output, and the main domain's records in **Show DNS records** point at it too. For an **apex domain**, the `TXT` token only exists once the domain is added: apply first, then create the `TXT` token and the `ALIAS` from the `redirect_domain_dns_records` output, which the **Show DNS records** task prints after the main domain's.

**Set the default domain in the Azure portal, once, after the first apply.** Azure redirects every other domain of the app to the one marked as its *default domain*, and nothing but the portal can mark it: neither Azure's REST API (so not Terraform) nor the Azure CLI has a way to set or read it. Until it is set, the redirect domains **serve the site instead of redirecting**. In the portal, open the Static Web App, **Custom domains**, select the main domain (`custom_domain`) and choose **Set default**, then check that a redirect domain answers with a `301` and the `Location` of the main domain (`curl -I https://old.example.com/some/path`). Terraform does not manage it, so later applies leave it alone; set it again if the main domain is ever removed and added back. See [Manage the default domain](https://learn.microsoft.com/azure/static-web-apps/custom-domain-default).

#### Cloudflare DNS (optional)

If the domain's DNS is on Cloudflare, Terraform can create the site's records for you. Set `cloudflare_dns = true` in `infra/variables.tf`, next to `custom_domain`. It is off by default: then there is no Cloudflare resource, no token is needed and you create the records by hand from the **Show DNS records** task.

With it on, the same apply that adds the domain also creates the records of the output in the domain's Cloudflare zone, DNS only (not proxied). A redirect domain with its own flag on gets the same records in its own zone:

- **A subdomain** (`cname-delegation`): the `CNAME`. It is created before the domain is added, so Azure finds it when it checks.
- **An apex domain** (`dns-txt-token`): the `TXT` token and the alias. Cloudflare serves the alias as a `CNAME` at the apex (CNAME flattening). The domain is added first, because the token only exists once it is, so the `TXT` record follows in the same apply.

Other things to know:

- **Only the site's records.** Terraform manages those records and never reads, changes or deletes any other record in the zone, such as email records.
- **An existing record is taken over.** If a record with the same name and type is already in the zone (one you added by hand, say), the first apply sets it to the needed value instead of failing or duplicating it, and the domain keeps resolving. The plan shows it as a create.
- **The zone is the last two labels of `custom_domain`**: `example.com` for `example.com` or `www.example.com`. Domains under a multi-part suffix, such as `example.co.uk`, are not supported: leave `cloudflare_dns` off and add the records by hand.
- **The token.** Create a [Cloudflare API token](https://dash.cloudflare.com/profile/api-tokens) with **Zone: Read** and **DNS: Edit** on **every zone Terraform manages**: the zone of `custom_domain` when `cloudflare_dns` is on, and the zone of each redirect domain whose flag is on (limit it to those zones, not the whole account), and set it as `CLOUDFLARE_API_TOKEN` in `.env`. `setup.sh` stores it as the repository secret `CLOUDFLARE_API_TOKEN`, which the pull request plan and the provision job both read (a pull request plan has no environment, so it cannot have an environment secret). It is never printed or committed. Only pull requests from this repository get it, never forks, so limit it to those zones and give it an expiry date.
- **If something is missing** (the switch is on but there is no token or no `custom_domain`, or a zone is not found or not visible to the token), the plan stops with a message saying what to set.

The plan on a pull request shows the records before they are applied on `main`.

The custom domain needs no role beyond Contributor on the app resource group, which the identity that provisions already has. Previews do not use the custom domain. The Free plan allows 2 custom domains, the Standard plan 6.

`owner` is taken from `RESOURCE_OWNER` (in `.env` or as a GitHub variable). The tag is left out when it is empty. The scripts put the tags on the create call of the resource groups and the state storage account, not after it, so a tag policy that denies untagged resources lets them through. If your organization requires an `owner` tag, set `RESOURCE_OWNER` before running `setup.sh` or `provision.sh`: without it the script prints a warning and Azure refuses the create. The default tags are `app` (the `project` name), `environment`, `region`, `managedby` (the repository, `owner/repo`), `hosted=azure` and `owner`, the same keys as the Vercel template; the state resources use `environment=global`. They are set in `infra/main.tf` for the Terraform resources and in `with_tags` in `scripts/common.sh` for the resource groups and the state account. Projects set up with the earlier version carry `project` and `managed_by` tags instead: the next apply replaces them on the Static Web App, and the scripts add the new keys to the app resource group next to the old ones. The state resource group and the state storage account are tagged only when they are created, so a project from the earlier version keeps `project` and `managed_by` on them: add the new keys with `az tag update --operation Merge` if your tag policy needs them. Tag policies that require other tags need them added in both places.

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

Terraform state is kept in an Azure Storage account so that local runs and GitHub Actions share it. Each project gets its own, which `provision.sh` (or `setup.sh`, whichever runs first) creates:

| Resource         | Name                                                      |
| ---------------- | --------------------------------------------------------- |
| Resource group   | `rg-<project>-<domain>-global-<location_short>`           |
| Storage account  | `st<project><domain>tf<suffix>` (letters and digits only) |
| Container / blob | `tfstate` / `terraform.tfstate`                           |

Storage account names must be globally unique, so `<suffix>` is derived from the subscription ID and project name. It is the same on every run and every machine. The account name has at most 24 characters, so `project` and `domain` share 12 letters and digits; the scripts stop with a message before creating anything when the name is longer.
The state is read and written with Entra ID sign-in, not with a storage key:

- **Shared-key access is off** on the account, so a leaked account key opens nothing.
- **Data access is a role.** An identity needs `Storage Blob Data Contributor` on the account. `setup.sh` gives it to the GitHub identity and to the person who runs the script.
- **Deleted state is recoverable.** Blob versioning is on, and soft delete is on for blobs and containers for 14 days, so earlier and deleted versions of the state can be restored.

`provision.sh` applies these settings on every run, so a storage account made by an earlier version of the template gets them on its next run.

The state lives outside the app's resource group on purpose: `terraform destroy` must not delete its own state.

To use an existing account instead, set `TFSTATE_RESOURCE_GROUP`, `TFSTATE_STORAGE_ACCOUNT`, `TFSTATE_CONTAINER` and `TFSTATE_KEY` (in `.env` and as GitHub variables). The script still creates them if they don't exist, and it applies the settings above to the account, shared-key access off included. Anything else that reads that account with a key stops working.

#### Projects made before the domain part

The domain part changed the default names. For a project made from an earlier version of the template, the next `provision.sh` run would find no state at the new names, so it would create new, empty state storage and a second Static Web App, and the old ones would stay behind. Pick one of these before running it again.

Old names, with `<suffix>` unchanged (it does not depend on the domain):

| Resource              | Old name                                         |
| --------------------- | ------------------------------------------------ |
| State resource group  | `rg-<project>-tfstate-<location_short>`          |
| State storage account | `st<project, first 12 characters>tf<suffix>`     |
| App resource group    | `rg-<project>-<environment>-<location_short>`    |
| Static Web App        | `stapp-<project>-<environment>-<location_short>` |

**Keep the old names.** This changes nothing in Azure.

1. Set `TFSTATE_RESOURCE_GROUP` and `TFSTATE_STORAGE_ACCOUNT` to the old state names, in `.env` and as GitHub variables, so the existing state is used.
2. Remove the domain from the app names again: in `infra/main.tf` (the resource group data source and the Static Web App `name`) and in `app_resource_group` and `app_name` in `scripts/common.sh`. `deploy.sh` and `preview.sh` look the app up by `app_name`, so without this they find no deployment token.
3. Run `terraform plan` (or `plan.sh`) and check that it shows no replacement of the app.
4. Set `preview_role` in `scripts/setup.sh` back to its old name too (`swa-preview-deployer-<project>-<environment>-<location_short>-<suffix>`), otherwise `setup.sh` creates a second preview role next to the old one.

**Move to the new names.** The Static Web App is created again, so it gets a new default hostname and a new deployment token, and the site is unavailable at the old name once the old app is deleted.

1. Leave `custom_domain` empty, run `provision.sh` with the old `TFSTATE_*` values unset. It creates the new state storage, resource group and Static Web App. The new app cannot take a custom domain the old app still holds.
2. Deploy the site and check it on the new default hostname.
3. With the old `TFSTATE_*` values and the old names (steps 1 and 2 above) in a separate checkout, run `terraform destroy` to remove the old app and its custom domain. Then delete the old state resource group, the old app resource group if nothing else is in it, and the old preview role (`swa-preview-deployer-<project>-<environment>-<location_short>-<suffix>`, in the tenant).
4. Point the DNS records at the new app, set `custom_domain` and run `provision.sh` again. `dns-records.sh` shows the records. With `cname-delegation`, Azure checks the CNAME when the domain is added, so the DNS change has to come first. The domain is down between step 3 and the end of this step.

Existing resources keep their old tags until they are retagged; see the tags note above.

### 4. Configure local settings

```sh
cp .env.example .env
```

Nothing in it is required. It only holds optional overrides. `.env` is git-ignored.

Locally, Terraform authenticates with your `az login` session, so `ARM_CLIENT_SECRET` is optional. Set it (with `ARM_CLIENT_ID` and `ARM_TENANT_ID`) only if you want to run as a service principal. Because the state uses Entra ID sign-in, your user needs the `Storage Blob Data Contributor` role on the state account. `setup.sh` and `provision.sh` assign it to you when you are allowed to assign roles; otherwise ask an owner of the subscription to.

### 5. Provision the infrastructure

Run from the repository root, or use the **Provision Azure infrastructure** VS Code task (`Tasks: Run Task`):

```sh
sh scripts/provision.sh
```

The script registers the `Microsoft.Web` and `Microsoft.Storage` resource providers when you run it locally (it needs the right to, otherwise ask an owner), creates the resource groups and the state storage if needed, runs `terraform init` against the state and then `terraform apply`. The app resource group is created by the script, not by Terraform: Terraform only reads it. The script keeps the default tags (see above: `app`, `environment`, `region`, `managedby`, `hosted` and `owner`) on it. The `tags` variable applies to the Static Web App. Locally it asks for confirmation before applying. After `apply`, the site URL is shown in the `default_hostname` output.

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

Both jobs run in the GitHub `production` environment. `setup.sh` creates it when the GitHub CLI is signed in, and the workflow creates it on its first run otherwise. The script restricts it to deployments from `main` (a branch rule), because the credential trusts the environment, not a branch: without the rule, a workflow on any pushed branch that names `production` could sign in to Azure. Re-running the script applies the rule to an environment that already exists and keeps the reviewers, wait timer, self-review and administrator-bypass settings you added (an environment restricted to protected branches is switched to the `main` rule). To require a reviewer before a push to `main` provisions or deploys, add them under **Settings → Environments → production**. The workflow does not need to change.

### Sign-in from GitHub Actions

Both jobs sign in to Azure with [OpenID Connect](https://learn.microsoft.com/azure/developer/github/connect-from-azure-openid-connect): GitHub issues a short-lived token for each run, so there is no client secret to store or rotate. They sign in as two **shared** user-assigned managed identities that you create once for all your GitHub repositories, not per project:

- the **deploy identity** provisions and deploys. It is trusted only from the `production` environment of a repository, which only deploys from `main`
- the **pull request identity** reads the state and the resources for the plan and deploys previews. It is trusted only from pull requests of a repository and can never write the state or touch production

The template creates neither of them and names neither of them. It reads their client IDs, and the tenant, from variables (see below). Create them once, with the roles and credentials of every project coming from that project's own `setup.sh`.

Set up a project from the repository root, or use the **Set up the project (setup.sh)** VS Code task:

```sh
sh scripts/setup.sh
```

You need rights to assign roles on the subscription and to write federated credentials on the two identities, and the GitHub CLI signed in (`gh auth login`) to read the variables. The script first reads `ARM_CLIENT_ID`, `ARM_PLAN_CLIENT_ID` and `ARM_TENANT_ID`, finds the two identities, and stops before changing anything if a variable is missing or an identity can't be found. Then it:

- registers the `Microsoft.Web` and `Microsoft.Storage` resource providers, which the identities can't do themselves
- creates the app and state resource groups and the state storage account
- gives the deploy identity Contributor on those two resource groups **only**, and `Storage Blob Data Contributor` on the state account. It gives the pull request identity Reader on the two groups, `Storage Blob Data Reader` on the state account, and a custom role `swa-preview-deployer-<project>-<environment>-<location_short>-<suffix>` on the app resource group (the name is unique in the tenant; it can read the Static Web App and its deployment token and delete preview environments, nothing more). Neither has a role on the subscription. Each setup adds roles on its own project's groups only, but the identities are shared, so over time each one holds the roles of **every** project whose setup ran. A production workflow in any of those repositories can sign in as the deploy identity (Contributor on every project's groups and state), and a pull request in any of them as the pull request identity (it reads every project's state and Static Web App deployment token, and can deploy to their previews). Only give write access to repositories that use the pair to people you trust with all of them. To isolate a project, set `ARM_CLIENT_ID` and `ARM_PLAN_CLIENT_ID` as variables of that repository, pointing at identities of its own (see below)
- adds a federated credential for the `production` environment to the deploy identity, and one for pull requests of this repository to the pull request identity only (the plan in the pull request checks, below). The deploy identity has no pull request credential, and the pull request identity has no production one. Setup checks this before it changes anything: if the deploy identity holds a credential that trusts a pull request or the `plan` environment, it names the credential and stops, and you delete it yourself. Credential names start with `gh-<owner>-<repo>` (characters Azure does not accept become `-`), so every repository gets its own. The repository is taken from the `origin` remote (set `GITHUB_REPOSITORY=<owner>/<repo>` in the environment or `.env` to override). The subject format is read from GitHub, so repositories whose tokens use immutable IDs (`repo:<owner>@<id>/<repo>@<id>`) work too. A credential of this name that holds the same subject in the other format is updated; one that trusts another repository stops the script, naming it
- creates the `production` environment if it is missing, and restricts it to deployments from `main`. It applies the same rule to an existing environment and keeps its reviewers
- sets `ARM_SUBSCRIPTION_ID` as a repository variable, and no other. If the GitHub CLI is not signed in, it prints the variable to add by hand, and reads the three identity variables from the environment of the command instead

It reuses whatever already exists, so it is safe to run again. Run it for one repository at a time: Azure rejects credentials written to one identity at the same time.

**A project set up with an earlier version of the template** has its own app registrations and repository variables, and there is no migration script. To move it: delete the repository variables `ARM_CLIENT_ID`, `ARM_PLAN_CLIENT_ID` and `ARM_TENANT_ID`, so the organization ones apply; run `sh scripts/setup.sh`; then delete the old app registrations `sp-<project>-github` and `sp-<project>-github-plan`, which removes their credentials. Azure keeps their role assignments as "Identity not found", so delete those on the project's resource groups and state account too.

**One pair of identities holds 20 repositories.** A managed identity takes at most 20 federated credentials, and every repository uses one on each identity. For the 21st repository, create a second pair (for example with the suffix `-02`) and set `ARM_CLIENT_ID` and `ARM_PLAN_CLIENT_ID` as variables of that repository. Setup then uses those. The same applies to a project that needs identities of its own for any other reason.

### Repository variables

These live in **Settings → Secrets and variables → Actions → Variables**. None of them are secrets. Until `ARM_CLIENT_ID` and `ARM_SUBSCRIPTION_ID` are set, the workflow is skipped instead of failing. `ARM_SUBSCRIPTION_ID` is the one `setup.sh` writes to the repository, so a repository that has not run setup skips every job that signs in to Azure, even when the organization sets the identity variables. A variable of the repository wins over one of the organization with the same name, which is how GitHub resolves them for the workflows and how `setup.sh` reads them.

| Name                      | Value                                                                    | Set on                                      |
| ------------------------- | ------------------------------------------------------------------------ | ------------------------------------------- |
| `ARM_CLIENT_ID`           | Client ID of the deploy identity                                         | Organization, or the repository to override |
| `ARM_PLAN_CLIENT_ID`      | Client ID of the pull request identity                                   | Organization, or the repository to override |
| `ARM_TENANT_ID`           | Tenant ID (`az account show --query tenantId -o tsv`)                    | Organization, or the repository to override |
| `ARM_SUBSCRIPTION_ID`     | Subscription to deploy into                                              | The repository only (`setup.sh` sets it)    |
| `RESOURCE_OWNER`          | Optional, value of the `owner` tag                                       | The repository                              |
| `TFSTATE_RESOURCE_GROUP`  | Optional, overrides the state resource group                             | The repository                              |
| `TFSTATE_STORAGE_ACCOUNT` | Optional, overrides the state storage account                            | The repository                              |
| `TFSTATE_CONTAINER`       | Optional, defaults to `tfstate`                                          | The repository                              |
| `TFSTATE_KEY`             | Optional, defaults to `terraform.tfstate`                                | The repository                              |

If an organization variable is limited to selected repositories, include this one. Outside an organization, set the three identity variables on the repository.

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

The plan reads the real state and is shown as one comment on the pull request, which is updated on each push (it is also in the run's summary). It never applies anything and takes no state lock, so it never blocks a deploy. The same plan runs locally with `sh scripts/plan.sh`. Until the project has been provisioned there is no state to read, and the comment says so instead of failing. An Azure error (for example a missing role) is not mistaken for that: the plan fails and says why. The plan job is skipped until `ARM_PLAN_CLIENT_ID` and `ARM_SUBSCRIPTION_ID` are set, like the deploy workflow.

**Pull requests from forks never sign in to Azure** and never run the plan: their code gets only the checks above.

**Pull requests sign in as a separate identity** (the one in `ARM_PLAN_CLIENT_ID`), not as the one that provisions and deploys. For the plan it only reads: Reader on the two resource groups and `Storage Blob Data Reader` on the state. Pull request code can run during a plan (a Terraform `external` data source or `local-exec` runs commands), so the identity cannot change your infrastructure. Because it only reads, the plan compares your change with the state recorded by the last provision and does **not** refresh it from Azure: it shows what your change would do, and does not show drift made outside Terraform. The plan job is skipped until `ARM_PLAN_CLIENT_ID` and `ARM_SUBSCRIPTION_ID` are set.

What this identity can still reach, so know it before you give anyone write access: the state, which holds the Static Web App's deployment token, and, for previews (below), the token itself through a custom role. The token is a secret that can publish to the site, production included. A pull request's code can use it, so only give write access to people you would trust with that, and review changes to `.github/workflows/` and `infra/` before relying on a plan or a preview. **Because the pull request identity is shared, this holds for every project that uses the pair: a pull request in any of those repositories can read the deployment token of every other project's Static Web App and publish to its production site.** This is accepted by design, and the template has no per-project preview identity. Only give write access to a repository that uses the pair to people you trust with all of them, or give a project identities of its own (repository variables `ARM_CLIENT_ID` and `ARM_PLAN_CLIENT_ID`). For stronger isolation, run these jobs in a GitHub environment that needs a reviewer's approval, and trust that environment's credential instead of the pull request one.

The comment and the run summary are public on a public repository, so the plan is cleaned before it is shown: every GUID (subscription, tenant and client IDs) and the `owner` tag value are replaced. Resource names and the plan's changes are shown. The raw log is not printed in the run.

### Previews

`pr-preview.yml` gives every pull request from this repository its own preview of the site, in a [Static Web Apps preview environment](https://learn.microsoft.com/azure/static-web-apps/preview-environments) named `pr<number>`:

- **Opening the pull request** deploys the preview and posts its URL on the pull request, once.
- **Each push** deploys to the same preview, at the same URL, and posts nothing again.
- **Closing or merging** deletes the preview environment, and the comment is changed to say so.

Pull requests from forks get no preview and no Azure sign-in. The production site is never touched: the preview script refuses the production environment, and a preview is a separate environment with its own URL. The workflow is skipped until `ARM_PLAN_CLIENT_ID` and `ARM_SUBSCRIPTION_ID` are set, and it is skipped in the template repository itself, which is never provisioned.

The same scripts run locally: `sh scripts/preview.sh deploy pr12` prints the preview URL, and `sh scripts/preview.sh delete pr12` removes it. The name is letters and digits only, 16 characters at most.

Previews count against a limit: the **Free plan allows 3 preview environments at once**, the Standard plan 10 ([quotas](https://learn.microsoft.com/azure/static-web-apps/quotas)). With more open pull requests than that, the next preview fails to deploy until one is closed. The pull request identity can deploy to previews because it has a custom role that reads the deployment token. Within one project that adds no access it did not already have, because the same token is in the state, which the identity reads for the plan. Across projects that share the identity pair it does add access; see above. If you do not want previews, leave the workflow out or set no `ARM_PLAN_CLIENT_ID` (which also turns the plan off). Custom domains do not work with preview environments.

## Tearing down

```sh
terraform -chdir=infra destroy
```

Run `provision.sh` first on a fresh clone so Terraform is initialised against the remote state.

This removes the Static Web App but leaves both resource groups in place, because the scripts created them. Once you no longer need them, remove them too, together with the state:

```sh
az group delete --name rg-<project>-<domain>-<environment>-<location_short>
az group delete --name rg-<project>-<domain>-global-<location_short>
```
