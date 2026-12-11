#!/bin/bash
# Makes the Tableflow REST Catalog the default Spark catalog in this container,
# so that `spark-sql` can query Tableflow tables without extra configuration.
cat >> /opt/spark/conf/spark-defaults.conf <<CONF
spark.sql.catalog.tableflow                                  org.apache.iceberg.spark.SparkCatalog
spark.sql.catalog.tableflow.type                             rest
spark.sql.catalog.tableflow.uri                              $TABLEFLOW_REST_URI
spark.sql.catalog.tableflow.credential                       $TABLEFLOW_API_KEY:$TABLEFLOW_API_SECRET
spark.sql.catalog.tableflow.io-impl                          org.apache.iceberg.aws.s3.S3FileIO
spark.sql.catalog.tableflow.rest-metrics-reporting-enabled   false
spark.sql.catalog.tableflow.s3.remote-signing-enabled        true
spark.sql.defaultCatalog                                     tableflow
CONF
exec ./entrypoint.sh "$@"
