#!/usr/bin/env python3
"""Read audit-gate rows (`snow sql --format json`) on stdin; print 'check=failures; ...'."""

import json
import sys

print("; ".join(f"{r['CHECK_NAME']}={r['FAILURES']}" for r in json.load(sys.stdin)))
