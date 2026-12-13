#!/usr/bin/env bash
# agent-cli installer - macOS, Apple Silicon (arm64).
#
#   curl -fsSL https://raw.githubusercontent.com/mkgeka/agent-cli/main/install.sh | bash
#   # or, to read it first:
#   curl -fsSL <url>/install.sh -o install.sh && less install.sh && bash install.sh
#
# What it does (no sudo, nothing outside your home folder):
#   1. checks this is macOS on Apple Silicon and the OS version is new enough
#   2. checks that AWS credentials are configured (agent-cli runs on Amazon Bedrock)
#   3. downloads the binary + its SHA-256 and VERIFIES the checksum before installing
#   4. installs it to ~/.local/bin/agent-cli (keeps the previous version as agent-cli.previous)
#   5. runs a smoke test (this also creates ~/.agent-cli/{config,skills} on first run)
#   6. adds ~/.local/bin to your PATH (idempotent) and prints next steps
#
# Options:  --version TAG   install a specific release (default: latest)
#           --skip-aws-check  install even if no AWS credentials are found
#           --no-path       do not edit your shell profile
#           --uninstall     remove the binary (your ~/.agent-cli data is kept)
#           -h, --help
# Environment: AGENT_CLI_REPO (GitHub OWNER/REPO), AGENT_CLI_BASE_URL (any host: the
#   directory holding the asset + .sha256), AGENT_CLI_VERSION, AGENT_CLI_BIN_DIR,
#   AGENT_CLI_SKIP_AWS_CHECK=1, AGENT_CLI_MIN_MACOS (major version, default 26).
#
# Everything runs inside main() so a partially downloaded script can never execute.
set -euo pipefail

# ---- publisher settings: edit once, before publishing ---------------------------------
DEFAULT_REPO="mkgeka/agent-cli"      # GitHub "owner/repo" that holds the release assets
ASSET="agent-cli-macos-arm64"        # release asset name; "<ASSET>.sha256" must sit next to it
MIN_MACOS_DEFAULT="26"               # the binary is built on macOS 26; lower it if you rebuild with an older deployment target
# ---------------------------------------------------------------------------------------

REPO="${AGENT_CLI_REPO:-$DEFAULT_REPO}"
VERSION="${AGENT_CLI_VERSION:-latest}"
BASE_URL="${AGENT_CLI_BASE_URL:-}"
BIN_DIR="${AGENT_CLI_BIN_DIR:-$HOME/.local/bin}"
MIN_MACOS="${AGENT_CLI_MIN_MACOS:-$MIN_MACOS_DEFAULT}"
SKIP_AWS_CHECK="${AGENT_CLI_SKIP_AWS_CHECK:-0}"
MODIFY_PATH=1
DO_UNINSTALL=0
TMP_DIR=""

if [ -t 1 ]; then BOLD=$'\033[1m'; RED=$'\033[31m'; YEL=$'\033[33m'; GRN=$'\033[32m'; DIM=$'\033[2m'; OFF=$'\033[0m'; else BOLD=""; RED=""; YEL=""; GRN=""; DIM=""; OFF=""; fi
say()  { printf '%s==>%s %s\n' "$BOLD" "$OFF" "$*"; }
ok()   { printf '%s ok%s  %s\n' "$GRN" "$OFF" "$*"; }
warn() { printf '%swarn%s %s\n' "$YEL" "$OFF" "$*" >&2; }
die()  { printf '%serror%s %s\n' "$RED" "$OFF" "$*" >&2; exit 1; }

cleanup() { if [ -n "$TMP_DIR" ] && [ -d "$TMP_DIR" ]; then rm -rf "$TMP_DIR"; fi; }
trap cleanup EXIT

usage() { sed -n '2,26p' "$0" 2>/dev/null | sed 's/^# \{0,1\}//'; }

parse_args() {
  while [ $# -gt 0 ]; do
    case "$1" in
      --version) [ $# -ge 2 ] || die "--version needs a tag, e.g. --version v1.2.0"; VERSION="$2"; shift 2 ;;
      --version=*) VERSION="${1#--version=}"; shift ;;
      --skip-aws-check) SKIP_AWS_CHECK=1; shift ;;
      --no-path) MODIFY_PATH=0; shift ;;
      --uninstall) DO_UNINSTALL=1; shift ;;
      -h|--help) usage; exit 0 ;;
      *) die "unknown option: $1 (try --help)" ;;
    esac
  done
}

# ---- 1. platform ----------------------------------------------------------------------
check_platform() {
  [ "$(uname -s)" = "Darwin" ] || die "this build is for macOS only (found $(uname -s))."
  local arm64_capable
  arm64_capable="$(sysctl -n hw.optional.arm64 2>/dev/null || echo 0)"
  if [ "$(uname -m)" != "arm64" ] && [ "$arm64_capable" != "1" ]; then
    die "this build is for Apple Silicon (arm64); this Mac is $(uname -m). Intel Macs are not supported."
  fi
  if [ "$(uname -m)" != "arm64" ]; then
    die "your shell is running under Rosetta (x86_64). Open a native Terminal (not 'Open using Rosetta') and run the installer again."
  fi
  local ver major
  ver="$(sw_vers -productVersion 2>/dev/null || echo 0)"
  major="${ver%%.*}"
  case "$major" in ''|*[!0-9]*) major=0 ;; esac
  if [ "$major" -lt "$MIN_MACOS" ]; then
    die "macOS $MIN_MACOS or newer is required by this build (you have $ver)."
  fi
  ok "macOS $ver on Apple Silicon"
  command -v curl >/dev/null 2>&1 || die "curl is required but was not found."
  command -v shasum >/dev/null 2>&1 || die "shasum is required but was not found."
}

# ---- 2. AWS credentials ---------------------------------------------------------------
# Looks for any credential source the AWS SDK understands, then (if the AWS CLI exists)
# validates it with a read-only `sts get-caller-identity`. Never prints secrets.
find_aws_source() {
  local creds_file="${AWS_SHARED_CREDENTIALS_FILE:-$HOME/.aws/credentials}"
  local cfg_file="${AWS_CONFIG_FILE:-$HOME/.aws/config}"
  if [ -n "${AWS_ACCESS_KEY_ID:-}" ] && [ -n "${AWS_SECRET_ACCESS_KEY:-}" ]; then echo "environment variables (AWS_ACCESS_KEY_ID)"; return 0; fi
  if [ -n "${AWS_WEB_IDENTITY_TOKEN_FILE:-}" ] && [ -n "${AWS_ROLE_ARN:-}" ]; then echo "web identity role"; return 0; fi
  if [ -n "${AWS_CONTAINER_CREDENTIALS_RELATIVE_URI:-}${AWS_CONTAINER_CREDENTIALS_FULL_URI:-}" ]; then echo "container credentials"; return 0; fi
  if [ -f "$creds_file" ] && grep -Eq '^[[:space:]]*aws_access_key_id[[:space:]]*=' "$creds_file" 2>/dev/null; then echo "credentials file ($creds_file)"; return 0; fi
  if [ -f "$cfg_file" ] && grep -Eq '^[[:space:]]*(sso_session|sso_start_url|sso_account_id|role_arn|credential_process|aws_access_key_id)[[:space:]]*=' "$cfg_file" 2>/dev/null; then echo "AWS config ($cfg_file)"; return 0; fi
  return 1
}

check_aws() {
  if [ "$SKIP_AWS_CHECK" = "1" ]; then warn "skipping the AWS credentials check (you asked for it)."; return 0; fi
  say "Checking AWS credentials"
  local source identity
  if ! source="$(find_aws_source)"; then
    cat >&2 <<'EOF'

No AWS credentials found (checked environment variables, ~/.aws/credentials and ~/.aws/config).
agent-cli talks to Amazon Bedrock on every run, so it cannot work without them. Set them up first:

  aws configure                                     # needs the AWS CLI:  brew install awscli
  aws configure sso && aws sso login --profile NAME && export AWS_PROFILE=NAME

or create ~/.aws/credentials by hand:

  [default]
  aws_access_key_id     = <your key id>
  aws_secret_access_key = <your secret key>

then run this installer again. To install anyway: re-run with --skip-aws-check.
EOF
    exit 1
  fi
  ok "found credentials via $source"
  if command -v aws >/dev/null 2>&1; then
    if identity="$(aws sts get-caller-identity --query Arn --output text --cli-connect-timeout 8 --cli-read-timeout 15 2>&1)"; then
      ok "credentials are valid: $identity"
    else
      printf '%s\n' "$identity" | tail -n 3 >&2
      die "the credentials were found but AWS rejected them (see above). Fix them (for SSO: aws sso login) or re-run with --skip-aws-check."
    fi
  else
    warn "the AWS CLI is not installed, so I could not verify that the credentials work (brew install awscli to check)."
  fi
  printf '%s     region: %s (override with AWS_REGION). Bedrock model access (DeepSeek, Qwen) must be enabled in your account.%s\n' "$DIM" "${AWS_REGION:-${AWS_DEFAULT_REGION:-us-east-1}}" "$OFF"
}

# ---- 3. download + verify -------------------------------------------------------------
asset_url() {
  local name="$1"
  if [ -n "$BASE_URL" ]; then printf '%s/%s' "${BASE_URL%/}" "$name"; return; fi
  [ "$REPO" != "OWNER/REPO" ] || die "this installer is not configured: set DEFAULT_REPO in the script, or pass AGENT_CLI_REPO=owner/repo (or AGENT_CLI_BASE_URL=https://host/path)."
  if [ "$VERSION" = "latest" ]; then
    printf 'https://github.com/%s/releases/latest/download/%s' "$REPO" "$name"
  else
    printf 'https://github.com/%s/releases/download/%s/%s' "$REPO" "$VERSION" "$name"
  fi
}

download_and_verify() {
  TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/agent-cli-install.XXXXXX")"
  local bin_url sum_url
  bin_url="$(asset_url "$ASSET")"
  sum_url="$(asset_url "$ASSET.sha256")"
  say "Downloading $ASSET ($VERSION)"
  curl --fail --location --retry 3 --connect-timeout 15 --progress-bar -o "$TMP_DIR/$ASSET" "$bin_url" \
    || die "download failed: $bin_url"
  curl --fail --location --retry 3 --connect-timeout 15 --silent --show-error -o "$TMP_DIR/$ASSET.sha256" "$sum_url" \
    || die "could not download the checksum file: $sum_url (refusing to install an unverified binary)"
  local expected actual
  expected="$(awk 'NF {print $1; exit}' "$TMP_DIR/$ASSET.sha256" | tr 'A-F' 'a-f')"
  case "$expected" in
    [0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]*) : ;;
    *) die "the checksum file is not valid." ;;
  esac
  [ "${#expected}" -eq 64 ] || die "the checksum file is not a SHA-256 digest."
  actual="$(shasum -a 256 "$TMP_DIR/$ASSET" | awk '{print $1}')"
  if [ "$expected" != "$actual" ]; then
    die "CHECKSUM MISMATCH - the download is corrupted or has been tampered with. Nothing was installed.
       expected $expected
       actual   $actual"
  fi
  ok "SHA-256 verified ($(printf '%s' "$actual" | cut -c1-12)...)"
  chmod 755 "$TMP_DIR/$ASSET"
  xattr -d com.apple.quarantine "$TMP_DIR/$ASSET" 2>/dev/null || true
}

# ---- 4/5. install + smoke test --------------------------------------------------------
smoke_test() {
  # '!status' answers locally (no AWS call) but exercises startup and first-run setup.
  ( cd "$HOME" && "$1" -p '!status' ) >"$TMP_DIR/smoke.out" 2>&1
}

install_binary() {
  mkdir -p "$BIN_DIR"
  local target="$BIN_DIR/agent-cli" staged="$BIN_DIR/.agent-cli.new.$$" had_previous=0
  say "Installing to $target"
  cp "$TMP_DIR/$ASSET" "$staged"
  chmod 755 "$staged"
  xattr -d com.apple.quarantine "$staged" 2>/dev/null || true
  if [ -e "$target" ]; then
    mv -f "$target" "$BIN_DIR/agent-cli.previous"
    had_previous=1
  fi
  mv -f "$staged" "$target"

  say "Running a smoke test (first run unpacks the app, it can take ~10 seconds)"
  if ! smoke_test "$target"; then
    warn "the binary did not start; re-signing it locally and retrying"
    if command -v codesign >/dev/null 2>&1; then codesign --force -s - "$target" 2>/dev/null || true; fi
    if ! smoke_test "$target"; then
      tail -n 8 "$TMP_DIR/smoke.out" >&2 || true
      rm -f "$target"
      if [ "$had_previous" = 1 ]; then mv -f "$BIN_DIR/agent-cli.previous" "$target"; warn "restored your previous version."; fi
      die "the installed binary failed its smoke test. Nothing was changed."
    fi
  fi
  ok "agent-cli runs"
}

# ---- 6. PATH --------------------------------------------------------------------------
add_path_line() {
  local profile="$1"
  [ -f "$profile" ] || touch "$profile"
  if grep -Fqs "$BIN_DIR" "$profile"; then
    ok "$profile already mentions $BIN_DIR"
  else
    printf '\n# Added by the agent-cli installer\nexport PATH="%s:$PATH"\n' "$BIN_DIR" >> "$profile"
    ok "added $BIN_DIR to PATH in $profile"
  fi
}

setup_path() {
  case ":$PATH:" in *":$BIN_DIR:"*) ok "$BIN_DIR is already on your PATH"; return 0 ;; esac
  if [ "$MODIFY_PATH" != "1" ]; then warn "$BIN_DIR is not on your PATH (--no-path given). Add it yourself: export PATH=\"$BIN_DIR:\$PATH\""; return 0; fi
  case "${SHELL:-}" in
    */zsh)  add_path_line "$HOME/.zshrc" ;;
    */bash) add_path_line "$HOME/.bash_profile" ;;
    *)      add_path_line "$HOME/.zshrc" ;;
  esac
  NEED_NEW_SHELL=1
}

finish() {
  cat <<EOF

${BOLD}agent-cli is installed.${OFF}

  Binary:   $BIN_DIR/agent-cli
  Settings: ~/.agent-cli/config/settings.json   (model IDs, optional GEMINI_API_KEY for web_search)
  Skills:   ~/.agent-cli/skills                 (use them with ! , e.g. !init, !status)

EOF
  if [ "${NEED_NEW_SHELL:-0}" = "1" ]; then printf '  Open a new terminal (or run: export PATH="%s:$PATH") and then:\n\n' "$BIN_DIR"; else printf '  Try it:\n\n'; fi
  cat <<EOF
    agent-cli                     # interactive
    agent-cli -p "your prompt"    # one prompt, then exit

  Zed: in ~/.config/zed/settings.json add
    "agent_servers": { "agent-cli": { "type": "custom", "command": "$BIN_DIR/agent-cli", "args": ["--acp"] } }

  Uninstall: run this installer again with --uninstall
EOF
}

uninstall() {
  say "Uninstalling"
  local removed=0 f
  for f in "$BIN_DIR/agent-cli" "$BIN_DIR/agent-cli.previous"; do
    if [ -e "$f" ]; then rm -f "$f"; ok "removed $f"; removed=1; fi
  done
  [ "$removed" = 1 ] || warn "nothing to remove in $BIN_DIR"
  printf '%s\n' "Your data in ~/.agent-cli (settings, sessions, memory, logs) was kept. Remove it with: rm -rf ~/.agent-cli" \
    "The PATH line in your shell profile was left alone; it is harmless." \
    "The unpacked app cache (if any) can be removed with: rm -rf ~/.cache/agent-cli"
}

main() {
  parse_args "$@"
  if [ "$DO_UNINSTALL" = "1" ]; then uninstall; return 0; fi
  printf '%sagent-cli installer%s\n' "$BOLD" "$OFF"
  check_platform
  check_aws
  download_and_verify
  install_binary
  setup_path
  finish
}

main "$@"
