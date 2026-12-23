#!/usr/bin/env bash
# Runs cleanup.sh against a fake gh; never touches the network.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d); trap 'rm -r "$tmp"' EXIT
export CALLS="$tmp/calls" PATH="$tmp:$PATH" LOGIN=me
cat > "$tmp/gh" <<'G'
#!/usr/bin/env bash
args="$*"
case "$args" in
  *updateRefs*) echo "$args" | tr '\n' ' ' >> "$CALLS"; echo >> "$CALLS"; [[ "$args" != *refs/heads/raced* ]] ;;
  *'node(id:'*)
    jq -n --arg a "$args" '
      {defaultBranchRef:{name:"main"},ref:{target:{oid:"aaa"},branchProtectionRule:null,associatedPullRequests:{totalCount:0}},pullRequests:{totalCount:0}}
      | if $a|contains("refs/heads/moved-late") then .ref.target.oid="bbb" else . end
      | if $a|contains("refs/heads/protected") then .ref.branchProtectionRule={id:"x"} else . end
      | if $a|contains("refs/heads/open-head") then .ref.associatedPullRequests.totalCount=1 else . end
      | if $a|contains("refs/heads/open-base") then .pullRequests.totalCount=1 else . end
      | if $a|contains("refs/heads/gone") then .ref=null else . end
      | {data:{node:.}}' ;;
  *pullRequests*)
    jq -n 'def pr(b): {url:"u",headRefName:b,headRefOid:"aaa",headRef:{target:{oid:"aaa"}},headRepository:{id:"R",nameWithOwner:"me/f",isFork:true,isArchived:false,deleteBranchOnMerge:(env.SETTING=="on"),owner:{login:"Me"},defaultBranchRef:{name:"main"}}};
      {data:{user:{pullRequests:{nodes:[
        pr("ok"), pr("ok"), pr("main"), pr("moved-late"), pr("protected"), pr("open-head"), pr("open-base"), pr("gone"), pr("keep/x"),
        (pr("reused")|.headRef.target.oid="ccc"), (pr("not-mine")|.headRepository.owner.login="other"),
        (pr("not-fork")|.headRepository.isFork=false), (pr("archived")|.headRepository.isArchived=true),
        (pr("no-ref")|.headRef=null), (pr("no-repo")|.headRepository=null),
        (if env.RACED then pr("raced") else empty end)]}}}}' ;;
  *) echo "unexpected gh call: $args" >&2; exit 1 ;;
esac
G
chmod +x "$tmp/gh"
fail() { echo "FAIL: $1" >&2; exit 1; }
reset() { : > "$CALLS"; }

reset; out=$(EXCLUDE='keep/*' ./cleanup.sh)
[[ ! -s "$CALLS" ]] || fail "dry run must not delete"
grep -q '^would delete: 1, deleted: 0, kept: 6, failed: 0$' <<< "$out" || fail "dry-run totals: $out"
for b in reused not-mine not-fork archived no-ref no-repo; do ! grep -q "$b" <<< "$out" || fail "$b listed"; done

reset; out=$(EXCLUDE='keep/*' DRY_RUN=false ./cleanup.sh)
[[ $(wc -l < "$CALLS") -eq 1 ]] || fail "exactly one delete expected"
grep -q 'ref=refs/heads/ok -f before=aaa -f after=0000000000000000000000000000000000000000' "$CALLS" || fail "delete must be conditional"
grep -q 'restore: gh api repos/me/f/git/refs -f ref=refs/heads/ok -f sha=aaa' <<< "$out" || fail "restore command"

reset; if out=$(RACED=1 DRY_RUN=false ./cleanup.sh); then fail "a failed delete must fail the run"; fi
grep -q 'failed: 1$' <<< "$out" || fail "failure count"

reset; out=$(ONLY_REPO=me/other DRY_RUN=false ./cleanup.sh)
[[ ! -s "$CALLS" ]] || fail "only-repo ignored"

reset; out=$(REQUIRE_SETTING=true DRY_RUN=false ./cleanup.sh)
[[ ! -s "$CALLS" ]] || fail "deleted from a fork with the setting off"
[[ $(grep -c '^::notice.*https://github.com/me/f/settings' <<< "$out") -eq 1 ]] || fail "one notice per fork expected"
reset; SETTING=on REQUIRE_SETTING=true DRY_RUN=false ./cleanup.sh > /dev/null
grep -q 'refs/heads/ok ' "$CALLS" || fail "setting on must delete"
if REQUIRE_SETTING=yes ./cleanup.sh 2>/dev/null; then fail "invalid require-setting accepted"; fi
if DRY_RUN=no ./cleanup.sh 2>/dev/null; then fail "invalid dry-run accepted"; fi
echo "all tests passed"
