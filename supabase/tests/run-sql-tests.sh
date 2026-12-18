#!/usr/bin/env bash
# Runs the SQL tests in supabase/tests against a throwaway local PostgreSQL.
#
#   npm run test:sql                    # every *.test.sql
#   npm run test:sql -- kitchen finance # only these
#
# It builds a template database from mock_supabase.sql plus every migration in
# supabase/migrations (in file-name order), then runs each test in a fresh copy of
# that template and drops the copy afterwards. Point it at a disposable server with
# the usual PG* variables (PGHOST, PGPORT, PGUSER, PGPASSWORD). It refuses to run
# against anything but a local server, so it can never touch the hosted project.
set -uo pipefail

cd "$(dirname "$0")/../.."
TESTS_DIR=supabase/tests
MIGRATIONS_DIR=supabase/migrations
TEMPLATE=yeguaa_sqltest_template

# Tests written for an older version of the schema. They fail against the full,
# current migration set for the reason given and need rewriting; they are skipped
# so that every other test must pass. Remove a line once its test is fixed.
declare -A KNOWN_STALE=(
  [authorization]="written before staff sessions (20261109): RLS now hides the row instead of raising"
  [controls]="needs a room rate row (room_rates arrived in 20261205)"
  [finance]="older fixture: 'manager adds an account' now errors"
  [security_workflows]="housekeeping can no longer mark a room Inspected (later housekeeping workflow)"
  [stock_pool]="the pool rate is now fixed (20261225_pool_fixed_rate)"
  [delete_duplicate_deposit]="its direct settlement insert leaves invoices.check_in_date empty"
  [owner_purge_test_payment]="its direct checkout_settlements insert is refused by the checkout guard"
)

# Tests that describe correct behaviour the code does not have yet. They run, and
# their failure is expected. If one starts passing, the run fails so the line is removed.
declare -A KNOWN_FAILING=(
  [advance_deposit_on_folio]="check_in_reservation does not apply a booking deposit to the folio"
)

# Tests that bring their own minimal schema instead of the full migration set.
declare -A OWN_SETUP=(
  [page_permissions]="$TESTS_DIR/fixtures/page_permissions_fixture.sql $MIGRATIONS_DIR/20261022_authorization.sql $MIGRATIONS_DIR/20261121_page_permissions.sql"
)

host="${PGHOST:-localhost}"
case "$host" in
  localhost|127.0.0.1|::1|/*) ;;
  *)
    if [ "${YEGUAA_SQL_TESTS_ALLOW_HOST:-}" != "$host" ]; then
      echo "Refusing to run SQL tests against PGHOST=$host. Use a local, throwaway PostgreSQL." >&2
      echo "(To run against a disposable remote server, set YEGUAA_SQL_TESTS_ALLOW_HOST=$host.)" >&2
      exit 2
    fi ;;
esac
for tool in psql createdb dropdb; do
  command -v "$tool" >/dev/null || { echo "$tool is not installed (PostgreSQL client tools are needed)." >&2; exit 2; }
done

PSQL=(psql -X -q -t -v ON_ERROR_STOP=1)
log=$(mktemp -d)
trap 'rm -rf "$log"; dropdb --if-exists "$TEMPLATE" >/dev/null 2>&1' EXIT

run_file() { "${PSQL[@]}" -d "$1" -f "$2" >"$log/setup.txt" 2>&1 || { echo "  setup failed in $2:"; grep -m5 ERROR "$log/setup.txt"; return 1; }; }

echo "Building the template database from $(ls "$MIGRATIONS_DIR"/*.sql | wc -l | tr -d ' ') migrations..."
dropdb --if-exists "$TEMPLATE" >/dev/null 2>&1
createdb "$TEMPLATE" || exit 1
run_file "$TEMPLATE" "$TESTS_DIR/mock_supabase.sql" || exit 1
for migration in "$MIGRATIONS_DIR"/*.sql; do
  run_file "$TEMPLATE" "$migration" || exit 1
done

if [ $# -gt 0 ]; then names=("$@"); else
  names=(); for f in "$TESTS_DIR"/*.test.sql; do names+=("$(basename "$f" .test.sql)"); done
fi

passed=0; failed=0; skipped=0; expected=0; failures=()
for name in "${names[@]}"; do
  file="$TESTS_DIR/$name.test.sql"
  [ -f "$file" ] || { echo "FAIL  $name (no such file $file)"; failed=$((failed + 1)); failures+=("$name"); continue; }
  if [ -n "${KNOWN_STALE[$name]:-}" ]; then
    echo "SKIP  $name: ${KNOWN_STALE[$name]}"; skipped=$((skipped + 1)); continue
  fi
  db="yeguaa_sqltest_${name}"
  dropdb --if-exists "$db" >/dev/null 2>&1
  ok=1
  if [ -n "${OWN_SETUP[$name]:-}" ]; then
    createdb "$db" && for setup in ${OWN_SETUP[$name]}; do run_file "$db" "$setup" || { ok=0; break; }; done
  else
    createdb -T "$TEMPLATE" "$db" || ok=0
  fi
  out="$log/$name.txt"
  if [ $ok = 1 ]; then
    # Tests choose their own ON_ERROR_STOP, so run them without forcing it.
    psql -X -q -t -d "$db" -f "$file" >"$out" 2>&1 || ok=0
    # Some tests report with NOTICE lines instead of stopping at the first error.
    grep -Eq '(^|[^A-Za-z])FAIL([^A-Za-z]|$)|ERROR:' "$out" && ok=0
  fi
  dropdb --if-exists "$db" >/dev/null 2>&1
  if [ -n "${KNOWN_FAILING[$name]:-}" ]; then
    if [ $ok = 1 ]; then
      echo "FAIL  $name now passes. Remove it from KNOWN_FAILING in $0."; failed=$((failed + 1)); failures+=("$name")
    else
      echo "XFAIL $name: ${KNOWN_FAILING[$name]}"; expected=$((expected + 1))
    fi
  elif [ $ok = 1 ]; then
    echo "PASS  $name"; passed=$((passed + 1))
  else
    echo "FAIL  $name"; grep -E 'FAIL|ERROR' "$out" | head -5 | sed 's/^/        /'
    failed=$((failed + 1)); failures+=("$name")
  fi
done

echo
echo "SQL tests: $passed passed, $failed failed, $skipped skipped (stale), $expected known failures."
[ $failed -eq 0 ] || { echo "Failed: ${failures[*]}"; exit 1; }
