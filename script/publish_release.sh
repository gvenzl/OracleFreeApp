#!/usr/bin/env bash
set -euo pipefail

: "${GITHUB_SERVER_URL:?}" "${GITHUB_REPOSITORY:?}" "${PACKAGE_SHA:?}" "${RELEASE_ASSET:?}" "${RELEASE_TAG:?}"
if [[ ! -f "$RELEASE_ASSET" ]]; then
  echo "::error::Expected release asset at $RELEASE_ASSET."
  exit 1
fi

tag_ref="refs/tags/$RELEASE_TAG"
peeled_ref="$tag_ref^{}"
repo_url="${GITHUB_SERVER_URL%/}/$GITHUB_REPOSITORY.git"
remote_tag_commit() {
  local refs sha ref direct="" peeled=""
  refs="$(git ls-remote "$repo_url" "$tag_ref" "$peeled_ref")" || return
  while IFS=$'\t' read -r sha ref; do
    case "$ref" in
      "$tag_ref") direct="$sha" ;;
      "$peeled_ref") peeled="$sha" ;;
    esac
  done <<< "$refs"
  printf '%s\n' "${peeled:-$direct}"
}

tag_commit="$(remote_tag_commit)"
if [[ -z "$tag_commit" ]]; then
  # Create, never update, the ref. A concurrent creation fails this request.
  gh api --method POST "repos/$GITHUB_REPOSITORY/git/refs" \
    -f "ref=$tag_ref" -f "sha=$PACKAGE_SHA" >/dev/null
  tag_commit="$(remote_tag_commit)"
fi

if [[ "$tag_commit" != "$PACKAGE_SHA" ]]; then
  echo "::error::Tag $RELEASE_TAG resolves to ${tag_commit:-no commit}; the DMG was built from $PACKAGE_SHA."
  exit 1
fi

gh release create "$RELEASE_TAG" "$RELEASE_ASSET" \
  --repo "$GITHUB_REPOSITORY" \
  --verify-tag \
  --target "$PACKAGE_SHA" \
  --title "${RELEASE_NAME:-$RELEASE_TAG}" \
  --notes "${RELEASE_NOTES:-Ad hoc signed, non-notarized Oracle Free App build.}"
