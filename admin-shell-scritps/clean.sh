#!/usr/bin/env bash
#
# cleanup-rke2-stacks.sh
# Safely identify and clean up duplicate/orphaned CloudFormation stacks
# and stuck EFS mount targets for the RKE2/Rancher deployment.
#
# Usage:
#   ./cleanup-rke2-stacks.sh                # dry-run (default, no changes made)
#   ./cleanup-rke2-stacks.sh --execute       # actually perform deletions
#
set -euo pipefail

REGION="us-gov-west-1"
STACK_FILTER="rke2"          # matches rke2, rke2-a, SuNetProdStack-style, etc. (case-insensitive substring)
DRY_RUN=true

if [[ "${1:-}" == "--execute" ]]; then
  DRY_RUN=false
fi

echo "=============================================="
echo " RKE2 Stack & EFS Cleanup Utility"
echo " Region: $REGION"
if $DRY_RUN; then
  echo " Mode: DRY RUN (no changes will be made)"
else
  echo " Mode: EXECUTE (changes WILL be made)"
fi
echo "=============================================="
echo

# ---------------------------------------------
# Step 1: List all relevant stacks
# ---------------------------------------------
echo "Step 1: Discovering stacks matching '$STACK_FILTER'..."
echo

STACKS_JSON=$(aws cloudformation list-stacks \
  --region "$REGION" \
  --query "StackSummaries[?StackStatus!='DELETE_COMPLETE']" \
  --output json)

echo "$STACKS_JSON" | python3 -c "
import json, sys
stacks = json.load(sys.stdin)
filtered = [s for s in stacks if '$STACK_FILTER'.lower() in s['StackName'].lower()]
if not filtered:
    print('No matching stacks found.')
else:
    print(f'{\"NAME\":<30} {\"STATUS\":<25} {\"CREATED\"}')
    print('-' * 80)
    for s in filtered:
        print(f\"{s['StackName']:<30} {s['StackStatus']:<25} {s['CreationTime']}\")
"
echo
echo "----------------------------------------------"
read -rp "Enter the EXACT stack name you want to KEEP (e.g. rke2): " KEEP_STACK
echo

if [[ -z "$KEEP_STACK" ]]; then
  echo "No stack name entered. Aborting."
  exit 1
fi

echo "You chose to KEEP: $KEEP_STACK"
echo "All other matching stacks will be targeted for deletion."
echo

# ---------------------------------------------
# Step 2: Identify stacks to delete
# ---------------------------------------------
TO_DELETE=$(echo "$STACKS_JSON" | python3 -c "
import json, sys
stacks = json.load(sys.stdin)
filtered = [s['StackName'] for s in stacks if '$STACK_FILTER'.lower() in s['StackName'].lower() and s['StackName'] != '$KEEP_STACK']
print('\n'.join(filtered))
")

if [[ -z "$TO_DELETE" ]]; then
  echo "No other stacks found to delete. Nothing to clean up."
else
  echo "Stacks queued for deletion:"
  echo "$TO_DELETE" | sed 's/^/  - /'
  echo
fi

read -rp "Proceed? (yes/no): " CONFIRM
if [[ "$CONFIRM" != "yes" ]]; then
  echo "Aborted by user."
  exit 0
fi
echo

# ---------------------------------------------
# Step 3: Delete each stack, with retain-resources fallback
# ---------------------------------------------
while IFS= read -r STACK_NAME; do
  [[ -z "$STACK_NAME" ]] && continue

  echo "=============================================="
  echo "Processing stack: $STACK_NAME"
  echo "=============================================="

#   STATUS=$(aws cloudformation describe-stacks \
#     --stack-name "$STACK_NAME" \
#     --region "$REGION" \
#     --query "Stacks[0].StackStatus" --output text 2>/dev/null || echo "NOT_FOUND")

#   echo "Current status: $STATUS"

  if [[ "$STATUS" == "NOT_FOUND" ]]; then
    echo "Stack no longer exists. Skipping."
    continue
  fi

  if $DRY_RUN; then
    echo "[DRY RUN] Would delete stack: $STACK_NAME"
    continue
  fi

  echo "Attempting standard delete..."
  if aws cloudformation delete-stack --stack-name "$STACK_NAME" --region "$REGION"; then
    echo "Waiting for deletion to complete..."
    if aws cloudformation wait stack-delete-complete --stack-name "$STACK_NAME" --region "$REGION" 2>/dev/null; then
      echo "Stack $STACK_NAME deleted successfully."
      continue
    fi
  fi

  echo "Standard delete did not complete cleanly. Checking for stuck resources..."

  FAILED_RESOURCES=$(aws cloudformation describe-stack-events \
    --stack-name "$STACK_NAME" \
    --region "$REGION" \
    --query "StackEvents[?ResourceStatus=='DELETE_FAILED'].LogicalResourceId" \
    --output text 2>/dev/null || true)

  if [[ -n "$FAILED_RESOURCES" ]]; then
    echo "Found stuck resources: $FAILED_RESOURCES"
    echo "Retrying delete with --retain-resources..."
    # shellcheck disable=SC2086
    aws cloudformation delete-stack \
      --stack-name "$STACK_NAME" \
      --region "$REGION" \
      --retain-resources $FAILED_RESOURCES

    aws cloudformation wait stack-delete-complete --stack-name "$STACK_NAME" --region "$REGION" \
      && echo "Stack $STACK_NAME deleted (resources retained in AWS, Retain policy already protects EFS data)." \
      || echo "WARNING: $STACK_NAME still did not delete cleanly. Manual review needed."
  else
    echo "WARNING: Delete failed but no DELETE_FAILED resources found via events. Manual review needed."
  fi

done <<< "$TO_DELETE"

echo
echo "=============================================="
echo "Step 4: Checking for orphaned EFS mount targets"
echo "=============================================="

FILE_SYSTEMS=$(aws efs describe-file-systems --region "$REGION" \
  --query "FileSystems[*].FileSystemId" --output text)

for FS_ID in $FILE_SYSTEMS; do
  echo "File system: $FS_ID"
  aws efs describe-mount-targets --file-system-id "$FS_ID" --region "$REGION" \
    --query "MountTargets[*].{ID:MountTargetId,State:LifeCycleState,Subnet:SubnetId}" \
    --output table
  echo
done

echo "Review the mount targets above. If any show 'error' state or you know they"
echo "are orphaned (not owned by any current stack), delete them manually with:"
echo "  aws efs delete-mount-target --mount-target-id <id> --region $REGION"
echo

echo "=============================================="
echo "Cleanup pass complete."
if $DRY_RUN; then
  echo "This was a DRY RUN. Re-run with --execute to apply changes:"
  echo "  ./cleanup-rke2-stacks.sh --execute"
fi
echo "=============================================="