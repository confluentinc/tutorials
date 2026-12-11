"""Mock checkout page: looks up the customer's membership level and applies a discount."""
import time

import streamlit as st

from customer_lookup import get_customer, pick_customer

DISCOUNTS = {"standard": 0, "silver": 5, "gold": 10, "platinum": 15}
CART = [("Running shoes", 89.99), ("Water bottle", 14.50), ("Socks (3-pack)", 12.00)]

st.set_page_config(page_title="Checkout", page_icon="🛒")
st.title("🛒 Checkout")
customer_id = pick_customer()


@st.fragment(run_every=5)
def checkout(customer_id):
    customer = get_customer(customer_id)
    if customer is None:
        st.warning(f"Customer {customer_id} no longer exists.")
        return
    discount = DISCOUNTS.get(customer["membership"], 0)
    subtotal = sum(price for _, price in CART)
    st.subheader(f"Hi, {customer['name']}")
    st.write(f"Membership: **{customer['membership']}**")
    for item, price in CART:
        st.write(f"{item}: ${price:.2f}")
    st.divider()
    st.write(f"Subtotal: ${subtotal:.2f}")
    st.write(f"Member discount ({discount}%): -${subtotal * discount / 100:.2f}")
    st.subheader(f"Total: ${subtotal * (100 - discount) / 100:.2f}")
    st.caption(f"Looked up from customer_360 at {time.strftime('%H:%M:%S')}. Refreshes every 5 seconds.")


checkout(customer_id)
