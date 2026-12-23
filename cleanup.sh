#!/usr/bin/env bash
# Delete fork branches whose pull request was merged. Dry run unless DRY_RUN=false.
set -euo pipefail

DRY_RUN="${DRY_RUN:-true}"
ONLY_REPO="${ONLY_REPO:-}"
EXCLUDE="${EXCLUDE:-}"
REQUIRE_SETTING="${REQUIRE_SETTING:-false}"
SUMMARY="${GITHUB_STEP_SUMMARY:-/dev/null}"
ZERO_OID=0000000000000000000000000000000000000000

case "$DRY_RUN" in true|false) ;; *) echo "dry-run must be true or false" >&2; exit 2 ;; esac
case "$REQUIRE_SETTING" in true|false) ;; *) echo "require-setting must be true or false" >&2; exit 2 ;; esac
LOGIN="${LOGIN:-$(gh api user --jq .login)}"

# shellcheck disable=SC2016
LIST_QUERY='query($login:String!,$endCursor:String){user(login:$login){pullRequests(first:50,after:$endCursor,states:MERGED){
  pageInfo{hasNextPage endCursor}
  nodes{url headRefName headRefOid headRef{target{oid}}
    headRepository{id nameWithOwner isFork isArchived deleteBranchOnMerge owner{login} defaultBranchRef{name}}}}}}'

# shellcheck disable=SC2016
CHECK_QUERY='query($id:ID!,$ref:String!,$branch:String!){node(id:$id){... on Repository{
  defaultBranchRef{name}
  ref(qualifiedName:$ref){target{oid} branchProtectionRule{id} associatedPullRequests(states:OPEN){totalCount}}
  pullRequests(states:OPEN,baseRefName:$branch){totalCount}}}}'

# shellcheck disable=SC2016
DELETE_QUERY='mutation($id:ID!,$ref:GitRefname!,$before:GitObjectID!,$after:GitObjectID!){
  updateRefs(input:{repositoryId:$id,refUpdates:[{name:$ref,beforeOid:$before,afterOid:$after,force:true}]}){clientMutationId}}'

# Own, non-archived forks where the branch still points at the commit that was merged.
# shellcheck disable=SC2016
CANDIDATES='[.[].data.user.pullRequests.nodes[]
  | select(.headRef != null and .headRepository != null)
  | select(.headRepository.isFork and (.headRepository.isArchived | not))
  | select((.headRepository.owner.login | ascii_downcase) == ($login | ascii_downcase))
  | select($only == "" or (.headRepository.nameWithOwner | ascii_downcase) == ($only | ascii_downcase))
  | select(.headRefName != .headRepository.defaultBranchRef.name)
  | select(.headRef.target.oid == .headRefOid)]
  | unique_by([.headRepository.id, .headRefName])[]
  | [.headRepository.id, .headRepository.nameWithOwner, .headRefName, .headRefOid, .url, .headRepository.deleteBranchOnMerge] | @tsv'

is_excluded() {
  local pattern
  while IFS= read -r pattern; do
    # shellcheck disable=SC2053 # the pattern is meant to be a glob
    [[ -n "$pattern" && "$1" == $pattern ]] && return 0
  done <<< "$EXCLUDE"
  return 1
}

# Prints why the branch must be kept; prints nothing when it can go.
blocker() {
  gh api graphql -f query="$CHECK_QUERY" -f id="$1" -f ref="refs/heads/$2" -f branch="$2" |
    jq -r --arg oid "$3" --arg branch "$2" '.data.node as $r |
      if $r == null then "repository not accessible"
      elif $r.ref == null then "already deleted"
      elif $r.defaultBranchRef.name == $branch then "default branch"
      elif $r.ref.target.oid != $oid then "new commits"
      elif $r.ref.branchProtectionRule != null then "protected"
      elif $r.ref.associatedPullRequests.totalCount > 0 then "head of an open pull request"
      elif $r.pullRequests.totalCount > 0 then "base of an open pull request"
      else empty end'
}

pages=$(gh api graphql --paginate -f login="$LOGIN" -f query="$LIST_QUERY")
rows=$(jq -rs --arg login "$LOGIN" --arg only "$ONLY_REPO" "$CANDIDATES" <<< "$pages")

ready=0 deleted=0 kept=0 failed=0
printf '| Result | Branch | Pull request | Restore |\n|---|---|---|---|\n' >> "$SUMMARY"

report() { # result repo branch oid url
  local restore
  restore="gh api repos/$2/git/refs -f ref=$(printf %q "refs/heads/$3") -f sha=$4"
  printf '%-32s %s:%s  %s\n' "$1" "$2" "$3" "$5"
  [[ "$1" == deleted ]] && printf '    restore: %s\n' "$restore"
  # shellcheck disable=SC2016 # literal backticks for Markdown
  printf '| %s | `%s:%s` | %s | `%s` |\n' "$1" "$2" "$3" "$5" "$restore" >> "$SUMMARY"
}

notified=""
while IFS=$'\t' read -r id repo branch oid url setting <&3; do
  [[ -n "$id" ]] || continue
  if [[ "$REQUIRE_SETTING" == true && "$setting" != true ]]; then
    if [[ "$notified" != *" $repo "* ]]; then
      notified+=" $repo "
      echo "::notice title=Fork branch cleanup is off::To delete merged branches from $repo, turn on 'Automatically delete head branches' at https://github.com/$repo/settings"
    fi
    kept=$((kept + 1)); report "kept: setting is off" "$repo" "$branch" "$oid" "$url"; continue
  fi
  if is_excluded "$branch"; then
    kept=$((kept + 1)); report "kept: excluded" "$repo" "$branch" "$oid" "$url"; continue
  fi
  if ! reason=$(blocker "$id" "$branch" "$oid"); then
    failed=$((failed + 1)); report "failed: check" "$repo" "$branch" "$oid" "$url"; continue
  fi
  if [[ -n "$reason" ]]; then
    kept=$((kept + 1)); report "kept: $reason" "$repo" "$branch" "$oid" "$url"; continue
  fi
  if [[ "$DRY_RUN" == true ]]; then
    ready=$((ready + 1)); report "would delete" "$repo" "$branch" "$oid" "$url"; continue
  fi
  # beforeOid makes GitHub refuse the delete if the branch moved after the check.
  if gh api graphql -f query="$DELETE_QUERY" -f id="$id" -f ref="refs/heads/$branch" \
      -f before="$oid" -f after="$ZERO_OID" > /dev/null; then
    deleted=$((deleted + 1)); report "deleted" "$repo" "$branch" "$oid" "$url"
  else
    failed=$((failed + 1)); report "failed: delete" "$repo" "$branch" "$oid" "$url"
  fi
done 3<<< "$rows"

total="would delete: $ready, deleted: $deleted, kept: $kept, failed: $failed"
echo "$total"; printf '\n%s\n' "$total" >> "$SUMMARY"
[[ "$failed" -eq 0 ]]
