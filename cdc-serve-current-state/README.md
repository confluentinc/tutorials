<!-- title: Streamhouse for Change Data Capture Part 3 of 3: Serve one current state to every consumer -->
<!-- description: In this tutorial, learn how a checkout page, a support console, and an Iceberg table can all read the same current customer state from one definition, with step-by-step instructions and supporting code. -->

# Streamhouse for Change Data Capture Part 3 of 3: Serve one current state to every consumer

In [Part 1](https://developer.confluent.io/confluent-tutorials/cdc-capture-postgres/) and [Part 2](https://developer.confluent.io/confluent-tutorials/cdc-customer-360/) of this series, you captured changes from a Postgres database running locally and used Flink SQL to maintain one continuously updated customer 360 record per customer. A definition of current state only helps if every consumer reads it from the same place. Otherwise the checkout page, the support console, and the analytics team each build their own copy, and the copies drift apart.

In this tutorial, you'll serve the current state of each customer to applications and to analytics from one definition. You'll:

1. Enable [Lightning Tables](https://docs.confluent.io/cloud/current/lightning-tables/overview.html) on the topic, so applications can look up a customer by key with low latency
2. Run two mock apps, a checkout page and a support console, and change a customer in Postgres to see both show the same new value
3. Review what Lightning Tables are and aren't designed for
4. Enable [Tableflow](https://docs.confluent.io/cloud/current/topics/tableflow/overview.html) on the same topic and query the current state as an Iceberg table

> **How this tutorial relates to [Streamhouse](https://streamhouse.com/):** Streamhouse describes five stages: capture, transport, transform, govern, and serve. This tutorial is the serve stage. The same customer 360 topic, which Postgres changes keep current, is served to operational readers through Lightning Tables and to analytical readers through an Iceberg table. Neither needs its own pipeline or copy of the data.

## Prerequisites

* Completion of [Part 2](https://developer.confluent.io/confluent-tutorials/cdc-customer-360/) of this tutorial series, with the Postgres and Connect containers and the Flink statement that maintains customer 360 left running
* A Kafka cluster in a [region supported by Lightning Tables](https://docs.confluent.io/cloud/current/lightning-tables/limitations.html). If you used the default cloud provider in Part 1, you're on AWS.
* The [Confluent CLI](https://docs.confluent.io/confluent-cli/current/install.html) and [jq](https://jqlang.org/)
* Navigate into the top-level directory of your `confluentinc/tutorials` clone (see Part 1 for cloning instructions)

## Enable Lightning Tables on the customer 360 topic

Enable Lightning Tables on the topic, using your cluster's region. The CLI calls this an RTCE topic. The description helps AI agents decide when the topic is relevant, and it's useful to people too:

```shell
confluent rtce rtce-topic create \
  --cloud aws \
  --region us-east-1 \
  --topic-name customer_360 \
  --description "Current state of each online store customer: name, email, membership level, order count, lifetime value, last order status, and open support tickets. One row per customer, keyed by the id column."
```

Re-run this until `Phase` is `ACTIVE`:

```shell
confluent rtce rtce-topic describe customer_360
```

The [upsert requirements](https://docs.confluent.io/cloud/current/lightning-tables/limitations.html#upsert-requirements) are a compacted topic and a Kafka record key, which Lightning Tables uses as the primary key. The `WITH` clause in Part 2 set up both.

Lightning Tables also give the topic an MCP endpoint, so AI agents can query customer 360 as a tool. You'll find the endpoint URL in the Confluent Cloud Console under the topic's `Settings`, in the `Lightning Table` section. It authenticates with the same kind of global-scope API key you create next. [Part 3 of the AI Agents series](https://developer.confluent.io/confluent-tutorials/agentic-ai-real-time-context/flinksql/) shows how to connect that endpoint to a Flink SQL streaming agent, which can then use a customer's membership level to prioritize support issues.

## Create credentials

The Lightning Tables query API needs a global-scope API key. Create one:

```shell
confluent api-key create --resource global --description "CDC tutorial lightning queries"
```

Save the key and secret, then set the variables that the apps read:

```shell
export CONFLUENT_API_KEY=<API_KEY>
export CONFLUENT_API_SECRET=<API_SECRET>
export CONFLUENT_ENV_ID=$(confluent environment describe -o json | jq -r .id)
export CONFLUENT_CLUSTER_ID=$(confluent kafka cluster describe -o json | jq -r .id)
```

## Run two mock apps

A *reader* is any service that needs a customer's current state. Two small [Streamlit](https://streamlit.io/) apps in the [`apps`](https://github.com/confluentinc/tutorials/tree/master/cdc-serve-current-state/apps) directory stand in for two readers:

* A **checkout page** looks up the customer's membership level to apply a member discount.
* A **support console** shows the customer's open tickets and last order status, as an agent would see them on a call.

Each app looks up one customer by key with a Lightning Tables query (see [`customer_lookup.py`](https://github.com/confluentinc/tutorials/blob/master/cdc-serve-current-state/apps/customer_lookup.py)):

```sql
SELECT id, name, email, membership, order_count, lifetime_value, last_order_status, open_tickets
FROM customer_360 WHERE id = 2
```

Start both apps in Docker:

```shell
docker compose -f cdc-serve-current-state/docker-compose.yml up -d --build checkout support
```

Open the checkout page at [http://localhost:8501](http://localhost:8501) and the support console at [http://localhost:8502](http://localhost:8502). Both pick Ben Ortiz (customer 2) by default. The checkout page shows a `gold` membership with a 10% discount, and the support console shows no open tickets and a last order status of `placed`. The apps look the customer up again every 5 seconds.

## Change a customer in Postgres

Now change customer 2 in the local database:

```shell
docker exec -i cdc-postgres psql -U postgres -d store <<'EOF'
UPDATE customers SET membership = 'platinum' WHERE id = 2;
INSERT INTO support_tickets (id, customer_id, subject, status) VALUES (203, 2, 'Package never arrived', 'open');
EOF
```

After about a minute, both apps update on their own. The checkout page shows `platinum` with a 15% discount, and the support console shows one open ticket.

The change went from Postgres through the connector, Kafka, and the Flink join to the serving layer, with no code between the database and the apps. Neither app knows how customer 360 is built.

## Lightning Tables use cases

Lightning Tables are built for key lookups on current state, not as a general-purpose database. Know where they fit:

* **No aggregates, joins, or subqueries.** `SELECT COUNT(*) FROM customer_360` returns `400: GROUP BY and aggregation functions are not supported`, and a self-join returns `400: JOIN queries are not supported`. The Flink statement computed the aggregates ahead of time, so the query only has to read them. Filters on other columns do work, such as `WHERE membership = 'platinum'`.
* **Up to 200 rows per query.** Point lookups and small filtered scans fit. Large result sets don't.
* **Not for many writers competing over one item.** The state is read-only and derived from the stream. Use a database when applications need to update the same record transactionally.
* **Not for large analytical scans.** Use Iceberg for those, which is covered in the next section.

For a Lightning Tables example that serves aggregates computed by a Flink process table function, see [Part 3 of the Analytics series](https://developer.confluent.io/confluent-tutorials/analytics-lightning-queries/).

## Query the same state as an Iceberg table

Data engineers and analysts want the same customers in a table format their tools understand. Enable Tableflow on the topic, using Confluent-managed storage so there's no bucket to configure:

```shell
confluent tableflow topic enable customer_360 --cluster $CONFLUENT_CLUSTER_ID
```

`Phase` becomes `RUNNING` within a minute or two. If `describe` reports that the table isn't found, run `enable` again.

```shell
confluent tableflow topic describe customer_360 --cluster $CONFLUENT_CLUSTER_ID
```

For an upsert topic like this one, Tableflow keeps the Iceberg table at one row per customer, and a customer deleted in Postgres eventually disappears from it too.

To query it, run Spark in Docker, connected to Tableflow's Iceberg REST catalog. (The [Analytics series](https://developer.confluent.io/confluent-tutorials/analytics-tableflow/) goes deeper on Tableflow and querying Iceberg with Spark.) First create an API key scoped to Tableflow:

```shell
confluent api-key create --resource tableflow --description "CDC tutorial Tableflow"
```

Save the key and secret, then set the variables that the Spark container reads. The REST catalog endpoint is built from your organization and environment IDs:

```shell
export TABLEFLOW_API_KEY=<TABLEFLOW_API_KEY>
export TABLEFLOW_API_SECRET=<TABLEFLOW_API_SECRET>
export TABLEFLOW_REST_URI=https://tableflow.us-east-1.aws.confluent.cloud/iceberg/catalog/organizations/$(confluent organization describe -o json | jq -r .id)/environments/$CONFLUENT_ENV_ID
```

Start the container. The [`docker-compose.yml`](https://github.com/confluentinc/tutorials/blob/master/cdc-serve-current-state/docker-compose.yml) file runs Spark with Tableflow's REST catalog as the default catalog, using the variables you just set:

```shell
docker compose -f cdc-serve-current-state/docker-compose.yml up -d spark-iceberg
```

Then query the table:

```shell
docker exec cdc-spark-iceberg spark-sql -e \
  "SELECT id, name, membership, order_count, lifetime_value, open_tickets FROM \`$CONFLUENT_CLUSTER_ID\`.\`customer_360\` ORDER BY id;" \
  | column -t -s $'\t'
```

If the query returns no rows, Tableflow is still writing the first data files, which can take a few minutes. Run it again. You see the same values the Lightning Tables queries returned:

```plaintext
1  Ada Park      platinum  2  155.5   0
2  Ben Ortiz     platinum  2  139.99  1
3  Chloe Nguyen  silver    0  0.0     0
```

Customer 4, deleted in Part 2, is absent. The Iceberg table also answers questions a Lightning Tables query can't, such as average lifetime value by membership level:

```shell
docker exec cdc-spark-iceberg spark-sql -e \
  "SELECT membership, COUNT(*) AS customers, ROUND(AVG(lifetime_value), 2) AS avg_lifetime_value FROM \`$CONFLUENT_CLUSTER_ID\`.\`customer_360\` GROUP BY membership ORDER BY membership;" \
  | column -t -s $'\t'
```

Result:

```plaintext
platinum  2  147.75
silver    1  0.0
```

## What you built

Across the series, you:

* Captured every change from a local Postgres database with a CDC connector (Part 1)
* Rebuilt one customer record from three change streams with Flink SQL (Part 2)
* Served that record to applications through Lightning Tables and to analytics through Iceberg (Part 3)

Postgres stayed the system of record the whole time, and each consumer reads from a definition of the customer that's maintained in one place.

## Related Streamhouse tutorials

* **[Streamhouse for Analytics](https://developer.confluent.io/confluent-tutorials/analytics-tableflow/).** Land a Kafka topic in Iceberg with Tableflow, query it with Spark, and serve computed results with Lightning Tables.
* **[Streamhouse for AI Agents](https://developer.confluent.io/confluent-tutorials/agentic-ai-model-tool-setup/flinksql/).** Build a Flink SQL streaming agent that calls an LLM and MCP tools. In [Part 3](https://developer.confluent.io/confluent-tutorials/agentic-ai-real-time-context/flinksql/), the agent reads current state through a Lightning Tables MCP endpoint, like the one customer 360 now has.

## Clean up

Remove the apps, the Spark container, and the CDC containers and Postgres's data from the top-level `tutorials` directory:

```shell
docker compose -f cdc-serve-current-state/docker-compose.yml down
docker compose -f cdc-capture-postgres/docker-compose.yml down -v
```

Then delete the Confluent Cloud environment from Part 1. First get its ID, which looks like `env-123456`:

```shell
confluent environment list
```

Deleting the environment also deletes the cluster, topics, Flink compute pool and statements, and the Lightning Tables and Tableflow topics:

```shell
confluent environment delete <ENVIRONMENT_ID>
```

API keys outlive the environment, so list yours:

```shell
confluent api-key list --current-user -o json
```

Then delete each key from this series: Kafka and Schema Registry (Part 1) and global and Tableflow (this part):

```shell
confluent api-key delete <API_KEY>
```
