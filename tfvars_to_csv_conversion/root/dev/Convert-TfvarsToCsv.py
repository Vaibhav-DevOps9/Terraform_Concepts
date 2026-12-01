#!/usr/bin/env python3
"""
Convert a literal Terraform .tfvars map-of-objects file to a generic typed CSV.

Requires:
    python -m pip install python-hcl2

The CSV is compatible with a generic CSV -> tfvars converter that understands
explicit type prefixes: string:, number:, bool:, list:, object:, and null.
"""

from __future__ import annotations

import csv
import json
import sys
from pathlib import Path
from typing import Any


def unwrap_object(value: Any, context: str) -> dict:
    """Accept a dict, or a one-element wrapper list containing a dict."""
    if isinstance(value, dict):
        return value
    if isinstance(value, list) and len(value) == 1 and isinstance(value[0], dict):
        return value[0]
    raise ValueError(
        f"{context} must be an HCL object/map. "
        f"Parser returned {type(value).__name__}; expressions and non-map "
        "top-level variables are not supported by this CSV schema."
    )


def encode_value(value: Any, context: str) -> str:
    """Encode Python values with explicit type prefixes for round-trip safety."""
    if value is None:
        return "null"

    # bool must be checked before int because bool subclasses int in Python.
    if isinstance(value, bool):
        return "bool:true" if value else "bool:false"

    if isinstance(value, (int, float)):
        if isinstance(value, float) and (value != value or value in (float("inf"), float("-inf"))):
            raise ValueError(f"{context}: non-finite numbers are not supported.")
        return f"number:{value}"

    if isinstance(value, str):
        return "string:" + value

    if isinstance(value, list):
        # JSON representation preserves nested lists/objects and scalar types.
        return "list:" + json.dumps(value, ensure_ascii=False, separators=(",", ":"))

    if isinstance(value, dict):
        return "object:" + json.dumps(value, ensure_ascii=False, separators=(",", ":"))

    raise ValueError(
        f"{context}: unsupported parsed value type {type(value).__name__}. "
        "Refusing to silently stringify it."
    )


def main() -> int:
    if len(sys.argv) != 3:
        print(
            "Usage: Convert-TfvarsToCsv.py <input.tfvars> <output.csv>",
            file=sys.stderr,
        )
        return 2

    input_path = Path(sys.argv[1]).resolve()
    output_path = Path(sys.argv[2]).resolve()

    try:
        import hcl2
    except ImportError:
        print(
            "Missing dependency: python-hcl2\n"
            "Install it with: python -m pip install python-hcl2",
            file=sys.stderr,
        )
        return 3

    if not input_path.is_file():
        print(f"Input tfvars file not found: {input_path}", file=sys.stderr)
        return 4

    try:
        with input_path.open("r", encoding="utf-8-sig") as handle:
            parsed = hcl2.load(handle)

        if not isinstance(parsed, dict) or not parsed:
            raise ValueError("The tfvars file contains no top-level variables.")

        output_rows: list[dict[str, str]] = []
        attribute_names: list[str] = []
        seen_attributes: set[str] = set()

        for resource_type, raw_resources in parsed.items():
            resources = unwrap_object(raw_resources, f"Top-level variable '{resource_type}'")

            for resource_key, raw_attributes in resources.items():
                attributes = unwrap_object(
                    raw_attributes,
                    f"Resource '{resource_type}.{resource_key}'",
                )

                row: dict[str, str] = {
                    "resource_type": str(resource_type),
                    "resource_key": str(resource_key),
                }

                for attribute_name, value in attributes.items():
                    attribute_name = str(attribute_name)

                    if attribute_name in ("resource_type", "resource_key"):
                        raise ValueError(
                            f"Attribute name '{attribute_name}' conflicts with a reserved CSV column."
                        )

                    row[attribute_name] = encode_value(
                        value,
                        f"{resource_type}.{resource_key}.{attribute_name}",
                    )

                    if attribute_name not in seen_attributes:
                        seen_attributes.add(attribute_name)
                        attribute_names.append(attribute_name)

                output_rows.append(row)

        if not output_rows:
            raise ValueError("No resource entries were found in the tfvars file.")

        fieldnames = ["resource_type", "resource_key"] + attribute_names
        output_path.parent.mkdir(parents=True, exist_ok=True)

        with output_path.open("w", newline="", encoding="utf-8-sig") as handle:
            writer = csv.DictWriter(
                handle,
                fieldnames=fieldnames,
                extrasaction="raise",
                restval="",
            )
            writer.writeheader()
            writer.writerows(output_rows)

        print("HCL parser       : python-hcl2")
        print(f"Input tfvars     : {input_path}")
        print(f"Output CSV       : {output_path}")
        print(f"Resource types   : {len({row['resource_type'] for row in output_rows})}")
        print(f"Resource rows    : {len(output_rows)}")
        print(f"Attribute columns: {len(attribute_names)}")
        return 0

    except Exception as exc:
        print(f"Conversion error: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
