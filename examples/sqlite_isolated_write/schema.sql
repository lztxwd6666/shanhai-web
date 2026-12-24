-- For a new disposable file only.
PRAGMA journal_mode=WAL;
CREATE TABLE stock(id INTEGER PRIMARY KEY, units INTEGER NOT NULL CHECK(units >= 0));
CREATE TABLE receipts(
  id INTEGER PRIMARY KEY,
  reservation_id TEXT UNIQUE, -- NULL for the anonymous route
  units INTEGER NOT NULL CHECK(units BETWEEN 1 AND 100)
);
INSERT INTO stock VALUES (1, 3);
