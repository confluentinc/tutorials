<!-- title: Streamhouse for Change Data Capture Part 2 of 3: Rebuild a customer entity from change streams with Materialized Tables -->
<!-- description: In this tutorial, learn how to turn Postgres CDC change streams into one continuously updated customer record with Flink SQL and Materialized Tables in Confluent Cloud, with step-by-step instructions and supporting code. -->

# Streamhouse for Change Data Capture Part 2 of 3: Rebuild a customer entity from change streams with Materialized Tables

In [Part 1](https://developer.confluent.io/confluent-tutorials/cdc-capture-postgres/) of this series, you captured changes from three Postgres tables (`customers`, `orders`, and `support_tickets`) into Kafka topics. Those topics describe what happened to individual rows, but a checkout page, a support console, and a dashboard all want one thing: the current state of a customer, not three change logs.

In this tutorial, you'll use Flink SQL on Confluent Cloud to build that. You'll:

1. Read the CDC topics as Flink tables and see how Flink interprets inserts, updates, and deletes
2. Join the three tables into a customer 360 [Materialized Table](https://docs.confluent.io/cloud/current/flink/reference/statements/materialized-table.html) with order count, lifetime value, open tickets, and last order status
3. Change rows in Postgres and watch customer 360 follow, including deletes
4. Configure the output as a compacted, upsert-mode topic so that it can be served in Part 3

> **How this tutorial relates to [Streamhouse](https://streamhouse.com/):** Streamhouse describes five stages: capture, transport, transform, govern, and serve. Part 1 was capture and transport. Here, the Flink statement is the transform stage: it incrementally maintains the customer record as changes arrive, instead of rebuilding it in a batch job. The schema that Confluent Cloud registers for customer 360 is the govern stage, so every consumer reads the same typed, versioned definition.

## Prerequisites

* Completion of [Part 1](https://developer.confluent.io/confluent-tutorials/cdc-capture-postgres/) of this tutorial series, with the Docker containers and the connector left running
* The [Confluent CLI](https://docs.confluent.io/confluent-cli/current/install.html) and [jq](https://jqlang.org/)
* Navigate into the top-level directory of your `confluentinc/tutorials` clone (see Part 1 for cloning instructions)

## Set up a Flink compute pool

Check that the environment from Part 1 is active:

```shell
confluent environment list
```

If it isn't, set the active environment and cluster:

```shell
confluent environment use <ENVIRONMENT_ID>
confluent kafka cluster use <CLUSTER_ID>
```

Create a Flink compute pool in the cluster's cloud and region (see `confluent kafka cluster describe`). This tutorial uses `aws` and `us-east-1`:

```shell
confluent flink compute-pool create cdc-pool \
  --cloud aws \
  --region us-east-1 \
  --max-cfu 10
```

Open the Flink SQL shell:

```shell
confluent flink shell --compute-pool \
  $(confluent flink compute-pool list -o json | jq -r '.[] | select(.name == "cdc-pool") | .id')
```

## Inspect the change topics as tables

Every Confluent Cloud topic with a registered schema is a Flink table, so the Debezium topics already exist:

```sql
SHOW TABLES;
DESCRIBE `store.public.customers`;
```

`DESCRIBE` shows the row's columns (`id`, `name`, `email`, `membership`, `updated_at`), not the envelope's `before`, `after`, and `op` fields. Flink unwraps the Debezium envelope for you. To see how it interprets the topic:

```sql
SHOW CREATE TABLE `store.public.customers`;
```

In the output, look at these properties:

```plaintext
'changelog.mode' = 'retract',
'key.format' = 'avro-registry',
'value.format' = 'avro-debezium-registry'
```

The `avro-debezium-registry` format and `retract` changelog mode mean Flink reads the topic as a *changelog*, where each row carries an operation, instead of as independent events. Query it:

```sql
SELECT id, name, membership FROM `store.public.customers`;
```

The result has one row per customer, with the current values.

## How Flink handles updates and deletes

A changelog row is an insert (`+I`), an update's old value (`-U`), an update's new value (`+U`), or a delete (`-D`). A Debezium `u` event becomes a `-U`/`+U` pair built from the event's `before` and `after` (which is why Part 1 set `REPLICA IDENTITY FULL`), and a `d` event becomes a `-D`.

With the `SELECT` still running, update a customer in another terminal:

```shell
docker exec -i cdc-postgres psql -U postgres -d store \
  -c "UPDATE customers SET membership = 'platinum' WHERE id = 1;"
```

The old row is retracted and the new one replaces it, so the result shows `platinum` for customer 1 and no longer shows `gold`.

This matters downstream. A statement that joins or aggregates a changelog must *retract* results computed from old values and emit corrected ones, and anything reading that output has to understand retractions. That's why the next step makes the output an *upsert* table with a primary key, where a new record replaces the previous one for the same key.

## Create the customer 360 Materialized Table

A [Materialized Table](https://docs.confluent.io/cloud/current/flink/reference/statements/materialized-table.html) is defined by a query. Confluent Cloud runs it continuously, creating the backing topic and the streaming statement that keeps the table current with its inputs.

Two `WITH` properties control how customer 360 is stored. The defaults, `'changelog.mode' = 'retract'` and a `delete` cleanup policy, write every retraction and update as a separate record and keep them for the retention period. That suits a Flink consumer that needs the full changelog. A reader that wants *the current row for each customer* needs `'changelog.mode' = 'upsert'`, where each record replaces the previous one for its key, and `'kafka.cleanup-policy' = 'compact'`, which keeps only the latest record per key. [Lightning Tables](https://docs.confluent.io/cloud/current/lightning-tables/overview.html) in Part 3 picks upsert behavior from the topic's cleanup policy.

```sql
CREATE MATERIALIZED TABLE customer_360 (
  PRIMARY KEY (id) NOT ENFORCED
) WITH (
  'changelog.mode' = 'upsert',
  'kafka.cleanup-policy' = 'compact'
) AS
SELECT
  c.id,
  c.name,
  c.email,
  c.membership,
  COALESCE(o.order_count, CAST(0 AS BIGINT)) AS order_count,
  COALESCE(o.lifetime_value, 0.0)            AS lifetime_value,
  lo.status                                  AS last_order_status,
  COALESCE(t.open_tickets, CAST(0 AS BIGINT)) AS open_tickets
FROM `store.public.customers` AS c
LEFT JOIN (
  SELECT customer_id, COUNT(*) AS order_count, SUM(total) AS lifetime_value
  FROM `store.public.orders`
  WHERE status <> 'cancelled'
  GROUP BY customer_id
) AS o ON c.id = o.customer_id
LEFT JOIN (
  SELECT customer_id, status
  FROM (
    SELECT customer_id, status,
           ROW_NUMBER() OVER (PARTITION BY customer_id ORDER BY created_at DESC, id DESC) AS rn
    FROM `store.public.orders`
  )
  WHERE rn = 1
) AS lo ON c.id = lo.customer_id
LEFT JOIN (
  SELECT customer_id, COUNT(*) AS open_tickets
  FROM `store.public.support_tickets`
  WHERE status = 'open'
  GROUP BY customer_id
) AS t ON c.id = t.customer_id;
```

Walk through the structure:

* There's one input per Postgres table. Each aggregate subquery reduces its table to *one row per customer*, so the joins don't multiply rows.
* `ROW_NUMBER() ... WHERE rn = 1` keeps each customer's most recent order. The `id DESC` tie-breaker makes the choice deterministic when orders share a `created_at` (as the seeded orders 101 and 102 do). Flink recognizes it as a Top-N query and maintains it incrementally.
* `LEFT JOIN` keeps customers with no orders or tickets, and `COALESCE` turns their missing counts into zero.

`SHOW CREATE MATERIALIZED TABLE customer_360;` shows the full definition. Its `START_MODE` is `RESUME_OR_FROM_BEGINNING`, so the statement reads the CDC topics from the start and then keeps up with new events. Query the result:

```sql
SELECT * FROM customer_360;
```

Right after creation you may see intermediate values, such as a customer with zero orders that then changes to two. Flink is catching up on the topics' history one input at a time, and results converge within a minute or so.

## Watch it follow Postgres

In a second terminal, make changes that touch each input:

```shell
docker exec -i cdc-postgres psql -U postgres -d store <<'EOF'
INSERT INTO orders (id, customer_id, total, status) VALUES (105, 2, 59.99, 'placed');
UPDATE orders SET status = 'shipped' WHERE id = 103;
UPDATE support_tickets SET status = 'closed' WHERE id = 201;
DELETE FROM orders WHERE id = 104;
DELETE FROM customers WHERE id = 4;
EOF
```

Changes can take up to a minute to appear. Re-run `SELECT * FROM customer_360;`. Customer 2 has two orders worth 139.99, customer 1's open ticket is gone, customer 3 has no orders, and customer 4 no longer appears. No code touched customer 360. The Postgres change events were enough.

## How deletes and keys carry through

The deleted customer shows what `upsert` and `compact` do. When Postgres deleted customer 4, Flink retracted the row, which in an upsert table becomes a *tombstone* on the customer's key. Compaction eventually drops everything stored for that key, so readers of current state stop seeing the customer, just like the Debezium tombstone in Part 1.

Also note the key. Because customer 360 has `PRIMARY KEY (id)`, Flink writes the key as Avro (`avro-registry`) with a single `id` field. You don't need to convert it: Lightning Tables accepts Avro, Protobuf, and JSON Schema keys as well as raw bytes. You'll look up customers by `id` in Part 3.

## What to watch in production

* **State grows with the join.** Flink keeps every input row it might need to re-join, so the three tables are held in state in full, plus a counter per customer. That's inherent to a table that holds each customer's complete current state. If state becomes a problem, change what you compute. For example, aggregate only recent orders, or emit an order-level stream enriched with customer attributes using an [event-time temporal join](https://docs.confluent.io/cloud/current/flink/reference/queries/joins.html#flink-sql-event-time-temporal-joins), which keeps only the latest customer rows and the orders still waiting on the watermark.
* **Source deletes cascade.** Deleting an order changes aggregates, and deleting a customer removes its row from customer 360. Make sure consumers expect that.
* **Changing the definition.** Altering a stateful statement can reset its state. Check how a change will behave before applying it to a table that consumers depend on.

## What's next

Customer 360 is a continuously updated, governed topic with one record per customer. In [Part 3](https://developer.confluent.io/confluent-tutorials/cdc-serve-current-state/), you'll serve it to a checkout page, a support console, and an Iceberg table. To see Flink SQL used to run an AI agent on streaming data, try the [Streamhouse for AI Agents](https://developer.confluent.io/confluent-tutorials/agentic-ai-model-tool-setup/flinksql/) series.

## Clean up

If you're continuing to [Part 3](https://developer.confluent.io/confluent-tutorials/cdc-serve-current-state/), leave everything running.

When you're finished with the whole series, follow the clean up steps in [Part 1](https://developer.confluent.io/confluent-tutorials/cdc-capture-postgres/). Deleting the environment also deletes the Flink compute pool and its statements.
