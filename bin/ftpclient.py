#!/usr/bin/env python3
"""Compatibility wrapper for the canonical raw-socket client.

Existing lab commands call bin/ftpclient.py with the historical argument form.
The implementation lives in bin/ftp_client.py.
"""

import os
import runpy
import sys

target = os.path.join(os.path.dirname(os.path.abspath(__file__)), "ftp_client.py")
sys.argv[0] = target
runpy.run_path(target, run_name="__main__")
