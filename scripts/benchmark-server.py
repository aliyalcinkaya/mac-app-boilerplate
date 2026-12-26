#!/usr/bin/env python3
"""A pretend payment service for scripts/benchmark: made-up payments, 100 a page, in the shape that Examples/payments.json reads.

Prints its port, then answers until it is stopped. Usage: benchmark-server.py ROWS DELAY_MS
"""
import json, sys, threading, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

ROWS, DELAY = int(sys.argv[1]), int(sys.argv[2]) / 1000
END = int(time.time()) // 86400 * 86400          # last midnight, UTC
STEP = 300 * 86400 / ROWS                        # the rows cover the last 300 days, newest first
ROW = json.dumps({
    "id": "pay_%09d", "object": "payment", "amount": 4900, "amount_captured": 4900, "amount_refunded": 0, "application": None,
    "balance_transaction": "txn_%09d", "billing": {"address": {"city": "Oslo", "country": "NO", "line1": "1 Example Street", "line2": None, "postal_code": "0150", "state": None},
    "email": "person%d@example.com", "name": "Example Person", "phone": None}, "calculated_statement_descriptor": "EXAMPLE", "captured": True, "created": 111222333,
    "currency": "usd", "customer": "cus_%09d", "description": "Subscription update", "disputed": False, "failure_code": None, "failure_message": None, "invoice": "in_%09d",
    "livemode": False, "metadata": {"plan": "pro", "campaign": "spring"}, "outcome": {"network_status": "approved_by_network", "reason": None, "risk_level": "normal", "risk_score": 12,
    "seller_message": "Payment complete.", "type": "authorized"}, "paid": True, "payment_intent": "pi_%09d", "payment_method": "pm_%09d",
    "method": {"card": {"brand": "visa", "checks": {"address_line1_check": "pass", "cvc_check": "pass"}, "country": "US", "exp_month": 4, "exp_year": 2030,
    "funding": "credit", "last4": "4242", "network": "visa", "wallet": None}, "type": "card"}, "receipt_email": None, "receipt_number": None,
    "receipt_url": "https://pay.example.com/receipts/%09d", "refunded": False, "refunds": {"object": "list", "data": [], "has_more": False, "total_count": 0}, "status": "succeeded",
}, separators=(",", ":")).replace("111222333", "%d")
ORDER = (0, 0, 0, None, 0, 0, 0, 0, 0)            # None is `created`; every other place is the row's number


def created(n): return END - 1 - int(n * STEP)
def row(n): return ROW % tuple(created(n) if part is None else n for part in ORDER)


class Handler(BaseHTTPRequestHandler):
    protocol_version, disable_nagle_algorithm, wbufsize = "HTTP/1.1", True, -1

    def do_GET(self):
        parts = urlparse(self.path); query = {k: v[0] for k, v in parse_qs(parts.query).items()}
        if DELAY: time.sleep(DELAY)
        if parts.path != "/v1/payments":
            return self.answer('{"id":"acct_example","name":"Example Shop"}')
        low, high = int(query.get("from", 0)), int(query.get("to", END))
        first = max(0, int((END - 1 - high) / STEP) - 2)
        while first < ROWS and created(first) > high: first += 1
        if "after" in query: first = int(query["after"][4:]) + 1
        size = int(query.get("limit", 10)); rows = []
        for n in range(first, min(ROWS, first + size)):
            if created(n) < low: break
            rows.append(row(n))
        after = first + len(rows)
        more = len(rows) == size and after < ROWS and created(after) >= low
        self.answer('{"object":"list","url":"/v1/payments","has_more":%s,"data":[%s]}' % ("true" if more else "false", ",".join(rows)))

    def answer(self, text):
        body = text.encode()
        self.send_response(200); self.send_header("Content-Type", "application/json"); self.send_header("Content-Length", str(len(body))); self.end_headers()
        self.wfile.write(body)

    def log_message(self, *_): pass


server = ThreadingHTTPServer(("127.0.0.1", 0), Handler); server.daemon_threads = True
print(server.server_port, flush=True)
server.serve_forever()
