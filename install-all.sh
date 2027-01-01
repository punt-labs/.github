#!/bin/sh
# Install all Punt Labs tools and Claude Code plugins.
# Usage: curl -fsSL https://raw.githubusercontent.com/punt-labs/.github/<SHA>/install-all.sh | sh
#
# This is a thin orchestrator. Each CLI tool has its own installer that handles
# pre-flight checks, uv setup, and plugin registration independently. This
# script downloads each one and runs it in sequence, and adds the pure-plugin
# installs that have no standalone installer. A tool that fails does not stop
# the others: the script lists every failure at the end and exits 1. Child
# installer URLs are pinned to auditable SHAs.
set -eu

# --- Colors (disabled when not a terminal) ---
if [ -t 1 ]; then
  BOLD='\033[1m' GREEN='\033[32m' YELLOW='\033[33m' NC='\033[0m'
else
  BOLD='' GREEN='' YELLOW='' NC=''
fi

info()   { printf '%b▶%b %s\n' "$BOLD" "$NC" "$1"; }
ok()     { printf '  %b✓%b %s\n' "$GREEN" "$NC" "$1"; }
warn()   { printf '  %b!%b %s\n' "$YELLOW" "$NC" "$1"; }
fail()   { printf '  %b✗%b %s\n' "$YELLOW" "$NC" "$1"; exit 1; }
banner() { printf '\n%b── %s ──%b\n\n' "$BOLD" "$1" "$NC"; }

GH="https://raw.githubusercontent.com/punt-labs"

# One line per failure, reported at the end.
FAILURES=""
record_failure() {
  printf '  %b✗%b %s\n' "$YELLOW" "$NC" "$1"
  FAILURES="${FAILURES}  - $1
"
}

# Download a child installer to a temp file, then run it. Piping curl into sh
# under `set -eu` (no pipefail in POSIX sh) turns a failed download into an
# empty script that exits 0, so the orchestrator would report success. Two
# steps make each failure observable. A failure is recorded and the function
# returns 0, so `set -e` does not stop the remaining installers. The installer
# reads /dev/null so it cannot consume this script's own stdin when we are run
# as `curl ... | sh`. The temp file is removed on every path; the INT/TERM trap
# is local to the call and reset before returning, so it never competes with
# the later cleanup_https_rewrite trap.
run_installer() {
  url="$1"
  tmp="$(mktemp)" || fail "mktemp failed; cannot run installer: $url"
  trap 'rm -f "$tmp"; exit 130' INT TERM
  if ! curl -fsSL "$url" -o "$tmp"; then
    rm -f "$tmp"
    trap - INT TERM
    record_failure "Download failed: $url"
    return 0
  fi
  if ! sh "$tmp" < /dev/null; then
    rm -f "$tmp"
    trap - INT TERM
    record_failure "Installer failed: $url"
    return 0
  fi
  rm -f "$tmp"
  trap - INT TERM
}

# --- Pre-flight ---

info "Checking prerequisites..."

if command -v claude >/dev/null 2>&1; then
  ok "claude CLI found"
else
  fail "'claude' CLI not found. Install Claude Code first: https://docs.anthropic.com/en/docs/claude-code"
fi

if command -v git >/dev/null 2>&1; then
  ok "git found"
else
  fail "'git' not found. Install git first: https://git-scm.com/downloads"
fi

# --- Step 1: Marketplace ---

banner "Marketplace"
run_installer "$GH/claude-plugins/04c4ca5/install.sh"

# --- Step 2: CLI tools ---
# Each installer handles its own pre-flight (Python, uv, SSH fallback).

# mcp-proxy goes first: other tools' hooks, such as biff's, run through it.
banner "mcp-proxy"
run_installer "$GH/mcp-proxy/af23cdb/install.sh"

banner "oo-ratchet"
run_installer "$GH/python-oo-ratchet/dfe5f837/install.sh"

banner "punt-kit"
run_installer "$GH/punt-kit/ba49435/install.sh"

banner "beadle"
run_installer "$GH/beadle/355710a/install.sh"

banner "biff"
run_installer "$GH/biff/ab2dcb61/install.sh"

banner "quarry"
run_installer "$GH/quarry/89ff0e8/install.sh"

banner "vox"
run_installer "$GH/vox/c1ae8dd8/install.sh"

banner "lux"
run_installer "$GH/lux/2445fe36/install.sh"

banner "ethos"
run_installer "$GH/ethos/86370165/install.sh"

banner "z-spec"
run_installer "$GH/z-spec/fb966b4/install.sh"

# --- Step 3: Pure plugins (no CLI, marketplace-only) ---

banner "Plugins"

NEED_HTTPS_REWRITE=0
cleanup_https_rewrite() {
  if [ "$NEED_HTTPS_REWRITE" = "1" ]; then
    git config --global --unset url."https://github.com/".insteadOf 2>/dev/null || true
    NEED_HTTPS_REWRITE=0
  fi
}
trap cleanup_https_rewrite EXIT INT TERM

if ! ssh -n -o StrictHostKeyChecking=accept-new -o BatchMode=yes -o ConnectTimeout=5 -T git@github.com 2>&1 | grep -q "successfully authenticated"; then
  if ! git config --global --get url."https://github.com/".insteadOf >/dev/null 2>&1; then
    warn "SSH auth to GitHub unavailable, using HTTPS fallback"
    git config --global url."https://github.com/".insteadOf "git@github.com:"
    NEED_HTTPS_REWRITE=1
  fi
fi

# Pure plugins (marketplace-only, no CLI), space-separated for POSIX sh.
# Add a plugin name here to install it after the CLI tools.
PURE_PLUGINS="prfaq"
# shellcheck disable=SC2043  # one plugin today; the loop stays so adding to
# PURE_PLUGINS above needs no structural change, and word-splitting the list
# is the POSIX-sh way to iterate it.
for plugin in $PURE_PLUGINS; do
  info "Installing $plugin plugin..."
  claude plugin uninstall "$plugin@punt-labs" < /dev/null 2>/dev/null || true
  if claude plugin install "$plugin@punt-labs" --scope user < /dev/null 2>/dev/null; then
    ok "$plugin"
  else
    record_failure "Plugin failed: $plugin (install manually: claude plugin install $plugin@punt-labs)"
  fi
done

cleanup_https_rewrite

# A child installer can succeed without its plugin (beadle falls back to a
# standalone MCP server), so ask Claude Code what is installed.
PLUGINS="beadle biff ethos lux oo-ratchet prfaq punt quarry vox z-spec"
INSTALLED_PLUGINS=""
if plugin_list="$(claude plugin list < /dev/null 2>/dev/null)"; then
  for plugin in $PLUGINS; do
    case "$plugin_list" in
      *" $plugin@punt-labs"*) INSTALLED_PLUGINS="${INSTALLED_PLUGINS:+$INSTALLED_PLUGINS, }$plugin" ;;
      *) record_failure "Plugin not installed: $plugin (install manually: claude plugin install $plugin@punt-labs)" ;;
    esac
  done
else
  record_failure "Could not list Claude Code plugins; check with: claude plugin list"
fi

# --- Done ---

if [ -n "$FAILURES" ]; then
  printf '\n%b%bSome installs failed:%b\n%s\n' "$YELLOW" "$BOLD" "$NC" "$FAILURES"
  printf 'Every other tool was installed. Fix the errors above, then run this script again.\n\n'
  exit 1
fi

printf '\n%b%bAll Punt Labs tools are installed!%b\n\n' "$GREEN" "$BOLD" "$NC"
printf 'CLIs:    beadle, biff, ethos, lux, mcp-proxy, oo-ratchet, punt, quarry, vox, z-spec\n'
printf 'Plugins: %s\n\n' "$INSTALLED_PLUGINS"
printf 'Restart Claude Code twice to activate all plugins.\n\n'
