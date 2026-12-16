#!/usr/bin/env bash
# Turn this Mac into a GitHub Actions runner for the Redline release workflow.
#
#   scripts/setup-self-hosted-runner.sh install   download and register the runner
#   scripts/setup-self-hosted-runner.sh start     run it in this terminal (Ctrl-C stops it)
#   scripts/setup-self-hosted-runner.sh service   run it in the background, at login
#   scripts/setup-self-hosted-runner.sh use       release workflow runs on this Mac
#   scripts/setup-self-hosted-runner.sh unuse     release workflow runs on GitHub's macos-26 again
#   scripts/setup-self-hosted-runner.sh status    what is registered and set
#   scripts/setup-self-hosted-runner.sh remove    stop, unregister and delete the runner
#
# Uses the gh login of GH_ACCOUNT (default nicobar97), so there is no token to paste.
# Environment: REPO, GH_ACCOUNT, RUNNER_DIR (default ~/actions-runner), RUNNER_LABEL
# (default redline-mac). Works with bash 3.2 (the macOS default).

set -euo pipefail
GH_TOKEN_VALUE=""

REPO="${REPO:-nicobar97/redline-api-client}"
GH_ACCOUNT="${GH_ACCOUNT:-nicobar97}"
RUNNER_DIR="${RUNNER_DIR:-$HOME/actions-runner}"
RUNNER_LABEL="${RUNNER_LABEL:-redline-mac}"
HOSTED_LABEL="macos-26"

usage() { sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 2; }

# The token of GH_ACCOUNT, or a clear stop: a failing `$(...)` in a command prefix
# (`GH_TOKEN="$(...)" gh ...`) does not abort the script, so it is checked here, once.
require_login() {
  command -v gh >/dev/null || { echo "Install the GitHub CLI first: brew install gh" >&2; exit 1; }
  GH_TOKEN_VALUE="$(gh auth token -u "$GH_ACCOUNT" 2>/dev/null || true)"
  if [[ -z "$GH_TOKEN_VALUE" ]]; then
    # An older gh (no `auth token -u`, one login in hosts.yml), or this account is the
    # active one: use the active login, but only if it really is GH_ACCOUNT.
    local active login
    active="$(gh auth token 2>/dev/null || true)"
    if [[ -n "$active" ]]; then
      login="$(GH_TOKEN="$active" gh api user -q .login 2>/dev/null || true)"
      if [[ "$(printf '%s' "$login" | tr '[:upper:]' '[:lower:]')" == "$(printf '%s' "$GH_ACCOUNT" | tr '[:upper:]' '[:lower:]')" ]]; then
        GH_TOKEN_VALUE="$active"
      fi
    fi
  fi
  if [[ -z "$GH_TOKEN_VALUE" ]]; then
    echo "gh has no login for '$GH_ACCOUNT' on this Mac. Logged in here:" >&2
    gh auth status 2>&1 | grep -i "account" | sed 's/^/  /' >&2 || true
    cat >&2 <<EOT

Add it next to the existing one (answer "Yes" to "re-authenticate", then sign in as $GH_ACCOUNT
in the browser, which must be logged in to GitHub as $GH_ACCOUNT):

  gh auth login -h github.com -p https -w

Then run this script again.
EOT
    exit 1
  fi
}
ghx() { GH_TOKEN="$GH_TOKEN_VALUE" gh "$@"; }

need_installed() {
  [[ -x "$RUNNER_DIR/run.sh" ]] || { echo "No runner in $RUNNER_DIR. Run: $0 install" >&2; exit 1; }
}

install_runner() {
  [[ "$(uname -s)" == "Darwin" && "$(uname -m)" == "arm64" ]] || {
    echo "This needs an Apple silicon Mac (the release is arm64-only)." >&2; exit 1; }
  if [[ -f "$RUNNER_DIR/.runner" ]]; then
    echo "A runner is already registered in $RUNNER_DIR. Use '$0 start', or '$0 remove' first." >&2; exit 1
  fi

  # The workflow builds with the selected Xcode; the Command Line Tools are not enough.
  if ! DEVELOPER_DIR="${DEVELOPER_DIR:-}" xcodebuild -version >/dev/null 2>&1; then
    echo "Warning: xcodebuild doesn't work with the current developer directory." >&2
    echo "         Fix once with: sudo xcode-select -s /Applications/Xcode.app/Contents/Developer" >&2
  fi

  local version
  version="$(ghx api repos/actions/runner/releases/latest -q .tag_name | sed 's/^v//')"
  echo "Downloading actions runner ${version}..."
  mkdir -p "$RUNNER_DIR"
  curl -fsSL -o "$RUNNER_DIR/runner.tar.gz" \
    "https://github.com/actions/runner/releases/download/v${version}/actions-runner-osx-arm64-${version}.tar.gz"
  tar -xzf "$RUNNER_DIR/runner.tar.gz" -C "$RUNNER_DIR"
  rm -f "$RUNNER_DIR/runner.tar.gz"

  local token name
  token="$(ghx api -X POST "repos/$REPO/actions/runners/registration-token" -q .token)"
  name="$(scutil --get ComputerName | tr ' ' '-')-redline"
  (cd "$RUNNER_DIR" && ./config.sh --url "https://github.com/$REPO" --token "$token" \
    --name "$name" --labels "$RUNNER_LABEL" --work _work --unattended --replace)

  cat <<EOF

Registered '$name' (label: $RUNNER_LABEL) for $REPO.
Next:
  $0 start     # run it in this terminal while you release
  $0 use       # make the release workflow pick this Mac
EOF
}

case "${1:-}" in
  install) require_login; install_runner ;;
  start)
    need_installed
    echo "Runner listening. Ctrl-C stops it."
    cd "$RUNNER_DIR" && exec ./run.sh
    ;;
  service)
    need_installed
    cd "$RUNNER_DIR"
    ./svc.sh install && ./svc.sh start
    echo "Running in the background. Stop with: $0 remove (or ./svc.sh stop in $RUNNER_DIR)."
    ;;
  use)
    require_login
    ghx variable set RELEASE_RUNNER --body "$RUNNER_LABEL" -R "$REPO"
    echo "RELEASE_RUNNER=$RUNNER_LABEL: the next release runs on this Mac (keep '$0 start' open)."
    ;;
  unuse)
    require_login
    ghx variable set RELEASE_RUNNER --body "$HOSTED_LABEL" -R "$REPO"
    echo "RELEASE_RUNNER=$HOSTED_LABEL: the next release runs on GitHub's runner."
    ;;
  status)
    require_login
    echo "Repository variable:"; ghx variable list -R "$REPO" | grep RELEASE_RUNNER || echo "  RELEASE_RUNNER not set"
    echo "Runners:"
    ghx api "repos/$REPO/actions/runners" -q '.runners[] | "  \(.name)  \(.status)  busy=\(.busy)  labels=\([.labels[].name]|join(","))"' \
      || true
    [[ -f "$RUNNER_DIR/.runner" ]] && echo "This Mac: registered in $RUNNER_DIR" || echo "This Mac: not registered"
    ;;
  remove)
    require_login
    need_installed
    cd "$RUNNER_DIR"
    if ls "$HOME/Library/LaunchAgents" 2>/dev/null | grep -q '^actions.runner'; then
      ./svc.sh stop || true; ./svc.sh uninstall || true
    fi
    token="$(ghx api -X POST "repos/$REPO/actions/runners/remove-token" -q .token)"
    ./config.sh remove --token "$token"
    cd "$HOME" && rm -rf "$RUNNER_DIR"
    echo "Removed. If RELEASE_RUNNER still says $RUNNER_LABEL, run: $0 unuse"
    ;;
  *) usage ;;
esac
