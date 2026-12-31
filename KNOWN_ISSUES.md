# Known issues

Limits of veins that come from Caqti 3.1, its drivers and the database client libraries below them, what veins does
about each, and what is still open upstream
([paurkedal/ocaml-caqti](https://github.com/paurkedal/ocaml-caqti/issues), unless another project is named).

Costs below were measured on 2026-11-20 against the devcontainer databases, about 45 µs per round trip. In
production, anything counted in round trips grows with the real network latency.

## Filed upstream

Until a fixed Caqti release is out, veins keeps these workarounds (#147 is fixed on Caqti's main branch since
2026-12-10, but not released; checked on 2026-12-30):

| Upstream                                                    | Issue                                                                       | Workaround in veins                                                                                    |
|-------------------------------------------------------------|-----------------------------------------------------------------------------|--------------------------------------------------------------------------------------------------------|
| [#147](https://github.com/paurkedal/ocaml-caqti/issues/147) | caqti-driver-mariadb: `rollback` leaves `autocommit` off                    | `SET autocommit = 1` after every rollback on MariaDB connections; a commit is that statement alone     |
| [#148](https://github.com/paurkedal/ocaml-caqti/issues/148) | caqti-driver-postgresql: `connect` blocks the event loop (`PQconnectdb`)    | adds `connect_timeout=5` to PostgreSQL URLs that don't set one (see [below](#postgresql-connects-block-the-event-loop)) |
| [#149](https://github.com/paurkedal/ocaml-caqti/issues/149) | caqti-driver-mariadb: `populate` leaves a transaction open when a row fails | inserts the rows itself on MariaDB, 100 per statement, in a transaction rolled back on error           |
| [#150](https://github.com/paurkedal/ocaml-caqti/issues/150) | an `Error` from a custom type's encoder escapes as `Row_type.Reject`        | none: callers get the exception; the "custom row type" test accepts it                                 |

Found, not filed yet:

- caqti-driver-postgresql: a connection lost while a statement waits for its answer, or while the session is set up
  after connecting, is raised as `Postgresql.Error`. `Pg_io.get_next_result` catches the exception with a plain
  `try`, which no longer covers it once `Unix.poll` had to wait. `Veins.Connection.fixed` and the pools return it as
  a Caqti error (`Driver.lost_connection`), so it drops the pool and is reported like any lost connection. The
  statement isn't repeated: the database may have run it.
- MariaDB Connector/C: on arm64, connecting crashes the process with some distributions' builds
  (see [below](#mariadb-on-arm64-connecting-crashes-with-some-builds-of-connectorc)).

## Performance

### MariaDB: a round trip to check each borrowed connection

When a statement takes a connection from the pool (every statement on a `label_ctx`, every `Pool.use`), Caqti's
pool first checks it: the MariaDB driver's `validate` is a `COM_PING` to the server. PostgreSQL's `validate` only
looks at the local connection state.

| µs per operation                                      | MariaDB | PostgreSQL |
|-------------------------------------------------------|---------|------------|
| Borrow a connection, no statement                     | 45      | 0.7        |
| One statement on a held connection (`connection_ctx`) | 101     | 48         |
| One statement, borrowing each time (`label_ctx`)      | 136     | 51         |

veins can't turn the check off: `Caqti_lwt_unix` neither exposes `Pool.create` nor takes a `validate` in
`connect_pool`. Avoiding it would take a pool of veins' own.

**What to do:** run a handler's statements on one `connection_ctx` or `transaction_ctx`, which pays the check once.
**Upstream (not filed):** ask for a `?validate` on `connect_pool`, or for checking only connections idle longer than
about a second.

### MariaDB: a round trip to reset each prepared statement

After running a prepared (`static` or `dynamic`) request, caqti-driver-mariadb resets the statement on the server
(`mysql_stmt_reset`, a `COM_STMT_RESET` round trip). That is why one statement on a held MariaDB connection costs
about two round trips. A `direct` request without parameters and without result rows is sent as text in one round
trip; veins builds its own transaction statements that way.

**Upstream (not filed):** skip or defer the reset when the statement returned all its rows.

### PostgreSQL connects block the event loop

caqti-driver-postgresql 3.1 connects with libpq's blocking `PQconnectdb` ([#148](https://github.com/paurkedal/ocaml-caqti/issues/148)):
while a connection is being opened, no other request of the process runs. veins bounds each connect with
`connect_timeout=5`, but can't make it non-blocking.

It shows when many connections open at once:

- after an outage, when the pools reconnect;
- after a quiet period: idle connections close after `Pool_options.max_idle_age` (300 s by default), and the next
  burst of traffic opens them again one blocking connect at a time.

**What to do:** where traffic is bursty after quiet periods, raise `max_idle_age` (or set it to `None`) so the
connections stay open.

### MariaDB transactions take more round trips than PostgreSQL's

The driver starts a transaction by turning `autocommit` off; veins commits by turning it back on (one round trip)
and rolls back with `ROLLBACK` plus `SET autocommit = 1` (two). With the check of the borrowed connection, a
`transaction_ctx` with one statement costs 225 µs on MariaDB, 148 µs on PostgreSQL. Sending `START TRANSACTION`
instead would save the rollback's second round trip, but would change what a rollback undoes after DDL (MariaDB
commits DDL implicitly), which migration steps rely on.

## Correctness traps

### MariaDB on arm64: connecting crashes with some builds of Connector/C

On arm64 (aarch64), a program using `veins.mariadb`, or caqti-driver-mariadb without veins, can die with a
segmentation fault as soon as it opens a connection. The bug is in MariaDB Connector/C (`libmariadb.so.3`), in the
assembly behind its non-blocking API, which the driver uses. It is in 3.4.12 and on the main branch (checked on
2026-12-31). Whether it shows depends on how the distribution compiled the library, and on which registers the
code called while connecting overwrites:

| arm64 library                              | Built with the flaw | Offline tests                                         |
|--------------------------------------------|---------------------|-------------------------------------------------------|
| Fedora 43 (3.4.11), Fedora 44 (3.4.12)     | yes                 | crash in opam-repository's CI and when reproduced     |
| Ubuntu 26.04 (MariaDB 11.8.6)              | yes                 | crash in opam-repository's CI, passed when reproduced |
| Fedora 45, Ubuntu 26.10                    | not checked         | crash in opam-repository's CI                         |
| Debian 13; 11.8.10 of Debian's newer suite | no (the newer one)  | pass                                                  |

This is why opam-repository's CI reports veins' tests as failed on these systems
([#31597](https://github.com/ocaml/opam-repository/pull/31597)): `test_offline` ends without a message in its first
test, because dune doesn't print the signal. x86_64 uses other assembly and isn't affected.

**What veins does:** nothing, it can't be worked around from OCaml. The test stays enabled: the crash is real.
**What to do:** on arm64, deploy on a distribution whose library isn't affected (e.g. Debian), or build Connector/C
with the patch in the report.

#### How it was reproduced

On arm64 Linux, in the devcontainer (RHEL 9, GCC 11.5), whose own Connector/C (3.2.6) passes all offline tests. No
database is needed: the first offline test connects to a fake server.

1. **With the distribution's libraries**, without installing them. Unpack the packages of glibc, Connector/C, OpenSSL,
   zlib and zstd (Fedora 43: `glibc`, `mariadb-connector-c`, `openssl-libs`, `zlib-ng-compat`, `libzstd`, and `libgcc`)
   into a directory `$ROOT`, and start the test with that distribution's loader:

   ```bash
   dune build ./test/offline/test_offline.exe
   $ROOT/usr/lib/ld-linux-aarch64.so.1 --library-path $ROOT/usr/lib64 \
     _build/default/test/offline/test_offline.exe test resilience 0
   echo $?   # 139: segmentation fault
   ```

   Replacing only `libmariadb.so.3` with RHEL's makes the test pass, so the fault is in that library.

2. **With Connector/C built from its source**, with link-time optimisation. This shows the bug without another
   distribution, and tests the patch:

   ```bash
   # in the source of Connector/C 3.4.12
   cmake -B build -DCMAKE_BUILD_TYPE=None -DWITH_UNIT_TESTS=OFF -DWITH_EXTERNAL_ZLIB=ON -DWITH_CURL=OFF \
     -DCLIENT_PLUGIN_AUTH_GSSAPI_CLIENT=OFF \
     -DCMAKE_C_FLAGS="-O2 -flto=2 -ffat-lto-objects -mbranch-protection=standard"
   make -C build libmariadb
   # in veins
   LD_LIBRARY_PATH=<connector source>/build/libmariadb \
     _build/default/test/offline/test_offline.exe test resilience 0
   ```

   The unpatched library crashes (139). With the patch, all 18 offline tests pass (leave out `test resilience 0`).

3. **With a small C program**, without veins and OCaml: `repro.c` in the report.

<details>
<summary>Issue text for MariaDB (<a href="https://jira.mariadb.org/projects/CONC">CONC</a>), not filed yet, ready to paste</summary>

**Title:** aarch64: `my_context_spawn/continue/yield` miss clobbered registers, `mysql_*_start` crashes

On aarch64, the non-blocking API can crash with SIGSEGV in the first `mysql_real_connect_start`, depending on how the
compiler allocates registers. We see it with Fedora 43 (3.4.11) and Fedora 44 (3.4.12). The code is the same in
3.4.12 and on the main branch.

#### Cause

The inline assembly in `libmariadb/ma_context.c` calls a C function or switches to another stack, so all
caller-saved registers can change. The clobber lists leave some of them out:

| Function              | Missing                    |
|-----------------------|----------------------------|
| `my_context_spawn`    | `x8`, `x12`, `x16`, `x17`  |
| `my_context_continue` | `x8`, `x16`, `x17`         |
| `my_context_yield`    | `x8`, `x16`, `x17`         |

The compiler may therefore keep a value in them across the assembly. This normally stays hidden, because a caller in
another file has to assume that a call overwrites them. It shows when the compiler sees both sides, which
link-time optimisation makes possible:

- GCC's `-fipa-ra` (on from `-O2`) uses the clobber list of `my_context_spawn` in its callers. In Fedora 43's
  library, `mysql_real_connect_start` keeps the `struct mysql_async_context *` in `x8` across the call:

  ```
  2fc28:  strb  w12, [x8, #20]
  2fc2c:  bl    my_context_spawn
  2fc30:  strh  wzr, [x8, #20]      <- SIGSEGV, x8 = 0xcb, fault address 0xdf
  ```

- When `my_context_spawn` is inlined, the surrounding function does the same. Ubuntu 26.04's library (11.8.6) keeps the
  pointer in `x12` and a constant in `w16`. It didn't crash in our reproduction, but relies on `x12` in all 34 places.

#### Reproduce

`repro.c`, in the source directory after running `cmake -B build`:

```c
#include "ma_context.c"
#include <stdio.h>

/* overwrites caller-saved registers, as any function may */
static void __attribute__((noinline)) work(void *d)
{
  __asm__ volatile("mov x8, #0xcb\n\tmov x12, #0xcb" ::: "x8", "x12");
  *(int *)d += 1;
}

struct values { long a, b, c, d; };

static long __attribute__((noinline))
start(struct my_context *c, struct values *p, int *n)
{
  long a = p->a * 3, b = p->b * 5;
  my_context_spawn(c, work, n);
  return a + b + p->c + p->d;
}

int main(void)
{
  struct my_context c;
  struct values v = { 1, 2, 3, 4 };
  int n = 0;
  if (my_context_init(&c, 65536)) return 2;
  printf("%ld (expected 20)\n", start(&c, &v, &n));
  return 0;
}
```

```bash
gcc -O2 -Ibuild/include -Iinclude -Ilibmariadb repro.c -o repro && ./repro
```

With GCC 11.5 on aarch64 this crashes with SIGSEGV. It prints `20 (expected 20)` with the patch below, and also
without the patch when compiled with `-fno-ipa-ra`.

The library itself crashes the same way when built with `-O2 -flto`: `mysql_real_connect_start` then fails like in
Fedora's build. With the patch, no caller keeps a value in these registers any more, and our tests of the non-blocking
API pass.

#### Suggested patch

```diff
--- a/libmariadb/ma_context.c
+++ b/libmariadb/ma_context.c
@@ -754,8 +754,8 @@
        [d] "+r" (d_reg),
        [stack] "+r" (stack)
      : [save] "r" (save)
-     : "x3", "x4", "x5", "x6", "x7",
-       "x9", "x10", "x11", "x14", "x15",
+     : "x3", "x4", "x5", "x6", "x7", "x8",
+       "x9", "x10", "x11", "x12", "x14", "x15", "x16", "x17",
 #if defined(__linux__) && !defined(__ANDROID__)
        "x18",
 #endif
@@ -863,8 +863,8 @@
      "3:\n"
      : [ret] "=r" (ret)
      : [save] "r" (save)
-     : "x1", "x2", "x3", "x4", "x5", "x6", "x7",
-       "x9", "x10", "x11", "x12", "x13", "x14", "x15",
+     : "x1", "x2", "x3", "x4", "x5", "x6", "x7", "x8",
+       "x9", "x10", "x11", "x12", "x13", "x14", "x15", "x16", "x17",
 #if defined(__linux__) && !defined(__ANDROID__)
        "x18",
 #endif
@@ -945,8 +945,8 @@
      BTI_J_STR "\n\t"
      :
      : [save] "r" (save)
-     : "x0", "x1", "x2", "x3", "x4", "x5", "x6", "x7",
-       "x9", "x10", "x11", "x12", "x13", "x14", "x15",
+     : "x0", "x1", "x2", "x3", "x4", "x5", "x6", "x7", "x8",
+       "x9", "x10", "x11", "x12", "x13", "x14", "x15", "x16", "x17",
 #if defined(__linux__) && !defined(__ANDROID__)
        "x18",
 #endif
```

</details>

### `static` requests whose SQL varies leak prepared statements

Caqti keeps a `static` request's prepared statement on each connection for as long as the connection lives, one per
distinct SQL text, and never releases it. A request built per call with SQL that changes (a `Dynparam` filter, an
`IN (?, ?, …)` of varying length) adds one per call: 2000 such calls took MariaDB's `Prepared_stmt_count` from 1 to
2001, against 34 for `dynamic` requests, which Caqti releases least recently used first. Once the server holds
`max_prepared_stmt_count` (16382 by default, for the whole server), MariaDB refuses to prepare any statement.
veins' default `max_use_count = None` keeps connections open longer, so the leak grows further.

**What to do:** build such requests as `dynamic` or `direct` (documented in `Veins.Dynparam`). veins' own requests
are created once at top level or are `direct`.

### MariaDB `populate` and `max_allowed_packet`

On MariaDB, `populate` sends 100 rows per statement. Rows of the usual size stay well below the server's
`max_allowed_packet` (16 MiB by default); 100 rows with large `TEXT` or `BLOB` values may not, and the statement
fails. Insert such rows in smaller lists, or one `exec` per row.

### `connection_transaction` wraps a connection twice

`connection_transaction` fixes the connection it gets, which may come from outside veins. A connection veins handed
out is already fixed, so it gets wrapped twice, and a rollback through it sends `SET autocommit = 1` twice: one
round trip more, on rollback only. veins can't tell a fixed connection from a raw one: Caqti's connection signature
has no field to mark it with.

### Errors are read per driver

`Caqti.Error.cause` covers constraint violations and insufficient resources only. veins reads lost connections and
missing privileges from each driver's own error constructors, which is why `Veins_mariadb.Driver` and
`Veins_postgresql.Driver` exist. The issue below asks Caqti to classify both.

<details>
<summary>Issue text, not filed yet, ready to paste</summary>

**Title:** Classify "insufficient privilege" and "connection lost" in `Caqti.Error.cause`

`Caqti.Error.cause` lets applications react to a failed request without matching on driver-specific messages, but it
currently covers integrity constraint violations and insufficient resources only. Two other classes come up in every
pooling layer we've built on Caqti 3, and today they can only be detected by linking each driver and matching its
private message constructors:

1. **Insufficient privilege**: the server refused the statement because the user lacks a grant. This matters when an
   application connects as several database users with different grants (e.g. a read-only user for queries and a
   writing user for commands): the error is a configuration problem, not a data problem, and should be reported as
   such.

2. **Connection lost**: the statement failed because the connection is gone (server restart, idle timeout, killed
   session). A pool on top of Caqti has to drop and reconnect in this case, but must *not* do so for a constraint
   violation or a syntax error.

#### What we do today

```ocaml
(* MariaDB *)
match msg with
| Caqti_driver_mariadb.Error_msg { errno; _ } ->
  (errno >= 2000 && errno < 3000) || List.mem errno [ 1053; 1927; 4031 ]   (* lost *)
  (* or *) List.mem errno [ 1044; 1142; 1143; 1227; 1370 ]                  (* privilege *)

(* PostgreSQL *)
match msg with
| Caqti_driver_postgresql.Result_error_msg { sqlstate; _ } ->
  String.starts_with ~prefix:"08" sqlstate || List.mem sqlstate [ "57P01"; "57P02"; "57P03" ]
  (* or *) sqlstate = "42501"
| Caqti_driver_postgresql.Connection_error_msg { connection_status; _ } -> connection_status = Bad
```

This forces a library that is otherwise driver-agnostic to ship one package per driver only to read errors; the SQL
itself can already be made dialect-aware with `Caqti.Template.Request.create`.

#### Proposal

Extend `cause` with two cases, following the existing `__don't_match` convention so the change is source
compatible:

```ocaml
type access_violation = [
  | `Insufficient_privilege
  | `Access_violation__don't_match
]

type connection_failure = [
  | `Connection_lost
  | `Connection_failure__don't_match
]

type cause = [
  | integrity_constraint_violation
  | insufficient_resources
  | access_violation
  | connection_failure
  | `Unspecified__don't_match
]
```

Suggested mappings:

| Cause                    | MariaDB / MySQL errno                                | PostgreSQL                                   | SQLite3                       |
|--------------------------|------------------------------------------------------|----------------------------------------------|-------------------------------|
| `Insufficient_privilege` | 1044, 1142, 1143, 1227, 1370                         | SQLSTATE 42501                               | `SQLITE_AUTH` / `SQLITE_PERM` |
| `Connection_lost`        | 2006, 2013, 2055 (client); 1053, 1927, 4031 (server) | SQLSTATE class 08, 57P01–57P03; status `Bad` | —                             |

For the connection case a predicate may fit better (`Caqti.Error.is_connection_lost : [< t] -> bool`), since some
drivers report it outside `Request_failed` / `Response_failed`. Happy to adjust to whatever suits Caqti's design.

We'd be glad to send a PR for the MariaDB and PostgreSQL drivers if this direction is acceptable.

</details>
