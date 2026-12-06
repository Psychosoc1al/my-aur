#!/usr/bin/env bash
set -euo pipefail

# Automated AUR-mirror updater and pacman repo builder.
# Runs inside an archlinux:base-devel container with root privileges;
# invokes pkgctl/makepkg as the non-root `builder` user.

REPO_NAME="${REPO_NAME:-my-aur}"
RELEASE_TAG="${RELEASE_TAG:-repo}"
FORCE_REBUILD="${FORCE_REBUILD:-false}"
WORKSPACE="${GITHUB_WORKSPACE:-$(pwd)}"
REPO_DIR="${WORKSPACE}/repo"
RELEASE_ASSETS="/tmp/release-assets.txt"

mkdir -p "${REPO_DIR}"
chown -R builder:builder "${WORKSPACE}"

run_as_builder() {
  sudo -u builder -H env TERM=xterm bash -c "$1"
}

# Configure nvchecker GitHub token to avoid API rate limits.
if [[ -n "${GITHUB_TOKEN:-}" ]]; then
  install -d -m 700 -o builder -g builder /home/builder/.config/nvchecker
  cat > /home/builder/.config/nvchecker/keyfile.toml <<EOF
[keys]
github = "${GITHUB_TOKEN}"
EOF
  chown builder:builder /home/builder/.config/nvchecker/keyfile.toml
  chmod 600 /home/builder/.config/nvchecker/keyfile.toml
fi

# Fetch existing release metadata and repo DB so untouched packages remain in the DB.
: > "${RELEASE_ASSETS}"
if gh release view "${RELEASE_TAG}" --json assets -q '.assets[].name' > "${RELEASE_ASSETS}" 2>/dev/null; then
  echo "::notice::Found existing release '${RELEASE_TAG}', downloading repo database..."
  gh release download "${RELEASE_TAG}" \
    --pattern "${REPO_NAME}.db.tar.gz" \
    --pattern "${REPO_NAME}.files.tar.gz" \
    --dir "${REPO_DIR}" \
    --clobber || true
  chown -R builder:builder "${REPO_DIR}"
else
  echo "::notice::Release '${RELEASE_TAG}' does not exist yet; starting fresh."
fi

BUILT_FILES=()
REBUILT_PKGS=()
UPDATED_PKGS=()
FAILED_PKGS=()

for pkgbuild in "${WORKSPACE}"/packages/*/PKGBUILD; do
  [[ -f "${pkgbuild}" ]] || continue
  pkg_dir="$(dirname "${pkgbuild}")"
  pkg_name="$(basename "${pkg_dir}")"
  echo "::group::Processing ${pkg_name}"

  if [[ -f "${pkg_dir}/.nvchecker.toml" ]]; then
    set +e
    run_as_builder "cd '${pkg_dir}' && pkgctl version check -v"
    check_rc=$?
    set -e
    if [[ ${check_rc} -eq 2 ]]; then
      echo "New upstream version detected for ${pkg_name}, upgrading PKGBUILD..."
      if ! run_as_builder "cd '${pkg_dir}' && pkgctl version upgrade"; then
        echo "::error::pkgctl version upgrade failed for ${pkg_name}"
        FAILED_PKGS+=("${pkg_name}")
        echo "::endgroup::"
        continue
      fi
    elif [[ ${check_rc} -ne 0 ]]; then
      echo "::error::pkgctl version check failed for ${pkg_name} (exit ${check_rc})"
      FAILED_PKGS+=("${pkg_name}")
      echo "::endgroup::"
      continue
    fi
  fi

  pkg_changed=false
  if [[ -n "$(git -C "${WORKSPACE}" status --porcelain -- "packages/${pkg_name}/PKGBUILD")" ]]; then
    pkg_changed=true
    UPDATED_PKGS+=("${pkg_name}")
  fi

  # Determine exact package artifact filename(s) makepkg will produce.
  mapfile -t expected_paths < <(run_as_builder "cd '${pkg_dir}' && makepkg --packagelist")
  missing_in_release=false
  for p in "${expected_paths[@]}"; do
    fname="$(basename "${p}")"
    if ! grep -Fxq "${fname}" "${RELEASE_ASSETS}"; then
      missing_in_release=true
    fi
  done

  if [[ "${pkg_changed}" == "true" || "${missing_in_release}" == "true" || "${FORCE_REBUILD}" == "true" ]]; then
    echo "Building ${pkg_name} (changed=${pkg_changed}, missing=${missing_in_release}, force=${FORCE_REBUILD})..."
    if ! run_as_builder "cd '${pkg_dir}' && makepkg --printsrcinfo > .SRCINFO && makepkg -s --noconfirm --clean"; then
      echo "::error::Build failed for ${pkg_name}"
      # Revert partial PKGBUILD changes so we never push a broken update.
      git -C "${WORKSPACE}" checkout -- "packages/${pkg_name}"
      FAILED_PKGS+=("${pkg_name}")
      echo "::endgroup::"
      continue
    fi

    for p in "${expected_paths[@]}"; do
      if [[ -f "${p}" ]]; then
        fname="$(basename "${p}")"
        cp -f "${p}" "${REPO_DIR}/${fname}"
        chown builder:builder "${REPO_DIR}/${fname}"
        BUILT_FILES+=("${REPO_DIR}/${fname}")
      fi
    done

    REBUILT_PKGS+=("${pkg_name}")
  else
    echo "${pkg_name} is up to date and already published."
  fi

  echo "::endgroup::"
done

# Commit and push any PKGBUILD / .SRCINFO updates.
if [[ -n "$(git -C "${WORKSPACE}" status --porcelain)" ]]; then
  git -C "${WORKSPACE}" config user.name "github-actions[bot]"
  git -C "${WORKSPACE}" config user.email "41898282+github-actions[bot]@users.noreply.github.com"
  git -C "${WORKSPACE}" add -A
  if [[ ${#UPDATED_PKGS[@]} -gt 0 ]]; then
    msg="chore: update ${UPDATED_PKGS[*]}"
  else
    msg="chore: refresh .SRCINFO"
  fi
  git -C "${WORKSPACE}" commit -m "${msg}"
  git -C "${WORKSPACE}" push
fi

# Update pacman DB and upload artifacts to GitHub Release.
if [[ ${#BUILT_FILES[@]} -gt 0 ]]; then
  echo "::group::Publishing pacman repository '${REPO_NAME}'"
  run_as_builder "repo-add --remove '${REPO_DIR}/${REPO_NAME}.db.tar.gz' $(printf "'%s' " "${BUILT_FILES[@]}")"

  # Pacman fetches .db and .files directly; dereference symlinks for GitHub Releases.
  cp --remove-destination -L "${REPO_DIR}/${REPO_NAME}.db.tar.gz" "${REPO_DIR}/${REPO_NAME}.db"
  cp --remove-destination -L "${REPO_DIR}/${REPO_NAME}.files.tar.gz" "${REPO_DIR}/${REPO_NAME}.files"

  if ! gh release view "${RELEASE_TAG}" >/dev/null 2>&1; then
    gh release create "${RELEASE_TAG}" \
      --title "Arch Linux Repository (x86_64)" \
      --notes "Automated pacman repository for ${REPO_NAME}."
  fi

  gh release upload "${RELEASE_TAG}" \
    "${BUILT_FILES[@]}" \
    "${REPO_DIR}/${REPO_NAME}.db" \
    "${REPO_DIR}/${REPO_NAME}.db.tar.gz" \
    "${REPO_DIR}/${REPO_NAME}.files" \
    "${REPO_DIR}/${REPO_NAME}.files.tar.gz" \
    --clobber

  # Remove superseded package tarballs from the release to avoid bloat.
  for pkg_name in "${REBUILT_PKGS[@]}"; do
    while IFS= read -r asset; do
      [[ "${asset}" =~ ^${pkg_name}-[0-9].*\.pkg\.tar\. ]] || continue
      keep=false
      for built in "${BUILT_FILES[@]}"; do
        if [[ "$(basename "${built}")" == "${asset}" ]]; then
          keep=true
          break
        fi
      done
      if [[ "${keep}" == "false" ]]; then
        echo "Deleting superseded asset: ${asset}"
        gh release delete-asset "${RELEASE_TAG}" "${asset}" --yes || true
      fi
    done < "${RELEASE_ASSETS}"
  done
  echo "::endgroup::"
fi

rm -f "${RELEASE_ASSETS}"

if [[ ${#FAILED_PKGS[@]} -gt 0 ]]; then
  echo "::error::Failed packages: ${FAILED_PKGS[*]}"
  exit 1
fi
