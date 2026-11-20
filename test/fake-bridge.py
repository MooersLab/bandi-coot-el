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

package_dir = os.path.abspath(sys.argv[1])
port = int(sys.argv[2]) if len(sys.argv) > 2 else 18766
sys.path.insert(0, package_dir)

fake = types.ModuleType("coot")
timers = []
names = ["model.pdb", "map.mtz"]
fake.bandicoot_python_timeout_add = lambda ms, fn: timers.append(fn) or 1
fake.use_graphics_interface_state = lambda: 1
fake.graphics_n_molecules = lambda: len(names)
fake.is_valid_model_molecule = lambda i: 1 if i == 0 else 0
fake.is_valid_map_molecule = lambda i: 1 if i == 1 else 0
fake.valid_model_molecule_qm = lambda i: i == 0
fake.molecule_name = lambda i: names[i]
fake.rotation_centre_position = lambda axis: [1.0, 2.0, 3.0][axis]
fake.set_rotation_centre = lambda x, y, z: None
fake.chain_ids = lambda imol: ["A", "B"]
sys.modules["coot"] = fake

import __main__  # noqa: E402
for name in dir(fake):
    if not name.startswith("_"):
        setattr(__main__, name, getattr(fake, name))

import bandicoot_ai  # noqa: E402

bandicoot_ai.start(port)
try:
    while True:
        for fn in timers:
            fn()
        time.sleep(0.02)
except KeyboardInterrupt:
    bandicoot_ai.stop()
