CREATE TABLE tasks_strict (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  title TEXT NOT NULL,
  done INTEGER NOT NULL CHECK (done IN (0, 1))
) STRICT;
INSERT INTO tasks_strict (id, title, done)
SELECT id, title, done FROM tasks;
INSERT INTO sqlite_sequence (name, seq)
SELECT 'tasks_strict', seq FROM sqlite_sequence
WHERE name = 'tasks'
  AND NOT EXISTS (SELECT 1 FROM sqlite_sequence WHERE name = 'tasks_strict');
UPDATE sqlite_sequence
SET seq = MAX(seq, COALESCE(
  (SELECT seq FROM sqlite_sequence WHERE name = 'tasks'), seq
))
WHERE name = 'tasks_strict';
DROP TABLE tasks;
ALTER TABLE tasks_strict RENAME TO tasks;
