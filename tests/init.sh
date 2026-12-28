#!/usr/bin/env bash
# First start and start-time behavior of lotuswebagency/mysql-percona, on fresh
# data directories.
#
#   IMAGE=<ref> tests/init.sh
#
# Accounts from the environment, init scripts (success and failure), the
# healthcheck during init, certificates across container replacement and ones
# the image must not use, the start-time bootstrap, generated and one-time
# passwords, a failed-login flood and GTID stability on a read-only restart.
set -uo pipefail

IMAGE="${IMAGE:?set IMAGE to the image under test}"
RUN_ID="init-$$"
NET="${RUN_ID}-net"
# Quotes, backslash, space, $, # and ; all have a meaning in SQL, a shell or an
# option file.
ROOT_PW="r'o\"o\\t \$pw#;1"
APP_PW="a'p\"p\\n \$pw#;2"
BKP_PW="b'k\"p\\ \$pw#;3"

GREEN='\033[0;32m'; RED='\033[0;31m'; BOLD='\033[1m'; NC='\033[0m'
PASS=0; FAIL=0
pass() { PASS=$((PASS + 1)); printf "  ${GREEN}✓${NC} %s\n" "$1"; }
fail() { FAIL=$((FAIL + 1)); printf "  ${RED}✗${NC} %s\n" "$1"; }
check() { local label="$1"; shift; if "$@"; then pass "$label"; else fail "$label"; fi; }
step() { printf "\n${BOLD}%s${NC}\n" "$1"; }

D="$(mktemp -d "${TMPDIR:-/tmp}/init-XXXXXX")"
cleanup() {
    local c v
    for c in $(docker ps -aq --filter "name=^${RUN_ID}-"); do docker rm -f -v "$c" >/dev/null 2>&1; done
    for v in $(docker volume ls -q --filter "name=^${RUN_ID}-"); do docker volume rm -f "$v" >/dev/null 2>&1; done
    docker network rm "$NET" >/dev/null 2>&1
    rm -rf "$D"
}
trap cleanup EXIT

# run NAME [docker run args...] — container NAME on volume NAME-data
run() {
    local name="${RUN_ID}-$1" volume="${RUN_ID}-${VOLUME:-$1}-data"; shift
    docker run -d --name "$name" --network "$NET" --label claude.adhoc=1 \
        -v "$volume:/var/lib/mysql" "$@" "$IMAGE" >/dev/null
}
# -v: every container of the image brings an anonymous volume unless one is named.
remove() { docker rm -f -v "${RUN_ID}-$1" >/dev/null 2>&1; }
logs() { docker logs "${RUN_ID}-$1" 2>&1; }
# logged NAME PATTERN — captured first: under pipefail grep -q's early exit
# would fail the pipe.
logged() { local l; l="$(logs "$1")"; grep -q -- "$2" <<<"$l"; }
health() { docker inspect -f '{{.State.Health.Status}}' "${RUN_ID}-$1" 2>/dev/null; }
# wait_for SECONDS COMMAND...
wait_for() { local i; for ((i = 0; i < $1; i++)); do "${@:2}" && return 0; sleep 1; done; return 1; }
is_healthy() { [ "$(health "$1")" = healthy ]; }
exited() { [ "$(docker inspect -f '{{.State.Running}}' "${RUN_ID}-$1")" = false ]; }
exit_code() { docker inspect -f '{{.State.ExitCode}}' "${RUN_ID}-$1"; }
wait_healthy() { wait_for 180 is_healthy "$1" || { logs "$1" | tail -n 30; return 1; }; }
# Healthy and done with the start-time bootstrap, whatever its result.
bootstrapped() { is_healthy "$1" && logged "$1" "${2:-start-time bootstrap complete}"; }
wait_bootstrap() { wait_for 180 bootstrapped "$@" || { logs "$1" | tail -n 30; return 1; }; }
# The image's own healthcheck command, run now.
healthcheck() {
    docker exec "${RUN_ID}-$1" sh -c "$(docker inspect -f '{{index .Config.Healthcheck.Test 1}}' "${RUN_ID}-$1")"
}
# q NAME SQL [PASSWORD] — as root over the socket
q() { docker exec -e MYSQL_PWD="${3-$ROOT_PW}" "${RUN_ID}-$1" mysql -uroot -N -B -e "$2" 2>/dev/null; }
# login NAME USER PASSWORD — over TCP from the server container
login() { [ "$(docker exec -e MYSQL_PWD="$3" "${RUN_ID}-$1" mysql -h127.0.0.1 -u"$2" -N -B -e 'SELECT 1' 2>/dev/null)" = 1 ]; }
# in_volume NAME SCRIPT — sh in a throwaway container, inside NAME's data directory
in_volume() {
    docker run --rm --network none --label claude.adhoc=1 -v "${RUN_ID}-$1-data:/var/lib/mysql" \
        --entrypoint sh "$IMAGE" -ec "cd /var/lib/mysql; $2"
}
ca_of() { docker exec "${RUN_ID}-$1" cat "$2/ca.pem" 2>/dev/null; }
# A client in its own container, with the image's default client options.
remote() {
    local pw="$1"; shift
    docker run --rm --network "$NET" --label claude.adhoc=1 -e MYSQL_PWD="$pw" --entrypoint mysql "$IMAGE" "$@"
}

docker network create "$NET" >/dev/null
chmod 755 "$D"
mkdir "$D/secrets" "$D/initdb" "$D/badinit" "$D/exitinit" "$D/always"
printf '%s\n' "$APP_PW" > "$D/secrets/app"
printf 'app' > "$D/secrets/user"
# Sourced: the entrypoint's functions, and a client that relies on the default socket.
cat > "$D/initdb/10-sourced.sh" <<'EOF'
docker_process_sql <<<'CREATE TABLE seeded (v VARCHAR(20));'
MYSQL_PWD="$MYSQL_ROOT_PASSWORD" mysql -uroot my_db -e "INSERT INTO seeded VALUES ('sourced')"
"${mysql[@]}" <<<"INSERT INTO seeded VALUES ('array')"
until [ -e /tmp/release ]; do sleep 1; done
EOF
# Executed: its own process, default socket path spelled out.
cat > "$D/initdb/20-exec.sh" <<'EOF'
#!/bin/sh
MYSQL_PWD="$MYSQL_ROOT_PASSWORD" mysql --socket=/var/run/mysqld/mysqld.sock -uroot my_db -e "INSERT INTO seeded VALUES ('executed')"
EOF
printf "INSERT INTO seeded VALUES ('sql');\n" | gzip > "$D/initdb/30-data.sql.gz"
printf 'CREATE DATABASE half; SELECT * FROM no_such.table;\n' > "$D/badinit/10-bad.sql"
printf 'exit 0\n' > "$D/exitinit/10-exit.sh"
# Sourced files share one shell, past a failing file too. 10-bad.sh: a failing
# command followed by a successful one.
printf 'tag=seen\n' > "$D/always/05-vars.sh"
printf 'false\ntrue\n' > "$D/always/10-bad.sh"
# shellcheck disable=SC2016 # expanded when the file is sourced
printf 'docker_process_sql <<<"CREATE DATABASE IF NOT EXISTS after_${tag:-lost}"\n' > "$D/always/20-after.sh"
printf 'SELECT * FROM no_such.table;\n' > "$D/always/30-bad.sql"
printf 'CREATE DATABASE IF NOT EXISTS after_all;\n' > "$D/always/40-last.sql"
chmod -R a+rX "$D"; chmod +x "$D/initdb/20-exec.sh"

step "First start: accounts from the environment and init scripts"
run main -e MYSQL_ROOT_PASSWORD="$ROOT_PW" -e MYSQL_DATABASE=my_db -e MYSQL_USER_FILE=/run/s/user \
    -e MYSQL_PASSWORD_FILE=/run/s/app -e MYSQL_BACKUP_PASSWORD="$BKP_PW" \
    -v "$D/secrets:/run/s:ro" -v "$D/initdb:/docker-entrypoint-initdb.d:ro"
holding() { [ "$(q main 'SELECT COUNT(*) FROM my_db.seeded')" = 2 ]; }
check "sourced init script reaches the server with and without the entrypoint's functions" wait_for 120 holding
if healthcheck main >/dev/null 2>&1; then fail "healthcheck passes while init scripts run"; else pass "healthcheck fails while init scripts run"; fi
sleep 20
check "container is not healthy while init scripts run" test "$(health main)" != healthy
# The temporary server can answer the healthcheck before init has ended.
q main "CREATE USER 'ping'@'localhost' IDENTIFIED WITH auth_socket AS 'mysql';"
if healthcheck main >/dev/null 2>&1; then fail "healthcheck passes once the account exists, during init"; else pass "nor once the healthcheck account exists"; fi
docker exec "${RUN_ID}-main" touch /tmp/release
if ! wait_bootstrap main; then fail "first start did not finish"; fi
check "executed and compressed init files ran" test "$(q main 'SELECT GROUP_CONCAT(v ORDER BY v) FROM my_db.seeded')" = "array,executed,sourced,sql"
check "root logs in with a special-character password" login main root "$ROOT_PW"
check "MYSQL_USER_FILE/PASSWORD_FILE account logs in" login main app "$APP_PW"
check "backup account logs in" login main xtrabackup "$BKP_PW"
check "no in-progress marker left" docker exec "${RUN_ID}-main" test ! -e /var/lib/mysql/.init-incomplete
check "log names the server version" logged main 'Entrypoint script for MySQL Server [0-9]'
check "client in another container connects with default options" \
    test "$(remote "$APP_PW" -h "${RUN_ID}-main" -uapp -N -B -e 'SELECT 1' 2>/dev/null)" = 1

step "Certificates survive container replacement, no GTIDs written on a read-only start"
ca="$(ca_of main /etc/mysql/ssl)"
check "CA kept in the data directory" test -n "$ca" -a "$ca" = "$(ca_of main /var/lib/mysql)"
check "server key in the data directory is private" \
    test "$(docker exec "${RUN_ID}-main" stat -c %a /var/lib/mysql/server-key.pem)" = 600
gtid="$(q main 'SELECT @@GLOBAL.gtid_executed')"
docker stop -t 60 "${RUN_ID}-main" >/dev/null; remove main
again=(-e MYSQL_ROOT_PASSWORD="$ROOT_PW" -e MYSQL_BACKUP_PASSWORD="$BKP_PW")
VOLUME=main run main "${again[@]}" -e MYSQL_READ_ONLY=ON
if wait_bootstrap main; then
    check "new container serves the same CA" test "$(ca_of main /etc/mysql/ssl)" = "$ca"
    check "GTID set unchanged by a read_only start" test "$(q main 'SELECT @@GLOBAL.gtid_executed')" = "$gtid"
    # A datadir from before certificates were kept there.
    docker exec "${RUN_ID}-main" sh -c 'rm /var/lib/mysql/ca.pem /var/lib/mysql/server-cert.pem /var/lib/mysql/server-key.pem'
else
    fail "read_only restart did not finish its bootstrap"
fi
docker stop -t 60 "${RUN_ID}-main" >/dev/null; remove main
VOLUME=main run main "${again[@]}"
if wait_bootstrap main; then
    check "existing data directory without certificates gets them" \
        test -n "$(ca_of main /var/lib/mysql)" -a "$(ca_of main /var/lib/mysql)" = "$(ca_of main /etc/mysql/ssl)"
    check "GTID set unchanged by a writable start" test "$(q main 'SELECT @@GLOBAL.gtid_executed')" = "$gtid"
else
    fail "restart did not finish its bootstrap"
fi

step "TLS files the image did not generate, or only partly"
tls_env=(-e MYSQL_ROOT_PASSWORD="$ROOT_PW" -e MYSQL_DATABASE=app -e MYSQL_USER=app -e MYSQL_PASSWORD="$APP_PW")
# A new container on the same data directory.
new_tls() {
    docker stop -t 60 "${RUN_ID}-tls" >/dev/null 2>&1; remove tls
    VOLUME=tls run tls "${tls_env[@]}"
    wait_bootstrap tls
}
# TCP with the CA the server's own files name.
verified() {
    [ "$(docker exec -e MYSQL_PWD="$APP_PW" "${RUN_ID}-tls" mysql -h127.0.0.1 -uapp --ssl-mode=VERIFY_CA \
        --ssl-ca=/etc/mysql/ssl/ca.pem -N -B -e 'SELECT 1' 2>/dev/null)" = 1 ]
}
sums() { in_volume tls 'sha256sum ca.pem server-cert.pem server-key.pem 2>&1 || :'; }
# usage: user_set NEWKEY VALIDITY THEN — the user's own CA and certificate, then THEN
user_set() {
    in_volume tls "rm -f ca.pem server-cert.pem server-key.pem
        openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -noenc -days 30 \
            -keyout /tmp/ca.key -out ca.pem -subj /CN=user-ca 2>/dev/null
        openssl req -x509 -newkey $1 -noenc $2 -CA ca.pem -CAkey /tmp/ca.key -keyout server-key.pem \
            -out server-cert.pem -subj /CN=user -addext basicConstraints=critical,CA:FALSE 2>/dev/null
        $3"
}
# usage: left_alone LABEL — a new container works and touches none of the files
left_alone() {
    local before
    before="$(sums)"
    if ! new_tls; then fail "$1: did not start"; return; fi
    check "$1: verified TLS login works" verified
    check "$1: files untouched" test "$(sums)" = "$before"
    check "$1: warned" logged tls 'TLS files in .* cannot be used'
}
# usage: replaced LABEL — the image's own partial set is completed and kept
replaced() {
    local ca
    if ! new_tls; then fail "$1: did not start"; return; fi
    check "$1: warned" logged tls 'TLS files kept in .* are incomplete'
    ca="$(ca_of tls /etc/mysql/ssl)"
    check "$1: a complete set is kept" test -n "$ca" -a "$ca" = "$(ca_of tls /var/lib/mysql)"
    new_tls
    check "$1: the next container has the same CA" test "$(ca_of tls /etc/mysql/ssl)" = "$ca"
    check "$1: and verifies" verified
}

run tls "${tls_env[@]}"
if wait_bootstrap tls; then
    in_volume tls 'rm ca.pem'
    replaced "CA missing"
    in_volume tls 'rm ca.pem server-key.pem; echo partial > server-key.pem.tmp'
    replaced "interrupted copy"

    user_set rsa:2048 '-days 30' 'rm ca.pem'
    left_alone "the user's set without a CA"
    user_set rsa:2048 '-days 30' 'openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256 -out server-key.pem'
    left_alone "mismatched key"
    user_set rsa:2048 '-days 30' 'openssl pkey -in server-key.pem -aes256 -passout pass:x -out /tmp/k; cat /tmp/k > server-key.pem'
    left_alone "encrypted key"
    user_set rsa:1024 '-days 30' :
    left_alone "RSA-1024"
    user_set rsa:2048 '-days 30' 'echo junk > ca.pem'
    left_alone "corrupt CA"
    user_set rsa:2048 '-not_before 20200101000000Z -not_after 20200102000000Z' :
    left_alone "expired certificate"

    user_set rsa:2048 '-days 30' :
    if new_tls; then
        check "the user's working set is served" test "$(ca_of tls /etc/mysql/ssl)" = "$(ca_of tls /var/lib/mysql)"
        check "and verifies" verified
    else
        fail "did not start with the user's own certificates"
    fi
    # The kind percona/percona-server and MySQL leave in a data directory.
    in_volume tls 'rm ca.pem server-cert.pem server-key.pem
        mysqld --no-defaults --initialize-insecure --datadir=/tmp/d >/dev/null 2>&1
        mysqld --no-defaults --datadir=/tmp/d --socket=/tmp/s --pid-file=/tmp/p --mysqlx=OFF --skip-networking \
            --daemonize >/dev/null 2>&1
        cp /tmp/d/ca.pem /tmp/d/server-cert.pem /tmp/d/server-key.pem .'
    if new_tls; then
        check "a set MySQL generated itself is served" test "$(ca_of tls /etc/mysql/ssl)" = "$(ca_of tls /var/lib/mysql)"
        check "and verifies" verified
    else
        fail "did not start with MySQL's own certificates"
    fi
else
    fail "server did not start"
fi
remove tls

step "A failure on one backup account host is reported"
q main "GRANT SYSTEM_USER ON *.* TO 'xtrabackup'@'localhost'; REVOKE SYSTEM_USER ON *.* FROM 'root'@'localhost';"
docker restart -t 60 "${RUN_ID}-main" >/dev/null
check "bootstrap reports the failed account" wait_for 90 logged main 'could not set up backup support'

step "Changed root password: the bootstrap stops instead of retrying"
q main "ALTER USER 'root'@'localhost' IDENTIFIED BY 'changed';"
docker restart -t 60 "${RUN_ID}-main" >/dev/null
check "clear message about the password" wait_for 90 logged main 'does not accept MYSQL_ROOT_PASSWORD'
sleep 20
started=${EPOCHREALTIME/./}
got="$(q main 'SELECT 1' changed)"
ms=$(( (${EPOCHREALTIME/./} - started) / 1000 ))
check "root login is not throttled afterwards (${ms} ms)" test "$got" = 1 -a "$ms" -lt 3000
remove main

step "Failed init script, then restart"
run bad -e MYSQL_ROOT_PASSWORD="$ROOT_PW" -v "$D/badinit:/docker-entrypoint-initdb.d:ro"
check "first start fails" wait_for 120 exited bad
docker start "${RUN_ID}-bad" >/dev/null
check "restart exits too" wait_for 60 exited bad
check "with a non-zero status" test "$(exit_code bad)" != 0
check "with the reason" logged bad 'did not finish'
check "volume name in the message" logged bad "Docker volume '${RUN_ID}-bad-data'"
remove bad
docker run --rm --network none --label claude.adhoc=1 -v "${RUN_ID}-marker-data:/var/lib/mysql" \
    --entrypoint sh "$IMAGE" -c ': > /var/lib/mysql/.init-incomplete'
run marker -e MYSQL_ROOT_PASSWORD="$ROOT_PW"
check "a directory holding only the marker initializes" wait_healthy marker
remove marker
docker run --rm --network none --label claude.adhoc=1 -v "${RUN_ID}-foreign-data:/var/lib/mysql" \
    --entrypoint sh "$IMAGE" -c ': > /var/lib/mysql/somebody.txt'
run foreign -e MYSQL_ROOT_PASSWORD="$ROOT_PW"
check "a directory with other files is refused by --initialize" wait_for 60 exited foreign
check "and is not marked" docker run --rm --network none --label claude.adhoc=1 \
    -v "${RUN_ID}-foreign-data:/var/lib/mysql" --entrypoint sh "$IMAGE" -c 'test ! -e /var/lib/mysql/.init-incomplete'
remove foreign

run exit0 -e MYSQL_ROOT_PASSWORD="$ROOT_PW" -v "$D/exitinit:/docker-entrypoint-initdb.d:ro"
check "a sourced 'exit 0' ends the first start" wait_for 120 exited exit0
check "with a non-zero status" test "$(exit_code exit0)" != 0
check "naming the script" logged exit0 'did not finish: it stopped at /docker-entrypoint-initdb.d/10-exit.sh'
remove exit0

step "Standby initialized super_read_only"
run standby -e MYSQL_ROOT_PASSWORD="$ROOT_PW" -e MYSQL_BACKUP_PASSWORD="$BKP_PW" -e MYSQL_SUPER_READ_ONLY=ON
if wait_healthy standby; then
    check "has the backup account" test "$(q standby "SELECT COUNT(*) FROM mysql.user WHERE user='xtrabackup'")" = 2
    check "has component_mysqlbackup" \
        test "$(q standby "SELECT COUNT(*) FROM mysql.component WHERE component_urn='file://component_mysqlbackup'")" = 1
    throttle="$(q standby "SELECT COUNT(*) FROM information_schema.plugins WHERE plugin_name='CONNECTION_CONTROL' AND plugin_status='ACTIVE'")"
    component="$(q standby "SELECT COUNT(*) FROM mysql.component WHERE component_urn='file://component_connection_control'")"
    check "has connection_control" test "$((throttle + component))" -ge 1
else
    fail "super_read_only first start did not become healthy"
fi
remove standby

step "Failing always.d file"
run always -e MYSQL_ROOT_PASSWORD="$ROOT_PW" -v "$D/always:/docker-entrypoint-always.d:ro"
check "reported as a failed bootstrap" wait_for 120 logged always 'start-time bootstrap FAILED'
if logged always 'start-time bootstrap complete'; then fail "also reported as complete"; else pass "not reported as complete"; fi
check "server stays up and healthy" wait_healthy always
for f in 10-bad.sh 30-bad.sql; do
    check "$f is named" logged always "/docker-entrypoint-always.d/$f failed"
done
check "later files still run, with the variables of earlier ones" \
    test "$(q always "SELECT GROUP_CONCAT(schema_name ORDER BY schema_name) FROM information_schema.schemata WHERE schema_name LIKE 'after%'")" = "after_all,after_seen"
remove always

step "Generated, one-time root password"
run random -e MYSQL_RANDOM_ROOT_PASSWORD=1 -e MYSQL_ONETIME_PASSWORD=1 -e MYSQL_BACKUP_PASSWORD="$BKP_PW"
if wait_healthy random; then
    pass "first start finishes"
    pw="$(logs random | sed -n 's/.*GENERATED ROOT PASSWORD: //p')"
    out="$(docker exec -e MYSQL_PWD="$pw" "${RUN_ID}-random" mysql -uroot -e 'SELECT 1' 2>&1)"
    check "root must change the generated password" grep -q -- '--connect-expired-password' <<<"$out"
    check "backup account was created before the expiry" login random xtrabackup "$BKP_PW"
    docker restart -t 60 "${RUN_ID}-random" >/dev/null
    check "restart: the bootstrap stops with a message" wait_for 90 logged random 'does not accept MYSQL_ROOT_PASSWORD'
else
    fail "first start with MYSQL_ONETIME_PASSWORD failed"
fi
remove random
run onetime -e MYSQL_ROOT_PASSWORD="$ROOT_PW" -e MYSQL_ONETIME_PASSWORD=1
if wait_healthy onetime; then
    docker restart -t 60 "${RUN_ID}-onetime" >/dev/null
    check "expired MYSQL_ROOT_PASSWORD: the bootstrap stops instead of retrying" \
        wait_for 90 logged onetime 'does not accept MYSQL_ROOT_PASSWORD'
else
    fail "first start with MYSQL_ROOT_PASSWORD and MYSQL_ONETIME_PASSWORD failed"
fi
remove onetime

step "Reserved backup account names"
run nobackup -e MYSQL_ROOT_PASSWORD="$ROOT_PW" -e MYSQL_BACKUP_USER=root
check "MYSQL_BACKUP_USER=root without a backup password starts" wait_bootstrap nobackup
check "and root keeps its password" login nobackup root "$ROOT_PW"
remove nobackup
for name in root ping; do
    run "reserved-$name" -e MYSQL_ROOT_PASSWORD="$ROOT_PW" -e MYSQL_BACKUP_USER="$name" -e MYSQL_BACKUP_PASSWORD="$BKP_PW"
    wait_for 60 exited "reserved-$name"
    check "MYSQL_BACKUP_USER=$name is refused" logged "reserved-$name" "MYSQL_BACKUP_USER may not be '$name'"
    remove "reserved-$name"
done

step "Failed-login flood on 2 CPUs"
run flood --cpus=2 --memory=2g -e MYSQL_ROOT_PASSWORD="$ROOT_PW" -e MYSQL_DATABASE=app \
    -e MYSQL_USER=app -e MYSQL_PASSWORD="$APP_PW"
if wait_bootstrap flood; then
    # 40 clients that give up after 2 s and retry: each attempt the server still
    # delays keeps its connection, so a long delay uses up max_connections.
    # shellcheck disable=SC2016 # expanded in the flood container
    docker run -d --name "${RUN_ID}-attacker" --network "$NET" --label claude.adhoc=1 --cpus=2 --entrypoint bash "$IMAGE" -c '
        for i in $(seq 40); do
            while :; do MYSQL_PWD=wrong timeout 2 mysql --no-defaults -h "$0" -uroot -e "SELECT 1"; sleep 0.1; done >/dev/null 2>&1 &
        done; wait' "${RUN_ID}-flood" >/dev/null
    sleep 45
    worst=0; bad=0
    for _ in $(seq 5); do
        for who in root app; do
            if [ "$who" = root ]; then pw="$ROOT_PW"; host=localhost; else pw="$APP_PW"; host=127.0.0.1; fi
            # Timed inside the container, without docker exec's own start-up.
            read -r got ms <<<"$(docker exec -e MYSQL_PWD="$pw" "${RUN_ID}-flood" bash -c '
                s=${EPOCHREALTIME/./}
                got=$(timeout 30 mysql -h "$1" -u "$0" -N -B -e "SELECT 1" 2>/dev/null)
                echo "${got:-0} $(( (${EPOCHREALTIME/./} - s) / 1000 ))"' "$who" "$host")"
            [ "${got:-0}" = 1 ] || bad=$((bad + 1))
            [ "${ms:-30000}" -le "$worst" ] || worst="${ms:-30000}"
        done
        sleep 3
    done
    check "root (socket) and app (TCP) logins succeed during the flood" test "$bad" -eq 0
    check "and stay under 1 s (worst ${worst} ms)" test "$worst" -lt 1000
    check "healthcheck stays green" test "$(docker inspect -f '{{.State.Health.Status}} {{.State.Health.FailingStreak}}' "${RUN_ID}-flood")" = "healthy 0"
    check "the flood clients were running" test "$(docker inspect -f '{{.State.Running}}' "${RUN_ID}-attacker")" = true
    check "the server saw the failed logins" \
        test "$(q flood "SELECT variable_value > 40 FROM performance_schema.global_status WHERE variable_name='Aborted_connects'")" = 1
else
    fail "server did not start"
fi
remove attacker; remove flood

printf "\n${BOLD}%d passed, %d failed${NC}\n" "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
