#!/usr/bin/env bash
#
# mayhem/test.sh — RUN ansible-core's whole unit-test suite (test/units, pytest) the way upstream's
# `ansible-test units` does. Emits CTRF; exit 0 iff failed==0. The suite asserts behavior (known inputs ->
# expected values), so a no-op patch fails it. Nothing is built here: build.sh installed pytest
# and compiled the ansible_run_tests ELF wrapper (non-system, so the sabotage check bites).
set -uo pipefail
[ -n "${SOURCE_DATE_EPOCH:-}" ] || unset SOURCE_DATE_EPOCH
: "${MAYHEM_JOBS:=$(nproc)}"
SRC="${SRC:-/mayhem}"
cd "$SRC"
export PYTHONPATH="/opt/toolchains/python/site:$SRC/lib:$SRC/test/lib"
export ANSIBLE_LOCAL_TEMP="${TMPDIR:-/tmp}/ansible-test-local"

# emit_ctrf <tool> <passed> <failed> [skipped] [pending] [other]
emit_ctrf() {
  local tool="$1" passed="$2" failed="$3" skipped="${4:-0}" pending="${5:-0}" other="${6:-0}"
  local tests=$(( passed + failed + skipped + pending + other ))
  cat > "${CTRF_REPORT:-$SRC/ctrf-report.json}" <<JSON
{
  "results": {
    "tool": { "name": "$tool" },
    "summary": {
      "tests": $tests,
      "passed": $passed,
      "failed": $failed,
      "pending": $pending,
      "skipped": $skipped,
      "other": $other
    }
  }
}
JSON
  printf 'CTRF {"results":{"tool":{"name":"%s"},"summary":{"tests":%d,"passed":%d,"failed":%d,"pending":%d,"skipped":%d,"other":%d}}}\n' \
    "$tool" "$tests" "$passed" "$failed" "$pending" "$skipped" "$other"
  [ "$failed" -eq 0 ]
}

RUNNER="$SRC/ansible_run_tests"
if [ ! -x "$RUNNER" ]; then
  echo "test.sh: $RUNNER missing — mayhem/build.sh must build it first" >&2
  emit_ctrf pytest 0 1
  exit 1
fi

# Upstream's Units stage (.azure-pipelines: `ansible-test units`) runs ALL of test/units, in the
# three contexts ansible-test uses (test/lib/ansible_test/_internal/commands/units/__init__.py):
#   controller  — everything except modules/ and module_utils/, with lib/ on PYTHONPATH;
#   modules     — test/units/modules, against a PYTHONPATH holding only ansible/{module_utils,modules};
#   module_utils— test/units/module_utils, against only ansible/module_utils.
# Same pytest options, config (default.ini), per-test fork plugin (ansible_forked) and the ansible
# environment ansible-test sets (ansible_util.ansible_environment).
export ANSIBLE_FORCE_COLOR=false ANSIBLE_FORCE_HANDLERS=true ANSIBLE_HOST_PATTERN_MISMATCH=error \
  ANSIBLE_INVENTORY=/dev/null ANSIBLE_DEPRECATION_WARNINGS=false ANSIBLE_HOST_KEY_CHECKING=false \
  ANSIBLE_RETRY_FILES_ENABLED=false ANSIBLE_CONFIG="$SRC/test/lib/ansible_test/_data/ansible.cfg" \
  ANSIBLE_LIBRARY=/dev/null ANSIBLE_DEVEL_WARNING=false PAGER=/bin/cat \
  ANSIBLE_INVENTORY_PLUGIN_EXTS='.yaml, .yml, .json, .winrm, .networking' \
  ANSIBLE_WORKER_SHUTDOWN_POLL_COUNT=100 ANSIBLE_WORKER_SHUTDOWN_POLL_DELAY=0.1 \
  ANSIBLE_TEST_ANSIBLE_LIB_ROOT="$SRC/lib/ansible" ANSIBLE_CONTROLLER_MIN_PYTHON_VERSION=3.13 \
  PYTEST_PLUGINS=ansible_test._util.target.pytest.plugins.ansible_forked

# Deselected (each fails on a pristine tree outside ansible-test's CI image, not part of the oracle):
DESELECT=(
  # mock os.stat with a stub lacking follow_symlinks=; pytest 9's tmp_path teardown calls
  # Path.stat(follow_symlinks=...) under the mock, so the forked test child crashes.
  --deselect test/units/config/manager/test_find_ini_config_file.py::TestFindIniFile::test_no_cwd_cfg_no_warning_on_writable
  --deselect test/units/config/manager/test_find_ini_config_file.py::TestFindIniFile::test_cwd_warning_on_writable
  --deselect test/units/config/manager/test_find_ini_config_file.py::TestFindIniFile::test_cwd_warning_on_writable_no_warning_set
  # runs the ssh-keygen binary (openssh-client), which the image does not ship.
  --deselect test/units/modules/test_known_hosts.py::KnownHostsDiffTestCase::test_sanity_check
)

MMU="$(mktemp -d)"
mkdir -p "$MMU/modules/ansible" "$MMU/module_utils/ansible"
: > "$MMU/modules/ansible/__init__.py"; : > "$MMU/module_utils/ansible/__init__.py"
ln -s "$SRC/lib/ansible/module_utils" "$MMU/modules/ansible/module_utils"
ln -s "$SRC/lib/ansible/modules" "$MMU/modules/ansible/modules"
ln -s "$SRC/lib/ansible/module_utils" "$MMU/module_utils/ansible/module_utils"
SITE=/opt/toolchains/python/site
CONTROLLER_PATHS=()
for d in test/units/*; do
  case "$d" in test/units/modules|test/units/module_utils) ;; *) CONTROLLER_PATHS+=("$d") ;; esac
done

passed=0 failed=0 skipped=0
run_ctx() {  # run_ctx <PYTHONPATH> <paths...>
  local pp="$1"; shift
  local log; log="$(mktemp)"
  PYTHONPATH="$pp" "$RUNNER" -r a -n "$MAYHEM_JOBS" -p no:cacheprovider \
    -c test/lib/ansible_test/_data/pytest/config/default.ini --strict-markers \
    --rootdir "$SRC" --confcutdir "$SRC" \
    --pythonwarnings='error:Passing a non-Collection iterable to parametrize is deprecated' \
    -q "${DESELECT[@]}" "$@" 2>&1 | tee "$log"
  local rc=${PIPESTATUS[0]}
  local line; line="$(grep -E '^(=+ )?[0-9]+ (passed|failed|error|skipped)' "$log" | tail -1)"
  rm -f "$log"
  get() { echo "$line" | grep -oE "[0-9]+ $1" | grep -oE '^[0-9]+' | head -1; }
  local p f e s x xp
  p="$(get passed)"; f="$(get failed)"; e="$(get error)"; s="$(get skipped)"; x="$(get xfailed)"; xp="$(get xpassed)"
  p=$(( ${p:-0} + ${xp:-0} )); f=$(( ${f:-0} + ${e:-0} )); s=$(( ${s:-0} + ${x:-0} ))
  if [ $(( p + f + s )) -eq 0 ] || { [ "$rc" -ne 0 ] && [ "$f" -eq 0 ]; }; then f=$(( f + 1 )); fi
  passed=$(( passed + p )); failed=$(( failed + f )); skipped=$(( skipped + s ))
}

run_ctx "$SITE:$SRC/lib:$SRC/test/lib" "${CONTROLLER_PATHS[@]}"
run_ctx "$SITE:$MMU/modules:$SRC/test/lib" test/units/modules
run_ctx "$SITE:$MMU/module_utils:$SRC/test/lib" test/units/module_utils
rm -rf "$MMU"

emit_ctrf pytest "$passed" "$failed" "$skipped"
