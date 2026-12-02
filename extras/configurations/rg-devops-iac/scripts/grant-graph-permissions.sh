#!/bin/bash

# Grants the Microsoft Graph application permissions that two Azure Sandbox identities need when a module that uses
# them is enabled, such as mssql or mysql.
#
# Deployment identity: the module creates a security group whose members are the operator (a user) and a
# user-assigned managed identity (a service principal):
#   * Group.Create          creates the group. The deployment identity becomes the group's owner.
#   * GroupMember.Read.All  reads the group's owners and members after it is created.
#   * User.Read.All         reads the user added as a member.
#   * Application.Read.All  reads the service principal added as a member.
#
# Graph reader identity: attached by configurations to Azure resources that look up Microsoft Entra principals, for
# example when an Azure Sandbox MySQL server runs CREATE AADUSER:
#   * User.Read.All, GroupMember.Read.All, Application.Read.All
#
# Works for any deployment identity: the service principal used with auth_mode = "client_secret", or the
# user-assigned managed identity this configuration creates (deployment_identity = "managed_identity" or "oidc").
#
# Must be run with Azure CLI signed in as a Microsoft Entra Privileged Role Administrator, the least privileged
# role that can grant Microsoft Graph application permissions (Global Administrator also works). Azure RBAC
# roles, including subscription Owner, cannot grant application permissions.
#
# Usage: ./scripts/grant-graph-permissions.sh [-d|--deployment-identity <id>] [-r|--graph-reader <id>]
# Each <id> is a client id or object id. The script grants only the identities passed. Without options, it reads both
# from the 'deployment_identity' and 'graph_reader_identity' terraform outputs, skipping an empty one, which requires jq.
# The script is idempotent: permissions that are already granted are skipped.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TERRAFORM_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"

GRAPH_APP_ID="00000003-0000-0000-c000-000000000000"
DEPLOYMENT_PERMISSIONS=("Group.Create" "GroupMember.Read.All" "User.Read.All" "Application.Read.All")
GRAPH_READER_PERMISSIONS=("User.Read.All" "GroupMember.Read.All" "Application.Read.All")
USAGE="Usage: $0 [-d|--deployment-identity <id>] [-r|--graph-reader <id>]"

GRAPH_READER=""
IDENTITY=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    -d|--deployment-identity|-r|--graph-reader)
      if [[ $# -lt 2 ]]; then
        echo "Error: $1 requires a client id or object id."
        echo "${USAGE}"
        exit 1
      fi
      if [[ "$1" == -d || "$1" == --deployment-identity ]]; then
        IDENTITY="$2"
      else
        GRAPH_READER="$2"
      fi
      shift 2
      ;;
    -h|--help)
      echo "${USAGE}"
      exit 0
      ;;
    *)
      echo "Error: unknown argument '$1'."
      echo "${USAGE}"
      exit 1
      ;;
  esac
done

# Prints the given field of a terraform output, or nothing when the output is missing or null.
terraform_output_field() {
  terraform -chdir="${TERRAFORM_DIR}" output -json "$1" 2>/dev/null | jq -r ".$2 // empty" || true
}

FROM_OUTPUTS=false
if [[ -z "${IDENTITY}" && -z "${GRAPH_READER}" ]]; then
  FROM_OUTPUTS=true
  if ! command -v jq >/dev/null 2>&1; then
    echo "Error: jq is required to read the terraform outputs. Install jq, or pass the identities."
    echo "${USAGE}"
    exit 1
  fi
  echo "Retrieving identity principal ids from terraform output..."
  IDENTITY=$(terraform_output_field deployment_identity principal_id)
  GRAPH_READER=$(terraform_output_field graph_reader_identity principal_id)
  if [[ -z "${IDENTITY}" && -z "${GRAPH_READER}" ]]; then
    echo "Error: the 'deployment_identity' and 'graph_reader_identity' terraform outputs are both empty."
    echo "Set deployment_identity or enable_graph_reader_identity and run 'terraform apply', or pass the identities."
    echo "${USAGE}"
    exit 1
  fi
fi

GRAPH_SP_ID=$(az ad sp show --id "${GRAPH_APP_ID}" --query id -o tsv)

# Grants the listed Microsoft Graph application permissions to an identity and sets SP_OBJECT_ID.
# Arguments: label, client id or object id, permissions...
grant_permissions() {
  local label="$1" identity="$2"
  shift 2

  if ! [[ "${identity}" =~ ^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$ ]]; then
    echo "Error: '${identity}' is not a valid client id or object id."
    exit 1
  fi

  local sp_name=""
  SP_OBJECT_ID=""
  read -r SP_OBJECT_ID sp_name < <(az ad sp show --id "${identity}" --query "[id, displayName]" -o tsv | paste -sd' ' -) || true
  if [[ -z "${SP_OBJECT_ID:-}" ]]; then
    echo "Error: Service principal '${identity}' not found."
    exit 1
  fi
  echo "${label}: ${sp_name} (${SP_OBJECT_ID})"

  local existing_role_ids
  existing_role_ids=$(az rest --method GET \
    --uri "https://graph.microsoft.com/v1.0/servicePrincipals/${SP_OBJECT_ID}/appRoleAssignments" \
    --query "value[?resourceId=='${GRAPH_SP_ID}'].appRoleId" -o tsv)

  local permission role_id
  for permission in "$@"; do
    role_id=$(az ad sp show --id "${GRAPH_APP_ID}" \
      --query "appRoles[?value=='${permission}' && contains(allowedMemberTypes, 'Application')].id | [0]" -o tsv)

    if [[ -z "${role_id}" ]]; then
      echo "Error: Microsoft Graph application permission '${permission}' not found."
      exit 1
    fi

    if grep -qx "${role_id}" <<<"${existing_role_ids}"; then
      echo "  ${permission}: already granted."
      continue
    fi

    echo "  ${permission}: granting..."
    az rest --method POST \
      --uri "https://graph.microsoft.com/v1.0/servicePrincipals/${SP_OBJECT_ID}/appRoleAssignments" \
      --headers "Content-Type=application/json" \
      --body "{\"principalId\": \"${SP_OBJECT_ID}\", \"resourceId\": \"${GRAPH_SP_ID}\", \"appRoleId\": \"${role_id}\"}" \
      --output none
    echo "  ${permission}: granted."
  done
}

if [[ -n "${GRAPH_READER}" ]]; then
  grant_permissions "Graph reader identity" "${GRAPH_READER}" "${GRAPH_READER_PERMISSIONS[@]}"
elif [[ "${FROM_OUTPUTS}" == true ]]; then
  echo "Graph reader identity: 'graph_reader_identity' terraform output is empty, skipped."
fi

if [[ -z "${IDENTITY}" ]]; then
  if [[ "${FROM_OUTPUTS}" == true ]]; then
    echo "Deployment identity: 'deployment_identity' terraform output is empty, skipped."
  fi
  echo "Microsoft Graph permission grant complete."
  exit 0
fi

grant_permissions "Deployment identity" "${IDENTITY}" "${DEPLOYMENT_PERMISSIONS[@]}"

LEGACY_ASSIGNMENT_ID=$(az rest --method GET \
  --uri "https://graph.microsoft.com/v1.0/servicePrincipals/${SP_OBJECT_ID}/appRoleAssignments" \
  --query "value[?resourceId=='${GRAPH_SP_ID}' && appRoleId=='62a82d76-70ea-41e2-9197-370581804d09'].id | [0]" -o tsv)
if [[ -n "${LEGACY_ASSIGNMENT_ID}" ]]; then
  echo "Warning: the deployment identity still has Group.ReadWrite.All. It is no longer required. Remove it with:"
  echo "  az rest --method DELETE --uri \"https://graph.microsoft.com/v1.0/servicePrincipals/${SP_OBJECT_ID}/appRoleAssignments/${LEGACY_ASSIGNMENT_ID}\""
fi

echo "Microsoft Graph permission grant complete."
