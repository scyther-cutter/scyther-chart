#!/usr/bin/env python3
import base64
import hashlib
import os
import sys

password = sys.argv[1].encode()
salt = os.urandom(4)
print(base64.b64encode(salt + hashlib.sha256(salt + password).digest()).decode())
