# GitHub Runner Module (github-runner)

## Contents

* [Overview](#overview)
* [Getting Started](#getting-started)
* [Documentation](#documentation)

## Overview

This optional module makes `jumplinux2` a [GitHub Actions self-hosted runner](https://docs.github.com/actions/hosting-your-own-runners/managing-self-hosted-runners/about-self-hosted-runners) for the [Azure Sandbox](https://github.com/Azure-Samples/azuresandbox) repository. `rg-devops-iac` creates it when `enable_github_runner` is true. Without it, `rg-devops-iac` is a basic Terraform execution environment.

The runner requires `deployment_identity` to be `managed_identity` or `oidc`. With `managed_identity`, jobs on the runner use the deployment identity attached to `jumplinux2`. With `oidc`, this module adds federated identity credentials so jobs can sign in as the deployment identity.

The module creates, depending on its inputs:

* The [GitHub Actions runner](https://github.com/actions/runner) agent on `jumplinux2`, installed and registered by a managed Run Command. See [Runner Installation](#runner-installation).
* GitHub Actions federated identity credentials on the rg-devops-iac [deployment identity](../../README.md#optional-deployment-identity), when `deployment_identity` is `oidc`. See [OIDC Federated Identity Credentials](#oidc-federated-identity-credentials).
* A separate runner power state identity, when `deployment_identity` is `oidc`. See [Runner Power State Identity](#runner-power-state-identity).

The runner exists to run the Azure Sandbox [Sandbox deployment workflow](../../../../../.github/workflows/sandbox-deployment.yml), which supports the **release gate** and **on-demand deployment** use cases. The workflow's design, prerequisites, configuration, setup and runs are documented in [Sandbox deployment workflow](../../../../../CONTRIBUTING.md#sandbox-deployment-workflow) in CONTRIBUTING.md.

## Getting Started

The **devops administrator** deploys rg-devops-iac with the runner from an interactive Terraform execution environment. Arrange the [workflow prerequisites](../../../../../CONTRIBUTING.md#workflow-prerequisites) first.

* [Step 1: Log In and Initialize Terraform](#step-1-log-in-and-initialize-terraform)
* [Step 2: Configure Variables](#step-2-configure-variables)
* [Step 3: Create a Registration Token](#step-3-create-a-registration-token)
* [Step 4: Validate and Apply Configuration](#step-4-validate-and-apply-configuration)
* [Step 5: Collect Configuration Values](#step-5-collect-configuration-values)
* [Step 6: Grant Microsoft Graph Permissions](#step-6-grant-microsoft-graph-permissions)
* [Step 7: Configure GitHub Variables and Secrets](#step-7-configure-github-variables-and-secrets)
* [Step 8: Complete Smoke Testing](#step-8-complete-smoke-testing)

### Step 1: Log In and Initialize Terraform

In the rg-devops-iac Getting Started, follow the [Log In](../../README.md#step-1-log-in), [Clone the Repository](../../README.md#step-2-clone-the-repository) and [Initialize Terraform](../../README.md#step-3-initialize-terraform) steps.

**NOTE:** Before continuing, the **devops administrator** confirms that their role assignments in [Personas and Role Assignments](../../README.md#personas-and-role-assignments) are active on the subscription, and activates any that are PIM eligible. They also need the GitHub **Admin** role on the target repository, which may also be granted just in time.

### Step 2: Configure Variables

Create `terraform.tfvars` as in the rg-devops-iac [Configure Variables](../../README.md#step-4-configure-variables) step, then add the runner settings from [Workflow configuration](../../../../../CONTRIBUTING.md#workflow-configuration). For example, with `oidc`:

```hcl
enable_graph_reader_identity = true
deployment_identity          = "oidc"
enable_github_runner         = true
```

### Step 3: Create a Registration Token

In the shell that runs Terraform, sign in to the [GitHub CLI](https://cli.github.com) as a repository administrator (Admin role), then source the token script. It reads `github_runner_url` from `terraform.tfvars` and sets `TF_VAR_github_runner_token` without displaying it:

```bash
source ./modules/github-runner/scripts/new-runner-registration-token.sh
```

The token expires after one hour, so complete Step 4 in the same shell within the hour. See [Runner Installation](#runner-installation).

### Step 4: Validate and Apply Configuration

```bash
terraform validate
terraform plan -out=freshapply.tfplan
terraform apply freshapply.tfplan
```

### Step 5: Collect Configuration Values

Make a note of the following values. They are used in subsequent steps.

Value | From | Used in | Modes
--- | --- | --- | ---
Deployment identity client id | `deployment_identity.client_id` in `terraform output` | `client_id` in `SANDBOX_TFVARS_HCL` | Both
Graph reader identity id | `graph_reader_identity.id` in `terraform output` | `graph_reader_identity_id` in `SANDBOX_TFVARS_HCL` | Both
Storage account name | `resource_names.storage_account` in `terraform output` | `storage_account_name` in `SANDBOX_BACKEND_HCL` | Both
Tenant id | `entra_tenant_id` in `terraform.tfvars` | `SANDBOX_BACKEND_HCL`, `SANDBOX_TFVARS_HCL`, `AZURE_TENANT_ID` | Both
Subscription id | `subscription_id` in `terraform.tfvars` | `SANDBOX_BACKEND_HCL`, `SANDBOX_TFVARS_HCL` | Both
Location | `location` in `terraform.tfvars` | `location` in `SANDBOX_TFVARS_HCL` | Both
Operator object id | `az ad user show --id OPERATOR-UPN --query id -o tsv` | `operator_object_id` in `SANDBOX_TFVARS_HCL` | Both
Runner power state identity client id | `github_runner.power_state_identity_client_id` in `terraform output` | `RUNNER_POWER_STATE_CLIENT_ID` | `oidc`
`jumplinux2` resource id | `resource_ids.virtual_machine_jumplinux2` in `terraform output` | `RUNNER_VM_ID` | `oidc`

### Step 6: Grant Microsoft Graph Permissions

If the sandbox configuration uses Microsoft Graph, for example to create security groups, the **entra administrator** grants the deployment identity and the graph reader identity standing Microsoft Graph permissions. See rg-devops-iac [Granting Microsoft Graph Permissions](../../README.md#optional-granting-microsoft-graph-permissions).

```bash
./scripts/grant-graph-permissions.sh
```

### Step 7: Configure GitHub Variables and Secrets

The **devops administrator** creates the deployment environments with the protection rules in [Deployment environments and identities](../../../../../CONTRIBUTING.md#deployment-environments-and-identities), then sets these values. See [Workflow configuration](../../../../../CONTRIBUTING.md#workflow-configuration) for details:

* The `SANDBOX_AUTH_MODE` repository variable, set to `managed_identity` or `oidc`. Must match [`auth_mode`](../../../../../README.md#deployment-identity) used in the Azure Sandbox configuration.
* The `SANDBOX_BACKEND_HCL` and `SANDBOX_TFVARS_HCL` secrets, in both the `sandbox-deployment` and `sandbox-release-gate` environments. See below for examples.
* With `oidc`, the `RUNNER_POWER_STATE_CLIENT_ID`, `AZURE_TENANT_ID` and `RUNNER_VM_ID` secrets in the `sandbox-runner-power-state` environment.

Example `SANDBOX_BACKEND_HCL`. Don't set `key` or any credential, because each run sets its own state key:

```hcl
terraform {
  backend "azurerm" {
    use_azuread_auth     = true
    use_msi              = true
    tenant_id            = "<entra-tenant-id>"
    subscription_id      = "<azure-subscription-id>"
    storage_account_name = "<resource_names.storage_account>"
    container_name       = "tfstate"
  }
}
```

Example `SANDBOX_TFVARS_HCL` for a release run with `oidc`:

```hcl
auth_mode                = "oidc"
client_id                = "<deployment_identity.client_id>"
entra_tenant_id          = "<entra-tenant-id>"
graph_reader_identity_id = "<graph_reader_identity.id>"
location                 = "<location>"
operator_object_id       = "<operator-object-id>"
subscription_id          = "<azure-subscription-id>"

tags = {
  project     = "sand",
  costcenter  = "mycostcenter",
  environment = "dev"
}

enable_module_vnet_app         = true
enable_module_vm_jumpbox_linux = true
enable_module_vm_mssql_win     = true
enable_module_mssql            = true
enable_module_mysql            = true
enable_module_vwan             = true
```

### Step 8: Complete Smoke Testing

Navigate to the target repository on GitHub > *Settings* > *Actions* > *Runners* and verify that a runner named *jumplinux2* is listed with an *Idle* status and the expected labels.

## Documentation

This section provides additional information on various aspects of this module.

* [Dependencies](#dependencies)
* [Module Structure](#module-structure)
* [Input Variables](#input-variables)
* [Module Resources](#module-resources)
* [Outputs](#outputs)
* [Runner Installation](#runner-installation)
* [Elevated Permissions for Integration Tests](#elevated-permissions-for-integration-tests)
* [Terraform Version on the Runner](#terraform-version-on-the-runner)
* [Terraform State](#terraform-state)
* [OIDC Federated Identity Credentials](#oidc-federated-identity-credentials)
* [Runner Power State Identity](#runner-power-state-identity)

### Dependencies

This module depends upon resources provisioned by `rg-devops-iac`:

* The resource group.
* The `jumplinux2` VM, from the [vm-jumpbox-linux](../vm-jumpbox-linux/README.md) module. It hosts the Run Command that installs the runner, and scopes the runner power state identity's role assignment.
* The [deployment identity](../../README.md#optional-deployment-identity), only when `deployment_identity` is `oidc`. This module adds federated identity credentials to it.

`rg-devops-iac` passes the VM id from the `vm-jumpbox-linux` module's `virtual_machine_extensions_complete` output, which is available only after the VM's extensions are installed, so installing the runner doesn't contend with them for the apt locks.

The Run Command that installs the runner also installs the VPN tunnel scripts from Azure Sandbox's root `scripts/` directory. The `vwan` integration tests use them to open a VPN tunnel. See [Elevated Permissions for Integration Tests](#elevated-permissions-for-integration-tests).

### Module Structure

This module is organized as follows:

```plaintext
├── scripts/                              # Runner, administrator and workflow scripts
│   ├── configure-github-runner.sh        # Runner: installs and registers the runner
│   ├── Connect-SandboxRunner.ps1         # Workflow: runs unit tests as the deployment identity
│   ├── Invoke-RunnerPowerState.sh        # Workflow: starts and stops jumplinux2
│   ├── Invoke-SandboxDeployment.ps1      # Workflow: runs the deployment stages
│   ├── Invoke-SandboxDeployment.sh       # Workflow: Bash entry point for the .ps1
│   ├── new-runner-registration-token.sh  # Administrator: gets a registration token (sourced)
│   ├── SandboxOidc.ps1                   # Workflow: OIDC sign-in helpers
│   ├── SandboxProgress.ps1               # Workflow: progress parsing helpers
│   ├── SandboxRedaction.ps1              # Workflow: redacts ids and tags from job output
│   └── SandboxTerraformError.ps1         # Workflow: extracts Terraform errors for job output
├── compute.tf                            # Run Command that installs the runner
├── locals.tf                             # Repository ids and OIDC subjects
├── main.tf                               # Repository lookup, federated credentials, power state identity and checks
├── outputs.tf                            # Output values
├── terraform.tf                          # Terraform configuration block
└── variables.tf                          # Input variables
```

### Input Variables

This section lists the input variables used in this module. All of them except `github_runner_version` are set by the root module. Those that come from root variables are documented in [Optional: GitHub Self-Hosted Runner Configuration](../../README.md#optional-github-self-hosted-runner-configuration).

Variable | Default | Description
--- | --- | ---
deployment_identity | | `managed_identity` or `oidc`. The federated identity credentials and runner power state identity are created only for `oidc`.
deployment_identity_github_environments | | The GitHub Actions environments whose jobs can sign in as the deployment identity. Only used when `deployment_identity` is `oidc`.
deployment_identity_id | | The resource id of the rg-devops-iac [deployment identity](../../README.md#optional-deployment-identity).
github_repository_id | `null` | The numeric id of the GitHub repository. Only used when `deployment_identity` is `oidc`. When null, it is looked up from the repository in `github_runner_url`.
github_repository_owner_id | `null` | The numeric id of the repository's owner. Only used when `deployment_identity` is `oidc`. When null, it is looked up from the repository in `github_runner_url`.
github_runner_labels | | [Labels](https://docs.github.com/en/actions/how-tos/manage-runners/self-hosted-runners/apply-labels) that route GitHub Actions workflow jobs to the self-hosted runner, in addition to the default `self-hosted`, `linux` and `x64` labels.
github_runner_power_state_environment | | The GitHub Actions environment whose jobs can sign in as the runner power state identity. Only used when `deployment_identity` is `oidc`.
github_runner_token | `null` | Ephemeral. The runner registration token. Passed to the Run Command through a write-only protected parameter, so it never lands in Terraform state or the saved plan. Required only when the runner is registered (when the Run Command is created or `github_runner_token_version` changes).
github_runner_token_version | `1` | The version of the write-only `github_runner_token`, required because Terraform can't detect changes to write-only values.
github_runner_url | | The GitHub repository URL to register the runner with, e.g. `https://github.com/myorg/myrepo`.
github_runner_version | `2.338.2` | The version of the GitHub Actions runner agent to install, without the leading `v`.
location | | The Azure region where the resources will be created.
resource_group_name | | The name of the resource group.
tags | | The tags from the root module.
virtual_machine_id | | The resource id of `jumplinux2`.
virtual_machine_name | | The name of `jumplinux2`. The runner is registered with this name.

### Module Resources

Address | Name | Notes
--- | --- | ---
module.github_runner[0].azapi_resource.github_runner | vmx-devops-dev-jumplinux2-ConfigureGitHubRunner | Managed Run Command on `jumplinux2` that installs and registers the GitHub Actions runner after the VM's extensions. See [Runner Installation](#runner-installation).
module.github_runner[0].azurerm_federated_identity_credential.deployment_identity_github[*] | github-sandbox-deployment, github-sandbox-release-gate | Trusts GitHub Actions OIDC tokens for the deployment identity, one per environment in `deployment_identity_github_environments`. Created only when `deployment_identity` is `oidc`.
module.github_runner[0].azurerm_federated_identity_credential.runner_power_state_github[0] | github-sandbox-runner-power-state | Trusts GitHub Actions OIDC tokens for the runner power state identity from the `github_runner_power_state_environment` environment. Created only when `deployment_identity` is `oidc`.
module.github_runner[0].azurerm_role_assignment.runner_power_state[0] | | Assigns `Desktop Virtualization Power On Off Contributor` on `jumplinux2` to the runner power state identity. Created only when `deployment_identity` is `oidc`.
module.github_runner[0].azurerm_user_assigned_identity.runner_power_state[0] | id-devops-dev-runner | Identity that GitHub Actions jobs use to start and stop `jumplinux2`. Created only when `deployment_identity` is `oidc`.

### Outputs

The root module includes `github_subjects` in its `deployment_identity` output, returns `github_runner` unchanged, and merges `resource_ids` and `resource_names` into its own.

Name | Description
--- | ---
github_runner | The runner. An object with `name`, `power_state_identity_client_id` and `power_state_identity_github_subject`. `power_state_identity_client_id` sets the `RUNNER_POWER_STATE_CLIENT_ID` environment secret. The other fields are included for troubleshooting.
github_subjects | The GitHub OIDC subjects accepted by the deployment identity's federated identity credentials, keyed by environment. An empty map unless `deployment_identity` is `oidc`. Included for troubleshooting.
resource_ids | A map with `runner_power_state_identity` when `deployment_identity` is `oidc`.
resource_names | A map with `runner_power_state_identity` when `deployment_identity` is `oidc`.

### Runner Installation

* **Installation**
  * A managed Run Command (`ConfigureGitHubRunner`) runs [configure-github-runner.sh](./scripts/configure-github-runner.sh) after cloud-init and the VM extensions finish.
  * The [registration token](#step-3-create-a-registration-token) is an [ephemeral](https://developer.hashicorp.com/terraform/language/values/variables#exclude-values-from-state) variable sent through the Run Command's write-only `sensitive_body`, so it's never stored in Terraform state or the saved plan.
  * Registration errors fail `terraform apply` (`treatFailureAsDeploymentFailure`). Script output is in the Run Command instance view.
* **Runner service**
  * Installed to `/opt/actions-runner`.
  * Named using the VM name (*jumplinux2*).
  * Runs as a systemd service (`actions.runner.*`) that starts on boot.
  * Runs as the non-root service account `githubrunner`.
  * Has passwordless `sudo` only for two root-owned wrappers: one for the `vwan` VPN integration tests and one that installs a specific Terraform version. See [Elevated Permissions for Integration Tests](#elevated-permissions-for-integration-tests) and [Terraform Version on the Runner](#terraform-version-on-the-runner).
  * Agent automatically updates itself.
* **Tools**
  * `terraform`, `az` and `pwsh` (with Az modules) are on the runner `PATH`.

### Elevated Permissions for Integration Tests

The `vwan` integration tests ([Test-Integration-VwanConnectivity.ps1](../../../../../scripts/Test-Integration-VwanConnectivity.ps1)) open a point-to-site VPN tunnel, which needs root. The configuration script runs the root repo's [install-vwan-tunnel.sh](../../../../../scripts/install-vwan-tunnel.sh), which:

* Installs [vwan-tunnel.sh](../../../../../scripts/vwan-tunnel.sh) as the root-owned wrapper `/usr/local/libexec/azuresandbox/vwan-tunnel`.
* Grants the runner service account passwordless `sudo` for that wrapper only, using the validated sudoers drop-in `/etc/sudoers.d/azuresandbox-vwan`.

The wrapper only starts, checks and stops its own tunnel with an allowlisted OpenVPN configuration. It's copied at deployment time, so redeploy the VM to pick up changes.

### Terraform Version on the Runner

Cloud-init installs the latest Terraform, which may not satisfy the `required_version` of the branch being deployed. When it doesn't, preflight in the [Sandbox deployment workflow](../../../../../CONTRIBUTING.md#workflow-runs) installs the version static CI uses. It does this with the root-owned wrapper `/usr/local/sbin/azuresandbox-install-terraform`, the only Terraform command the runner service account can run with passwordless `sudo`. See [configure-github-runner.sh](./scripts/configure-github-runner.sh) for details.

**IMPORTANT:** This changes the system-wide Terraform, so attended sessions on *jumplinux2* use whichever version the last workflow run installed.

### Terraform State

Azure Sandbox workflows on this runner store state in the rg-devops-iac storage account using the `azurerm` backend from the `SANDBOX_BACKEND_HCL` secret (see [Step 7](#step-7-configure-github-variables-and-secrets)). `jumplinux2`'s system-assigned identity has `Storage Blob Data Contributor` on the storage account, so no secrets are needed. The runner keeps no local state because it isn't locked, durable or private, and it diverges from interactive applies.

### OIDC Federated Identity Credentials

With `deployment_identity = "oidc"`, this module adds GitHub Actions federated identity credentials to the rg-devops-iac [deployment identity](../../README.md#optional-deployment-identity), one per environment in `deployment_identity_github_environments`, so approved jobs on the runner can sign in as it without a secret. See [Deployment Identity Options](../../README.md#deployment-identity-options).

* Each federated credential has issuer `https://token.actions.githubusercontent.com`, audience `api://AzureADTokenExchange` and a subject such as `repository_owner_id:987654321:repository_id:123456789:environment:sandbox-deployment`. `github_subjects` in the `deployment_identity` output lists them.
* The subjects use numeric repository and owner ids, which don't change on a rename. Terraform looks them up anonymously from the GitHub API on each plan, which works only for public repositories. For a private repository, set `github_repository_id` (`gh api repos/OWNER/NAME --jq .id`) and `github_repository_owner_id` (`gh api repos/OWNER/NAME --jq .owner.id`).
* The unit-test stage signs in once. A GitHub Actions OIDC token expires after 5 minutes, after which the session can't get a token for a new audience. So `Connect-SandboxRunner.ps1` gets the Azure Resource Manager, Key Vault and Microsoft Graph tokens the tests use right after sign-in. If a later token request still fails because the OIDC token has expired, the test signs in again once with a new OIDC token and retries.

#### OIDC Subject Claim Template

The federated credentials accept only subjects in the `repository_owner_id`, `repository_id` and `context` format. The Azure Sandbox repository's OIDC subject claim template already uses this format.

If a sign-in fails with `AADSTS70021`, compare the subject in the error with `github_subjects` in the `deployment_identity` output, and check the template:

```bash
gh api repos/Azure-Samples/azuresandbox/actions/oidc/customization/sub
```

### Runner Power State Identity

With `deployment_identity = "oidc"`, this module also creates a separate identity to save cost. GitHub-hosted jobs use it to start `jumplinux2` before an approved run and stop it afterwards, so the VM runs only when a workflow needs it. The identity can't deploy anything.

Property | Value
--- | ---
Role | `Desktop Virtualization Power On Off Contributor` on `jumplinux2` only. It allows reading the VM and changing its power state, but not running commands, changing extensions or deleting it. `Virtual Machine Contributor` would allow all of those.
Federated credential | Trusts the `github_runner_power_state_environment` environment (default `sandbox-runner-power-state`). The subject is `power_state_identity_github_subject` in the `github_runner` output.
Environment | Must not be in `deployment_identity_github_environments`, so neither identity accepts the other's tokens. Restrict it to `main`, with no required reviewers. The workflow uses this name, so keep the default unless you change the workflow too.

The Sandbox deployment workflow's `start_runner` and `stop_runner` jobs sign in as this identity. Their behavior and the environment secrets they need are described in [Runner power state jobs](../../../../../CONTRIBUTING.md#runner-power-state-jobs). With `managed_identity`, the identity isn't created; keep `jumplinux2` running.
