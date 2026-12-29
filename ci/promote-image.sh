#!/usr/bin/env bash
# Publish one tested manifest list from the staging repository (GHCR) to Docker
# Hub: copy it by digest, sign and verify it there, and only then move tags.
#
#   ci/promote-image.sh <src-repo> <list-digest> <dst-repo> <tag>...
#
# The order and the rollback guard are those of docker-images-php's
# ci/promote-image.sh; this pipeline signs on the destination instead of
# copying signatures over.
#
# 0. Checks, before anything is written:
#    - the list carries the merge job's run annotations
#      (com.lotuswebagency.ci.run-id, .run-attempt,
#      org.opencontainers.image.revision) and they are PROMOTE_RUN_ID,
#      PROMOTE_RUN_ATTEMPT and PROMOTE_REVISION, when those are set;
#    - every tag that exists on dst points at this list already, or at a list
#      from an older run, so re-running an old run cannot move a tag back. The
#      annotations of the list a tag holds are read from src, or from dst when
#      src does not have it. A list without a run id predates the annotations
#      and may be replaced; one that cannot be read, or whose annotations are
#      malformed, is refused.
# 1. Copy to dst by digest and wait until it answers. Nothing is tagged.
# 2. `cosign sign --recursive`, then `cosign verify` with the identity users are
#    told to check, both retried.
# 3. Every tag that does not point at the list yet, then every tag checked.
#
# Idempotent. Registry calls go through ci/retry.sh (429/5xx/network only).
# Env: COSIGN_VERIFY_FLAGS (required), REGCTL, COSIGN, AWAIT_DELAYS (see
# ci/await-digest.sh), VERIFY_DELAYS (seconds before each verify attempt, default
# "0 10 20 30 60 120": Docker Hub can list a new signature minutes late).
set -euo pipefail
[ "$#" -ge 4 ] || { echo "usage: $0 <src-repo> <list-digest> <dst-repo> <tag>..." >&2; exit 2; }
src="$1" list="$2" dst="$3"
shift 3
tags=("$@")
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REGCTL="${REGCTL:-regctl}"
COSIGN="${COSIGN:-cosign}"
retry() { "$HERE/retry.sh" "$@"; }
arrived() { REGCTL="$REGCTL" "$HERE/await-digest.sh" "$1" "$2"; }
read -ra verify_flags <<<"${COSIGN_VERIFY_FLAGS:?the identity to verify against}"

RUN_ID_KEY=com.lotuswebagency.ci.run-id
RUN_ATTEMPT_KEY=com.lotuswebagency.ci.run-attempt
REVISION_KEY=org.opencontainers.image.revision

[[ "$list" =~ ^sha256:[0-9a-f]{64}$ ]] || { echo "FAIL: not a digest: $list" >&2; exit 2; }

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# lookup <head|get> <ref>: the digest (head) or the raw manifest (get) on stdout;
# returns 3 when the registry answered 404, 1 on any other failure.
lookup() {
  local rc=0
  if [ "$1" = head ]; then
    retry "$REGCTL" manifest head "$2" >"$work/out" 2>"$work/err" || rc=$?
  else
    retry "$REGCTL" manifest get "$2" --format raw-body >"$work/out" 2>"$work/err" || rc=$?
  fi
  if [ "$rc" -eq 0 ]; then cat "$work/out"; return 0; fi
  grep -q '\[http 404\]' "$work/err" && return 3
  cat "$work/err" >&2
  return 1
}

# run_of <raw-manifest>: "<run-id> <run-attempt> <revision>" from its annotations,
# empty when any of them is missing or malformed.
run_of() {
  jq -r --arg i "$RUN_ID_KEY" --arg a "$RUN_ATTEMPT_KEY" --arg r "$REVISION_KEY" '
    .annotations // {} | [.[$i], .[$a], .[$r]]
    | if (.[0] // "" | test("^[0-9]+$")) and (.[1] // "" | test("^[0-9]+$")) and (.[2] // "" | length > 0)
      then join(" ") else empty end' <<<"$1"
}

# ------------------------------------------------------------------ 0. checks
raw="$(lookup get "$src@$list")" || { echo "FAIL: cannot read $src@$list" >&2; exit 1; }
mapfile -t children < <(jq -r '.manifests[]?.digest' <<<"$raw")
[ "${#children[@]}" -gt 0 ] || { echo "FAIL: $src@$list holds no manifests -- not a manifest list" >&2; exit 1; }

own_run="$(run_of "$raw")"
[ -n "$own_run" ] || { echo "FAIL: $src@$list has no run annotations -- not a list the merge job made" >&2; exit 1; }
read -r own_id own_attempt _ <<<"$own_run"
if [ -n "${PROMOTE_RUN_ID:-}${PROMOTE_RUN_ATTEMPT:-}${PROMOTE_REVISION:-}" ]; then
  want="${PROMOTE_RUN_ID:-?} ${PROMOTE_RUN_ATTEMPT:-?} ${PROMOTE_REVISION:-?}"
  [ "$own_run" = "$want" ] || { echo "FAIL: $src@$list was made by '$own_run', the record says '$want'" >&2; exit 1; }
fi

move=()
refused=0
for t in "${tags[@]}"; do
  rc=0; cur="$(lookup head "$dst:$t")" || rc=$?
  case "$rc" in
    0) ;;
    3) move+=("$t"); echo "tag $t: new on $dst"; continue ;;
    *) echo "FAIL: cannot tell where $dst:$t points" >&2; refused=$((refused + 1)); continue ;;
  esac
  if [ "$cur" = "$list" ]; then
    echo "tag $t: already $list"
    continue
  fi
  rc=0; cur_raw="$(lookup get "$src@$cur")" || rc=$?
  if [ "$rc" -eq 3 ]; then rc=0; cur_raw="$(lookup get "$dst@$cur")" || rc=$?; fi
  [ "$rc" -eq 0 ] || { echo "FAIL: cannot read $cur, which $dst:$t points at" >&2; refused=$((refused + 1)); continue; }
  has_id="$(jq -r --arg i "$RUN_ID_KEY" '.annotations // {} | has($i)' <<<"$cur_raw")"
  if [ "$has_id" = false ]; then
    echo "tag $t: moves from $cur, published before lists carried run annotations"
    move+=("$t")
    continue
  fi
  cur_run="$(run_of "$cur_raw")"
  [ -n "$cur_run" ] || { echo "FAIL: $dst:$t is $cur, whose run annotations are malformed" >&2; refused=$((refused + 1)); continue; }
  read -r cur_id cur_attempt cur_rev <<<"$cur_run"
  if [ "$cur_id" -lt "$own_id" ] || { [ "$cur_id" -eq "$own_id" ] && [ "$cur_attempt" -lt "$own_attempt" ]; }; then
    echo "tag $t: moves from $cur (run $cur_id attempt $cur_attempt) to the newer list"
    move+=("$t")
  else
    echo "FAIL: $dst:$t is $cur, from run $cur_id attempt $cur_attempt ($cur_rev) -- not older than this list (run $own_id attempt $own_attempt); refusing to roll it back" >&2
    refused=$((refused + 1))
  fi
done
[ "$refused" -eq 0 ] || { echo "FAIL: $refused of ${#tags[@]} tags refused; nothing copied, nothing tagged" >&2; exit 1; }

# ------------------------------------------------------------ 1. copy by digest
retry "$REGCTL" image copy "$src@$list" "$dst@$list" >/dev/null
for d in "$list" "${children[@]}"; do
  arrived "$dst@$d" "$d" || { echo "FAIL: $dst@$d missing after the copy; nothing tagged" >&2; exit 1; }
done
echo "copied: $dst@$list"

# ----------------------------------------------------------- 2. sign, then verify
# A retried sign can leave a second signature; a verifier needs any one.
retry "$COSIGN" sign --yes --recursive "$dst@$list"
verified=0
read -ra delays <<<"${VERIFY_DELAYS:-0 10 20 30 60 120}"
for delay in "${delays[@]}"; do
  sleep "$delay"
  if "$COSIGN" verify "$dst@$list" "${verify_flags[@]}" >/dev/null 2>"$work/err"; then verified=1; break; fi
done
[ "$verified" -eq 1 ] || { cat "$work/err" >&2; echo "FAIL: the signature of $dst@$list does not verify; nothing tagged" >&2; exit 1; }
echo "signed and verified: $dst@$list"

# ------------------------------------------------------------------ 3. tags last
for t in ${move[@]+"${move[@]}"}; do
  # From src by digest: re-tagging inside Docker Hub would GET the manifest there.
  retry "$REGCTL" image copy "$src@$list" "$dst:$t" >/dev/null
done
for t in "${tags[@]}"; do
  arrived "$dst:$t" "$list" || { echo "FAIL: $dst:$t does not resolve to $list" >&2; exit 1; }
  echo "ok: $dst:$t -> $list"
done
