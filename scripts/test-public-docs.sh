#!/usr/bin/env bash
set -euo pipefail

repository_root="$(git rev-parse --show-toplevel)"
cd "$repository_root"

current_documents=(
  README.md
  SECURITY.md
  docs/index.html
  docs/guide.html
  docs/install.html
  docs/ja/index.html
  docs/ja/guide.html
  docs/ja/install.html
  docs/architecture.md
  docs/data-protection.md
  docs/enforcement-requirements.md
  docs/operations.md
  docs/osmanthus-apt-repository.md
  docs/osmanthus-rpm-repository.md
  docs/ssm.md
  docs/windows-server.md
)

site_pages=(
  docs/index.html
  docs/guide.html
  docs/install.html
  docs/ja/index.html
  docs/ja/guide.html
  docs/ja/install.html
)

fail_if_present() {
  local pattern="$1"
  local explanation="$2"
  local matches
  matches="$(grep -nE "$pattern" "${current_documents[@]}" || true)"
  if [[ -n "$matches" ]]; then
    echo "$explanation" >&2
    echo "$matches" >&2
    return 1
  fi
}

fail_in_site() {
  local pattern="$1"
  local explanation="$2"
  local matches
  matches="$(grep -niE "$pattern" "${site_pages[@]}" || true)"
  if [[ -n "$matches" ]]; then
    echo "$explanation" >&2
    echo "$matches" >&2
    return 1
  fi
}

fail_if_present \
  'feature/(enforced-shell-monitoring|package-release-readiness)' \
  'mutable development branch found in current public guidance'
fail_if_present \
  'github\.com/ttr1563/onyx|ttr1563\.github\.io/onyx' \
  'legacy Onyx URL found outside the historical inventory'
fail_if_present \
  'scripts/(build|test)-(deb|rpm)\.sh 0\.1\.3' \
  'fixed historical package version found in current build guidance'
fail_if_present \
  '(public|公開済み) (Onyx )?v0\.1\.3' \
  'historical Onyx release is described as the current public product'
fail_in_site \
  'Windows Server|WSL|macOS|release gate|clean-host|ephemeral test|blue-green|未実装|未受入' \
  'internal platform or release-engineering status found in the public site copy'

fail_in_site 'noindex|nofollow' 'Public pages must allow indexing'
site=https://ttr1563.github.io/osmanthus-shell
grep -Fxq "Sitemap: $site/sitemap.xml" docs/robots.txt
if grep -Ei '^Disallow:[[:space:]]*/' docs/robots.txt; then
  echo 'Public site contains a crawler restriction' >&2
  exit 1
fi
for file in "${site_pages[@]}"; do
  path="${file#docs/}"
  url="$site/${path%index.html}"
  grep -Fq "rel=\"canonical\" href=\"$url\"" "$file"
  grep -Fq "<loc>$url</loc>" docs/sitemap.xml
done

for page in index guide install; do
  english_sections="$(grep -c '<section' "docs/$page.html")"
  japanese_sections="$(grep -c '<section' "docs/ja/$page.html")"
  if [[ "$english_sections" != "$japanese_sections" ]]; then
    echo "English/Japanese section mismatch: $page ($english_sections/$japanese_sections)" >&2
    exit 1
  fi
done

if grep -q -- '--onyx' docs/styles.css; then
  echo 'legacy Onyx CSS variable found in the current site' >&2
  exit 1
fi

for historical_file in \
  Formula/onyx.rb \
  packaging/deb/onyx.sources \
  packaging/rpm/onyx-release.spec \
  packaging/rpm/onyx.repo; do
  grep -qi 'historical' "$historical_file" || {
    echo "legacy artifact is not labeled as historical: $historical_file" >&2
    exit 1
  }
done

for release_note in docs/releases/0.1.0.md docs/releases/0.1.1.md \
  docs/releases/0.1.2.md docs/releases/0.1.3.md; do
  grep -Fq 'Historical Onyx release.' "$release_note" || {
    echo "legacy release note is not labeled as historical: $release_note" >&2
    exit 1
  }
done

for legacy_path in \
  Formula/onyx.rb \
  docs/apt-repository.md \
  docs/package-repository.md \
  packaging/deb/onyx.sources \
  packaging/rpm/onyx.repo; do
  grep -Fq "$legacy_path" docs/legacy-onyx.md || {
    echo "legacy inventory is missing: $legacy_path" >&2
    exit 1
  }
done

echo 'Public documentation identity checks passed.'
