# BloodRecord

BloodRecord is an experimental, Rails-inspired ORM prototype for Blood 0.0.25. It is **not yet a clone of Active Record**. Blood and its SQL adapters are pre-alpha. The sections below describe the current API and its limitations; they are not a promise of Rails compatibility.

**Why this project exists:** BloodRecord is an experiment to explore Blood's capabilities and to find out how a complete library or framework could be ported to the language. It rebuilds the core of a framework of known shape — Rails' Active Record — in Blood: models, validation, queries, associations, callbacks, timestamps, optimistic locking, and migrations with a checksummed ledger. The goal is not Rails parity; it is a working reference for a port of this size, recording what maps naturally (the SQL layer, the table DSL, the migration ledger), what needs redesign (declarative validation, callback composition), and what is impossible without runtime reflection (STI, dynamic finders). Every gap found is listed in the [coverage table](#active-record-basics-coverage).

**How to read this README:** if you are new, follow the [Quick start](#quick-start) and then the feature sections in order — each one adds a capability to the same running example, step by step. The [Active Record Basics coverage](#active-record-basics-coverage) table, the [benchmark](#file-backed-sqlite-workload-benchmark) and the [SQLite C backend notes](#possible-sqlite-c-backend-feasibility-notes) are reference material. Every code example is verified: it compiles and passes in the test suite, which runs it against in-memory SQLite; the `assert` lines show the expected results.

## Contents

- [Setup and verification](#setup-and-verification)
- [Quick start](#quick-start)
- [Using BloodRecord as a dependency](#using-bloodrecord-as-a-dependency)
- [Models and persistence](#models-and-persistence)
- [Save paths](#save-paths)
- [Timestamps](#timestamps)
- [Validation](#validation)
- [Queries](#queries)
- [Associations](#associations)
- [Optimistic locking](#optimistic-locking)
- [Callbacks](#callbacks)
- [Schema and migrations](#schema-and-migrations)
- [Migration files and commands](#migration-files-and-commands)
- [Active Record Basics coverage](#active-record-basics-coverage)
- [File-backed SQLite workload benchmark](#file-backed-sqlite-workload-benchmark)
- [Possible SQLite C backend (feasibility notes)](#possible-sqlite-c-backend-feasibility-notes)
- [License](#license)

## Setup and verification

Install Blood 0.0.25 and Clang 16 or newer, then run:

```sh
blood pkg lock
blood check
blood test --engine native
blood lint
```

On this workstation, Blood 0.0.25 is also available at `.blood/toolchain/blood`; add `$PWD/.blood/toolchain` to `PATH` while in the project directory to use the commands above. The local toolchain and official Blood skill in `.blood/skills/blood` are ignored by Git and must be installed separately on other machines.

The package depends on Blood's `sql` and `sql.sqlite`. Tests use in-memory SQLite. The suite has been run on macOS arm64 with Blood 0.0.25 and Clang. PostgreSQL has not been tested in this project.

## Quick start

This walkthrough builds a small blog feature step by step — the same `Article` example the rest of the guide extends. Follow the steps in order.

### Step 1 — Create the table

Create the table with the block DSL — the analog of a Rails `create_table` migration block. The closure receives a builder; each helper adds a column, and passing `false` as the second argument makes it `NOT NULL`:

```blood
create_table("articles", |t| {
    t.id()
    t.string("title", false)
    t.text("body", false)
    t.boolean("published", false)
})?
```

### Step 2 — Define the model

A model is a struct plus a `Model` implementation (validation + the insert and update queries) and, when it can be deleted, a `DeletableModel` implementation. There is no schema introspection — you declare the fields and the SQL explicitly. The `sql"..."` interpolator binds every value as a parameter, so the queries are injection-safe by construction.

```blood
@derive(sql.Table, Eq, Show)
@sql.Table(name: "articles")
pub struct Article {
    pub id: i64,
    pub title: str,
    pub body: str,
    pub published: bool,
}

impl Model for Article {
    fn validate(article: Article) -> Errors {
        let errors = Errors.new()
        errors.presence("title", article.title)
        errors.min_bytes("body", article.body, 1)
        errors
    }
    fn insert_query(article: Article) -> sql.Query {
        sql"INSERT INTO articles(id, title, body, published) VALUES(${article.id}, ${article.title}, ${article.body}, ${article.published})"
    }
    fn update_query(article: Article) -> sql.Query {
        sql"UPDATE articles SET title = ${article.title}, body = ${article.body}, published = ${article.published} WHERE id = ${article.id}"
    }
}

impl DeletableModel for Article {
    fn delete_query(article: Article) -> sql.Query {
        sql"DELETE FROM articles WHERE id = ${article.id}"
    }
}
```

### Step 3 — Create a record

`Record.new` starts in `.New` state. `save` validates, then inserts; `Saved(1)` reports one affected row and the record moves to `.Persisted`.

```blood
let article = Record.new(Article { id: 1, title: "Hello BloodRecord", body: "First post", published: false })
assert article.save()? is .Saved(1)
assert article.state() == .Persisted
```

### Step 4 — Read it back

`find` returns an `Option` — `.None` when the row is missing (unlike Rails `find`, which raises):

```blood
let found = find<Article>("articles", 1)?
if found is .Some(row) {
    assert row.title == "Hello BloodRecord"
    assert !row.published
} else { assert false }
```

### Step 5 — Update it

Mutate the fields on `record.value` and `save` again; the record's state selects the update query:

```blood
article.value.published = true
assert article.save()? is .Saved(1)
let reloaded = find<Article>("articles", 1)?
if reloaded is .Some(row) { assert row.published } else { assert false }
```

### Step 6 — Delete it

`delete` runs your `delete_query`; deleting exactly one row marks the record `.Destroyed`:

```blood
assert article.delete()? == 1
assert article.state() == .Destroyed
assert count("articles")? == 0
```

That is the whole CRUD loop. The sections that follow each add one capability to this same example: validation, queries, associations, timestamps, optimistic locking, callbacks, and migrations.

## Using BloodRecord as a dependency

To use BloodRecord in your own Blood project, add it as a Git dependency. The tool prints the exact `Dep` and `Grant` lines your manifest needs; paste them into `package.blood` and lock the tree:

```console
blood pkg add --name bloodrecord --caps Clock,Fs,Stdio,Env github:brusacco/BloodRecord@v0.2.0
```

```blood
// package.blood
Package {
    name: "myapp"
    version: "0.1.0"
    deps: [
        Dep { name: "bloodrecord", source: .Git { url: "https://github.com/brusacco/BloodRecord.git", tag: "v0.2.0" }, caps: [.Clock, .Fs, .Stdio, .Env] }
    ]
    grants: [
        Grant { via: ["bloodrecord", "sql"], caps: [.Clock] }
        Grant { via: ["bloodrecord", "sql.sqlite"], caps: [.Clock, .Fs, .Stdio] }
        Grant { via: ["bloodrecord", "sql.sqlite", "bsqlite"], caps: [.Clock, .Fs, .Stdio] }
    ]
}
```

Then `blood pkg lock` pins the tree (`bloodrecord`, `sql`, `sql.sqlite` and `bsqlite` — four verified dependencies) and `blood check` validates it. The `.Env` cap covers the generator program's argument reading (see [Migration files and commands](#migration-files-and-commands)); Blood checks a dependency's mains even when you never run them.

## Models and persistence

A model implements `Model`: its validation returns `Errors`; its insert and update functions build `sql.Query` values. Blood traits are pure, so database operations execute in BloodRecord, not inside the trait methods. Declare fields and SQL explicitly; there is no schema introspection. `model_identifier` converts ASCII names and dotted namespaces to snake case, and `table_name` adds common English plural endings and a small list of irregular words. This is not the full Rails inflector. `Relation.for_model` uses that convention; model table annotations remain explicit.

```blood
@derive(sql.Table, Eq, Show)
@sql.Table(name: "users")
pub struct User {
    pub id: i64,
    pub email: str,
}

impl bloodrecord.Model for User {
    fn validate(user: User) -> bloodrecord.Errors {
        let errors = bloodrecord.Errors.new()
        errors.presence("email", user.email)
        errors
    }
    fn insert_query(user: User) -> sql.Query {
        sql"INSERT INTO users(id, email) VALUES(${user.id}, ${user.email})"
    }
    fn update_query(user: User) -> sql.Query {
        sql"UPDATE users SET email = ${user.email} WHERE id = ${user.id}"
    }
}
```

Inside a `provide` scope supplying `sql.Db`, use `save(model, .New)` or `save(model, .Persisted)`. It returns `SaveResult.Invalid(errors)` without executing a write if validation fails, or `SaveResult.Saved(affected_rows)` when the query succeeds. Database errors propagate as `sql.Error`. `Saved(0)` does not mean a record was inserted or updated.

Alternatively, `Record.new(model)` begins in `.New` state, and `Record.persisted(model)` starts in `.Persisted`. `record.save()` selects the query based on that state and sets `.Persisted` after a write affecting exactly one row. `record.value` holds the model. Models implementing `DeletableModel` can use `record.delete()` to execute a caller-supplied delete query; exactly one deleted row marks the record `.Destroyed`, and saving or deleting a destroyed record fails. The query must target a unique row; it does not run callbacks. The ordinary `save()` does not retrieve generated IDs. The wrapper does not automatically restore its state if an enclosing transaction later rolls back. Reload or discard it after rollback.

For generated IDs, a model can also implement `ReturningModel` and `sql.Row`, and define `insert_returning` and `update_returning` queries with `RETURNING`. Call `record.save_returning()` to validate, execute the relevant query, replace the model with the returned row, and mark it persisted. An invalid model is returned as `ReturningResult.Invalid(errors)`; a database error or no returned row leaves the in-memory record unchanged. This operation does not invoke SQL callbacks and has not been verified against PostgreSQL.

**Transactions:** `save_returning` starts a write transaction and requires exactly one returned row; query and decoding failures cause a rollback. For nested transactions, provide the SQL package’s `sql.InTx` layer correctly. Discard or reload the wrapper after an outer rollback. The implementation is tested with SQLite; PostgreSQL requires integration tests.

Queries supplied by model authors must use bound values, a correctly scoped `WHERE` for updates, and a database unique constraint where uniqueness is required. BloodRecord does not inspect or restrict these queries. Directly calling the `sql.Table` CRUD methods bypasses BloodRecord validation.

## Save paths

BloodRecord offers nine save paths; each adds one capability to `save` (validate, then write, advancing the `Record` state only on a single-row write). They do not compose with each other — pick the one that covers your needs, or hand-roll the combination (Blood traits are pure, so a trait cannot declare the services a composed pipeline needs):

| Function | Adds | Zero-row write |
| --- | --- | --- |
| `save` | validation + write; `.New`/`.Persisted` dispatch | `.Saved(0)`, state unchanged |
| `save_unchecked` | skips validation | same as `save` |
| `save_bang` | fails `InvalidRecord` when invalid | same as `save` |
| `save_unique` | + database uniqueness check (advisory — see [Validation](#validation)) | same as `save` |
| `save_lifecycle` | + `LifecycleModel` hooks, model-threading, `CallbackAbort` → `.Invalid` on `"base"` | `.Saved(0)`, state unchanged |
| `save_with_callbacks` | + `SqlCallbacks` SQL hooks inside the write transaction | fails `Usage` |
| `save_timestamped` | + RFC3339 `created_at`/`updated_at` from the Clock | `.Saved(0)`, value and state unchanged |
| `save_locked` | + optimistic `lock_version` check (`.Stale` on a lost update) | `.Stale` for persisted records; inserts skip the check |
| `save_returning` | + `RETURNING` refresh of the record from the written row | multi-row returns roll back |

The zero-row column is the one place the paths disagree: the plain and lifecycle paths tolerate a zero-row write (e.g. an update whose `WHERE` matches nothing) and simply do not advance state, while the transactional SQL-hook paths treat it as a `Usage` error because their hooks assume the row existed. Deletes differ too: `Record.delete` returns the affected count and marks the record destroyed only for one row, while `destroy_lifecycle`, `Record.destroy` and `destroy_with_dependents` fail `Usage` unless exactly one row is deleted.

## Timestamps

Add `created_at`/`updated_at` to the example. The model gains two `TEXT` fields and supplies them in its queries; then implement one method — `TimestampedModel.with_timestamps` — and call `save_timestamped()` instead of `save()`.

The full model, the same shape as `Article` plus the two new columns:

```blood
@derive(sql.Table, Eq, Show)
@sql.Table(name: "timed_articles")
pub struct TimedArticle {
    pub id: i64,
    pub title: str,
    pub created_at: str,
    pub updated_at: str,
}

impl Model for TimedArticle {
    fn validate(article: TimedArticle) -> Errors {
        let errors = Errors.new()
        errors.presence("title", article.title)
        errors
    }
    fn insert_query(article: TimedArticle) -> sql.Query {
        sql"INSERT INTO timed_articles(id, title, created_at, updated_at) VALUES(${article.id}, ${article.title}, ${article.created_at}, ${article.updated_at})"
    }
    fn update_query(article: TimedArticle) -> sql.Query {
        sql"UPDATE timed_articles SET title = ${article.title}, updated_at = ${article.updated_at} WHERE id = ${article.id}"
    }
}
```

The feature itself is one method. `save_timestamped()` reads the UTC wall clock from `std.sys.Clock` (`Clock.Fixed` in tests, `Clock.Live` in apps), formats it as RFC3339, and invokes this before validation and persistence:

```blood
impl TimestampedModel for TimedArticle {
    fn with_timestamps(article: TimedArticle, now: str, is_new: bool) -> TimedArticle {
        TimedArticle {
            id: article.id,
            title: article.title.clone(),
            created_at: if is_new { now.clone() } else { article.created_at.clone() },
            updated_at: now.clone(),
        }
    }
}

let record = Record.new(TimedArticle { id: 1, title: "Hello", created_at: "", updated_at: "" })
assert record.save_timestamped()? is .Saved(1)
assert !record.value.created_at.is_empty()
assert record.value.created_at == record.value.updated_at
let created = record.value.created_at.clone()
record.value.title = "Updated"
assert record.save_timestamped()? is .Saved(1)
assert record.value.created_at == created   // created_at survives the update
```

This is opt-in and does not run the SQL callback path. The record value and state change only after a successful write affecting exactly one row; as always, reload or discard the wrapper if an outer transaction rolls back.

## Validation

Validation is plain code: accumulate field errors inside `Model.validate` with `Errors.new()` and its helpers. There are no declarative macros — Rails' `validates :field, ...` needs runtime reflection to discover fields, which Blood lacks. The helpers come in groups:

- **Presence / blank:** `presence`, `absence`, `acceptance`, `confirmation`
- **Length** (counts UTF-8 **bytes**, not characters): `min_bytes`, `max_bytes`, `length_is`
- **Numericality** (typed `i64`, so a typed integer field is always numeric by construction; `in_range` is inclusive): `in_range`, `greater_than`, `greater_than_or_equal_to`, `less_than`, `less_than_or_equal_to`, `equal_to`, `other_than`, `odd`, `even`
- **Format:** `format` takes a caller-supplied predicate closure (`|str| -> bool`) plus a message — Blood has no regex in its standard library, so you write the pattern check yourself
- **Set membership:** `inclusion` / `exclusion`, generic over any `std.Eq` type (`str`, integers, …)
- **Inspect / reset:** `add` (a custom message), `is_empty`, `count`, `all`, `full_messages` (renders `"field message"` for display), `field_errors` (one field's messages, Rails' `errors[:field]`), `clear`

Any helper's message can be replaced by calling `add` directly. Validation runs automatically only through BloodRecord `save` or `Record.save`, and validation errors are not attached to the underlying model.

Rails' declarative `validates :field, ...` macros need runtime reflection to discover fields, which Blood lacks; the BloodRecord equivalent is calling these helpers explicitly inside `Model.validate`, which is also where custom validations (`validate :method`) and conditional validations (`:if`/`:unless` — plain `if` statements) live. Rails' `:allow_nil`/`:allow_blank` options map to guarding the helper call on the model value (typed Blood fields are non-null by default; use `Option<str>` fields or an `if !value.is_empty()` guard). The `:on` create/update contexts and `validates_associated` are not implementable: the pure `Model.validate` trait receives no persistence state and there is no association reflection.

Uniqueness needs the database, so it lives outside the pure `Model` trait: `validate_unique(table, rules, errors)` runs one `COUNT` per `UniqueRule { column, value, exclude_column, exclude_id, scopes }` and adds `"has already been taken"` per violated rule; `save_unique(model, state, table, rules)` validates, checks uniqueness, and writes in one call. Pass `.None` for `exclude_id` when inserting and the row's own key when updating; `exclude_column` names the column the exclusion predicate targets — `"id"` unless the primary key is named otherwise. `scopes` is a list of `UniqueScope { column, value }` pairs narrowing the check to matching rows — the analog of `uniqueness: { scope: }`. The check and the write are not in one transaction: under concurrent inserts two writers can both pass the check (the same race Rails has), so the durable guard is a database `UNIQUE` index — declare one with `TableBuilder.column(..., unique: true, ...)` or `index_sql(..., unique: true, ...)`; `validate_unique` is advisory friendliness on top. Case-insensitive uniqueness (`case_sensitive: false`) is not implemented; SQLite's `=` is case-sensitive for text.

`Record.save_bang()` is the analog of Rails' `save!`: it fails with `InvalidRecord { errors }` instead of returning `.Invalid`, so `try`/`catch` around it surfaces validation failures as errors. `insert(model)` writes a row without running validations. `insert_all(table, cols, rows, encode)` bulk-inserts rows in one or a few statements (chunked, transactional on SQLite) through an infallible encoder closure; for fallible value conversion call `sql.insert_many` directly.

```blood
// Accumulate errors inside Model.validate
let article = Article { id: 1, title: "", body: "ab", published: false }
let errors = Errors.new()
errors.presence("title", article.title)
errors.min_bytes("body", article.body, 10)
errors.in_range("rating", 7, 1, 5)
errors.format("email", "no", |v: str| -> bool { v.len() > 3 }, "must be longer than 3 characters")
assert errors.count() == 4
let messages = errors.full_messages()
assert messages[0] == "title must be present"
assert messages[3] == "email must be longer than 3 characters"

// save_bang (here with the User model from the Models section) surfaces validation as an error
let rec = Record.new(User { id: 2, email: "" })
let is_email_error: bool = try {
    let _ = rec.save_bang()?
    false
} catch {
    InvalidRecord { errors: saved } => saved.count() == 1,
    _ => ?,
}
assert is_email_error
assert rec.state() == .New          // an invalid save changes nothing
rec.value.email = "ada@example.com"
assert rec.save_bang()? == 1
assert rec.state() == .Persisted
```

## Queries

The standalone helpers are `find<T>(table, id)`, `find_required<T>(table, key, id)`, `take<T>(table)`, `find_by_key<T>(table, key, id)`, `find_by_text<T>(table, column, value)`, `find_by<T>(table, filters)` (the first row matching every `Assign { column, value }` pair, AND-combined — the analog of `find_by(hash)`; an empty list behaves like `take`), `all<T>(table)`, `count(table)`, `first<T>(table)`, `last<T>(table)`, and `where_text<T>(table, column, value)`. `find` returns `None` when missing, unlike Rails `find`. `first` and `last` order by an `id` column; the generic `find` uses an integer `id`. `find_by_key` supports an explicitly named integer key.

`Relation` provides composable filters on a mutable query object:

```blood
let relation = bloodrecord.Relation.new("users")
relation.where_text("email", "ada@example.com")
relation.where_int("id", 1)
relation.order_desc("id")
relation.limit(10)
let users = relation.all<User>()?
```

Filters combine with AND. Beyond equality (`where_text`/`where_int`), relations support `where_null`/`where_not_null` (null checks), `where_ne`, `where_gt`, `where_ge`, `where_lt`, `where_le`, `where_like`, `where_in`, `where_not_in`, and `where_any` (an OR group of `sql.Query` predicates, AND-combined with the other filters — build the predicates with the `sql` clause helpers such as `sql.eq`/`sql.gt`).

A few things to keep in mind:

- **The methods mutate the relation** — they do not implement Rails' immutable chainable API — and results load eagerly.
- **Order clauses follow insertion order**; a negative limit fails with `sql.Error.Usage`.
- **Values are bound and identifiers validated** by `sql.ident`.
- **Generic comparison values need an explicit type at the call site** (for example an `i64` suffix on literals) — Blood does not infer literal types for generic parameters.
- `count()` and `exists()` respect filters and the limit; **ordering affects neither** — count emits a direct `COUNT(*)` unless a limit or offset forces the subquery, and exists stops at the first row with `SELECT 1 ... LIMIT 1`.

Relations also support:

- `where_between(column, low, high)` — an inclusive range, the analog of `where(age: 20..30)`
- `offset(count)` — the analog of `offset`/`skip`. Portable SQL requires a limit next to an offset: a bare offset fails with `sql.Error.Usage` (several engines refuse `OFFSET` without `LIMIT`), and negative limits or offsets fail the same way
- `Relation.pluck<T>(relation, column)` — loads one column as a typed `Vec<T>` (the analog of `pluck`; an `ids` list is a pluck of the id column), honoring ordering, limit and offset
- Calculations — `Relation.sum<T>`, `Relation.average<T>`, `Relation.minimum<T>` and `Relation.maximum<T>` — aggregate the filtered set, ignore ordering and limits, and return `.None` for an empty set where Rails returns `0`/`0.0`

Common patterns on the same shape of table (seeded here with 25 rows: `id` 1..=25, `email` `"user"`, `age = id`):

```blood
// Pagination: second page of 10, newest first (offset requires limit)
let page = Relation.new("users")
page.order_desc("id")
page.limit(10)
page.offset(10)
let page_rows = page.all<User>()?
assert page_rows[0].id == 15

// One typed column, honoring ordering and limit
let ages = Relation.new("users")
ages.order_asc("id")
ages.limit(3)
let picked = ages.pluck<i64>("age")?
assert picked[0] == 1

// Aggregates over the filtered set; .None when nothing matches
let seniors = Relation.new("users")
seniors.where_gt("age", 20i64)
let total = Relation.sum<i64>(seniors, "age")?
if total is .Some(value) { assert value == 115 } else { assert false }
let mean = Relation.average<f64>(seniors, "age")?
if mean is .Some(value) { assert value == 23.0 } else { assert false }

// find_by: first row matching every column/value pair, AND-combined
let filters: Vec<Assign> = [
    Assign { column: "email", value: sql.text("user") },
    Assign { column: "age", value: sql.int(5) },
]
let matched = find_by<User>("users", filters)?
if matched is .Some(row) { assert row.id == 5 } else { assert false }

// Bulk update: one statement over the filtered set
let scope = Relation.new("users")
scope.where_int("id", 1)
assert scope.update_all_text("email", "ada@example.com")? == 1
```

`delete_by_key(table, key, id)` executes a direct scoped delete and returns affected rows. `Relation.delete_all()`, `Relation.update_all_text(column, value)`, and `Relation.update_all(assigns)` modify all rows matching the relation filters; `Assign { column, value }` carries a bound `sql.Val`, so several columns update in one statement. `Relation.delete_query()` exposes the scoped `DELETE` for composition inside `sql.tx_write`. Bulk writes reject relations without filters and reject ordering or limits; they do not run validation, callbacks or dependent handling. A generic `update(hash)`-style attribute update is impossible without reflection: mutate fields and `save`, or use `update_all` for bulk sets.

Mapping of the [Query Interface guide](https://guides.rubyonrails.org/active_record_querying.html):

| Rails | BloodRecord |
| --- | --- |
| `find(id)` / `find_by(id)` | `find<T>(table, id)` — `.None` when missing |
| `find_by(hash)` / `find_by!` | `find_by<T>(table, [Assign])` — `.None` when missing; `find_required<T>` is the failing single-key variant |
| `take` / `first` / `last` | `take<T>` / `first<T>` / `last<T>` |
| Dynamic finders (`find_by_email`) | Impossible without reflection; use `find_by_text` / `find_by_key` / `find_by` |
| `find_by_sql` / `select_all` | `sql"..."query_as<T>()?` — the interpolator binds parameters, so this is the safe form |
| `pluck` / `pick` / `ids` | `Relation.pluck<T>(relation, column)`; `pick` = pluck with `limit(1)` and take the first |
| `exists?` / `any?` / `many?` | `relation.exists()` and `count()` comparisons |
| `find_each` / `find_in_batches` | No dedicated helper; loop with `offset` + `limit`, or keyset pagination (`where_gt(id, cursor)` + `order_asc(id)`) |
| `where` string conditions with binds | The `sql"..."` interpolator with `$param` — safer than string interpolation by construction |
| `where.not` | No generic NOT clause in the `sql` package; use the negation predicates (`where_ne`, `where_not_in`, `where_not_null`) or `sql.unsafe_raw` for arbitrary negations |
| `where(range)` | `where_between(column, low, high)` (inclusive); beginless/endless/exclusive ranges = chained comparisons |
| `order` / `limit` / `offset` | `order_asc` / `order_desc` (chainable), `limit(n)`, `offset(n)` — offset requires limit |
| `select` (partial columns) | Impossible without a projection clause; `pluck` covers one column, several columns = a custom `sql.Row` struct over raw SQL |
| `group` / `having` | No GROUP BY clause in the `sql` package; the tested pattern is raw SQL + a `sql.Row` struct (`sql"SELECT user_id, COUNT(*) AS total FROM posts GROUP BY user_id".query_as<PostCount>()?`) |
| `count` / `average` / `minimum` / `maximum` / `sum` | `relation.count()` and `Relation.average` / `Relation.minimum` / `Relation.maximum` / `Relation.sum` |
| Scopes (lambdas, defaults, merging) | A function returning a `Relation` is a scope — `has_many` uses exactly this pattern; there is no scope registry and no clause merging |
| `unscope` / `reorder` / `rewhere` / `only` / `except` | Impossible without reflection; relations are values, so build the desired relation from scratch |
| Null relation / `readonly` / `strict_loading` | No such concept |
| Optimistic locking | `LockableModel` + `save_locked` (see Optimistic locking below) |
| Pessimistic locking (`lock`) | Impossible — SQLite has no row-level locks |
| `joins` / `left_outer_joins` / `where.associated` / `where.missing` | `through` covers join-table fetching; arbitrary joins = raw SQL with a `sql.Row` struct |
| `preload` / `includes` (anti-N+1) | `preload_has_many` (see Associations) |
| `eager_load` | Raw SQL with a JOIN, decoded with `query_as` |
| Enums | No Rails-style enum registry; Blood's native `enum` plus explicit `FromVal`/`ToVal` implementations is the path (models write explicit queries anyway) |
| `explain` | No dedicated support |
| Query cache | None |
| Lazy evaluation | Same semantics: a `Relation` is lazy until `.all()`, `.count()` or `.exists()` |

## Associations

Blood has no runtime reflection, so associations are never declared on a model — they are explicit helpers that take table and column names. Each helper maps to a Rails association form; all keys are explicit integer keys.

At the rawest level, `related<T>(table, foreign_key, id)` fetches matching rows and `related_one<T>(...)` returns an optional row or a decode error if more than one matches; the helpers below build on the same explicit-key idea.

| Rails | BloodRecord |
| --- | --- |
| `belongs_to :author` (presence required) | `belongs_to_required<T>(table, primary_key, foreign_id)` — fails when the parent row is missing |
| `belongs_to :author, optional: true` | `belongs_to<T>(table, primary_key, optional_id: Option<i64>)` — `.None` resolves to `.None` |
| `has_many :books` | `has_many(table, foreign_key, id)` → `Relation`: chain with every `Relation` operator (`where_text`, `where_gt`, `where_like`, `where_in`, `order_asc/desc`, `limit`, `where_any`…), so association scopes and `collection.where` chain naturally; `Relation.count`/`exists`/`all` cover `size`/`exists?` |
| `has_one :account` | `has_one<T>(table, foreign_key, id)` → `Option<T>` |
| `has_many :through` / `has_and_belongs_to_many` | `through<T>(table, target_key, join_table, join_target_key, join_owner_key, owner_id)` → `Vec<T>`; create the join table with `create_join_table(first, second, table_name)` |
| `has_one :through` | `has_one_through<T>(...)` — same join shape, limited to one row |
| polymorphic `has_many` (`as: :commentable`) | `polymorphic_has_many(table, type_column, id_column, type_value, owner_id)` → `Relation`; `polymorphic_has_one<T>(...)` → `Option<T>`. Schema side: `TableBuilder.polymorphic_references(name)` adds `<name>_type` + `<name>_id` |
| `dependent: :destroy` | `destroy_with_dependents(record, dependents)` — bulk-deletes each scoped `Relation` then the parent, in one transaction (no per-child validation or callbacks) |
| `dependent: :nullify`, `collection.delete`, `collection.clear` | `nullify(relation, foreign_key)` — sets the foreign key to NULL across a filtered relation |
| `preload` (anti-N+1) | `preload_has_many(table, foreign_key, parent_ids, key_of)` — one batched query, `Map` from parent key to children |
| `foreign_key: true`, `index: true` | `TableBuilder.references(name, ref_table)` (foreign keys are enforced by bsqlite — an orphan insert fails) and `add_reference` (column + index on existing tables) |
| self joins | the same helpers with the same table on both sides |

Add a `comments` table and a `Comment` model to the blog — the same shape as `Article`:

```blood
create_table("comments", |t| {
    t.id()
    t.references("article", "articles", false) // article_id INTEGER NOT NULL REFERENCES articles(id)
    t.text("body", false)
})?

@derive(sql.Table, Eq, Show)
@sql.Table(name: "comments")
pub struct Comment {
    pub id: i64,
    pub article_id: i64,
    pub body: str,
}

impl Model for Comment {
    fn validate(comment: Comment) -> Errors {
        let errors = Errors.new()
        errors.presence("body", comment.body)
        errors
    }
    fn insert_query(comment: Comment) -> sql.Query {
        sql"INSERT INTO comments(id, article_id, body) VALUES(${comment.id}, ${comment.article_id}, ${comment.body})"
    }
    fn update_query(comment: Comment) -> sql.Query {
        sql"UPDATE comments SET body = ${comment.body} WHERE id = ${comment.id}"
    }
}

impl DeletableModel for Comment {
    fn delete_query(comment: Comment) -> sql.Query {
        sql"DELETE FROM comments WHERE id = ${comment.id}"
    }
}
```

With an article and two comments seeded, the helpers do the work — `has_many` returns a `Relation` you keep chaining, `belongs_to_required` fetches the parent, and `destroy_with_dependents` removes children and parent in one transaction:

```blood
let _ = Article.insert(Article { id: 1, title: "Hello", body: "First post", published: true })?
let _ = Comment.insert(Comment { id: 1, article_id: 1, body: "Nice" })?
let _ = Comment.insert(Comment { id: 2, article_id: 1, body: "Thanks" })?

// has_many: a Relation you can keep chaining
let comments = has_many("comments", "article_id", 1)
comments.order_asc("id")
let all_comments = comments.all<Comment>()?
assert all_comments.len() == 2

// belongs_to: the parent of one child, explicit foreign key
let article = belongs_to_required<Article>("articles", "id", all_comments[0].article_id)?
assert article.title == "Hello"

// dependent: :destroy — children and parent in one transaction
let record = Record.persisted(article)
assert destroy_with_dependents(mut record, [has_many("comments", "article_id", 1)])? == 1
assert count("comments")? == 0
assert count("articles")? == 0
```

Not implementable in Blood, by the reflection/lifecycle limits documented elsewhere:

- The declarative macros themselves (`has_many :books` generating methods)
- `inverse_of` — no inverse resolution; you always pass the foreign key explicitly
- Association caching with `reload_`/`reset_` — nothing is cached; every helper call queries
- `counter_cache` — cannot set the counter field without reflection
- `autosave` / `accept_nested_attributes` — no reflection or mass assignment
- `touch:` — no `touch`; use `save_timestamped`
- Association callbacks — the model-side `LifecycleModel`/`SqlCallbacks` cover the record's own lifecycle
- `collection=` / `collection_singular_ids=` assignment and `build_`/`create_` on associations — construct the child struct explicitly and save it
- Single Table Inheritance and delegated types — no struct inheritance or reflection; a discriminator column plus explicit queries is the workaround

## Optimistic locking

To detect lost updates, add a `lock_version` field to the model. The `update_query` must bump it (`lock_version = <current> + 1`) and scope its `WHERE` with `lock_version = <current>`; then implement `LockableModel` and call `save_locked()`.

The full model — note how the `update_query` scopes its `WHERE` with the current version:

```blood
@derive(sql.Table, Eq, Show)
@sql.Table(name: "locked_articles")
pub struct LockedArticle {
    pub id: i64,
    pub title: str,
    pub lock_version: i64,
}

impl Model for LockedArticle {
    fn validate(article: LockedArticle) -> Errors {
        let errors = Errors.new()
        errors.presence("title", article.title)
        errors
    }
    fn insert_query(article: LockedArticle) -> sql.Query {
        sql"INSERT INTO locked_articles(id, title, lock_version) VALUES(${article.id}, ${article.title}, ${article.lock_version})"
    }
    fn update_query(article: LockedArticle) -> sql.Query {
        sql"UPDATE locked_articles SET title = ${article.title}, lock_version = ${article.lock_version} + 1 WHERE id = ${article.id} AND lock_version = ${article.lock_version}"
    }
}

impl LockableModel for LockedArticle {
    fn lock_version(article: LockedArticle) -> i64 { article.lock_version }
    fn with_bumped_lock(article: LockedArticle) -> LockedArticle {
        LockedArticle { id: article.id, title: article.title.clone(), lock_version: article.lock_version + 1 }
    }
}
```

`save_locked()` validates, then updates only while the row still matches the in-memory version. Zero matching rows means another writer got there first: the result is `.Stale` and nothing is written. On success the in-memory version is bumped; new records insert normally.

```blood
let record = Record.new(LockedArticle { id: 1, title: "v0", lock_version: 0 })
assert record.save_locked()? is .Saved
record.value.title = "v1"
assert record.save_locked()? is .Saved
assert record.value.lock_version == 1        // the in-memory version is bumped

// Another writer updated the row in the meantime
let _ = sql"UPDATE locked_articles SET title = 'someone else', lock_version = 2 WHERE id = 1".exec()?
assert record.save_locked()? is .Stale      // nothing was written
assert sql"SELECT title FROM locked_articles WHERE id = 1".scalar<str>()? == "someone else"
```

There is no automatic schema or query generation for the lock column; the model author owns both the query and the field.

## Callbacks

A model can implement `LifecycleModel` to hook into the Rails save/destroy lifecycle. Every hook has a default no-op body, so implement only the ones you need. A hook receives the model as a read view and returns `Option<Self>`: `.None` means unchanged, `.Some(copy)` replaces the model. `save_lifecycle` / `Record.save_lifecycle()` thread the returned copies through the write in Rails' order — `before_validation` → validate → `after_validation` → `before_save` → (`before_create`/insert/`after_create` or `before_update`/update/`after_update`) → `after_save` — and adopt the final model back into the record. `destroy_lifecycle` / `Record.destroy_lifecycle()` run `before_destroy` → delete → `after_destroy`.

Here is a model that trims the title before validation and refuses a forbidden title in `before_save`. The `Model` impl is the same shape as `Article`, just on its own table:

```blood
@derive(sql.Table, Eq, Show)
@sql.Table(name: "callback_articles")
pub struct CallbackArticle {
    pub id: i64,
    pub title: str,
    pub body: str,
    pub published: bool,
}

impl Model for CallbackArticle {
    fn validate(article: CallbackArticle) -> Errors {
        let errors = Errors.new()
        errors.presence("title", article.title)
        errors
    }
    fn insert_query(article: CallbackArticle) -> sql.Query {
        sql"INSERT INTO callback_articles(id, title, body, published) VALUES(${article.id}, ${article.title}, ${article.body}, ${article.published})"
    }
    fn update_query(article: CallbackArticle) -> sql.Query {
        sql"UPDATE callback_articles SET title = ${article.title}, body = ${article.body}, published = ${article.published} WHERE id = ${article.id}"
    }
}

impl LifecycleModel for CallbackArticle {
    fn before_validation(model: CallbackArticle) -> Option<Self> fails { CallbackAbort } {
        .Some(CallbackArticle { id: model.id, title: model.title.trim(), body: model.body.clone(), published: model.published })
    }
    fn before_save(model: CallbackArticle) -> Option<Self> fails { CallbackAbort } {
        if model.title == "forbidden" { fail CallbackAbort { message: "title is not allowed" } }
        .None
    }
}
```

To halt an operation from a `before_*` hook — Rails' `throw :abort` — `fail CallbackAbort { message }`: on save it becomes `.Invalid` with the message on the `"base"` field and nothing is written; on destroy it propagates as an error and the row survives. The `Record` wrappers only borrow the record's value, so an aborted or invalid save leaves it untouched and still usable. `after_*` hooks cannot abort (the write or delete has already happened). Conditional callbacks (`:if`/`:unless`) are plain `if` statements inside the hook body; multiple conditions compose with `&&`.

```blood
let record = Record.new(CallbackArticle { id: 1, title: "  Hello  ", body: "First post", published: false })
assert record.save_lifecycle()? is .Saved(1)
assert record.value.title == "Hello"        // the hook's copy was adopted

record.value.title = "forbidden"
let outcome = record.save_lifecycle()?
if outcome is .Invalid(errors) {
    assert errors.field_errors("base").len() == 1   // the abort message lands on "base"
} else { assert false }
assert count("callback_articles")? == 1      // nothing new was written
```

Hooks are pure functions of the model — Blood traits cannot declare `needs` — so they cannot touch the database; this mirrors Rails' own guidance to avoid side effects inside callbacks. For SQL statements around the write, implement `SqlCallbacks.before_save` / `SqlCallbacks.after_save` returning ordered lists of `sql.Query`: `save_with_callbacks(model, state)` validates first and executes the before queries, write, and after queries in a single write transaction, rolling back on any failure or on a row count other than one. `Record.save_with_callbacks` updates the record state on success. `SqlDestroyCallbacks` with `Record.destroy()` does the same for deletion. Ordinary `save`, bulk operations and direct `sql.Table` operations invoke no hooks. For nested transactions the caller must correctly bind the SQL package's `sql.InTx`; see the SQL package documentation.

Not implementable in Blood, by the same reflection/lifecycle limits as elsewhere:

- `around_save` / `around_create` / `around_update` / `around_destroy` — no `yield` chaining; compose manually (do the pre-work, call the inner save, do the post-work)
- `after_initialize` and `after_find` — struct literals and generic finders have no hook points; call a normalizing function after construction or find
- `after_touch` — no `touch`; use `save_timestamped`
- `after_commit` / `after_rollback` — the SQL package commits inside `tx_write` with no post-commit registry; `SqlCallbacks` after-hooks run inside the transaction, the closest available semantics
- Association callbacks and cascading — no association reflection; `destroy_with_dependents` cascades explicitly
- `ActiveRecord::Suppressor` — no dynamic suppression registry

## Schema and migrations

`create_model_table_sql<T: sql.Table>(dialect)` renders DDL using Blood SQL metadata. `create_model_table<T: sql.Table>()` executes it using the active `sql.Db` dialect; it does not register a migration. DDL generated for SQLite and PostgreSQL is checked by tests, but only SQLite has been executed against a live database here.

The main table DSL is a block — the analog of a Rails `create_table` migration block:

```blood
create_table("articles", |t| {
    t.id()                          // id INTEGER NOT NULL PRIMARY KEY
    t.string("title", false)        // TEXT NOT NULL — pass `false` for NOT NULL
    t.text("body", false)
    t.boolean("published", false)
    t.timestamps()                  // created_at, updated_at TEXT
})?
```

`create_table(name, block)` creates the table with the active dialect; `create_table_sql(name, block, dialect)` renders the same DDL as a string — use it to build a migration's `up` without writing SQL by hand. There is no reflection: every column is declared explicitly.

Under the hood the block drives a `TableBuilder`, which you can also build directly when you need `column(name, sql_type, nullable, unique, default_expr)` — the explicit escape hatch (`sql_type` and `default_expr` are trusted fragments emitted verbatim — never bound values):

```blood
let b = bloodrecord.TableBuilder.new("widgets")
b.id()
b.column("email", "TEXT", false, true, .None) // NOT NULL, UNIQUE
b.integer("user_id")
bloodrecord.create_built_table(b)?
```

Typed helpers exist for `string`/`text`, `integer`, `bigint`, `real`, and `boolean` (all take a `nullable` flag, defaulting to `true`), plus `timestamps`. `to_sql(dialect)` renders the statement with dialect-correct identifier quoting and fail-closed identifier validation, `create_built_table` executes it, and `index_sql`/`create_index` render and execute `CREATE [UNIQUE] INDEX`. None of this records a migration; call it from a migration's `up` or manage the ledger yourself.

`TableBuilder` also covers the association and key shapes of the Rails migration guide: `references(name, ref_table)` adds a `<name>_id INTEGER REFERENCES <ref_table>(id)` column (in SQLite a foreign key must be declared at table creation), `polymorphic_references(name)` adds `<name>_type TEXT` and `<name>_id INTEGER`, and `primary_key(cols)` declares a table-level composite primary key. `create_join_table(first, second, table_name)` renders and creates a HABTM join table with two NOT NULL `<table>_id` columns, named in lexical order unless `table_name` is given.

Schema changes on existing tables mirror the Rails `SchemaStatements` helpers that SQLite can express without a table rebuild: `add_column`, `remove_column`, `rename_table`, `rename_column`, `set_column_null` (the `change_column_null` analog, native to bsqlite), `remove_index`, and `add_reference` (column plus index, Rails' default). Each has a pure `*_sql(..., dialect)` renderer and a `needs { sql.Db }` executor; none records a migration. Changing a column's type or default, or dropping a foreign key, requires a 13-step table rebuild in SQLite and is not implemented — the documented workaround is a new table, `INSERT INTO ... SELECT`, drop, and rename, all of which exist as primitives.

`bloodrecord.migrate` delegates to `sql.migrate` and takes an ordered list of `sql.Migration` values:

```blood
let up = create_table_sql("users", |t| {
    t.id()
    t.string("email", false)
}, sql.Dialect.Sqlite)?
let migrations: Vec<sql.Migration> = [
    sql.Migration { version: 1, name: "create_users", up: up },
]
let applied = bloodrecord.migrate(migrations)?
```

The SQL package maintains a checksummed `schema_migrations` ledger and applies new versions in transactions. `rollback_created_table(migration, table)` can reverse the latest applied migration when dropping that table is its complete inverse. It checks the version and checksum and executes the drop and ledger deletion atomically. The caller is responsible for choosing the correct table and confirming that the migration has no other effects; the function does not infer these from SQL. Run only one migrator at a time.

For reversible migrations, `ReversibleMigration { version, name, up, down }` pairs an `up` script with a `down` statement list. `migrate_reversible(migrations)` applies them forward-only exactly like `migrate` (the ledger checksums `up`, like Rails). `rollback_last(migrations)` and `rollback_steps(migrations, steps)` revert the newest applied migrations: for each one they verify the stored `up` checksum, run the `down` statements, and delete the ledger row in one transaction — the analog of `db:rollback` and `db:rollback STEP=n`. `down` statements are trusted migration SQL (the same trust model as Rails' `execute`). Migration status is available through `applied_versions()` and `pending_versions(migrations)`, and `schema_dump()` reports the stored DDL of every user table and index from `sqlite_master` (SQLite-specific) — an honest dump of what the database holds, not a typed `schema.rb` reconstruction.

```blood
let up = create_table_sql("articles", |t| {
    t.id()
    t.string("title", false)
}, sql.Dialect.Sqlite)?
let down: Vec<str> = [drop_table_sql("articles", sql.Dialect.Sqlite)?]
let migrations: Vec<ReversibleMigration> = [
    ReversibleMigration { version: 1, name: "create_articles", up: up, down: down },
]
assert migrate_reversible(migrations)? == 1
add_column("articles", "published", "INTEGER", false, .None)?
let applied = applied_versions()?
assert applied.len() == 1
assert rollback_steps(migrations, 1u64)? == 1      // db:rollback STEP=1
let tables = sql"SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name = 'articles'".scalar<i64>()?
assert tables == 0
```

What the Rails guide offers that Blood cannot: the `change` method's automatic reversal and `reversible` blocks (BloodRecord migrations carry an explicit `down` instead), and `throw :abort` to cancel a revert (a failing `down` statement already rolls the transaction back). Column modifiers like `comment`, `collation`, `limit`, `precision`, and `scale` are MySQL/PostgreSQL features or no-ops in SQLite. Running specific migrations, multiple environments, and seed-data tooling are application concerns outside this library; data migrations are plain `up`/`execute` SQL.

## Migration files and commands

BloodRecord follows the Rails file convention: one migration per file under `db/migrate/`, named with the generation timestamp. Blood compiles the whole package — there is no dynamic migration loading like Ruby's — so a registry file lists the migrations explicitly, and your project ships a small `main` that runs them.

### Generating the files

The generator core is `generate(args)`, which writes `db/migrate/<timestamp>_create_<table>.blood` into the current directory — the analog of `rails generate model`. Wire it into a one-line `main` of your own project, in its own namespace so it coexists with the migrate command's `main`:

```blood
// gen.blood — run: blood run myapp.gen.main -- model Article title:string! body:text published:boolean article:references
namespace myapp.gen

pub fn main() needs { std.sys.Env, std.sys.Fs, std.sys.Stdio, std.sys.Clock } fails { std.sys.IoError, sql.Error } {
    bloodrecord.generate(std.os.args())?
}
```

The package also ships a `bloodrecord.main` program, but it only runs when bloodrecord is the build-root package (its own checkout or a workspace member); a dependency's `main` is not a runnable entry from an external package.

Pass `--namespace <ns>` to stamp a `namespace` header into the generated file — useful when the registry and command files live in another namespace; without it the file inherits the consuming package's namespace. The generator refuses to overwrite an existing file (`sql.Error.Usage`).

Column specs are `name:type`, with types `string`, `text`, `integer`, `bigint`, `real`, `boolean`, and `references` (adds `<name>_id` referencing the pluralized table); a trailing `!` makes the column `NOT NULL`. The model name is pluralized and snake-cased for the table (`Article` → `articles`), and the file version is the current UTC time as `YYYYMMDDHHMMSS` (`migration_version()` does this by hand if you prefer). The emitted file uses the block DSL and contains no hand-written SQL:

```blood
// db/migrate/20261228141900_create_articles.blood (generated; edit as needed)
pub fn create_articles_migration() -> bloodrecord.ReversibleMigration fails { sql.Error } {
    bloodrecord.ReversibleMigration {
        version: 20261228141900,
        name: "create_articles",
        up: bloodrecord.create_table_sql("articles", |t| {
            t.id()
            t.string("title", false)
            t.text("body")
            t.boolean("published")
            t.references("article", "articles")
        }, sql.Dialect.Sqlite)?,
        down: [bloodrecord.drop_table_sql("articles", .Sqlite)?],
    }
}
```

Generated files carry no `namespace` declaration and inherit your package's, so the registry can reference them directly.

### Registering and running them

```blood
// db/migrate/registry.blood
namespace myapp

pub fn migrations() -> Vec<bloodrecord.ReversibleMigration> fails { sql.Error } {
    let out: Vec<bloodrecord.ReversibleMigration> = []
    out.push(create_articles_migration()?)
    out
}
```

The database layer can only be wired in a `main` (or `test`) `provide` block, so the analog of `rails db:migrate` is a small program in your project. A file that declares a `main` needs an explicit namespace — that is how `blood run` finds the entry:

```blood
// db/migrate_cmd.blood
namespace myapp

pub fn main() needs { std.sys.Clock, std.sys.Fs } fails { sql.Error } {
    provide { std.sys.Clock.Live, std.sys.Stdio = std.sys.SystemStdio, sql.sqlite.Open("myapp.db", .{}) } {
        let n = bloodrecord.migrate_reversible(migrations())?
        std.sys.Stdio.eprintln("applied ${n} migration(s)")
    }
}
```

Run it with `blood run myapp.main`. Rollback (`db:rollback`) is the same shape calling `bloodrecord.rollback_last(migrations())?` or `rollback_steps(migrations, n)?`; `applied_versions()` and `pending_versions(migrations)` report status. Put each command in its own namespace file (`namespace myapp.tools` → `blood run myapp.tools.main`) to keep them apart.

The consuming project's `package.blood` needs the dependency and the capability grants — `.Env` covers the generator program's argument reading:

```blood
Package {
    name: "myapp"
    version: "0.1.0"
    deps: [
        Dep { name: "bloodrecord", source: .Git { url: "https://github.com/brusacco/BloodRecord.git", tag: "v0.2.0" }, caps: [.Clock, .Fs, .Stdio, .Env] }
    ]
    grants: [
        Grant { via: ["bloodrecord", "sql"], caps: [.Clock] }
        Grant { via: ["bloodrecord", "sql.sqlite"], caps: [.Clock, .Fs, .Stdio] }
        Grant { via: ["bloodrecord", "sql.sqlite", "bsqlite"], caps: [.Clock, .Fs, .Stdio] }
    ]
}
```

Models already live in files of your own — a Blood model is a struct in your package, so `app/models/article.blood` is just good organization, not a framework requirement. Unlike `rails generate model`, the generator writes the migration only; the model struct and its `Model` implementation stay hand-written, because BloodRecord models declare their queries explicitly.

## Active Record Basics coverage

| Feature | Current status |
| --- | --- |
| Typed models and explicit table names | Partial: `sql.Table` and `Model` |
| Naming, namespaces and inflection conventions | Partial: ASCII snake case and limited English pluralization |
| Configurable primary key | Explicit integer key for query helpers; `sql.Table` supports its own annotations |
| Object creation and persistence state | Partial: `Record`, opt-in generated ID retrieval and destroyed state |
| Create, read, update and delete | Partial: explicit model queries, SQL derive helpers and direct scoped delete |
| Filtering, ordering and limits | Partial: equality, comparison, inclusive ranges, LIKE, IN lists, OR groups, null checks, ordering, limit and offset, pluck and calculations; no partial select, group/having or dynamic finders |
| Bulk writes and deletes | Partial: filtered multi-column and text updates, deletes, bulk insert, without callbacks |
| Validations | Partial: presence/absence, acceptance, confirmation, byte length, range and numericality comparisons, format predicate, inclusion/exclusion, scoped uniqueness checks, `full_messages`, bang and unchecked save |
| Callbacks | Partial: `LifecycleModel` with the full Rails save/create/update/destroy order, model-threading hooks, `throw :abort` via `CallbackAbort`, plus opt-in SQL hooks within a transaction; no around/after_commit/association callbacks |
| Migrations | SQL migrations with checksummed ledger, reversible up/down with step rollback, migration status, schema dump, procedural table/index/ALTER DSL |
| Associations | Explicit helpers for belongs_to/has_one/has_many/through/has_one_through/polymorphic, nullify and dependent destroy, batched eager loading; no declarative associations, STI or delegated types |
| Timestamps | Partial: opt-in UTC timestamped saves through `TimestampedModel` |
| Optimistic locking | Partial: opt-in `lock_version` through `LockableModel` and `Record.save_locked` |
| STI, polymorphism, counter caches | Not implemented: impossible without runtime reflection or struct inheritance |

Tests cover model validation and state, basic CRUD, query parameter binding and identifier rejection, associations through helpers, relation filtering, and migration application. They do not establish full Rails parity or production readiness.

## File-backed SQLite workload benchmark

Measured on 2026-12-28 on macOS 15.4.1 arm64, Blood 0.0.25 and Apple Clang 17.0.0. **This original run used the default development mode (`--dev`, -O0); it does not represent optimized performance.** This is one local run, not a general throughput guarantee or a comparison with Rails. The database layer was Blood's `sql.sqlite.Open` (bsqlite), with its default WAL and `synchronous=NORMAL` configuration; no concurrent clients were used.

The data set contains 1,000 customers, 100 products and 1,000,000 orders. Every synthetic order references one customer and one product and has a quantity. An index was created on `orders.customer_id`. Customers and products were inserted using SQL; each order was validated and inserted through `bloodrecord.save(order, .New)` in **one transaction**, including its final commit. The benchmark does not use `Record.save`, callbacks, generated IDs or timestamped saves.

| Measurement | Result |
| --- | ---: |
| Create schema and seed customers/products | 0.109 s |
| Validate and insert 1,000,000 orders, including commit | 164.467 s |
| Mean insertion rate | 6,080 orders/s |
| 1,000 indexed `has_many(...).count()` queries | 6.916 s total |
| Mean time per count query | 6.916 ms |
| Mean count-query rate | 144.6 queries/s |
| Database file after close | 34,934,784 bytes (33.32 MiB) |

The timings exclude compilation, opening the database, and the verification after the timed queries. A separate read-only check with Python's SQLite confirmed the three row counts, `PRAGMA integrity_check = ok`, no rows from `PRAGMA foreign_key_check`, and use of `idx_orders_customer` for a customer lookup. This verifies the resulting file with a second SQLite implementation; it does not benchmark PostgreSQL, concurrent readers/writers, crash recovery or one transaction per order. `synchronous=NORMAL` has different durability characteristics from `FULL`.

The local database is `.blood/benchmarks/orders_20261228_1m.sqlite` and is ignored by Git. To reproduce, choose a **new, nonexistent** database path and run from the project directory:

```sh
mkdir -p .blood/benchmarks
BLOOD_NO_VERDICT_CACHE=1 \
BLOODRECORD_BENCH_DB=.blood/benchmarks/orders_new_run.sqlite \
BLOODRECORD_BENCH_ORDERS=1000000 \
  .blood/toolchain/blood test --engine native --show-output -k 'file-backed order workload benchmark'
```

The benchmark in `benchmark_tests.blood` refuses to overwrite an existing path. Without `BLOODRECORD_BENCH_DB`, the workload is not executed. Output reports `orders`, `seed_ns`, `insert_ns`, and `queries_ns`; the elapsed durations are in nanoseconds and cover schema/seed, order insertion plus commit, and the 1,000 count queries. Add `--release` to measure optimized native code. Results will vary by machine and workload; the one-million-row run took roughly three minutes on this machine.

### Local comparison with Rails Active Record

On the same machine on 2026-12-28, a separate SQLite file was populated with the same schema, 1,000 customers, 100 products and one million identically distributed orders. The Rails run used Ruby 3.4.13, Active Record 7.0.10, sqlite3 gem 1.7.3 and SQLite 3.45.2. Rails used `create!` with a numericality validation, in one transaction. The Rails SQLite adapter and Blood bsqlite both used file databases with WAL, `synchronous=NORMAL`, foreign keys and the same index. This is one run of each, performed sequentially.

| Measurement | BloodRecord + bsqlite | Active Record + SQLite C |
| --- | ---: | ---: |
| Insert and commit 1,000,000 validated orders | 164.467 s | 115.138 s |
| Mean insertion rate | 6,080 orders/s | 8,685 orders/s |
| 1,000 counts by customer | 6.916 s | 0.140 s |
| Mean count latency | 6.916 ms | 0.140 ms |

Active Record's insertion throughput was about 1.43 times BloodRecord's in these two runs. The 1,000 counts were about 49.5 times faster for the Rails stack in this particular test. These are **stack-level results**, not an isolated ORM comparison: BloodRecord uses the pre-alpha Blood bsqlite engine, while Rails uses the SQLite C library. The validation implementations and generated count SQL also differ: Rails uses a direct `COUNT(*)`, while BloodRecord counted a subquery in these original runs; today `Relation.count` emits a direct `COUNT(*)` whenever the relation has no limit or offset (the benchmark's shape) and keeps the subquery only to preserve limit/offset semantics. SQLite C's `EXPLAIN QUERY PLAN` uses the covering customer index for both SQL forms; that plan does not describe bsqlite's execution.

A separate follow-up run on the BloodRecord database, using bsqlite for both variants in development mode before the count optimization, took 4.461 s for 1,000 direct SQL counts and 6.682 s for 1,000 `Relation.count` calls, with identical total counts. These single sequential measurements suggest that both the query path and backend warrant profiling, but they do not establish root cause. The comparison does not cover concurrency, callbacks, timestamps, separate transactions per order, PostgreSQL, or multiple runs and variance.

Both one-million-order databases passed a read-only SQLite `integrity_check` and `foreign_key_check`, and their counts and sums of order fields matched. The Rails benchmark is `benchmarks/active_record_sqlite.rb` and requires a Rails-compatible sqlite3 gem. Example with the locally isolated gem installation:

```sh
GEM_PATH="$PWD/.blood/ruby-gems:$(gem env path)" \
BLOODRECORD_BENCH_DB=.blood/benchmarks/rails_new_run.sqlite \
BLOODRECORD_BENCH_ORDERS=1000000 \
  ruby benchmarks/active_record_sqlite.rb
```

Choose a new path: the Ruby benchmark creates its database exclusively and will not overwrite an existing file. To repeat the additional Blood count comparison on an existing benchmark database:

```sh
BLOOD_NO_VERDICT_CACHE=1 \
BLOODRECORD_READ_DB=.blood/benchmarks/orders_20261228_1m.sqlite \
  .blood/toolchain/blood test --engine native --show-output -k 'compare count queries on existing workload database'
```

### Optimized run and Rails with YJIT

A later run on the same machine used Blood's `--release` mode (optimized native code) and the direct count path for relations without limits or ordering. Rails was also rerun with Ruby 3.4.13 `--yjit`. Each result is a single sequential run of the same one-million-order workload and includes the final commit; this is not a statistical benchmark.

| Measurement | BloodRecord dev, original | BloodRecord release, optimized count | Active Record 7.0.10 + YJIT |
| --- | ---: | ---: | ---: |
| Insert and commit 1,000,000 orders | 164.467 s | 11.477 s | 54.801 s |
| Mean insertion rate | 6,080/s | 87,130/s | 18,248/s |
| 1,000 counts by customer | 6.916 s | 0.972 s | 0.145 s |

In these particular runs, optimized BloodRecord's insertion throughput was about 4.77 times Rails with YJIT; its count queries were about 6.68 times slower. The improvement over the original Blood run combines compiler optimization and the code change, so the total cannot be attributed to `Relation.count` alone. BloodRecord and Rails have different validation implementations, features, SQL, database engines (bsqlite versus SQLite C) and runtimes; these numbers compare the complete stacks. There was no concurrency and no repeated-run variance measurement.

A separate release-mode diagnostic on the original million-row database compared 1,000 direct counts (0.812 s), optimized `Relation.count` calls (0.709 s) and the previous subquery SQL (0.904 s). The queries returned the same totals; measurement order and cache effects may influence this one run. A later development-mode run on the same million-row shape measured 1,000 direct counts at 4.474 s, `Relation.count` at 4.497 s (roughly 0% overhead over raw SQL) and the previous subquery SQL at 6.917 s (+54%): the fast path makes the ORM layer effectively free, and the remaining per-count cost is bsqlite's index range scan, not the query builder. The release database and the Rails YJIT database each passed read-only SQLite integrity and foreign-key checks, and their order counts and aggregate sums matched the original.

Reproduce Blood release with the earlier benchmark command plus `--release` and a new file path. Reproduce Rails with the earlier Ruby command plus `ruby --yjit`, again using a new file. To compare count variants, run the earlier `BLOODRECORD_READ_DB` command with `--release`; output includes the direct, current relation and previous subquery durations. `Relation.count` keeps the subquery path for limited or offset relations, preserving their semantics; ordering never changes a count, so ordered relations count directly. `Relation.exists` stops at the first match with `SELECT 1 ... LIMIT 1` instead of counting, and rejects a bare offset like the other windowed operations.

## Possible SQLite C backend (feasibility notes)

The benchmark gap above is a backend gap, not an ORM gap: bsqlite (pre-alpha, pure Blood) range-scans a count in ~4.5 ms where SQLite C does it in ~0.12 ms. A future `sql.csqlite` package binding the system SQLite library through Blood's FFI would close most of that gap. This section records that the idea is feasible and how it would fit; nothing here is implemented.

**Blood 0.0.25 supports the needed pieces** (`blood guide ffi`): `extern service` declares C imports; `Link { libs, lib_dirs, include_dirs, ld_flags }` links system or bundled libraries (on macOS `-Wl,-rpath,@loader_path/lib` finds a dylib bundled beside the binary); `@repr(transparent) struct H { priv raw: u64 }` is the documented handle pattern for opaque pointers like `sqlite3*`/`sqlite3_stmt*`; `std.ffi.{CStr, Ptr, MutPtr, CSize}` cover strings and buffers; and `std.os.Libc` proves the mechanism works in the standard library itself.

**The `sql` package already has the seam.** The engine sits behind `pub service Db` (`dialect`, `run`, `run_batch`, begin/commit/rollback); bsqlite is one implementation. A C driver would implement the same service — `Db.run` over `sqlite3_prepare_v2` → `sqlite3_bind_*` → `sqlite3_step` → `sqlite3_column_*` → `BatchOut.Rows`, `TxMode.Immediate`/`Deferred` over `BEGIN IMMEDIATE`/`BEGIN`, and the `stmt_id` cache over prepare/finalize. `Val` maps directly onto SQLite's storage classes (null/int/real/text/blob). **BloodRecord would not change at all**: it consumes only the `Db` service, so this package's whole test suite could run unmodified against the C engine — the natural correctness test for the driver.

**Dependencies it would add:** `libsqlite3` (shipped with macOS and most Linux distributions; Windows would bundle the dll in the package and rely on the rpath above) and the FFI permission chain — the driver declares `Ffi { symbols: ["sqlite3_*"] }` and consumers need `Dep { allow_ffi: true }` or a `Grant { via, allow_ffi: true }`. That friction is deliberate (FFI never activates by accident) but must be communicated.

**Trade-offs:** ~30-50x faster scans, a mature engine (WAL, FTS5, EXPLAIN, virtual tables) and a battle-tested file format — against a C memory-safety boundary (leaks/UAF become possible where pure Blood cannot express them), harder WebAssembly builds, more FFI code to maintain, and the `allow_ffi` grant step. bsqlite keeps its niche as the zero-dependency pure-Blood option, and both drivers would share the same on-disk format.

**Positioning:** this would be an `sql`-ecosystem package (`sql.csqlite`), not a BloodRecord change — the ORM is backend-agnostic by design. Scope estimate: ~15-20 `sqlite3.h` functions, roughly 1-2k lines of careful FFI plus tests, with the BloodRecord suite as the acceptance gate.

## License

BloodRecord is released under the [MIT License](LICENSE).
