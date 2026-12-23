#!/usr/bin/env bash
set -Eeuo pipefail

usage() {
  echo "Usage: scripts/release.sh VERSION [release-notes.md]" >&2
  echo "Example: scripts/release.sh 0.0.5 notes/0.0.5.md" >&2
  echo >&2
  echo "Environment (all optional; the release workflow sets them):" >&2
  echo "  RELEASE_TITLE         Title of a release the script creates (default: \"Redline VERSION\");" >&2
  echo "                        an existing release keeps its own title and description" >&2
  echo "  SPARKLE_KEY_FILE      Sparkle EdDSA private key file, instead of the login Keychain" >&2
  echo "  RELEASE_SIGN_IDENTITY SHA-1 of the signing certificate (default: the one from" >&2
  echo "                        scripts/signing-certificate.sh)" >&2
  echo "  RELEASE_KEYCHAIN      Keychain that holds it (default: the search list)" >&2
  echo "  RELEASE_DRY_RUN=1     Build, sign and verify everything, then stop: no commit," >&2
  echo "                        tag, push or release" >&2
  exit 2
}

[[ $# -ge 1 && $# -le 2 ]] || usage
VERSION="$1"
NOTES_INPUT="${2:-}"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || usage

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
PROJECT="Redline.xcodeproj/project.pbxproj"
DIST="$ROOT/dist"
TAG="v$VERSION"
RELEASE_TITLE="${RELEASE_TITLE:-Redline $VERSION}"
DRY_RUN="${RELEASE_DRY_RUN:-0}"
# Sparkle tools read the update key from the login Keychain unless a key file is
# given (CI has no Keychain with it). An empty array is expanded with the
# ${arr[@]+"${arr[@]}"} idiom: macOS ships bash 3.2, where "${arr[@]}" fails
# under `set -u` when the array is empty.
KEY_ARGS=()
if [[ -n "${SPARKLE_KEY_FILE:-}" ]]; then
  [[ -s "$SPARKLE_KEY_FILE" ]] || { echo "SPARKLE_KEY_FILE is empty or missing." >&2; exit 1; }
  KEY_ARGS=(--ed-key-file "$SPARKLE_KEY_FILE")
fi
BRANCH="$(git branch --show-current)"
[[ "$BRANCH" == "main" ]] || { echo "Release from main (current branch: $BRANCH)." >&2; exit 1; }
[[ -z "$(git status --porcelain)" ]] || { echo "Commit or stash workspace changes before releasing." >&2; exit 1; }
command -v xcodebuild >/dev/null
command -v hdiutil >/dev/null
command -v gh >/dev/null
command -v python3 >/dev/null
command -v xmllint >/dev/null
gh auth status >/dev/null || { echo "Run 'gh auth login' before releasing." >&2; exit 1; }
git remote get-url origin >/dev/null
# Two ways in. Create: nothing exists for the tag, so the script tags and creates
# the release. Attach: the release already exists (published from GitHub with its
# title and description, which is what triggers the workflow) and has no build yet,
# so the script builds it, moves the tag onto the version commit, and uploads the
# files into that release without touching its title or description.
EXISTING_RELEASE=0
if gh release view "$TAG" >/dev/null 2>&1; then
  if gh release view "$TAG" --json assets -q '.assets[].name' | grep -qx "Redline-$VERSION.dmg"; then
    echo "$TAG is already released (its DMG is attached)." >&2
    exit 1
  fi
  EXISTING_RELEASE=1
elif git rev-parse -q --verify "refs/tags/$TAG" >/dev/null; then
  echo "Tag $TAG exists but has no release; publish the release on GitHub, or delete the tag." >&2
  exit 1
fi
# The release before this one: not the tag being released, which may already exist.
LAST_TAG="$(git describe --tags --abbrev=0 --exclude "$TAG")"
python3 - "$VERSION" "${LAST_TAG#v}" <<'PY'
import sys
new = tuple(map(int, sys.argv[1].split('.')))
old = tuple(map(int, sys.argv[2].split('.')))
if new <= old:
    raise SystemExit(f"Version {sys.argv[1]} must be newer than {sys.argv[2]}.")
PY

mkdir -p "$DIST"
WORK="$(mktemp -d "$DIST/release-$VERSION.XXXXXX")"
TRACKED_UPDATED=0
COMMITTED=0
cleanup() {
  result=$?
  if [[ $result -ne 0 && $TRACKED_UPDATED -eq 1 && $COMMITTED -eq 0 ]]; then
    git restore -- "$PROJECT"
    echo "Restored generated version edits; release artifacts are in $WORK" >&2
  fi
  exit "$result"
}
trap cleanup EXIT

REPO="$(gh repo view --json nameWithOwner -q .nameWithOwner)"
gh release download "$LAST_TAG" --pattern appcast.xml --dir "$WORK"
FEED_VERSIONS="$(python3 - "$WORK/appcast.xml" <<'PY'
import sys, xml.etree.ElementTree as ET
root = ET.parse(sys.argv[1]).getroot()
ns = {'s': 'http://www.andymatuschak.org/xml-namespaces/sparkle'}
for item in root.findall('.//item'):
    version = item.findtext('s:shortVersionString', namespaces=ns)
    if version:
        print(version)
PY
 )"
[[ -n "$FEED_VERSIONS" ]] || { echo "The latest appcast has no versions." >&2; exit 1; }
while IFS= read -r old_version; do
  old_tag="v$old_version"
  if ! gh release download "$old_tag" --pattern "Redline-$old_version.dmg" --dir "$WORK" >/dev/null 2>&1; then
    if [[ "$old_tag" == "$LAST_TAG" ]]; then
      echo "Could not download the previous release DMG from $old_tag." >&2
      exit 1
    fi
    echo "Note: $old_tag has no downloadable DMG; Sparkle will use a full update for it." >&2
  fi
done <<< "$FEED_VERSIONS"

if [[ -n "$NOTES_INPUT" ]]; then
  [[ -f "$NOTES_INPUT" ]] || { echo "Release notes file not found: $NOTES_INPUT" >&2; exit 1; }
  cp "$NOTES_INPUT" "$WORK/Redline-$VERSION.md"
elif [[ $EXISTING_RELEASE -eq 1 ]] && gh release view "$TAG" --json body -q .body | tr -d '\r' > "$WORK/Redline-$VERSION.md" \
    && [[ -s "$WORK/Redline-$VERSION.md" ]]; then
  : # the description written on the GitHub release is the release notes
else
  {
    echo "# Redline $VERSION"
    echo
    echo "## Changes since $LAST_TAG"
    git log "$LAST_TAG..HEAD" --no-merges --format='- %s'
  } > "$WORK/Redline-$VERSION.md"
fi
[[ -s "$WORK/Redline-$VERSION.md" ]] || { echo "Release notes are empty." >&2; exit 1; }
cp "$WORK/Redline-$VERSION.md" "$WORK/github-notes.md"
# The install note ends every release page; not added twice if the description has it.
if ! grep -q '^## Install' "$WORK/github-notes.md"; then
cat >> "$WORK/github-notes.md" <<'EOF'

## Install

Download the DMG, open it, and drag Redline to Applications. Requires a Mac with Apple silicon and macOS 26 or later. This build is not notarized by Apple, so macOS blocks the first launch: open Redline once, then go to System Settings → Privacy & Security and click **Open Anyway**.
EOF
fi

# The README names no version (it links to the latest release), so only the
# project's version settings change.
BUILD_NUMBER="$(python3 - "$VERSION" "$PROJECT" <<'PY'
from pathlib import Path
import re, sys
version, project_path = sys.argv[1:]
project = Path(project_path)
source = project.read_text()
builds = re.findall(r'CURRENT_PROJECT_VERSION = (\d+);', source)
marketing = re.findall(r'MARKETING_VERSION = ([^;]+);', source)
if len(builds) != 2 or len(set(builds)) != 1 or len(marketing) != 2 or len(set(marketing)) != 1:
    raise SystemExit('Expected matching Debug and Release version settings in the Xcode project.')
build = int(builds[0]) + 1
source = re.sub(r'CURRENT_PROJECT_VERSION = \d+;', f'CURRENT_PROJECT_VERSION = {build};', source)
source = re.sub(r'MARKETING_VERSION = [^;]+;', f'MARKETING_VERSION = {version};', source)
project.write_text(source)
print(build)
PY
)"
TRACKED_UPDATED=1

echo "Building Redline $VERSION (build $BUILD_NUMBER)…"
xcodebuild -resolvePackageDependencies -project Redline.xcodeproj -scheme Redline -derivedDataPath "$WORK/DerivedData"
# Apple silicon only, symbols stripped: about a third of the download. A plain
# `build` doesn't strip (only `archive` does); DEPLOYMENT_POSTPROCESSING turns it
# on, after the dSYM is written, so crash logs can still be symbolicated from
# $WORK/DerivedData/Build/Products/Release/Redline.app.dSYM. Sparkle's
# generate_appcast sees the arm64-only binary and marks the update
# `sparkle:hardwareRequirements` arm64, so Intel Macs stay on the last universal
# release (0.1.6) instead of installing one that can't launch.
# Built unsigned, then signed by sign-app.sh: Xcode refuses a self-signed certificate,
# and its automatic signing can make Apple revoke the certificate of earlier builds.
xcodebuild -project Redline.xcodeproj -scheme Redline -configuration Release \
  -destination 'generic/platform=macOS' -derivedDataPath "$WORK/DerivedData" \
  ARCHS=arm64 ONLY_ACTIVE_ARCH=NO DEPLOYMENT_POSTPROCESSING=YES STRIP_INSTALLED_PRODUCT=YES \
  CODE_SIGNING_ALLOWED=NO build
APP="$WORK/DerivedData/Build/Products/Release/Redline.app"
scripts/sign-app.sh "$APP"
[[ "$(lipo -archs "$APP/Contents/MacOS/Redline")" == "arm64" ]] || {
  echo "Expected an arm64-only app, got: $(lipo -archs "$APP/Contents/MacOS/Redline")" >&2; exit 1;
}
STAGE="$WORK/image-root"
mkdir -p "$STAGE"
ditto "$APP" "$STAGE/Redline.app"
ln -s /Applications "$STAGE/Applications"
DMG="$WORK/Redline-$VERSION.dmg"
# LZMA (ULMO) instead of zlib (UDZO): about 20% smaller; opens on macOS 10.15+.
hdiutil create -volname "Redline $VERSION" -srcfolder "$STAGE" -ov -format ULMO "$DMG"
hdiutil verify "$DMG"

SPARKLE_BIN="$WORK/DerivedData/SourcePackages/artifacts/sparkle/Sparkle/bin"
[[ -x "$SPARKLE_BIN/generate_appcast" && -x "$SPARKLE_BIN/sign_update" ]] || {
  echo "Sparkle signing tools were not found in DerivedData." >&2; exit 1;
}
if [[ ${#KEY_ARGS[@]} -eq 0 ]]; then
  echo "Generating Sparkle updates. macOS may ask you to allow generate_appcast and sign_update to use the update key; approve each prompt once. The script waits while those prompts are open."
else
  echo "Generating Sparkle updates with the key file."
fi
PREFIX="https://github.com/$REPO/releases/download/$TAG/"
"$SPARKLE_BIN/generate_appcast" ${KEY_ARGS[@]+"${KEY_ARGS[@]}"} --download-url-prefix "$PREFIX" \
  --release-notes-url-prefix "$PREFIX" "$WORK"

# Sparkle applies the new release prefix to historical entries too. Pin every
# update, delta, and notes link to the tag that actually owns that asset. Each
# item also gets a full release notes link, the GitHub releases page: Sparkle's
# "Version History" button opens it, and without one it falls back to the signed
# notes file, which the browser downloads instead of showing.
python3 - "$WORK/appcast.xml" "$REPO" <<'PY'
from pathlib import Path
import sys, xml.etree.ElementTree as ET
path, repo = sys.argv[1:]
ET.register_namespace('sparkle', 'http://www.andymatuschak.org/xml-namespaces/sparkle')
tree = ET.parse(path, parser=ET.XMLParser(target=ET.TreeBuilder(insert_comments=True)))
root = tree.getroot()
ns = '{http://www.andymatuschak.org/xml-namespaces/sparkle}'
base = f'https://github.com/{repo}/releases/download'
for item in root.iter('item'):
    version = item.findtext(f'{ns}shortVersionString')
    if not version:
        continue
    tag = f'v{version}'
    notes = item.find(f'{ns}releaseNotesLink')
    if notes is not None and notes.text:
        notes.text = f'{base}/{tag}/{Path(notes.text).name}'
    history = item.find(f'{ns}fullReleaseNotesLink')
    if history is None:
        history = ET.Element(f'{ns}fullReleaseNotesLink')
        children = list(item)
        at = children.index(notes) + 1 if notes is not None else len(children)
        item.insert(at, history)
        history.tail = notes.tail if notes is not None else None
    history.text = f'https://github.com/{repo}/releases'
    for enclosure in item.iter('enclosure'):
        url = enclosure.get('url')
        if url:
            enclosure.set('url', f'{base}/{tag}/{Path(url).name}')
tree.write(path, encoding='utf-8', xml_declaration=True)
PY
"$SPARKLE_BIN/sign_update" ${KEY_ARGS[@]+"${KEY_ARGS[@]}"} "$WORK/appcast.xml"
xmllint --noout "$WORK/appcast.xml"

if [[ "$DRY_RUN" == "1" ]]; then
  git restore -- "$PROJECT"
  echo "Dry run: built, signed and verified Redline $VERSION (build $BUILD_NUMBER). Nothing was committed, tagged, pushed or published."
  exit 0
fi

git diff --check
git add "$PROJECT"
git commit -m "Prepare Redline $VERSION release"
COMMITTED=1
# -f: in attach mode the tag already exists, on the commit the release was published
# at, which lacks this version bump. It moves onto the commit that has it (the
# release stays attached by tag name).
git tag -fa "$TAG" -m "Redline $VERSION"
if [[ $EXISTING_RELEASE -eq 1 ]]; then
  git push origin main
  git push --force origin "$TAG"
else
  git push origin main "$TAG"
fi

shopt -s nullglob
ASSETS=("$DMG" "$WORK/appcast.xml" "$WORK/Redline-$VERSION.md" "$WORK"/Redline"$BUILD_NUMBER"-*.delta)
((${#ASSETS[@]} >= 4)) || { echo "Sparkle did not produce the expected delta assets." >&2; exit 1; }
if [[ $EXISTING_RELEASE -eq 1 ]]; then
  gh release upload "$TAG" "${ASSETS[@]}" --clobber
  gh release edit "$TAG" --notes-file "$WORK/github-notes.md"
else
  gh release create "$TAG" "${ASSETS[@]}" --title "$RELEASE_TITLE" \
    --notes-file "$WORK/github-notes.md"
fi
echo "Published: https://github.com/$REPO/releases/tag/$TAG"
