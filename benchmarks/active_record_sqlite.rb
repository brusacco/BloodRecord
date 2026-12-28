# frozen_string_literal: true
# Single-process comparison with benchmark_tests.blood. A new file is required.
require "logger"
require "active_record"
require "sqlite3"
require "json"

path = ENV.fetch("BLOODRECORD_BENCH_DB")
orders = Integer(ENV.fetch("BLOODRECORD_BENCH_ORDERS", "20000"))
raise ArgumentError, "orders must be positive" unless orders.positive?
File.open(path, File::WRONLY | File::CREAT | File::EXCL, 0o600) {}

ActiveRecord::Base.establish_connection(adapter: "sqlite3", database: path, timeout: 5000)
ActiveRecord::Base.logger = nil
connection = ActiveRecord::Base.connection
connection.execute("PRAGMA journal_mode=WAL")
connection.execute("PRAGMA synchronous=NORMAL")
connection.execute("PRAGMA foreign_keys=ON")

class BenchOrder < ActiveRecord::Base
  self.table_name = "orders"
  validates :quantity, numericality: { only_integer: true, greater_than_or_equal_to: 1, less_than_or_equal_to: 100 }
end

def monotonic
  Process.clock_gettime(Process::CLOCK_MONOTONIC)
end

started = monotonic
connection.execute("CREATE TABLE customers(id INTEGER PRIMARY KEY, name TEXT NOT NULL)")
connection.execute("CREATE TABLE products(id INTEGER PRIMARY KEY, name TEXT NOT NULL, price_cents INTEGER NOT NULL)")
connection.execute("CREATE TABLE orders(id INTEGER PRIMARY KEY, customer_id INTEGER NOT NULL REFERENCES customers(id), product_id INTEGER NOT NULL REFERENCES products(id), quantity INTEGER NOT NULL)")
connection.execute("CREATE INDEX idx_orders_customer ON orders(customer_id)")
raw = connection.raw_connection
connection.transaction do
  1.upto(1_000) { |id| raw.execute("INSERT INTO customers(id, name) VALUES(?, ?)", id, "customer") }
  1.upto(100) { |id| raw.execute("INSERT INTO products(id, name, price_cents) VALUES(?, ?, ?)", id, "product", id * 100) }
end
seed_done = monotonic
connection.transaction do
  1.upto(orders) do |id|
    BenchOrder.create!(id: id, customer_id: ((id - 1) % 1_000) + 1, product_id: ((id - 1) % 100) + 1, quantity: (id % 5) + 1)
  end
end
insert_done = monotonic
1.upto(1_000) { |id| BenchOrder.where(customer_id: id).count }
query_done = monotonic
raise "wrong row count" unless BenchOrder.count == orders
puts JSON.pretty_generate(
  ruby: RUBY_DESCRIPTION, active_record: ActiveRecord::VERSION::STRING,
  sqlite_gem: SQLite3::VERSION, sqlite: SQLite3::SQLITE_VERSION,
  orders: orders, customers: 1_000, products: 100,
  schema_and_seed_seconds: seed_done - started,
  insert_and_commit_seconds: insert_done - seed_done,
  queries_seconds: query_done - insert_done,
  queries: 1_000, journal_mode: connection.select_value("PRAGMA journal_mode"),
  synchronous: connection.select_value("PRAGMA synchronous"),
  foreign_keys: connection.select_value("PRAGMA foreign_keys")
)
ActiveRecord::Base.connection_pool.disconnect!
