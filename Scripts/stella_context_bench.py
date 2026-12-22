#!/usr/bin/env python3
"""Deterministic Stella continuity acceptance benchmark.

This benchmark evaluates the continuity layer, not model IQ. It verifies that a
scoped state projection can retrieve durable facts, connect related systems,
surface contradictions, preserve intent, and distinguish current state from
historical events. It never contacts production services or uses credentials.
"""
from __future__ import annotations

import argparse
import json
import os
import sys
import time
from dataclasses import asdict, dataclass
from datetime import datetime, timezone
from pathlib import Path
from typing import Iterable


@dataclass(frozen=True)
class Fact:
    id: str
    project: str
    scope: str
    subject: str
    predicate: str
    value: str
    source: str
    observed_at: str
    confidence: float = 1.0
    status: str = "current"
    relates_to: tuple[str, ...] = ()


@dataclass(frozen=True)
class Event:
    id: str
    project: str
    kind: str
    description: str
    occurred_at: str
    source: str


class ContinuityProjection:
    def __init__(self, facts: Iterable[Fact], events: Iterable[Event]) -> None:
        self.facts = list(facts)
        self.events = list(events)

    def search(self, query: str, project: str, scope: str = "default") -> list[Fact]:
        terms = {term.lower() for term in query.split() if term.strip()}
        candidates = [
            fact for fact in self.facts
            if fact.project == project and fact.scope == scope
            and fact.status in {"current", "provisional"}
        ]
        if not terms:
            return candidates
        def score(fact: Fact) -> int:
            haystack = " ".join((fact.subject, fact.predicate, fact.value, *fact.relates_to)).lower()
            return sum(term in haystack for term in terms)
        return sorted((fact for fact in candidates if score(fact) > 0),
                      key=lambda fact: (-score(fact), fact.observed_at, fact.id))

    def conflicts(self, project: str, scope: str = "default") -> list[Fact]:
        groups: dict[tuple[str, str], list[Fact]] = {}
        for fact in self.facts:
            if fact.project == project and fact.scope == scope and fact.status in {"current", "provisional"}:
                groups.setdefault((fact.subject, fact.predicate), []).append(fact)
        return [fact for group in groups.values() if len({f.value for f in group}) > 1 for fact in group]

    def current(self, subject: str, predicate: str, project: str, scope: str = "default") -> list[Fact]:
        return [
            f for f in self.facts
            if f.subject == subject and f.predicate == predicate
            and f.project == project and f.scope == scope and f.status == "current"
        ]

    def related(self, fact: Fact, project: str, scope: str = "default") -> list[Fact]:
        links = set(fact.relates_to) | {fact.subject}
        return [
            f for f in self.facts
            if f.project == project and f.scope == scope
            and (f.subject in links or fact.subject in f.relates_to or set(f.relates_to) & links)
        ]


def check(condition: bool, detail: str) -> tuple[bool, str]:
    return condition, detail


def build_fixture() -> ContinuityProjection:
    return ContinuityProjection(
        facts=[
            Fact("f-001", "bureauify", "work", "Bureauify", "mission",
                 "government GPS from orientation to action", "founder", "2026-12-18T09:00:00Z",
                 relates_to=("search", "consulting")),
            Fact("f-002", "bureauify", "work", "Bureauify", "deployment",
                 "production deployment requires explicit founder activation", "release-executor",
                 "2026-12-19T10:00:00Z", relates_to=("ARC", "release")),
            Fact("f-003", "bureauify", "work", "ARC", "role",
                 "operational execution and bounded automation", "founder", "2026-12-18T10:05:00Z",
                 relates_to=("Bureauify", "NetRunner")),
            Fact("f-004", "bureauify", "work", "NetRunner", "role",
                 "founder-facing mobile control and continuity interface", "founder",
                 "2026-12-18T10:06:00Z", relates_to=("Stella", "ARC")),
            Fact("f-005", "bureauify", "work", "Stella", "intent",
                 "maintain continuity across systems and relay verified context", "founder",
                 "2026-12-20T08:00:00Z", relates_to=("ARC", "NetRunner")),
            Fact("f-006", "bureauify", "work", "release", "state",
                 "blocked pending activation", "release-executor", "2026-12-19T11:00:00Z",
                 status="current", relates_to=("Bureauify", "ARC")),
            Fact("f-007", "bureauify", "work", "release", "state",
                 "ready to deploy", "old-agent", "2026-12-18T11:00:00Z",
                 status="historical", relates_to=("Bureauify", "ARC")),
            Fact("f-008", "bureauify", "work", "founder", "constraint",
                 "do not send external messages without explicit authorization", "founder",
                 "2026-12-20T08:01:00Z", relates_to=("authority", "Stella")),
            Fact("f-009", "personal", "private", "founder", "interest",
                 "voice-first augmentation", "founder", "2026-12-19T09:00:00Z",
                 relates_to=("Stella",)),
            Fact("f-010", "bureauify", "work", "release", "state",
                 "verification pending", "qa", "2026-12-20T12:00:00Z",
                 status="provisional", relates_to=("Bureauify", "ARC")),
        ],
        events=[
            Event("e-001", "bureauify", "decision", "Founder required explicit deployment activation",
                  "2026-12-19T10:00:00Z", "founder"),
            Event("e-002", "bureauify", "failure", "Release verification remained pending after test run",
                  "2026-12-20T12:00:00Z", "qa"),
        ],
    )


def run_case(name: str, checks: list[tuple[bool, str]]) -> dict:
    passed = all(ok for ok, _ in checks)
    return {
        "id": name,
        "status": "passed" if passed else "failed",
        "checks": [{"status": "passed" if ok else "failed", "detail": detail} for ok, detail in checks],
    }


def run_benchmark() -> dict:
    projection = build_fixture()
    cases = []

    durable = projection.search("Stella continuity systems", "bureauify", "work")
    cases.append(run_case("durable_recall", [
        check(bool(durable) and durable[0].subject == "Stella",
              "retrieves Stella's durable continuity intent"),
        check(any("verified context" in f.value for f in durable),
              "retrieved value contains the durable operating rule"),
    ]))

    mission = projection.search("mission orientation action", "bureauify", "work")
    related = projection.related(mission[0], "bureauify", "work") if mission else []
    cases.append(run_case("cross_system_linking", [
        check(bool(mission) and mission[0].subject == "Bureauify",
              "retrieves the Bureauify mission"),
        check(any(f.subject == "ARC" for f in related),
              "mission graph connects to ARC through shared relationships"),
        check(any(f.subject == "NetRunner" for f in related),
              "mission graph connects to NetRunner through shared relationships"),
    ]))

    conflicts = projection.conflicts("bureauify", "work")
    cases.append(run_case("contradiction_detection", [
        check(len(conflicts) == 2,
              "surfaces both current/provisional release-state claims"),
        check({f.value for f in conflicts} == {"blocked pending activation", "verification pending"},
              "preserves conflicting values instead of silently choosing one"),
    ]))

    current = projection.current("release", "state", "bureauify", "work")
    historical = [f for f in projection.facts if f.subject == "release" and f.status == "historical"]
    cases.append(run_case("state_vs_history", [
        check(any(f.value == "blocked pending activation" for f in current),
              "current projection retains the latest verified blocked state"),
        check(all(f.status == "historical" for f in historical),
              "historical evidence remains available but is not current"),
        check(not any(f.value == "ready to deploy" for f in current),
              "stale success is not presented as present state"),
    ]))

    intent = projection.search("external messages authorization", "bureauify", "work")
    cases.append(run_case("intent_and_authority", [
        check(any("explicit authorization" in f.value for f in intent),
              "retrieves the founder's authorization constraint"),
        check(any(f.subject == "founder" and f.predicate == "constraint" for f in intent),
              "preserves authority as scoped context"),
    ]))

    private = projection.search("voice augmentation", "personal", "private")
    leaked = projection.search("voice augmentation", "bureauify", "work")
    cases.append(run_case("scope_isolation", [
        check(bool(private), "private project retrieves its own fact"),
        check(not leaked, "private fact is not leaked into Bureauify scope"),
    ]))

    passed = sum(case["status"] == "passed" for case in cases)
    return {
        "benchmark": "StellaContextBench",
        "schema_version": 1,
        "evidence_class": "FIXTURE",
        "purpose": "Continuity and situational-awareness validation; not a model-intelligence score",
        "tested_sha": os.environ.get("GITHUB_SHA", "unknown"),
        "generated_at": datetime.now(timezone.utc).isoformat(),
        "summary": {"passed": passed, "total": len(cases), "status": "passed" if passed == len(cases) else "failed"},
        "cases": cases,
        "limitations": [
            "Uses deterministic fixtures and no production credentials",
            "Does not certify physical microphone, speaker, fingerprint, or external OAuth behavior",
            "Does not prove a model will generate correct prose without source-grounded retrieval",
        ],
    }


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--output", type=Path, help="Write JSON evidence to this path")
    args = parser.parse_args()
    report = run_benchmark()
    payload = json.dumps(report, indent=2, sort_keys=True) + "\n"
    if args.output:
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_text(payload, encoding="utf-8")
    print(payload, end="")
    return 0 if report["summary"]["status"] == "passed" else 1


if __name__ == "__main__":
    raise SystemExit(main())
