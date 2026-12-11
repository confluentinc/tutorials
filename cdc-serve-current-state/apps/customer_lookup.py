"""Shared helpers for the mock apps: look up customers from the customer_360 Lightning Table."""
import base64
import os

import requests
import streamlit as st

COLUMNS = ["id", "name", "email", "membership", "order_count", "lifetime_value",
           "last_order_status", "open_tickets"]


def _config(name):
    value = os.environ.get(name)
    if not value:
        st.error(f"Set the {name} environment variable and restart the app.")
        st.stop()
    return value


API_KEY = _config("CONFLUENT_API_KEY")
API_SECRET = _config("CONFLUENT_API_SECRET")
ENV_ID = _config("CONFLUENT_ENV_ID")
CLUSTER_ID = _config("CONFLUENT_CLUSTER_ID")
REGION = os.environ.get("CONFLUENT_REGION", "us-east-1")
ENDPOINT = (os.environ.get("LIGHTNING_ENDPOINT")
            or f"https://sql.{REGION}.aws.confluent.cloud/query/v1alpha1")
TOKEN = base64.b64encode(f"{API_KEY}:{API_SECRET}".encode()).decode()


def query(sql):
    """Run a lightning query and return the rows, or stop the app with the API's error message."""
    resp = requests.post(
        ENDPOINT,
        headers={"Authorization": f"Basic {TOKEN}", "Content-Type": "application/json"},
        json={"catalog_name": ENV_ID, "database_name": CLUSTER_ID, "query": sql},
        timeout=10,
    )
    if not resp.ok:
        st.error(f"Lightning query failed ({resp.status_code}): {resp.text}")
        st.stop()
    return resp.json()["result"]["data"]


@st.cache_data(ttl=10)
def customer_choices():
    """(id, name) pairs for the customer picker."""
    return [(int(row[0]), row[1]) for row in query("SELECT id, name FROM customer_360 ORDER BY id")]


def pick_customer():
    """Render a customer picker in the sidebar and return the selected customer id."""
    choices = customer_choices()
    if not choices:
        st.info("No customers found in customer_360 yet. Check that the pipeline is running and the table is populated.")
        st.stop()
    ids = [cid for cid, _ in choices]
    selected = st.sidebar.selectbox(
        "Customer", ids, index=ids.index(2) if 2 in ids else 0,
        format_func=lambda cid: f"{cid}: {dict(choices)[cid]}")
    return selected


def get_customer(customer_id):
    """Look up one customer by key. Returns a dict, or None if the customer doesn't exist."""
    rows = query(
        f"SELECT {', '.join(COLUMNS)} FROM customer_360 WHERE id = {int(customer_id)}")
    if not rows:
        return None
    customer = dict(zip(COLUMNS, rows[0]))
    customer["order_count"] = int(customer["order_count"])
    customer["open_tickets"] = int(customer["open_tickets"])
    customer["lifetime_value"] = float(customer["lifetime_value"])
    return customer
