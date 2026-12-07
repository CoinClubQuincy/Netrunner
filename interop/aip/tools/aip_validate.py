#!/usr/bin/env python3
"""Validate JSON documents against the AIP 0.1 schemas, using only the standard library.

Implements the subset of JSON Schema 2020-12 that the AIP schemas use. A schema keyword this
validator does not implement is an error, so a rule can never be silently skipped.

    python3 aip_validate.py objective-request request.json
    python3 aip_validate.py --fixtures
"""
from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SCHEMAS = ROOT / "schemas"
ANNOTATIONS = {"$schema", "$id", "title", "description", "$defs"}
KEYWORDS = {"$ref", "type", "properties", "required", "additionalProperties", "enum", "const", "pattern",
            "minLength", "maxLength", "minimum", "maximum", "items", "minItems", "maxItems"} | ANNOTATIONS
_cache: dict[str, dict] = {}


def load_schema(file: str) -> dict:
    if file not in _cache:
        _cache[file] = json.loads((SCHEMAS / file).read_text(encoding="utf-8"))
    return _cache[file]


def _resolve(ref: str, current: str) -> tuple[dict, str]:
    file, _, pointer = ref.partition("#")
    file = file or current
    node = load_schema(file)
    for part in [p for p in pointer.split("/") if p]:
        node = node[part]
    return node, file


def _type_ok(value, expected: str) -> bool:
    if expected == "object":
        return isinstance(value, dict)
    if expected == "array":
        return isinstance(value, list)
    if expected == "string":
        return isinstance(value, str)
    if expected == "integer":
        return isinstance(value, int) and not isinstance(value, bool)
    if expected == "number":
        return isinstance(value, (int, float)) and not isinstance(value, bool)
    if expected == "boolean":
        return isinstance(value, bool)
    if expected == "null":
        return value is None
    raise ValueError(f"unsupported type {expected}")


def errors(value, schema: dict, file: str, path: str = "$") -> list[str]:
    unknown = set(schema) - KEYWORDS
    if unknown:
        raise ValueError(f"{file}: unsupported schema keyword(s) {sorted(unknown)} at {path}")
    if "$ref" in schema:
        target, target_file = _resolve(schema["$ref"], file)
        return errors(value, target, target_file, path)
    out: list[str] = []
    if "type" in schema and not _type_ok(value, schema["type"]):
        return [f"{path}: expected {schema['type']}"]
    if "const" in schema and value != schema["const"]:
        out.append(f"{path}: must be {schema['const']!r}")
    if "enum" in schema and value not in schema["enum"]:
        out.append(f"{path}: {value!r} is not one of {schema['enum']}")
    if isinstance(value, str):
        if "minLength" in schema and len(value) < schema["minLength"]:
            out.append(f"{path}: shorter than {schema['minLength']}")
        if "maxLength" in schema and len(value) > schema["maxLength"]:
            out.append(f"{path}: longer than {schema['maxLength']}")
        if "pattern" in schema and not re.search(schema["pattern"], value):
            out.append(f"{path}: does not match {schema['pattern']}")
    if isinstance(value, (int, float)) and not isinstance(value, bool):
        if "minimum" in schema and value < schema["minimum"]:
            out.append(f"{path}: below {schema['minimum']}")
        if "maximum" in schema and value > schema["maximum"]:
            out.append(f"{path}: above {schema['maximum']}")
    if isinstance(value, list):
        if "minItems" in schema and len(value) < schema["minItems"]:
            out.append(f"{path}: fewer than {schema['minItems']} items")
        if "maxItems" in schema and len(value) > schema["maxItems"]:
            out.append(f"{path}: more than {schema['maxItems']} items")
        if "items" in schema:
            for i, item in enumerate(value):
                out += errors(item, schema["items"], file, f"{path}[{i}]")
    if isinstance(value, dict):
        props = schema.get("properties", {})
        for key in schema.get("required", []):
            if key not in value:
                out.append(f"{path}: missing {key}")
        if schema.get("additionalProperties") is False:
            for key in value:
                if key not in props:
                    out.append(f"{path}: unexpected property {key}")
        for key, sub in props.items():
            if key in value:
                out += errors(value[key], sub, file, f"{path}.{key}")
    return out


def validate(kind: str, value) -> list[str]:
    """Errors for `value` against `<kind>.schema.json`; an empty list means valid."""
    file = f"{kind}.schema.json"
    return errors(value, load_schema(file), file)


def check_fixtures() -> int:
    failures = 0
    count = 0
    for expect_valid, folder in ((True, "valid"), (False, "invalid")):
        for path in sorted((ROOT / "fixtures" / folder).glob("*.json")):
            count += 1
            kind = path.name.split(".", 1)[0]
            problems = validate(kind, json.loads(path.read_text(encoding="utf-8")))
            if expect_valid and problems:
                failures += 1
                print(f"FAIL {folder}/{path.name}: {problems}")
            elif not expect_valid and not problems:
                failures += 1
                print(f"FAIL {folder}/{path.name}: accepted but should be refused")
    for file in sorted(SCHEMAS.glob("*.schema.json")):
        _walk(load_schema(file.name), file.name)
    print(f"{count} fixtures, {failures} failure(s)")
    return 1 if failures or count == 0 else 0


def _walk(node, file: str) -> None:
    """Every keyword in every schema must be one this validator implements."""
    if isinstance(node, dict):
        if "type" in node or "$ref" in node or "properties" in node or "enum" in node or "const" in node:
            unknown = set(node) - KEYWORDS
            if unknown:
                raise ValueError(f"{file}: unsupported schema keyword(s) {sorted(unknown)}")
        for key, child in node.items():
            if key in ("properties", "$defs"):
                for sub in child.values():
                    _walk(sub, file)
            elif isinstance(child, (dict, list)) and key not in ("enum", "const"):
                _walk(child, file)
    elif isinstance(node, list):
        for item in node:
            _walk(item, file)


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("kind", nargs="?", help="schema name, e.g. objective-request")
    parser.add_argument("file", nargs="?", help="JSON file to validate")
    parser.add_argument("--fixtures", action="store_true", help="check every fixture")
    args = parser.parse_args(argv)
    if args.fixtures:
        return check_fixtures()
    if not (args.kind and args.file):
        parser.error("give a schema name and a file, or --fixtures")
    problems = validate(args.kind, json.loads(Path(args.file).read_text(encoding="utf-8")))
    for p in problems:
        print(p)
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
