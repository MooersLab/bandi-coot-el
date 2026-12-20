#!/usr/bin/env python3
"""Run the Bandicoot bridge with a stand-in for Coot, for testing.

Usage: fake-bridge.py /path/to/site-packages/coot [port]

It loads the real bandicoot_ai package from the given folder, supplies a tiny
fake coot module, and serves until it is killed. The bridge file is written
under $HOME/.bandicoot-ai, so point HOME at a scratch folder first.
"""

import os
import sys
import time
import types

DEFAULT_PORT = 18766
TIMER_INTERVAL_SECONDS = 0.02

MOLECULE_NAMES = ["model.pdb", "map.mtz"]
MODEL = 0  # index of the coordinate model in MOLECULE_NAMES
MAP = 1  # index of the map in MOLECULE_NAMES


def make_fake_coot(timers):
    """Return a stand-in coot module that appends its callbacks to timers."""
    coot = types.ModuleType("coot")
    coot.bandicoot_python_timeout_add = lambda ms, fn: timers.append(fn) or 1
    coot.use_graphics_interface_state = lambda: 1
    coot.graphics_n_molecules = lambda: len(MOLECULE_NAMES)
    coot.is_valid_model_molecule = lambda i: 1 if i == MODEL else 0
    coot.is_valid_map_molecule = lambda i: 1 if i == MAP else 0
    coot.valid_model_molecule_qm = lambda i: i == MODEL
    coot.molecule_name = lambda i: MOLECULE_NAMES[i]
    coot.rotation_centre_position = lambda axis: [1.0, 2.0, 3.0][axis]
    coot.set_rotation_centre = lambda x, y, z: None
    coot.chain_ids = lambda imol: ["A", "B"]
    return coot


def publish_in_main(module):
    """Copy the public names of a module into __main__, as Coot does."""
    main_module = sys.modules["__main__"]
    for name, value in vars(module).items():
        if not name.startswith("_"):
            setattr(main_module, name, value)


def main():
    """Serve the bridge until the process is killed."""
    package_dir = os.path.abspath(sys.argv[1])
    port = int(sys.argv[2]) if len(sys.argv) > 2 else DEFAULT_PORT

    timers = []
    fake_coot = make_fake_coot(timers)
    sys.modules["coot"] = fake_coot
    publish_in_main(fake_coot)

    # The real package imports coot, so it must load after the stand-in.
    sys.path.insert(0, package_dir)
    import bandicoot_ai

    bandicoot_ai.start(port)
    try:
        while True:
            for callback in timers:
                callback()
            time.sleep(TIMER_INTERVAL_SECONDS)
    except KeyboardInterrupt:
        bandicoot_ai.stop()


if __name__ == "__main__":
    main()
