#!/usr/bin/env python3

import subprocess
from pathlib import Path

import yaml


CHART = Path(__file__).resolve().parents[2] / "deploy/charts/ceph-csi-drivers"
DRIVERS = {"rbd", "cephfs", "nfs", "nvmeof"}


def render(values):
    manifests = subprocess.check_output(
        ["helm", "template", "test", str(CHART), "-f", "-"],
        input=yaml.safe_dump(values),
        text=True,
    )
    drivers = {}
    defaults = None
    for manifest in filter(None, yaml.safe_load_all(manifests)):
        if manifest["kind"] == "Driver":
            name = manifest["metadata"]["name"].split(".", 1)[0]
            drivers[name] = manifest["spec"]
        elif manifest["kind"] == "OperatorConfig":
            defaults = manifest["spec"]["driverSpecDefaults"]
    assert drivers.keys() == DRIVERS
    return drivers, defaults


def test_inheritance():
    tolerations = [{"key": "ceph", "operator": "Exists"}]
    drivers, defaults = render({
        "operatorConfig": {
            "driverSpecDefaults": {
                "log": {"verbosity": 4, "rotation": {"enabled": False}},
                "nodePlugin": {"tolerations": tolerations},
                "controllerPlugin": {"tolerations": tolerations},
            },
        },
        "drivers": {
            "rbd": {
                "log": {"verbosity": 0, "rotation": {"enabled": True}},
                "nodePlugin": {"tolerations": []},
                "controllerPlugin": {"tolerations": []},
            },
            "cephfs": {"log": {"rotation": {"enabled": False}}},
        },
    })
    assert defaults["log"] == {"verbosity": 4}
    for plugin in ("nodePlugin", "controllerPlugin"):
        assert defaults[plugin]["tolerations"] == tolerations
        assert drivers["rbd"][plugin]["tolerations"] == []
        for name in DRIVERS - {"rbd"}:
            assert "tolerations" not in drivers[name][plugin], (name, plugin)
    assert drivers["rbd"]["log"] == {
        "verbosity": 0,
        "rotation": {"maxFiles": 7, "maxLogSize": "10G", "periodicity": "daily"},
    }
    assert drivers["cephfs"]["log"] == {"verbosity": 4}
    assert "log" not in drivers["nfs"]
    assert "log" not in drivers["nvmeof"]


def test_external_operator_config():
    drivers, defaults = render({
        "operatorConfig": {"create": False, "driverSpecDefaults": None},
        "drivers": {"rbd": {"log": {"rotation": {"enabled": True}}}},
    })
    assert defaults is None
    assert drivers["rbd"]["log"] == {
        "verbosity": 0,
        "rotation": {"maxFiles": 7, "maxLogSize": "10G", "periodicity": "daily"},
    }
    for name, spec in drivers.items():
        if name != "rbd":
            assert "log" not in spec, name
        for plugin in ("nodePlugin", "controllerPlugin"):
            assert "tolerations" not in spec[plugin], (name, plugin)


def test_rotation_can_be_disabled_for_one_driver():
    drivers, defaults = render({
        "drivers": {"rbd": {"log": {"rotation": {"enabled": False}}}},
    })
    assert "rotation" in defaults["log"]
    assert drivers["rbd"]["log"] == {"verbosity": 0}


if __name__ == "__main__":
    test_inheritance()
    test_external_operator_config()
    test_rotation_can_be_disabled_for_one_driver()
