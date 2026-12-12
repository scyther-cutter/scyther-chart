#!/usr/bin/env python3
"""Gera no chart as cópias do que o ambiente local já declara, ou confere se estão em dia (--check)."""
import json
import sys
from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parent.parent
LOCAL_DEFINITIONS = ROOT / "local/rabbitmq/definitions.json"
CHART_TOPOLOGY = ROOT / "charts/scyther/files/rabbitmq/topology.json"
LOCAL_ALERTS = ROOT / "local/observability/prometheus/alerts.yml"
CHART_VALUES = ROOT / "charts/scyther/values.yaml"


def topology() -> str:
    definitions = json.loads(LOCAL_DEFINITIONS.read_text())
    # Usuário e permissões vêm dos values do chart: a senha da nuvem não é a do compose.
    definitions.pop("users", None)
    definitions.pop("permissions", None)
    return json.dumps(definitions, indent=2, ensure_ascii=False) + "\n"


def alerts_match() -> bool:
    values = yaml.safe_load(CHART_VALUES.read_text())
    in_chart = values["prometheus"]["serverFiles"]["alerting_rules.yml"]
    return in_chart == yaml.safe_load(LOCAL_ALERTS.read_text())


def main() -> int:
    check = "--check" in sys.argv
    expected = topology()
    ok = True
    if check:
        if not CHART_TOPOLOGY.exists() or CHART_TOPOLOGY.read_text() != expected:
            print(f"{CHART_TOPOLOGY.relative_to(ROOT)} desatualizado: rode make sync")
            ok = False
    else:
        CHART_TOPOLOGY.write_text(expected)
    if not alerts_match():
        print("alertas divergem entre local/observability/prometheus/alerts.yml e prometheus.serverFiles do values.yaml")
        ok = False
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
