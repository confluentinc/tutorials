#!/bin/bash
# Creates a Kafka API key and a Schema Registry API key for the active Confluent Cloud
# environment and cluster, and writes everything the Docker Compose file needs to a .env file.
# It also makes the Kafka key the CLI's active key for the cluster, so you can consume from topics.
# Usage: ./create-env.sh [output-file]   (defaults to .env next to this script)
set -euo pipefail

OUT="${1:-$(cd "$(dirname "$0")" && pwd)/.env}"

for cmd in confluent jq; do
  command -v "$cmd" >/dev/null || { echo "Error: $cmd is required but not installed." >&2; exit 1; }
done

CLUSTER_JSON=$(confluent kafka cluster describe -o json)
SR_JSON=$(confluent schema-registry cluster describe -o json)

CLUSTER_ID=$(jq -r .id <<<"$CLUSTER_JSON")
# The endpoint looks like SASL_SSL://host:9092, but Kafka Connect wants only host:9092
BOOTSTRAP=$(jq -r .endpoint <<<"$CLUSTER_JSON" | sed 's|^SASL_SSL://||')
SR_ID=$(jq -r .cluster <<<"$SR_JSON")
SR_URL=$(jq -r .endpoint_url <<<"$SR_JSON")

echo "Creating a Kafka API key for $CLUSTER_ID..."
KAFKA_KEY_JSON=$(confluent api-key create --resource "$CLUSTER_ID" --description "CDC tutorial Kafka" -o json)
echo "Setting it as the active API key for the CLI..."
confluent api-key use "$(jq -r .api_key <<<"$KAFKA_KEY_JSON")" --resource "$CLUSTER_ID" >/dev/null
echo "Creating a Schema Registry API key for $SR_ID..."
SR_KEY_JSON=$(confluent api-key create --resource "$SR_ID" --description "CDC tutorial Schema Registry" -o json)

umask 077
cat > "$OUT" <<ENV
BOOTSTRAP_SERVERS=$BOOTSTRAP
KAFKA_API_KEY=$(jq -r .api_key <<<"$KAFKA_KEY_JSON")
KAFKA_API_SECRET=$(jq -r .api_secret <<<"$KAFKA_KEY_JSON")
SCHEMA_REGISTRY_URL=$SR_URL
SCHEMA_REGISTRY_API_KEY=$(jq -r .api_key <<<"$SR_KEY_JSON")
SCHEMA_REGISTRY_API_SECRET=$(jq -r .api_secret <<<"$SR_KEY_JSON")
ENV

echo "Wrote $OUT"
