#!/usr/bin/env python3
"""Read `SHOW TASKS|ALERTS ... --format json` on stdin; print ALTER ... SUSPEND statements.

    snow sql --format json -q "SHOW TASKS IN DATABASE X" | python scripts/ci/suspend_stmts.py TASK
"""

import json
import sys

kind = sys.argv[1].upper()
assert kind in ("TASK", "ALERT")
for o in json.load(sys.stdin):
    print(f'ALTER {kind} "{o["database_name"]}"."{o["schema_name"]}"."{o["name"]}" SUSPEND;')
