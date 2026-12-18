<!-- title: Streamhouse for Change Data Capture Part 1 of 3: Capture changes from Postgres into Kafka -->
<!-- description: In this tutorial, learn how to stream every insert, update, and delete from a Postgres database into Kafka with a CDC connector, with step-by-step instructions and supporting code. -->

# Streamhouse for Change Data Capture Part 1 of 3: Capture changes from Postgres into Kafka

Customers, orders, and inventory start life in an operational database, but other systems need that data too. [Change data capture](https://www.confluent.io/learn/change-data-capture/) (CDC) reads the database's transaction log and turns every insert, update, and delete into an event. Downstream systems see each change as it's committed, without adding query load to the database.

In this series, you'll build a customer 360 for an online store: one continuously updated record per customer, assembled from several Postgres tables and served to every system that needs it. This tutorial covers the first step, capturing the changes.

## Architecture overview

![Architecture: Postgres and Kafka Connect run in Docker and send change events to Kafka topics in Confluent Cloud. Flink SQL builds the customer 360 table, which is served through Lightning Tables and Tableflow.](https://raw.githubusercontent.com/confluentinc/tutorials/master/cdc-capture-postgres/img/architecture.png)

The series has three parts:

1. **Capture (this tutorial).** Postgres and Kafka Connect run in Docker on your machine. The Debezium connector reads Postgres's transaction log and writes a change event for every insert, update, and delete to Kafka topics in Confluent Cloud.
2. **Transform ([Part 2](https://developer.confluent.io/confluent-tutorials/cdc-customer-360/)).** A Flink SQL Materialized Table joins the three change topics into customer 360, a compacted topic with one continuously updated record per customer. Its schema is registered in Schema Registry.
3. **Serve ([Part 3](https://developer.confluent.io/confluent-tutorials/cdc-serve-current-state/)).** Applications look up a customer by key through [Lightning Tables](https://docs.confluent.io/cloud/current/lightning-tables/overview.html), and data engineers and analysts query the same topic as an Iceberg table through Tableflow.

## What you'll do

In this tutorial, you will:

1. Run Postgres and Kafka Connect in Docker on your machine
2. Configure a [Debezium](https://debezium.io/) Postgres connector that streams changes to Kafka topics in Confluent Cloud
3. Read a change event and see how it describes an insert, an update, and a delete
4. Compare the connector's initial snapshot phase with its streaming phase

Postgres and the connector run locally, so there's nothing to expose to the internet and no cloud provider resources to set up. The connector only makes an outbound connection to Confluent Cloud, which manages everything downstream. This setup keeps the requirements low. The same approach applies to capturing changes from an operational database running in the cloud, such as Amazon RDS or Cloud SQL: you point the connector at that database's host instead of the local container. For a database that Confluent Cloud can reach, you can also swap the local Connect worker for a [fully managed connector](#further-experimentation).

> **How this series relates to [Streamhouse](https://streamhouse.com/):** Streamhouse is an open, vendor-neutral data architecture that connects streaming and table-based systems so data stays current wherever it's consumed, instead of drifting out of sync between one-off pipelines. It describes five stages: capture, transport, transform, govern, and serve. This tutorial covers capture and transport: the Postgres transaction log is the source, the connector captures it, and Kafka transports it. Part 2 adds transform and govern, and Part 3 adds serve. The same stages appear in the [Streamhouse for Analytics](https://developer.confluent.io/confluent-tutorials/analytics-tableflow/) and [Streamhouse for AI Agents](https://developer.confluent.io/confluent-tutorials/agentic-ai-model-tool-setup/flinksql/) series, which start from a Kafka topic and don't need a database.

## Prerequisites

* A [Confluent Cloud](https://confluent.cloud/signup) account
* The [Confluent CLI](https://docs.confluent.io/confluent-cli/current/install.html) installed on your machine
* [jq](https://jqlang.org/) for parsing command line JSON output
* [Docker](https://docs.docker.com/get-docker/) with Docker Compose
* Clone the `confluentinc/tutorials` repository and navigate into its top-level directory:
  ```shell
  git clone git@github.com:confluentinc/tutorials.git
  cd tutorials
  ```

## Create Confluent Cloud resources

Install the `confluent-quickstart` CLI plugin, which streamlines the creation of resources in Confluent Cloud:

```shell
confluent plugin install confluent-quickstart
```

Create the environment and cluster for this series. Keep the default cloud provider (`aws`), because Part 3 uses a feature that's available on AWS only. You don't need an AWS account.

```shell
confluent quickstart \
  --environment-name cdc-tutorial-env \
  --kafka-cluster-name cdc-tutorial-cluster
```

Schema Registry is enabled automatically for every new environment. The plugin also sets the environment and cluster as active in your CLI context.

## Create credentials for the local connector

The Connect worker needs credentials for Kafka and Schema Registry. The [`create-env.sh`](https://github.com/confluentinc/tutorials/blob/master/cdc-capture-postgres/create-env.sh) script creates both API keys for the active environment and cluster, makes the Kafka key the CLI's active key, looks up the bootstrap server and Schema Registry endpoint, and saves everything to a `.env` file that Docker Compose reads:

```shell
./cdc-capture-postgres/create-env.sh
```

`.env` contains secrets, and the directory's `.gitignore` keeps it out of source control.

## Start Postgres and Kafka Connect

The [`docker-compose.yml`](https://github.com/confluentinc/tutorials/blob/master/cdc-capture-postgres/docker-compose.yml) file starts two containers:

* **Postgres**, started with `wal_level=logical`, which is the setting that lets a connector read changes from the transaction log. On first start, it runs [`init.sql`](https://github.com/confluentinc/tutorials/blob/master/cdc-capture-postgres/init.sql), which creates and seeds three tables: `customers`, `orders`, and `support_tickets`.
* **Kafka Connect**, with the Debezium Postgres connector plugin installed. It uses Confluent Cloud as its Kafka cluster, so Connect's internal topics (configs, offsets, status) live there too. Keys and values are serialized as Avro, with schemas in Schema Registry.

`init.sql` also sets `REPLICA IDENTITY FULL` on each table. By default, Postgres logs only the old row's primary key for an update or delete. `FULL` logs the entire old row, so change events carry complete `before` values. Part 2 relies on that.

```shell
docker compose -f cdc-capture-postgres/docker-compose.yml up -d
```

Wait for Connect's REST API to come up:

```shell
curl -s localhost:8083/connectors
```

It returns `[]` once the worker is ready. This can take a minute, because the container installs the Debezium plugin from Confluent Hub on every start.

## Create the connector

[`postgres-cdc-connector.json`](https://github.com/confluentinc/tutorials/blob/master/cdc-capture-postgres/postgres-cdc-connector.json) configures the connector. The properties worth knowing:

* `plugin.name=pgoutput` uses Postgres's built-in logical decoding plugin, so there's nothing to install in the database. The connector creates the replication slot and a publication for `table.include.list` automatically.
* `topic.prefix=store` makes each table's topic `store.<schema>.<table>`, for example `store.public.customers`.
* `snapshot.mode=initial` takes a consistent snapshot of the existing rows the first time the connector starts, and then switches to streaming.
* `decimal.handling.mode=double` represents `NUMERIC` columns as doubles. Without it, Debezium emits binary-encoded decimals, which are awkward to read in Flink SQL.
* `topic.creation.default.*` has Connect create the topics with the replication factor Confluent Cloud requires.

Create the connector:

```shell
curl -s -X POST -H "Content-Type: application/json" \
  --data @cdc-capture-postgres/postgres-cdc-connector.json \
  localhost:8083/connectors | jq
```

Check that it's running:

```shell
curl -s localhost:8083/connectors/PostgresCdcSource/status | jq
```

Then list the topics in Confluent Cloud:

```shell
confluent kafka topic list
```

You should see `store.public.customers`, `store.public.orders`, and `store.public.support_tickets`.

## Read a change event

Consume the `customers` topic from the beginning. The CLI uses the Kafka API key that `create-env.sh` set as active:

```shell
confluent kafka topic consume store.public.customers --from-beginning \
  --value-format avro --print-key --key-format avro
```

Each record's key is a struct with the row's primary key, such as `{"id":1}`. The value is a change event envelope, trimmed here for readability:

```json
{
  "before": null,
  "after": {"store.public.customers.Value": {"id": 1, "name": "Ada Park", "email": "ada@example.com", "membership": "gold", "updated_at": "2026-12-10T16:13:46.801596Z"}},
  "source": {"snapshot": "first", "lsn": 26833256, "table": "customers", "...": "..."},
  "op": "r",
  "ts_ms": 1796919268408
}
```

The CLI wraps Avro unions in their type name, which is why the row appears under `store.public.customers.Value`. It also prints a `% Headers: [...]` line after each record, which you can ignore.

* `op` is the operation: `r` (read, from the snapshot), `c` (create), `u` (update), or `d` (delete)
* `before` and `after` hold the row's state before and after the change. An insert has no `before`, and a delete has no `after`.
* `source` describes where the change came from: the table, the transaction log position (`lsn`), and whether it's part of the snapshot

The three seed customers arrive as `r` events because the connector read them during its initial snapshot.

## Make some changes

Keep a consumer running on `store.public.customers` in a second terminal. In the first, make one change of each kind with `psql` in the Postgres container. The delete is on `support_tickets`, which is a separate topic:

```shell
docker exec -i cdc-postgres psql -U postgres -d store <<'EOF'
INSERT INTO customers (id, name, email) VALUES (4, 'Dev Rao', 'dev@example.com');
UPDATE customers SET membership = 'gold', updated_at = now() WHERE id = 2;
DELETE FROM support_tickets WHERE id = 202;
EOF
```

Look at what arrives on `store.public.customers`:

* The **insert** is an event with `op: "c"`, `before: null`, and the new row in `after`.
* The **update** is an event with `op: "u"`. Because of `REPLICA IDENTITY FULL`, `before` has `membership: "standard"` and `after` has `membership: "gold"`.

The delete arrives on `store.public.support_tickets`. Stop the consumer in the second terminal with Ctrl-C, then consume that topic:

```shell
confluent kafka topic consume store.public.support_tickets --from-beginning \
  --value-format avro --print-key --key-format avro
```

After the two snapshot records for tickets 201 and 202, the delete is two records with the same key, `{"id":202}`:

* The first has `op: "d"` and the old row in `before`, with `after: null`.
* The second is a *tombstone*: the same key with a null value, which the CLI prints as `{}`. Tombstones tell Kafka's log compaction that it can discard everything stored for that key, so consumers that only track current state use them to drop the row.

## Snapshot phase versus streaming phase

The first events you read had `op` set to `r` and `source.snapshot` set to a snapshot value: `first` for the first record, `true` for those in the middle, and `last` or `last_in_data_collection` for the final ones. Your own changes have `source.snapshot` set to `false` and an `op` of `c`, `u`, or `d`. The connector works in two phases:

1. **Snapshot.** On first start, it reads the current contents of each included table so consumers get a complete starting point.
2. **Streaming.** It then reads the Postgres transaction log from the position recorded at the snapshot and emits a change event for every committed change from then on.

If you restart the connector, it resumes from its last committed log position (stored in Connect's offsets topic) instead of taking a new snapshot, so no changes are missed or duplicated. To see this, stop Connect, change a row, and start it again:

```shell
docker compose -f cdc-capture-postgres/docker-compose.yml stop connect
docker exec -i cdc-postgres psql -U postgres -d store -c "UPDATE customers SET name = 'Dev Rao Jr' WHERE id = 4;"
docker compose -f cdc-capture-postgres/docker-compose.yml start connect
```

Once the connector is running again, consume `store.public.customers`. The update appears, and the snapshot records aren't repeated.

## Further experimentation

* **Try the fully managed connector.** If your Postgres database is reachable from Confluent Cloud, for example a hosted database, you can swap the local Connect worker for the fully managed [Postgres CDC Source V2 connector](https://docs.confluent.io/cloud/current/connectors/cc-postgresql-cdc-source-v2-debezium/cc-postgresql-cdc-source-v2-debezium.html). The change events have the same shape, so the rest of this series works unchanged. To reach a private database, see the [AWS PrivateLink connector tutorial](https://developer.confluent.io/confluent-tutorials/confluent-cloud-connector-aws-privatelink/kafka/).
* **Other databases.** The same pattern applies to [MySQL](https://docs.confluent.io/cloud/current/connectors/cc-mysql-source-cdc-v2-debezium/cc-mysql-source-cdc-v2-debezium.html), SQL Server, Oracle, and others. Only the connector class and database-specific properties change.
* **Polling instead of CDC.** The [JDBC source connector](https://docs.confluent.io/kafka-connectors/jdbc/current/source-connector/overview.html) can poll a table on a timestamp column. It's simpler to set up, but it can't see deletes or intermediate updates, and freshness is capped at the polling interval.

## What's next

You now have three topics of change events flowing from a local Postgres database to Confluent Cloud. In [Part 2](https://developer.confluent.io/confluent-tutorials/cdc-customer-360/) of this series, you'll use Flink SQL to join them into one continuously updated record per customer. Once a topic is in Kafka, you can also land it in Iceberg with the [Streamhouse for Analytics](https://developer.confluent.io/confluent-tutorials/analytics-tableflow/) series or put an AI agent on it with [Streamhouse for AI Agents](https://developer.confluent.io/confluent-tutorials/agentic-ai-model-tool-setup/flinksql/).

## Clean up

If you're continuing to [Part 2](https://developer.confluent.io/confluent-tutorials/cdc-customer-360/), leave everything running.

When you're finished with the whole series, remove the containers and Postgres data:

```shell
docker compose -f cdc-capture-postgres/docker-compose.yml down -v
```

Then delete the Confluent Cloud environment. First get its ID, which looks like `env-123456`:

```shell
confluent environment list
```

Deleting the environment also deletes the cluster, Schema Registry, topics, and everything else inside it:

```shell
confluent environment delete <ENVIRONMENT_ID>
```

API keys outlive the environment, so list yours:

```shell
confluent api-key list --current-user -o json
```

Then delete every key created for this series: the two from `create-env.sh` (descriptions `CDC tutorial Kafka` and `CDC tutorial Schema Registry`) and any from later parts:

```shell
confluent api-key delete <API_KEY>
```
