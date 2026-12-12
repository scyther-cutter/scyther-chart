#!/usr/bin/env python3
"""Imprime o password_hash do RabbitMQ (rabbit_password_hashing_sha256) para uma senha.

Uso: scripts/rabbitmq-password-hash.py 'minha-senha'
"""
import base64
import hashlib
import os
import sys

password = sys.argv[1].encode()
salt = os.urandom(4)
print(base64.b64encode(salt + hashlib.sha256(salt + password).digest()).decode())
