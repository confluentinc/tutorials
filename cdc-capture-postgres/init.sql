-- Seed data for the Customer 360 series: an online store.
CREATE TABLE customers (
  id            INT PRIMARY KEY,
  name          TEXT NOT NULL,
  email         TEXT NOT NULL,
  membership    TEXT NOT NULL DEFAULT 'standard',
  updated_at    TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE orders (
  id            INT PRIMARY KEY,
  customer_id   INT NOT NULL REFERENCES customers (id),
  total         NUMERIC(10, 2) NOT NULL,
  status        TEXT NOT NULL,            -- placed | shipped | delivered | cancelled
  created_at    TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE support_tickets (
  id            INT PRIMARY KEY,
  customer_id   INT NOT NULL REFERENCES customers (id),
  subject       TEXT NOT NULL,
  status        TEXT NOT NULL,            -- open | closed
  created_at    TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- Emit the full old row on updates and deletes, so change events carry complete "before" values
ALTER TABLE customers       REPLICA IDENTITY FULL;
ALTER TABLE orders          REPLICA IDENTITY FULL;
ALTER TABLE support_tickets REPLICA IDENTITY FULL;

INSERT INTO customers (id, name, email, membership) VALUES
  (1, 'Ada Park',    'ada@example.com',    'gold'),
  (2, 'Ben Ortiz',   'ben@example.com',    'standard'),
  (3, 'Chloe Nguyen','chloe@example.com',  'silver');

INSERT INTO orders (id, customer_id, total, status) VALUES
  (101, 1, 120.00, 'delivered'),
  (102, 1,  35.50, 'shipped'),
  (103, 2,  80.00, 'placed'),
  (104, 3, 210.25, 'delivered');

INSERT INTO support_tickets (id, customer_id, subject, status) VALUES
  (201, 1, 'Late delivery', 'open'),
  (202, 3, 'Wrong size',    'closed');
