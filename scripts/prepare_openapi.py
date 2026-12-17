#!/usr/bin/env python3
"""Make the InterlinedList OpenAPI document digestible by swift-openapi-generator.

- Hoists JSON Schema `$defs` blocks into `components.schemas` and rewrites `#/$defs/...` refs.
- Drops admin-only operations (not used by the Mac app) to keep the generated client small.
"""
import json, sys

src, dst = sys.argv[1], sys.argv[2]
doc = json.load(open(src))
schemas = doc["components"]["schemas"]
renames = {}

def hoist(owner, obj):
    defs = obj.pop("$defs", None)
    if not defs:
        return
    for name, schema in defs.items():
        new = f"{owner}{name.strip('_').title().replace('_', '')}"
        renames[f"#/$defs/{name}"] = f"#/components/schemas/{new}"
        schemas[new] = schema

for name in list(schemas):
    hoist(name, schemas[name])

def rewrite(o):
    if isinstance(o, dict):
        if isinstance(o.get("$ref"), str) and o["$ref"] in renames:
            o["$ref"] = renames[o["$ref"]]
        for v in o.values():
            rewrite(v)
    elif isinstance(o, list):
        for v in o:
            rewrite(v)

rewrite(doc)
for path in [p for p in doc["paths"] if p.startswith("/v1/admin") or p.startswith("/hooks/")]:
    del doc["paths"][path]
json.dump(doc, open(dst, "w"), indent=1, sort_keys=True)
print(f"hoisted {len(renames)} $defs; {len(doc['paths'])} paths kept")
