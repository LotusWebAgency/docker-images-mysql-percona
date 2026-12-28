# mysql-percona

Percona Server for MySQL 8.4 LTS and 9.7 LTS, compiled from sha256-pinned source on Wolfi
(`cgr.dev/chainguard/wolfi-base`, pinned by digest), with Percona XtraBackup included. The server is
built with profile-guided optimization (PGO) and link-time optimization (LTO), hardened at the ELF
level, and runs as UID 1001. The entrypoint sizes InnoDB and the thread pool from the container's
memory and CPU limits.

Docker Hub: [`lotuswebagency/mysql-percona`](https://hub.docker.com/r/lotuswebagency/mysql-percona).
Source: [github.com/LotusWebAgency/docker-images-mysql-percona](https://github.com/LotusWebAgency/docker-images-mysql-percona).
Coming from `dementev/mysql-percona`? See [Migrating](#migrating). Coming from
`percona/percona-server`? See [Coming from percona/percona-server](#coming-from-perconapercona-server).

```yaml
services:
  db:
    image: lotuswebagency/mysql-percona:8.4
    environment:
      MYSQL_ROOT_PASSWORD: change-me
    volumes:
      - mysql-data:/var/lib/mysql
volumes:
  mysql-data:
```

## Tags

| Tag | Meaning |
|---|---|
| `8.4.13-13`, `9.7.4-4` | Exact Percona Server version. Rebuilt weekly, so the same tag can carry newer Wolfi packages. |
| `8.4`, `9.7` | Series. Follows the newest release of that series. |
| `latest` | The newest series, currently `9.7`. |
| `<tag>-v3` | The same tags built for a newer CPU baseline, for example `8.4-v3`. See [CPU baseline](#cpu-baseline). |

Every tag is a multi-platform image for `linux/amd64` and `linux/arm64`. Tags come from the
`mysqld --version` of the built image, so a tag cannot name a version the image does not contain.

| Series | Percona Server | XtraBackup | Size (uncompressed) |
|---|---|---|---|
| `8.4` | 8.4.13-13 | 8.4.0-8 | about 309 MB |
| `9.7` | 9.7.4-4 | 9.7.2-3 | about 325 MB |

**Pin a series tag (`8.4` or `9.7`) for a database, never `latest`.** A newer server upgrades the data
directory on first start, and that upgrade is one-way: you cannot start the old series on the
upgraded files. Moving from 8.4 to 9.7 is a planned migration, not a tag bump. Take a backup first.

### CPU baseline

The default tags target `x86-64-v2` on amd64 and `armv8-a` on arm64, tuned for a generic CPU. They run on
every supported host.

The `-v3` tags target newer cores:

- **amd64:** `x86-64-v3` (AVX2, BMI2, FMA; Haswell and Zen 1 or newer). On an older CPU the server
  refuses to start with `this build requires an x86-64-v3 CPU` and exits with code 127.
- **arm64:** `armv9-a`, tuned for Neoverse V2. It needs Neoverse N2 or V2 class cores: AWS Graviton4, Google
  Axion, Azure Cobalt 100, NVIDIA Grace. There is no startup check on arm64, so an older core dies with
  `SIGILL`. Graviton2 and Graviton3, Ampere Altra and Apple silicon must use the default tag.

XtraBackup and the client tools are always built for the baseline. In our sysbench runs the `-v3` build
showed no gain over the baseline build. Use it only after you measure a gain on your own workload.

## What is inside

- **Server:** Percona Server for MySQL, built from the upstream tarball pinned by version and SHA-256
  (see [`patches/series.json`](patches/series.json)). Five small patches on 8.4 and three on 9.7 make it
  build and run on OpenSSL 4 and with the compiler used; each carries its own header and is listed in
  [`patches/README.md`](patches/README.md).
- **Backups:** Percona XtraBackup of the same series (`xtrabackup`, `xbstream`, `xbcloud`,
  `xbcloud_osenv`, `xbcrypt`) and the `component_mysqlbackup` component for page-tracking incrementals.
- **Allocator:** jemalloc, linked in. No `LD_PRELOAD`.
- **Compiler setup:** `-O3`, PGO, and LTO. PGO is trained with Percona's MySQL Test Run (MTR) profile
  suite plus a sysbench OLTP run over TLS with the shipped config.
- **Client tools:** `mysql`, `mysqladmin`, `mysqlbinlog`, `mysqlcheck`, `mysqldump`, `mysqlimport`,
  `mysqlshow`, `mysql_config_editor`, `mysql_tzinfo_to_sql`, `my_print_defaults`, `ibd2sdi` and `innochecksum`.
  Not shipped: `myisam*`, `mysqlslap`, `mysql_secure_installation`, `mysql_migrate_keyring`, `perror`.
- **Left out of the build:** MyRocks, NDB, MySQL Router, the unit tests, the LDAP, SASL, Kerberos, PAM,
  FIDO and WebAuthn authentication plugins, the OCI authentication plugin, Percona telemetry, and the
  PMM client. Run `percona/pmm-client` as a sidecar if you use PMM.
- **Shell and base:** Wolfi with busybox and `bash`. `apk` and `adduser` stay for derived images.
  Network, login and privilege-changing busybox applets are removed, and every setuid and setgid bit
  is stripped.

## Image contract

| | |
|---|---|
| Platforms | `linux/amd64`, `linux/arm64` |
| User | `mysql`, UID and GID 1001, set numerically so Kubernetes `runAsNonRoot` can verify it |
| Entrypoint | `/usr/local/bin/docker-entrypoint.sh` (also `/docker-entrypoint.sh`), command `mysqld` |
| Port | `3306`. The X Plugin port `33060` is off. The admin port `33062` listens on `127.0.0.1` only. |
| Volume | `/var/lib/mysql` |
| Socket | `/var/run/mysqld/mysqld.sock` |
| Healthcheck | built in: interval 10 s, timeout 3 s, start period 60 s, start interval 15 s, 3 retries |
| Directories | `/docker-entrypoint-initdb.d`, `/docker-entrypoint-always.d`, `/backup`, `/var/lib/mysql-files`, `/var/log/mysql`, `/tmp-replica`, `/etc/mysql/ssl` |
| Labels | `com.lotuswebagency.percona-server`, `com.lotuswebagency.percona-xtrabackup`, `com.lotuswebagency.uarch` (`baseline` or `v3`), `com.lotuswebagency.pgo` |
| License labels | `org.opencontainers.image.licenses=MIT AND GPL-2.0-only` |

## Quick start

```sh
docker run -d --name db \
  --memory 2g --cpus 2 \
  -e MYSQL_ROOT_PASSWORD=change-me \
  -e MYSQL_DATABASE=app \
  -e MYSQL_USER=app \
  -e MYSQL_PASSWORD=change-me-too \
  -v mysql-data:/var/lib/mysql \
  lotuswebagency/mysql-percona:8.4
```

On an empty data directory you must set one of `MYSQL_ROOT_PASSWORD`, `MYSQL_ALLOW_EMPTY_PASSWORD` or
`MYSQL_RANDOM_ROOT_PASSWORD`. The generated password is printed to the log.

With Compose, a secret file, and limits that the entrypoint reads:

```yaml
services:
  db:
    image: lotuswebagency/mysql-percona:8.4
    restart: unless-stopped
    stop_grace_period: 2m  # time for a clean shutdown
    mem_limit: 4g          # buffer pool and redo log: 2 GB each
    cpus: 2                # thread pool size: 2
    environment:
      MYSQL_ROOT_PASSWORD_FILE: /run/secrets/mysql_root_password
      MYSQL_DATABASE: app
    secrets:
      - mysql_root_password
    volumes:
      - mysql-data:/var/lib/mysql
  app:
    image: your/app
    depends_on:
      db:
        condition: service_healthy   # uses the image's built-in healthcheck

secrets:
  mysql_root_password:
    file: ./secrets/mysql_root_password   # readable by UID 1001

volumes:
  mysql-data:
```

Files in `/docker-entrypoint-initdb.d` (`.sh`, `.sql`, `.sql.gz`, `.sql.bz2`, `.sql.xz`, `.sql.zst`) run
once, when the data directory is created. Files in `/docker-entrypoint-always.d` run on every start,
see [Start-time bootstrap](#start-time-bootstrap).

### First start

The healthcheck fails until the init scripts have finished and the real server is up: the `ping` account
is created last, and the check requires the first-start marker to be gone. With long init scripts, raise
the healthcheck's start period, and do not let an orchestrator replace the container for being unhealthy.
The temporary init server listens on the socket only, so a healthcheck of your own should connect over
TCP (`-h127.0.0.1`): over the socket, `mysqladmin ping` succeeds while the scripts still run.

If the first start fails or is interrupted (an `exit` in a sourced init script counts), the marker
`/var/lib/mysql/.init-incomplete` stays and every later start exits with a message naming the volume,
because accounts or scripts may be missing. Fix the cause, remove or empty the volume, and start again.
Nothing is deleted automatically. If you know the data is complete, delete the marker.

### Stopping

Docker kills a container 10 seconds after `docker stop`, which is too short for a busy server to shut down
cleanly. Set `stop_grace_period: 2m` in Compose, `--stop-timeout 120` with `docker run`, or
`terminationGracePeriodSeconds` in Kubernetes.

## Configuration

### Config files

`/etc/my.cnf` includes four directories, in this order. A later file wins.

| Directory | Purpose |
|---|---|
| `/etc/mysql/mysql.conf.d/` | Image defaults. Do not edit; override them below. |
| `/etc/mysql/conf.d/` | Your files. Mount a directory of `*.cnf` here. |
| `/etc/my.cnf.d/` | Also read, because `percona/percona-server` uses it. |
| `/etc/mysql/env.d/` | Written by the entrypoint from the environment variables below. Read last of the option files. |

Server defaults the image sets, so you do not have to:

- UTF-8: `utf8mb4` with `utf8mb4_0900_ai_ci`.
- GTID on: `gtid_mode` and `enforce_gtid_consistency` are `ON`, and `log_replica_updates` is `ON`.
- Strict SQL mode: `STRICT_TRANS_TABLES`, `STRICT_ALL_TABLES`, `NO_ZERO_IN_DATE`, `NO_ZERO_DATE`,
  `ERROR_FOR_DIVISION_BY_ZERO`, `NO_ENGINE_SUBSTITUTION`. `ONLY_FULL_GROUP_BY`, which is in MySQL's own
  default, is off; add it to `sql-mode` in your cnf if you want it.
- `thread_handling = pool-of-threads`, `skip-name-resolve`, `local_infile = OFF`.
- `thread_pool_oversubscribe = 64`, `thread_pool_stall_limit = 10` (ms) and a 1 s `connection_control`
  delay, so that clients retrying a wrong password cannot lock the others out. Root, application and
  healthcheck logins kept working with 40 and with 150 such clients, not with 300. For floods of that size,
  set `MYSQL_THREAD_HANDLING=one-thread-per-connection` and raise `max_connections` (1000 held with 300).
- `bind-address = *` (IPv4 and IPv6), port 3306, `mysqlx = 0`.
- `innodb_numa_interleave = OFF`: Percona's default logs an `mbind` error for every chunk when the container
  lacks `CAP_SYS_NICE`. Set it to `ON` in your own file if you grant the capability.
- On 8.4, `mysql_native_password = ON`. MySQL 9 removed that plugin.

### Environment variables

Variables that carry a value also have a `_FILE` form that reads it from a file, for Docker secrets, for
example `MYSQL_ROOT_PASSWORD_FILE`. Setting both a variable and its `_FILE` form is an error. The on/off
switches (`MYSQL_ALLOW_EMPTY_PASSWORD`, `MYSQL_RANDOM_ROOT_PASSWORD`, `MYSQL_ONETIME_PASSWORD`,
`MYSQL_INITDB_SKIP_TZINFO`, `MYSQL_HEALTHCHECK_DISABLE`) and `MYSQL_ALWAYS_TIMEOUT` have none. Values are
escaped before they reach SQL.

| Variable | Default | Effect |
|---|---|---|
| `MYSQL_ROOT_PASSWORD` | | Root password. One of the three root options is required on an empty data directory. |
| `MYSQL_ALLOW_EMPTY_PASSWORD` | | Any non-empty value allows an empty root password. |
| `MYSQL_RANDOM_ROOT_PASSWORD` | | Any non-empty value generates a root password and prints it to the log. |
| `MYSQL_ROOT_HOST` | `%` | Host part of the root account. `localhost` means no remote root. |
| `MYSQL_DATABASE` | | Database to create on first start. |
| `MYSQL_USER`, `MYSQL_PASSWORD` | | Account created with all privileges on `MYSQL_DATABASE`. `MYSQL_USER` cannot be `root`. |
| `MYSQL_ONETIME_PASSWORD` | | Any non-empty value expires the root password after init. Change it in an interactive `mysql` session, then update `MYSQL_ROOT_PASSWORD`. |
| `MYSQL_INITDB_SKIP_TZINFO` | | Any non-empty value skips loading the time zone tables. |
| `MYSQL_BACKUP_PASSWORD` | | Creates the backup account (below) with this password. |
| `MYSQL_BACKUP_USER` | `xtrabackup` | Backup account name. Letters, digits and `_` only; not `root` or `ping` with a backup password. |
| `MYSQL_BACKUP_HOST` | | An extra host pattern for the backup account, for CLONE or remote backups. |
| `MYSQL_HEALTHCHECK_DISABLE` | | Any non-empty value skips creating the `ping` account. |
| `MYSQL_ALWAYS_TIMEOUT` | `900` | Seconds, by the clock, the start-time bootstrap waits for the server. |
| `MYSQL_SERVER_ID` | | Non-negative integer. Written to `env.d/99-env.cnf`. |
| `MYSQL_REPORT_HOST` | | `report_host` for replication. |
| `MYSQL_READ_ONLY`, `MYSQL_SUPER_READ_ONLY` | | `ON` or `OFF`. Also accepts `1`, `0`, `true`, `false`, `yes`, `no`. |
| `MYSQL_INNODB_BUFFER_POOL_SIZE` | auto | Digits with `K`, `M` or `G`. See [Sizing](#sizing-from-container-limits). |
| `MYSQL_INNODB_REDO_LOG_CAPACITY` | auto | Digits with `K`, `M` or `G`. |
| `MYSQL_THREAD_HANDLING` | `pool-of-threads` | `pool-of-threads` or `one-thread-per-connection`. |
| `MYSQL_THREAD_POOL_SIZE` | auto | Positive integer. Used with `pool-of-threads`. |

A bad value stops the start with an error.

### Sizing from container limits

On every start the entrypoint reads the cgroup limits and writes `/etc/mysql/env.d/50-sizing.cnf`.
Precedence, highest first: an option on the `mysqld` command line, then the environment variable (it is
written to `env.d`, the last option file read), then a value in your cnf files, then the automatic value.

| Setting | Automatic value |
|---|---|
| `innodb_buffer_pool_size` | 50% of the container memory limit, rounded down to a multiple of chunk size times instances, at least 128 MB. One instance per GB of pool, 1 to 8. |
| `innodb_redo_log_capacity` | The buffer pool size, capped at 8 GB. Left to you if your cnf sets the buffer pool, `innodb_log_file_size` or `innodb_redo_log_capacity`. |
| `thread_pool_size` | The CPU quota (`--cpus`, rounded up, never above the CPUs the container sees). |
| `temptable_max_ram` (8.4) | 3% of the memory limit, 128 MB to 4 GB. 8.4's own default follows the host's RAM; 9.7 has a fixed 1 GB. |

Examples measured by the compatibility test: `--memory=2g --cpus=2` gives a 1024 MB buffer pool, 1024 MB
redo log, and a pool size of 2. `--memory=6g --cpus=1.5` gives 3072 MB, 3072 MB, and 2.

Edge cases:

- **No memory limit.** InnoDB keeps its 128 MB default and the entrypoint logs `No container memory limit`.
  Set `MYSQL_INNODB_BUFFER_POOL_SIZE` yourself on a production host.
- **`innodb_dedicated_server`.** It sizes from host RAM, which is wrong inside a container limit. The
  entrypoint warns if you set it, and stops if you combine it with `MYSQL_INNODB_*` variables.
- **Read-only `env.d`.** With sizing variables set, the entrypoint stops. Without them, it warns and keeps
  the compiled-in sizes.

### Start-time bootstrap

After `mysqld` is up, on every start and in the background, the entrypoint applies idempotent setup. A
failure is logged at `[ERROR]` and does not stop `mysqld`.

- **Healthcheck account.** `'ping'@'localhost'` uses `auth_socket AS 'mysql'`, has `USAGE` only and
  `MAX_USER_CONNECTIONS 3`, and has no password and no network host. The healthcheck connects over the
  socket as this account. The older password-based `ping` accounts on `127.0.0.1` and `172.%.%.%` are dropped.
  `MYSQL_HEALTHCHECK_DISABLE` turns this off, which also removes the working healthcheck.
- **Components.** `component_mysqlbackup` for page tracking. On 9.x, `component_connection_control`.
- **Backup account.** When `MYSQL_BACKUP_PASSWORD` is set, the account exists for `localhost`, `127.0.0.1`,
  and `MYSQL_BACKUP_HOST` if set. Grants: `BACKUP_ADMIN`, `PROCESS`, `RELOAD`, `LOCK TABLES`,
  `REPLICATION CLIENT`, `REPLICATION_SLAVE_ADMIN`, `SYSTEM_VARIABLES_ADMIN`, and `SELECT` on
  `performance_schema.log_status`, `keyring_component_status`, `replication_group_members` and
  `mysql.component`.
- **Always files.** `/docker-entrypoint-always.d/*` (`.sh`, `.sql`, and the compressed `.sql` forms) run in
  name order on every start. Write them to be idempotent: `CREATE USER IF NOT EXISTS`, then an
  unconditional `ALTER USER`. A failing command ends its file. The other files still run, the log names
  each failed file and says `start-time bootstrap FAILED`, and the server stays up.

**Replication.** The accounts and components above are not written to the binary log, so a `read_only`
replica gains no GTIDs of its own. Set the same `MYSQL_BACKUP_*` variables on every node. Your own SQL in
`always.d` is logged as usual: start it with `SET SESSION sql_log_bin = 0;` when it must stay local.

A `super_read_only` server refuses writes from root too, so the bootstrap skips it. A node that is
`super_read_only` from its first start gets the accounts and components during initialization. To add them
to an existing one, or to change the backup password, start it once with `MYSQL_SUPER_READ_ONLY=OFF` and
`MYSQL_READ_ONLY=ON`.

**Root password.** The bootstrap logs in as `root@localhost` with `MYSQL_ROOT_PASSWORD`. If the server
refuses it (changed, expired, or generated by `MYSQL_RANDOM_ROOT_PASSWORD`, which later starts do not
know), the bootstrap stops after one attempt and says so. Set the variable to the current password.

### TLS

On first start, if `/etc/mysql/ssl/server-cert.pem` does not exist, the entrypoint creates a throwaway CA
(ECDSA P-256, 3650 days) and signs a server certificate for `localhost` and `127.0.0.1`. The CA key is
deleted right after signing. Files: `ca.pem`, `server-cert.pem`, `server-key.pem`. There is no client
certificate.

The three files are also kept in the data directory, under the names MySQL's own auto-generation uses, with
the key readable by UID 1001 only. A new container copies them back, so an image update keeps the CA. A
data directory that already holds all three (from `percona/percona-server` or MySQL) is served with them.
To rotate, delete them there and recreate the container.

They are used only if they work: not expired, the certificate signed by `ca.pem`, the key matching it,
unencrypted and at least RSA 2048 or EC 224 bits. Otherwise, or if one is missing, the entrypoint warns,
leaves the files as they are and serves a temporary certificate from a new CA in every new container. An
incomplete set that the image wrote itself is replaced.

That suits `ssl-mode=VERIFY_CA` with `ca.pem` copied to the client. For `VERIFY_IDENTITY`, mount your own
certificate, key and CA at those three paths and the entrypoint leaves them alone. The clients in the image
do not verify the server unless you pass `--ssl-mode` and `--ssl-ca`.

TLS 1.2 and 1.3 are on. TLS 1.2 is limited to ECDHE key exchange with AES-GCM or ChaCha20-Poly1305.
`require_secure_transport` is off, so local clients can still connect without TLS; turn it on in your cnf
for production.

### Read-only root filesystem

The image starts with `--read-only`, all capabilities dropped and `no-new-privileges`. The data directory
is a volume. Everything else the server writes goes to tmpfs mounts that UID 1001 owns:

```sh
docker run -d --name db \
  --read-only --cap-drop ALL --security-opt no-new-privileges \
  --tmpfs /tmp:mode=1777 \
  --tmpfs /var/run/mysqld:uid=1001,gid=1001,mode=0750 \
  --tmpfs /etc/mysql/env.d:uid=1001,gid=1001,mode=0750 \
  --tmpfs /etc/mysql/ssl:uid=1001,gid=1001,mode=0750 \
  --tmpfs /var/log/mysql:uid=1001,gid=1001,mode=0750 \
  --tmpfs /tmp-replica:uid=1001,gid=1001,mode=0750 \
  -e MYSQL_ROOT_PASSWORD=change-me \
  -v mysql-data:/var/lib/mysql \
  lotuswebagency/mysql-percona:8.4
```

A tmpfs for `/etc/mysql/ssl` is filled from the data directory on every start, so the certificate does not
change. Mount your own certificate there to replace it.

## Benchmarks

Measured in December 2026 with sysbench 1.0.20 on an idle Xeon E-2286G (6 cores): the server on 3
cores, sysbench on the other 3, 8 tables of 100,000 rows, data on tmpfs, 60 s per measurement,
median of 3 rounds in rotated order.

**Same settings for all three** (1 GB buffer pool, 1 GB redo log, one thread per connection,
binary log and GTID on; checked by diffing `SHOW GLOBAL VARIABLES`). Transactions per second at 16
threads:

| Workload | `lotuswebagency/mysql-percona:8.4` | `percona/percona-server:8.4` | `mysql:8.4` |
|---|---|---|---|
| oltp_point_select | 152,411 | 132,088 (ours +15%) | 133,961 (ours +14%) |
| oltp_read_only | 5,630 | 4,934 (ours +14%) | 4,970 (ours +13%) |
| oltp_read_write | 3,492 | 3,069 (ours +14%) | 3,098 (ours +13%) |
| oltp_write_only | 12,230 | 10,916 (ours +12%) | 11,122 (ours +10%) |

Across 1, 16 and 64 threads ours was 7 to 18% faster than both, with equal or lower p95 latency
(up to 14% lower). Versions: ours 8.4.11-12, Percona 8.4.13-13, MySQL 8.4.13.

**Each image's own defaults** in a `--memory 4g --cpus 4` container, data on disk, a 1 GB dataset:
ours served about twice the point-select throughput and 16 to 27% more read-write transactions.
That gain comes mostly from sizing: ours gives InnoDB 2 GB and a thread pool, the others keep a
128 MB buffer pool.

## Performance

These are relative numbers from sysbench on a 12-thread Xeon, run while the image was built. Your hardware
and workload will differ. The numbers are not a promise.

| Change | Result |
|---|---|
| PGO against a build without it | Without PGO the server was 18 to 25% slower than Percona's own packages. With PGO it matches them within +0 to 1.6%. |
| OLTP training on top of MTR-only training | sysbench OLTP +5 to 10%. Untrained `select_random_points` and `select_random_ranges` +3%. TPC-C within 1% (contention-bound at scale 8). |
| `-O3 -fno-plt -fno-semantic-interposition` | +6.5 to 11% on sysbench, +7 to 9% on a held-out set. |
| Buffer pool at 50% of memory against the 128 MB default | On disk with durable settings: +20 to 44% reads, +63 to 200% writes. |
| Thread pool sized to the CPU quota, under `--cpus=4`, with the pool's own oversubscribe and stall limit (the image now sets both higher) | +81 to 98% `point_select` and +9 to 15% `read_write` at 16 to 512 connections, with lower p95 than thread-per-connection. A pool sized to all visible CPUs gained about 0 to 24%. |
| Hardening cost | The hardened 8.4 build with MTR-only PGO was level with `percona/percona-server` (within 2%). |

Two choices cost speed on purpose. `_GLIBCXX_ASSERTIONS` is off, because it costs about 4%. `performance_schema`
stays on, although turning it off gains 3 to 8%, because PMM needs it.

## Security

- **Smaller attack surface.** The authentication plugins for LDAP, SASL, Kerberos, PAM, FIDO, WebAuthn and OCI
  are not built, and neither are Percona telemetry and the PMM client. libcurl is a static HTTPS-only
  build, so the image has no LDAP, Kerberos or SASL libraries.
- **Compiler hardening.** GCC's `-fhardened` set spelled out without `_GLIBCXX_ASSERTIONS`: stack protector,
  stack clash protection, `_FORTIFY_SOURCE=3`, `-ftrivial-auto-var-init=zero`, PIE, full RELRO, immediate
  binding and a non-executable stack. On amd64 the link fails if any object lacks CET (IBT and SHSTK). On
  arm64 the build uses `-mbranch-protection=standard` (BTI and PAC).
- **Account hygiene.** Root is `'root'@'%'` by default, as in the docker-library images. Set
  `MYSQL_ROOT_HOST=localhost` for no remote root. The healthcheck account cannot log in over TCP.
- **Brute force.** `connection_control` is on: after 5 failed logins to an account, each further attempt
  waits 1 s, the right password included. The delay applies to the whole account (`'app'@'%'`), not to one
  client host. It slows guessing without stopping it (150 parallel clients still got about 65 guesses a
  second through), so use strong passwords and do not publish the port. The delay was up to 30 s before;
  a longer one lets clients that give up early use up `max_connections`.
- **Admin port.** `admin_address` is `127.0.0.1`, port 33062, with the same TLS settings. Use it when the
  main connection pool is full.
- **Off by choice.** `require_secure_transport` and `validate_password` are off. Enable them in your cnf.
- **No finite-field DH.** The system OpenSSL 4 has no finite-field Diffie-Hellman, so TLS 1.2 DHE suites are
  not offered. Clients that only speak DHE cannot connect. This is deliberate.

Run the container as non-root with `no-new-privileges`, drop capabilities, and use a read-only root, as
shown above.

### Verifying images

Every published image is scanned with Trivy before it is pushed (the build fails on any fixable HIGH or
CRITICAL finding), signed with Cosign keyless signing, and carries an SBOM and SLSA provenance
(`mode=max`).

```sh
cosign verify lotuswebagency/mysql-percona:8.4 \
  --certificate-identity 'https://github.com/LotusWebAgency/docker-images-mysql-percona/.github/workflows/ci.yml@refs/heads/main' \
  --certificate-oidc-issuer 'https://token.actions.githubusercontent.com'

docker buildx imagetools inspect lotuswebagency/mysql-percona:8.4 --format '{{ json .SBOM }}'
docker buildx imagetools inspect lotuswebagency/mysql-percona:8.4 --format '{{ json .Provenance }}'
```

Images built before 2026-12-21 were signed under the previous repository name. Verify them with `--certificate-identity 'https://github.com/LotusWebAgency/mysql-percona/.github/workflows/ci.yml@refs/heads/main'`.

Verify by digest in production. The weekly rebuild moves the tag.

## Backups

XtraBackup is in the image, so you back up from inside the same container, with the same version as the
server. Create the account by setting `MYSQL_BACKUP_PASSWORD`. The commands below ran in the test suite
([`tests.sh`](tests.sh)) against both series. Mount a volume at `/backup`.

```sh
BKP='--user=xtrabackup --password=<backup password>'

# Full backup, prepare, restore
docker exec db xtrabackup $BKP --backup --target-dir=/backup/full
docker exec db xtrabackup --prepare --target-dir=/backup/full
#   with the server stopped and an empty datadir:
#   cp -a /backup/full/. /var/lib/mysql/ && rm -f /var/lib/mysql/xtrabackup_* /var/lib/mysql/backup-my.cnf

# Incremental with page tracking: use --apply-log-only on the base when increments follow
docker exec db xtrabackup $BKP --backup --target-dir=/backup/full
docker exec db xtrabackup $BKP --backup --page-tracking --register-redo-log-consumer \
  --incremental-basedir=/backup/full --target-dir=/backup/inc
docker exec db xtrabackup --prepare --apply-log-only --target-dir=/backup/full
docker exec db xtrabackup --prepare --target-dir=/backup/full --incremental-dir=/backup/inc

# Streamed and compressed
docker exec db sh -c 'xtrabackup --backup --user=xtrabackup --password=... \
  --stream=xbstream --compress=zstd --target-dir=/backup/tmp > /backup/stream.xbs'
docker exec db sh -c 'xbstream -x --decompress -C /backup/restore < /backup/stream.xbs'

# From a replica
docker exec replica xtrabackup $BKP --backup --safe-slave-backup --slave-info --target-dir=/backup/replica
```

**Point in time.** Restore a prepared backup, start the server, then replay the binary logs
(`binlog.0*` in the data directory of the source) over it:

```sh
mysqlbinlog /backup/binlogs/binlog.0* | mysql -uroot
```

**CLONE.** The `clone` plugin is loaded. To provision a node from a running server, set
`MYSQL_BACKUP_PASSWORD` on the donor, set `MYSQL_BACKUP_HOST` to a pattern that matches the recipient, and run on the
recipient:

```sql
SET GLOBAL clone_valid_donor_list = 'donor:3306';
CLONE INSTANCE FROM 'xtrabackup'@'donor':3306 IDENTIFIED BY '...';
```

CLONE ends by restarting the server, and a container has no supervisor to do that, so you see `ERROR 3707`.
Run the recipient with `--restart unless-stopped` and Docker brings it back. To make it a replica, run
`RESET PERSIST; RESET REPLICA ALL;` first, because the clone copies the donor's persisted settings, then
`CHANGE REPLICATION SOURCE TO ... SOURCE_AUTO_POSITION=1, SOURCE_SSL=1`. `SOURCE_SSL=1` is required:
`caching_sha2_password` refuses to send credentials over a plaintext connection.

## Migrating

### From `dementev/mysql-percona`

This image is a drop-in successor. The UID and GID (1001), data directory, `/docker-entrypoint-*.d`
directories and the `MYSQL_*` variables all match. The test suite starts this image
on a data directory that `dementev/mysql-percona:8.4.11-12` created and checks the data, existing
users, GTID state and clone plugin.

What changes:

- **Base and paths.** Wolfi instead of Debian. Binaries live in `/usr/bin`; there is no `apt`, `useradd`
  or `groupadd`. Use `adduser` and `addgroup`, or `apk`, in derived images.
- **jemalloc** is linked in. Remove any `LD_PRELOAD` you copied from the old image.
- **Sizing is automatic.** With a container memory limit, the buffer pool is now 50% of it, where the old
  image kept 128 MB. Review it if you set limits tighter than your data needs.
- **Thread pool is the default.** `thread_handling` is `pool-of-threads`. Set
  `MYSQL_THREAD_HANDLING=one-thread-per-connection` for the old behavior.
- **Healthcheck user.** `ping` now uses `auth_socket` and its old TCP accounts (password `pong`) are dropped. Anything
  that logged in as `ping` over TCP with the password `pong` stops working.
- **connection_control is on.** Five failed logins in a row delay further attempts on that account by 1 s.
- **TLS 1.2** offers ECDHE with AEAD ciphers only. The DHE-RSA suites are gone.
- **Admin port** `33062` on `127.0.0.1`.
- **Init failures are final.** A data directory whose first start did not finish is refused, see
  [First start](#first-start).
- **Fewer tools.** See [What is inside](#what-is-inside) for the client programs that were dropped.
- **9.x** has no `mysql_native_password`.

### Coming from `percona/percona-server`

A data directory from `percona/percona-server` starts here. Differences to expect:

- **Config directory.** `/etc/my.cnf.d` is read, as there. Files you mount there keep working. The image
  also reads `/etc/mysql/conf.d`.
- **Socket.** `/var/run/mysqld/mysqld.sock`, as in the docker-library layout. The path differs from
  `percona/percona-server`, so point clients and scripts at it.
- **No X Plugin.** Port `33060` is off. Remove it from your publish list if you use it.
- **Telemetry component.** A data directory created by `percona/percona-server` has
  `component_percona_telemetry` registered. This image does not ship it, so every start logs two
  `[ERROR]` lines about it until you remove it once:

  ```sql
  UNINSTALL COMPONENT 'file://component_percona_telemetry';
  ```

### From 8.4 to 9.7

The server upgrades the data directory on first start. It cannot go back. Back up first, restore the backup
on 9.7 in a test, and read Percona's and MySQL's upgrade notes. MySQL 9 removed `mysql_native_password`, so
accounts that use it must be moved to `caching_sha2_password` before the upgrade.

## Tests

Every build runs these before it is pushed, on each series, uarch and platform that applies:

- [`tests.sh`](tests.sh), 33 checks: the patch inventory, a healthy source server, the backup tools and the
  `component_mysqlbackup` component, the backup account, the clone plugin, matching server and XtraBackup
  series, a `mysqldump` restore, full, incremental, streamed and point-in-time restores, CLONE, replication
  after a clone, and a backup from a replica.
- [`tests/init.sh`](tests/init.sh): first start and restarts on fresh data directories: accounts, init and
  always scripts, failures, certificates, one-time passwords, a failed-login flood and GTID stability.
- [`tests/compat.sh`](tests/compat.sh): upgrade from a previous image's data directory, a read-only root with
  all capabilities dropped, TLS on TCP, and the sizing from memory and CPU limits, environment variables
  and the command line.
- [`tests/uarch.sh`](tests/uarch.sh): a `-v3` image refuses to start on a Nehalem CPU under QEMU, and the
  baseline image runs.
- [`tests/elf-audit.sh`](tests/elf-audit.sh): PIE, RELRO, immediate binding, non-executable stack, CET on
  amd64, no `RPATH` outside `$ORIGIN`, BTI and PAC landing pads on arm64.
- [`tests/scan.sh`](tests/scan.sh): Trivy, failing on any fixable HIGH or CRITICAL finding.

To test a local build:

```sh
docker buildx build --network host -t mysql-percona:8.4 .
IMAGE=mysql-percona:8.4 ./tests.sh
```

`tests.sh` falls back to the published `lotuswebagency/mysql-percona:8.4` when `IMAGE` is unset, so always set it.

PGO builds are slow: expect 80 to 100 minutes for a cold build on a 12-thread machine.

## How it is built

One workflow, [`ci.yml`](.github/workflows/ci.yml), builds everything: it resolves the toolchain lock,
fetches the sources, trains the profile, builds XtraBackup and the server with PGO and LTO, assembles the
image, tests and scans it, then merges the platforms, signs, and publishes. Pull requests build and test the amd64 baseline only and publish nothing. Pushes to `main` and the
Monday schedule publish.

The toolchain lock is resolved once per ISO week. The runtime packages are installed fresh on every build,
so a weekly rebuild picks up Wolfi security updates even when the sources did not change.

## Related images

The Lotus Web Agency image family on Docker Hub:

| Image | What it does |
|---|---|
| [`lotuswebagency/php`](https://hub.docker.com/r/lotuswebagency/php) — [source](https://github.com/LotusWebAgency/docker-images-php) | PHP 7.0 to 8.5 compiled from source on Wolfi, hardened and signed |
| [`lotuswebagency/mysql-percona`](https://hub.docker.com/r/lotuswebagency/mysql-percona) — [source](https://github.com/LotusWebAgency/docker-images-mysql-percona) | Percona Server for MySQL 8.4 and 9.7 LTS with XtraBackup, compiled from source with PGO and hardened |
| [`lotuswebagency/nginx-nodejs`](https://hub.docker.com/r/lotuswebagency/nginx-nodejs) — [source](https://github.com/LotusWebAgency/docker-images-nginx-nodejs) | Rootless Node.js runtime behind Nginx, with sanitized logs and optional Loki delivery |
| [`lotuswebagency/angie`](https://hub.docker.com/r/lotuswebagency/angie) — [source](https://github.com/LotusWebAgency/docker-images-angie) | Public-facing reverse proxy and TLS terminator: Angie, the nginx fork, with brotli, zstd and cache-purge |
| [`lotuswebagency/nginx`](https://hub.docker.com/r/lotuswebagency/nginx) — [source](https://github.com/LotusWebAgency/docker-images-nginx) | nginx mainline for static sites and SPAs behind that proxy |
| [`lotuswebagency/adminer`](https://hub.docker.com/r/lotuswebagency/adminer) — [source](https://github.com/LotusWebAgency/docker-images-adminer) | Adminer 6 with ten database drivers and native dumps and restores, for reaching the databases above |
| [`lotuswebagency/deploy`](https://hub.docker.com/r/lotuswebagency/deploy) — [source](https://github.com/LotusWebAgency/docker-images-deploy) | Docker CLI, buildx, compose, ssh, rsync and friends for CI and deploy jobs, with an sshd sidecar mode |
| [`lotuswebagency/postgres`](https://hub.docker.com/r/lotuswebagency/postgres) — [source](https://github.com/LotusWebAgency/docker-images-postgres) | Percona Server for PostgreSQL 19 compiled from source on Wolfi, with pgvector, pg_cron and pg_tde, a drop-in for the official image |

Built by [Lotus Web Agency](https://lotuswebagency.com) and [Vasilii Dementev](https://vasiliidementev.com).

## Maintainer and license

Built and maintained by [Vasilii Dementev](https://vasiliidementev.com) at
[Lotus Web Agency](https://lotuswebagency.com). Issues and pull requests:
[github.com/LotusWebAgency/docker-images-mysql-percona](https://github.com/LotusWebAgency/docker-images-mysql-percona). Security
reports: [SECURITY.md](SECURITY.md). Tag lifecycle and rebuild cadence: [SUPPORT.md](SUPPORT.md).

Packaging in this repository is MIT licensed, see [LICENSE](LICENSE). The images contain Percona Server for
MySQL and Percona XtraBackup, which are licensed under the GNU General Public License, version 2. Their
license texts are in the image under `/usr/share/licenses/percona-server/` and
`/usr/share/licenses/percona-xtrabackup/`. The corresponding source is the upstream tarballs pinned by
version and SHA-256 in the `Dockerfile` and [`patches/series.json`](patches/series.json), plus
[`patches/`](patches/README.md) and `build/`, at the revision in the image's
`org.opencontainers.image.revision` label. See [NOTICE](NOTICE). Other packages come from Wolfi under their
own licenses.
