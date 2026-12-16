# Test the hyperve admin sql command.
test_sql() {
    # Invalid arguments
    ! hyperve admin sql foo "SELECT * FROM CONFIG" || false
    ! hyperve admin sql global "" || false

    # Local database query
    hyperve admin sql local "SELECT * FROM config" | grep -qF "core.https_address"

    # Global database query
    hyperve config set user.foo=bar
    hyperve admin sql global "SELECT * FROM config" | grep -qF "user.foo"

    # Global database insert
    hyperve admin sql global "INSERT INTO config(key,value) VALUES('core.https_allowed_credentials','true')" | grep -qxF "Rows affected: 1"
    hyperve admin sql global "DELETE FROM config WHERE key='core.https_allowed_credentials'" | grep -qxF "Rows affected: 1"

    # Standard input
    echo "SELECT * FROM config" | hyperve admin sql global - | grep -qF "user.foo"

    # Multiple queries
    hyperve admin sql global "SELECT * FROM config; SELECT * FROM instances" | grep -qxF "=> Query 0:"

    # Local database dump
    SQLITE_DUMP="${TEST_DIR}/dump.db"
    hyperve admin sql local .dump | sqlite3 "${SQLITE_DUMP}"
    sqlite3 "${SQLITE_DUMP}" "SELECT * FROM patches" | grep -qF "|dnsmasq_entries_include_device_name|"
    rm -f "${SQLITE_DUMP}"

    # Local database schema dump
    SQLITE_DUMP="${TEST_DIR}/dump.db"
    hyperve admin sql local .schema | sqlite3 "${SQLITE_DUMP}"
    [ "$(sqlite3 "${SQLITE_DUMP}" 'SELECT * FROM schema' | wc -l)" = "0" ]
    [ "$(sqlite3 "${SQLITE_DUMP}" 'SELECT * FROM patches' | wc -l)" = "0" ]
    rm -f "${SQLITE_DUMP}"

    # Global database dump
    SQLITE_DUMP="${TEST_DIR}/dump.db"
    GLOBAL_DUMP="$(hyperve admin sql global .dump)"
    echo "$GLOBAL_DUMP" | grep -F "CREATE TRIGGER" # ensure triggers are captured.
    echo "$GLOBAL_DUMP" | grep -F "CREATE INDEX"   # ensure indices are captured.
    echo "$GLOBAL_DUMP" | sqlite3 "${SQLITE_DUMP}"
    sqlite3 "${SQLITE_DUMP}" "SELECT * FROM profiles" | grep -qF "|Default HyperVE profile|"
    rm -f "${SQLITE_DUMP}"

    # Global database schema dump
    SQLITE_DUMP="${TEST_DIR}/dump.db"
    hyperve admin sql global .schema | sqlite3 "${SQLITE_DUMP}"
    [ "$(sqlite3 "${SQLITE_DUMP}" 'SELECT * FROM schema' | wc -l)" = "0" ]
    [ "$(sqlite3 "${SQLITE_DUMP}" 'SELECT * FROM profiles' | wc -l)" = "0" ]
    rm -f "${SQLITE_DUMP}"

    # Sync the global database to disk
    SQLITE_SYNC="${HYPERVE_DIR}/database/global/db.bin"
    echo "SYNC ${SQLITE_SYNC}"
    hyperve admin sql global .sync
    sqlite3 "${SQLITE_SYNC}" "SELECT * FROM schema" | grep -q "^1|"
    sqlite3 "${SQLITE_SYNC}" "SELECT * FROM profiles" | grep -qF "|Default HyperVE profile|"
}
