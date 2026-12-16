#!/usr/bin/env python3
"""
Times handsfree_refresh_traversal on one app: median wall time of N calls.

Usage (from project root, after `make build`):
    python3 scripts/bench_traversal.py --app Finder [--runs 5]
"""

import argparse
import contextlib
import io
import statistics
import time

from test_mcp import SERVER_BIN, MCPClient


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--app", required=True)
    parser.add_argument("--runs", type=int, default=5)
    args = parser.parse_args()

    with contextlib.redirect_stdout(io.StringIO()):  # the client logs every call
        client = MCPClient(SERVER_BIN)
        client.initialize()
        opened = client.call_tool("handsfree_open_application_and_traverse", {"identifier": args.app})
    if opened.pid is None:
        raise SystemExit(f"could not open {args.app}: {opened.raw}")

    times = []
    result = opened
    for _ in range(args.runs):
        start = time.perf_counter()
        with contextlib.redirect_stdout(io.StringIO()):
            result = client.call_tool("handsfree_refresh_traversal", {"pid": opened.pid})
        times.append((time.perf_counter() - start) * 1000)
    client.close()

    median_ms = statistics.median(times)
    elements = int(result._fields.get("elements", 0))
    truncated = "truncated" in result._fields
    print(
        f"app={args.app} runs={args.runs} median_ms={median_ms:.0f} elements={elements} "
        f"truncated={'true' if truncated else 'false'} elements_per_s={elements / (median_ms / 1000):.0f}"
    )


if __name__ == "__main__":
    main()
