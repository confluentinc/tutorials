"""Mock support console: shows what an agent needs to know about a customer on a call."""
import time

import streamlit as st

from customer_lookup import get_customer, pick_customer

st.set_page_config(page_title="Support console", page_icon="🎧", layout="wide")
st.title("🎧 Support console")
customer_id = pick_customer()


@st.fragment(run_every=5)
def console(customer_id):
    customer = get_customer(customer_id)
    if customer is None:
        st.warning(f"Customer {customer_id} no longer exists.")
        return
    st.subheader(f"{customer['name']} ({customer['email']})")
    cols = st.columns(5)
    cols[0].metric("Membership", customer["membership"])
    cols[1].metric("Open tickets", customer["open_tickets"])
    cols[2].metric("Last order", customer["last_order_status"] or "none")
    cols[3].metric("Orders", customer["order_count"])
    cols[4].metric("Lifetime value", f"${customer['lifetime_value']:.2f}")
    if customer["open_tickets"] > 0:
        st.warning(f"{customer['name']} has {customer['open_tickets']} open support ticket(s).")
    st.caption(f"Looked up from customer_360 at {time.strftime('%H:%M:%S')}. Refreshes every 5 seconds.")


console(customer_id)
