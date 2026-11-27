#!/bin/sh

set -u

PATH="/usr/bin:/bin:$PATH"
export PATH

PROJECT_ROOT="$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)"
TEST_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/cfcli-hook-test.XXXXXX")"
TEST_COUNT=0

cleanup() {
  rm -rf "$TEST_ROOT"
}
trap cleanup EXIT HUP INT TERM

fail() {
  printf 'FAIL: %s\n' "$1" >&2
  if [ -f "${HOOK_OUTPUT:-}" ]; then
    printf '%s\n' '--- hook output ---' >&2
    cat "$HOOK_OUTPUT" >&2
  fi
  if [ -f "${TEST_CFCLI_LOG:-}" ]; then
    printf '%s\n' '--- CyberFerret arguments ---' >&2
    cat "$TEST_CFCLI_LOG" >&2
  fi
  exit 1
}

assert_file_exists() {
  [ -f "$1" ] || fail "Expected file to exist: $1"
}

assert_file_not_exists() {
  [ ! -e "$1" ] || fail "Expected path not to exist: $1"
}

assert_file_contains() {
  grep -F -- "$2" "$1" >/dev/null 2>&1 || fail "Expected '$2' in $1"
}

assert_equals() {
  [ "$1" = "$2" ] || fail "Expected '$2', got '$1'"
}

write_fake_commands() {
  mkdir -p "$FAKE_BIN"

  cat > "$FAKE_BIN/uname" <<'EOF'
#!/bin/sh
case "${1:-}" in
  -s) printf '%s\n' "$TEST_UNAME_S" ;;
  -m) printf '%s\n' "$TEST_UNAME_M" ;;
  *) printf '%s\n' "$TEST_UNAME_S" ;;
esac
EOF

  cat > "$FAKE_BIN/date" <<'EOF'
#!/bin/sh
if [ "${1:-}" = "+%s" ]; then
  printf '%s\n' "$TEST_NOW"
else
  exec /usr/bin/date "$@"
fi
EOF

  cat > "$FAKE_BIN/curl" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >> "$TEST_CURL_LOG"

OUTPUT_PATH=
PREVIOUS=
for ARGUMENT in "$@"; do
  if [ "$PREVIOUS" = "--output" ]; then
    OUTPUT_PATH="$ARGUMENT"
  fi
  PREVIOUS="$ARGUMENT"
done

case "$*" in
  *api.github.com*)
    if [ "${TEST_API_FAIL:-0}" = "1" ]; then
      exit 28
    fi
    printf '%s\n' "$TEST_API_RESPONSE"
    ;;
  *)
    if [ "${TEST_DOWNLOAD_FAIL:-0}" = "1" ]; then
      exit 22
    fi
    cp "$TEST_DOWNLOAD_SOURCE" "$OUTPUT_PATH"
    ;;
esac
EOF

  cat > "$FAKE_BIN/git" <<'EOF'
#!/bin/sh
if [ "${1:-}" = "--exec-path" ]; then
  printf '%s\n' "/usr/lib/git-core"
elif [ "${3:-}" = "diff" ] && [ "${TEST_DIFF_FAIL:-0}" = "1" ]; then
  exit 1
else
  exec "$TEST_REAL_GIT" "$@"
fi
EOF

  chmod +x "$FAKE_BIN/uname" "$FAKE_BIN/date" "$FAKE_BIN/curl" "$FAKE_BIN/git"
}

write_native_executable() {
  TARGET_PATH="$1"
  MARKER="$2"
  cat > "$TARGET_PATH" <<EOF
#!/bin/sh
if [ "\$#" -eq 0 ]; then
  if [ "\$TEST_CFCLI_LEGACY" = "0" ]; then printf '%s\n' '  PATH_TO_PATCH  diff-no-removed-lines.patch'; fi
  exit 1
fi
printf '%s\n' '$MARKER' "\$@" >> "\$TEST_CFCLI_LOG"
if [ "\${3##*/}" = "diff-no-removed-lines.patch" ]; then
  cp "\$3" "\$TEST_CFCLI_LOG.patch"
  cp "\$(dirname "\$3")/diff.patch" "\$TEST_CFCLI_LOG.full.patch"
  exit "\${TEST_CFCLI_EXIT:-0}"
fi
PATCH_RELATIVE="\$(cat "\$3")"
git -C "\$2" ls-files --others --exclude-standard -- "\$PATCH_RELATIVE" > "\$TEST_CFCLI_LOG.eligible"
cp "\$2/\$PATCH_RELATIVE" "\$TEST_CFCLI_LOG.patch"
exit "\${TEST_CFCLI_EXIT:-0}"
EOF
  chmod +x "$TARGET_PATH"
}

setup_scenario() {
  TEST_COUNT=$((TEST_COUNT + 1))
  SCENARIO_ROOT="$TEST_ROOT/scenario-$TEST_COUNT"
  HOOKS_PATH="$SCENARIO_ROOT/install/hooks-global"
  DIST_PATH="$SCENARIO_ROOT/install/cyberferret-dist"
  REPO_PATH="$SCENARIO_ROOT/repository"
  FAKE_BIN="$SCENARIO_ROOT/fake-bin"
  TEST_CURL_LOG="$SCENARIO_ROOT/curl.log"
  TEST_CFCLI_LOG="$SCENARIO_ROOT/cfcli.log"
  TEST_DOWNLOAD_SOURCE="$SCENARIO_ROOT/downloaded-cfcli"
  HOOK_OUTPUT="$SCENARIO_ROOT/hook-output.log"
  MESSAGE_PATH="$REPO_PATH/commit-message.txt"
  GIT_CONFIG_GLOBAL="$SCENARIO_ROOT/gitconfig"
  HOME="$SCENARIO_ROOT/home"
  mkdir -p "$HOME/.qubership"
  export HOME

  mkdir -p "$HOOKS_PATH" "$DIST_PATH" "$REPO_PATH/.qubership"
  cp "$PROJECT_ROOT/hooks-global/commit-msg-addon" "$HOOKS_PATH/commit-msg-addon"
  cp "$PROJECT_ROOT/hooks-global/_bootstrap" "$HOOKS_PATH/_bootstrap"
  chmod +x "$HOOKS_PATH/commit-msg-addon"
  printf '{}\n' > "$REPO_PATH/.qubership/grand-report.json"
  printf 'commit message\n' > "$MESSAGE_PATH"
  write_native_executable "$TEST_DOWNLOAD_SOURCE" "downloaded"
  write_fake_commands

  git -C "$REPO_PATH" init -q
  git -C "$REPO_PATH" config user.email test@example.com
  git -C "$REPO_PATH" config user.name Test
  git -C "$REPO_PATH" config core.autocrlf false
  printf 'changed\n' > "$REPO_PATH/changed.txt"
  git -C "$REPO_PATH" add changed.txt .qubership/grand-report.json
  git config --file "$GIT_CONFIG_GLOBAL" core.hooksPath "$HOOKS_PATH"
  EXPECTED_REPO_PATH="$(git -C "$REPO_PATH" rev-parse --show-toplevel)"

  TEST_UNAME_S=Linux
  TEST_UNAME_M=x86_64
  TEST_NOW=200000
  TEST_API_RESPONSE='{"tag_name":"v2.0.0"}'
  TEST_API_FAIL=0
  TEST_DOWNLOAD_FAIL=0
  TEST_CFCLI_EXIT=0
  TEST_CFCLI_LEGACY=0
  TEST_DIFF_FAIL=0
  TEST_REAL_GIT="$(command -v git)"

  export GIT_CONFIG_GLOBAL TEST_UNAME_S TEST_UNAME_M TEST_NOW TEST_API_RESPONSE
  export TEST_API_FAIL TEST_DOWNLOAD_FAIL TEST_CFCLI_EXIT TEST_CFCLI_LEGACY
  export TEST_DIFF_FAIL
  export TEST_CURL_LOG TEST_CFCLI_LOG TEST_DOWNLOAD_SOURCE TEST_REAL_GIT
}

run_hook() {
  (
    cd "$REPO_PATH" || exit 99
    PATH="$FAKE_BIN:$PATH" "$HOOKS_PATH/commit-msg-addon" "$MESSAGE_PATH"
  ) >"$HOOK_OUTPUT" 2>&1
  HOOK_EXIT=$?
}

install_existing_executable() {
  ASSET_NAME="$1"
  write_native_executable "$DIST_PATH/$ASSET_NAME" "existing"
  printf '%s.version=v1.0.0\n' "$ASSET_NAME" >> "$DIST_PATH/.cfcli-state"
}

write_update_timestamp() {
  ASSET_NAME="$1"
  TIMESTAMP_VALUE="$2"
  printf '%s.update_check=%s\n' "$ASSET_NAME" "$TIMESTAMP_VALUE" >> "$DIST_PATH/.cfcli-state"
}

test_platform() {
  PLATFORM_OS="$1"
  PLATFORM_ARCH="$2"
  PLATFORM_ASSET="$3"
  setup_scenario
  TEST_UNAME_S="$PLATFORM_OS"
  TEST_UNAME_M="$PLATFORM_ARCH"
  export TEST_UNAME_S TEST_UNAME_M

  run_hook

  assert_equals "$HOOK_EXIT" "0"
  assert_file_exists "$DIST_PATH/$PLATFORM_ASSET"
  assert_file_contains "$TEST_CURL_LOG" "releases/latest/download/$PLATFORM_ASSET"
  assert_file_contains "$DIST_PATH/.cfcli-state" "$PLATFORM_ASSET.version=v2.0.0"
  assert_file_contains "$DIST_PATH/.cfcli-state" "$PLATFORM_ASSET.update_check=$TEST_NOW"
  assert_file_not_exists "$DIST_PATH/.cfcli-version"
  assert_file_not_exists "$DIST_PATH/.update-check.ts"
}

run_platform_tests() {
  test_platform MINGW64_NT-10.0 x86_64 cfcli-windows-amd64.exe
  test_platform MINGW64_NT-10.0 aarch64 cfcli-windows-arm64.exe
  test_platform Linux x86_64 cfcli-linux-amd64
  test_platform Linux aarch64 cfcli-linux-arm64
  test_platform Darwin x86_64 cfcli-darwin-amd64
  test_platform Darwin arm64 cfcli-darwin-arm64
}

run_update_tests() {
  setup_scenario
  rmdir "$DIST_PATH"
  run_hook
  assert_equals "$HOOK_EXIT" "0"
  assert_file_exists "$DIST_PATH/cfcli-linux-amd64"
  assert_file_contains "$DIST_PATH/.cfcli-state" "cfcli-linux-amd64.update_check=$TEST_NOW"

  setup_scenario
  install_existing_executable cfcli-linux-amd64
  write_update_timestamp cfcli-linux-amd64 "$((TEST_NOW - 1))"
  run_hook
  assert_equals "$HOOK_EXIT" "0"
  assert_file_not_exists "$TEST_CURL_LOG"
  assert_file_contains "$TEST_CFCLI_LOG" "existing"

  setup_scenario
  install_existing_executable cfcli-linux-amd64
  write_update_timestamp cfcli-linux-amd64 "$((TEST_NOW - 57600))"
  TEST_API_RESPONSE='{"tag_name":"v1.0.0"}'
  export TEST_API_RESPONSE
  run_hook
  assert_equals "$HOOK_EXIT" "0"
  assert_equals "$(wc -l < "$TEST_CURL_LOG" | tr -d ' ')" "1"
  assert_file_contains "$TEST_CURL_LOG" "--connect-timeout 5 --max-time 5"

  setup_scenario
  write_update_timestamp cfcli-linux-amd64 "$TEST_NOW"
  run_hook
  assert_equals "$HOOK_EXIT" "0"
  assert_equals "$(wc -l < "$TEST_CURL_LOG" | tr -d ' ')" "2"
  assert_file_contains "$TEST_CURL_LOG" "releases/latest/download/cfcli-linux-amd64"

  setup_scenario
  run_hook
  assert_equals "$HOOK_EXIT" "0"
  TEST_UNAME_S=MINGW64_NT-10.0
  export TEST_UNAME_S
  run_hook
  assert_equals "$HOOK_EXIT" "0"
  assert_file_exists "$DIST_PATH/cfcli-linux-amd64"
  assert_file_exists "$DIST_PATH/cfcli-windows-amd64.exe"
  assert_file_contains "$DIST_PATH/.cfcli-state" "cfcli-linux-amd64.version=v2.0.0"
  assert_file_contains "$DIST_PATH/.cfcli-state" "cfcli-linux-amd64.update_check=$TEST_NOW"
  assert_file_contains "$DIST_PATH/.cfcli-state" "cfcli-windows-amd64.exe.version=v2.0.0"
  assert_file_contains "$DIST_PATH/.cfcli-state" "cfcli-windows-amd64.exe.update_check=$TEST_NOW"
}

run_fallback_tests() {
  setup_scenario
  install_existing_executable cfcli-linux-amd64
  TEST_API_FAIL=1
  export TEST_API_FAIL
  run_hook
  assert_equals "$HOOK_EXIT" "0"
  assert_file_contains "$TEST_CFCLI_LOG" "existing"
  assert_file_contains "$DIST_PATH/.cfcli-state" "cfcli-linux-amd64.update_check=$TEST_NOW"

  setup_scenario
  install_existing_executable cfcli-linux-amd64
  TEST_API_RESPONSE='{"name":"missing tag"}'
  export TEST_API_RESPONSE
  run_hook
  assert_equals "$HOOK_EXIT" "0"
  assert_file_contains "$TEST_CFCLI_LOG" "existing"

  setup_scenario
  install_existing_executable cfcli-linux-amd64
  TEST_DOWNLOAD_FAIL=1
  export TEST_DOWNLOAD_FAIL
  run_hook
  assert_equals "$HOOK_EXIT" "0"
  assert_file_contains "$TEST_CFCLI_LOG" "existing"
  assert_file_contains "$DIST_PATH/.cfcli-state" "cfcli-linux-amd64.version=v1.0.0"

  setup_scenario
  TEST_API_FAIL=1
  export TEST_API_FAIL
  run_hook
  assert_equals "$HOOK_EXIT" "1"
  assert_file_contains "$HOOK_OUTPUT" "CyberFerret CLI is unavailable"

  setup_scenario
  install_existing_executable cfcli-linux-amd64
  write_update_timestamp cfcli-linux-amd64 "$TEST_NOW"
  TEST_CFCLI_EXIT=23
  export TEST_CFCLI_EXIT
  run_hook
  assert_equals "$HOOK_EXIT" "23"
  assert_file_contains "$HOOK_OUTPUT" "Commit is not allowed"
  assert_file_contains "$TEST_CFCLI_LOG" "--mode=quick"
  assert_file_contains "$TEST_CFCLI_LOG" "$EXPECTED_REPO_PATH"
  assert_file_contains "$TEST_CFCLI_LOG" "$EXPECTED_REPO_PATH/cf-scan."
  assert_equals "$(sed -n '3p' "$TEST_CFCLI_LOG")" "$EXPECTED_REPO_PATH"
  assert_file_contains "$TEST_CFCLI_LOG" "/diff-no-removed-lines.patch"

  setup_scenario
  TEST_UNAME_M=riscv64
  export TEST_UNAME_M
  run_hook
  assert_equals "$HOOK_EXIT" "1"
  assert_file_not_exists "$TEST_CURL_LOG"
}

write_pin() {
  printf 'version=%s\nversion-sha256=%s\n' "$2" "$3" > "$1"
}

run_pinned_tests() {
  setup_scenario
  EXPECTED_SHA="$(sha256sum "$TEST_DOWNLOAD_SOURCE" | cut -d ' ' -f 1)"
  write_pin "$REPO_PATH/.qubership/cfcli.properties" v1.2.3 "$EXPECTED_SHA"
  write_pin "$HOME/.qubership/cfcli.properties" v9.0.0 "$EXPECTED_SHA"
  run_hook
  assert_equals "$HOOK_EXIT" 0
  PIN_PATH="$HOME/.qubership/cfcli/v1.2.3/cfcli-linux-amd64"
  assert_file_exists "$PIN_PATH"
  assert_file_contains "$TEST_CURL_LOG" 'releases/download/v1.2.3/cfcli-linux-amd64'
  assert_equals "$(wc -l < "$TEST_CURL_LOG" | tr -d ' ')" 1
  assert_file_contains "$HOOK_OUTPUT" "Using CyberFerret CLI v1.2.3: $PIN_PATH"
  assert_file_contains "$HOOK_OUTPUT" "Reason: Version specified in the repository's .qubership/cfcli.properties."
  rm "$TEST_CURL_LOG"
  write_pin "$REPO_PATH/.qubership/cfcli.properties" v1.2.3 "sha256:$EXPECTED_SHA"
  run_hook
  assert_equals "$HOOK_EXIT" 0
  assert_file_not_exists "$TEST_CURL_LOG"
  TEST_CFCLI_EXIT=23
  export TEST_CFCLI_EXIT
  run_hook
  assert_equals "$HOOK_EXIT" 23
  assert_file_not_exists "$TEST_CURL_LOG"
  TEST_CFCLI_EXIT=0
  export TEST_CFCLI_EXIT
  printf 'corrupt\n' > "$PIN_PATH"
  run_hook
  assert_equals "$HOOK_EXIT" 0
  assert_file_contains "$TEST_CURL_LOG" 'releases/download/v1.2.3/'

  for CONFIG_CASE in missing malformed incomplete traversal duplicate invalid-sha invalid-prefixed-sha; do
    setup_scenario
    EXPECTED_SHA="$(sha256sum "$TEST_DOWNLOAD_SOURCE" | cut -d ' ' -f 1)"
    case "$CONFIG_CASE" in
      malformed) printf 'invalid line\n' > "$REPO_PATH/.qubership/cfcli.properties" ;;
      incomplete) printf 'version=v1\n' > "$REPO_PATH/.qubership/cfcli.properties" ;;
      traversal) write_pin "$REPO_PATH/.qubership/cfcli.properties" ../outside "$EXPECTED_SHA" ;;
      duplicate) printf 'version=v1\nversion=v2\n' > "$REPO_PATH/.qubership/cfcli.properties" ;;
      invalid-sha) write_pin "$REPO_PATH/.qubership/cfcli.properties" v1 not-a-hash ;;
      invalid-prefixed-sha) write_pin "$REPO_PATH/.qubership/cfcli.properties" v1 sha256:not-a-hash ;;
    esac
    printf '# Global pin\r\n version = v3.0.0\r\n version-sha256 = sha256:%s\r\n' "$EXPECTED_SHA" > "$HOME/.qubership/cfcli.properties"
    run_hook
    assert_equals "$HOOK_EXIT" 0
    assert_file_exists "$HOME/.qubership/cfcli/v3.0.0/cfcli-linux-amd64"
    assert_file_contains "$HOOK_OUTPUT" 'Reason: Version specified in ~/.qubership/cfcli.properties; no valid repository override found.'
    assert_equals "$(wc -l < "$TEST_CURL_LOG" | tr -d ' ')" 1
  done

  setup_scenario
  printf 'invalid\n' > "$HOME/.qubership/cfcli.properties"
  run_hook
  assert_equals "$HOOK_EXIT" 0
  assert_file_contains "$HOOK_OUTPUT" 'Reason: Using latest-release selection because neither configuration specifies a valid version.'
  assert_file_contains "$TEST_CURL_LOG" 'releases/latest/download/'

  setup_scenario
  write_pin "$REPO_PATH/.qubership/cfcli.properties" v1 "$(printf '%064d' 0)"
  run_hook
  assert_equals "$HOOK_EXIT" 0
  assert_file_not_exists "$HOME/.qubership/cfcli/v1/cfcli-linux-amd64"
  assert_file_contains "$TEST_CURL_LOG" 'releases/latest/download/'
  assert_file_contains "$HOOK_OUTPUT" 'Falling back to latest'
  assert_file_contains "$HOOK_OUTPUT" 'Reason: Using latest-release selection because the specified version could not be downloaded, verified, or installed at the moment.'

  setup_scenario
  EXPECTED_SHA="$(sha256sum "$TEST_DOWNLOAD_SOURCE" | cut -d ' ' -f 1)"
  write_pin "$REPO_PATH/.qubership/cfcli.properties" v1 "$EXPECTED_SHA"
  install_existing_executable cfcli-linux-amd64
  write_update_timestamp cfcli-linux-amd64 "$TEST_NOW"
  TEST_DOWNLOAD_FAIL=1
  export TEST_DOWNLOAD_FAIL
  run_hook
  assert_equals "$HOOK_EXIT" 0
  assert_file_contains "$TEST_CFCLI_LOG" existing
  assert_file_contains "$HOOK_OUTPUT" 'Using CyberFerret CLI v1.0.0:'
  assert_file_contains "$HOOK_OUTPUT" 'Reason: Using latest-release selection because the specified version could not be downloaded, verified, or installed at the moment.'
}

run_repository_tests() {
  assert_file_not_exists "$PROJECT_ROOT/cyberferret-dist/cyberferret-cli.jar"
  git -C "$PROJECT_ROOT" check-ignore -q cyberferret-dist/.cfcli-version ||
    fail "Expected .cfcli-version to be ignored"
  git -C "$PROJECT_ROOT" check-ignore -q cyberferret-dist/.update-check.ts ||
    fail "Expected .update-check.ts to be ignored"
  git -C "$PROJECT_ROOT" check-ignore -q cyberferret-dist/.cfcli-state ||
    fail "Expected .cfcli-state to be ignored"
  git -C "$PROJECT_ROOT" check-ignore -q cyberferret-dist/cfcli-linux-amd64 ||
    fail "Expected Linux executable to be ignored"
  git -C "$PROJECT_ROOT" check-ignore -q cyberferret-dist/cfcli-linux-arm64 ||
    fail "Expected Linux ARM64 executable to be ignored"
  git -C "$PROJECT_ROOT" check-ignore -q cyberferret-dist/cfcli-windows-amd64.exe ||
    fail "Expected Windows executable to be ignored"
  git -C "$PROJECT_ROOT" check-ignore -q cyberferret-dist/cfcli-windows-arm64.exe ||
    fail "Expected Windows ARM64 executable to be ignored"
  git -C "$PROJECT_ROOT" check-ignore -q cyberferret-dist/cfcli-darwin-amd64 ||
    fail "Expected macOS amd64 executable to be ignored"
  git -C "$PROJECT_ROOT" check-ignore -q cyberferret-dist/cfcli-darwin-arm64 ||
    fail "Expected macOS executable to be ignored"
}

run_diff_tests() {
  setup_scenario
  install_existing_executable cfcli-linux-amd64
  write_update_timestamp cfcli-linux-amd64 "$TEST_NOW"
  run_hook
  assert_equals "$HOOK_EXIT" "0"
  assert_file_contains "$TEST_CFCLI_LOG.patch" "changed"
  assert_file_contains "$TEST_CFCLI_LOG.patch" "+++ b/changed.txt"
  assert_file_contains "$TEST_CFCLI_LOG.full.patch" "@@ -0,0 +1 @@"
  STAGED_PATCH="$(tail -n 1 "$TEST_CFCLI_LOG")"
  assert_file_not_exists "$(dirname "$STAGED_PATCH")"

  # The index holds the replacement; the working tree holds an unrelated value.
  git -C "$REPO_PATH" -c core.hooksPath=/dev/null commit -qm initial
  printf 'email@example.com\nunchanged-context\nremoved-value\n' > "$REPO_PATH/changed.txt"
  git -C "$REPO_PATH" add changed.txt
  git -C "$REPO_PATH" -c core.hooksPath=/dev/null commit -qm baseline
  printf 'test@example.org\nunchanged-context\n+++literal\n' > "$REPO_PATH/changed.txt"
  git -C "$REPO_PATH" add changed.txt
  printf 'unstaged-value\n' > "$REPO_PATH/changed.txt"
  GIT_DIFF_OPTS=--unified=1 run_hook
  assert_equals "$HOOK_EXIT" "0"
  assert_file_contains "$TEST_CFCLI_LOG.full.patch" "-email@example.com"
  assert_file_contains "$TEST_CFCLI_LOG.patch" "+++ b/changed.txt"
  assert_file_contains "$TEST_CFCLI_LOG.patch" "@@ -0,0 +1,1 @@"
  assert_file_contains "$TEST_CFCLI_LOG.patch" "@@ -1,0 +3,1 @@"
  assert_file_contains "$TEST_CFCLI_LOG.patch" "+test@example.org"
  assert_file_contains "$TEST_CFCLI_LOG.patch" "++++literal"
  if grep '^-[^-]' "$TEST_CFCLI_LOG.patch"; then
    fail "Expected the filtered patch to omit removed lines"
  fi
  git -C "$REPO_PATH" apply --numstat "$TEST_CFCLI_LOG.patch" > "$TEST_CFCLI_LOG.numstat" ||
    fail "Expected Git to read the additions-only patch"
  assert_equals "$(cat "$TEST_CFCLI_LOG.numstat")" "$(printf '2\t0\tchanged.txt')"

  TEST_CFCLI_LEGACY=1
  run_hook
  assert_equals "$HOOK_EXIT" "0"
  assert_file_contains "$TEST_CFCLI_LOG.eligible" "/staged-lines.patch"
  EXPECTED_ADDITIONS="$(printf 'test@example.org\n+++literal')"
  assert_equals "$(cat "$TEST_CFCLI_LOG.patch")" "$EXPECTED_ADDITIONS"

  git -C "$REPO_PATH" reset -q HEAD -- changed.txt
  run_hook
  assert_equals "$HOOK_EXIT" "0"
  assert_equals "$(cat "$TEST_CFCLI_LOG.patch")" ""

  git -C "$REPO_PATH" rm -q -f changed.txt
  run_hook
  assert_equals "$HOOK_EXIT" "0"
  assert_equals "$(cat "$TEST_CFCLI_LOG.patch")" ""

  printf 'cf-scan.*/\n' > "$REPO_PATH/.gitignore"
  rm -f "$TEST_CFCLI_LOG"
  run_hook
  assert_equals "$HOOK_EXIT" "1"
  assert_file_not_exists "$TEST_CFCLI_LOG"
  assert_file_contains "$HOOK_OUTPUT" "Git ignore rules hide"

  rm -f "$REPO_PATH/.gitignore"
  printf 'cf-scan.*/\n' > "$HOME/.gitignore_global"
  run_hook
  assert_equals "$HOOK_EXIT" "1"
  assert_file_not_exists "$TEST_CFCLI_LOG"
  rm -f "$HOME/.gitignore_global"

  TEST_DIFF_FAIL=1
  export TEST_DIFF_FAIL
  run_hook
  assert_equals "$HOOK_EXIT" "1"
  assert_file_not_exists "$TEST_CFCLI_LOG"
  assert_file_contains "$HOOK_OUTPUT" "Cannot read staged changes"
  for SCAN_DIRECTORY in "$REPO_PATH"/cf-scan.*; do
    assert_file_not_exists "$SCAN_DIRECTORY"
  done
}

GROUP="${1:-all}"
case "$GROUP" in
  platform) run_platform_tests ;;
  update) run_update_tests ;;
  fallback) run_fallback_tests ;;
  repository) run_repository_tests ;;
  pinned) run_pinned_tests ;;
  diff) run_diff_tests ;;
  all)
    run_platform_tests
    run_update_tests
    run_fallback_tests
    run_repository_tests
    run_pinned_tests
    run_diff_tests
    ;;
  *) fail "Unknown test group: $GROUP" ;;
esac

printf 'PASS: %s\n' "$GROUP"
