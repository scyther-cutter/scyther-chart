#!/usr/bin/env python3
"""Reenvia as mensagens de uma DLQ para a fila principal, pela API de gestão do RabbitMQ.

Uso: scripts/reenviar-dlq.py <fila>.dlq [--max N] [--url http://localhost:15672] [--user scyther]
A senha vem de RABBITMQ_PASSWORD (padrão: scyther).

Primeiro copia (sem tirar da DLQ), republica cada mensagem na exchange padrão com a routing key
da fila principal e só depois remove da DLQ as que foram republicadas. Se cair no meio, a pior
consequência é uma mensagem repetida, que a idempotência por messageId absorve (ADR 0006).
"""
import argparse
import base64
import json
import os
import sys
import urllib.parse
import urllib.request


def call(base, auth, method, path, body=None):
    req = urllib.request.Request(
        base + "/api" + path,
        data=json.dumps(body).encode() if body is not None else None,
        method=method,
        headers={"Authorization": "Basic " + auth, "Content-Type": "application/json"},
    )
    with urllib.request.urlopen(req) as res:
        return json.load(res)


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("dlq")
    parser.add_argument("--max", type=int, default=1000)
    parser.add_argument("--url", default="http://localhost:15672")
    parser.add_argument("--user", default="scyther")
    args = parser.parse_args()
    if not args.dlq.endswith(".dlq"):
        sys.exit("a fila precisa terminar em .dlq")
    target = args.dlq[: -len(".dlq")]
    auth = base64.b64encode(f"{args.user}:{os.environ.get('RABBITMQ_PASSWORD', 'scyther')}".encode()).decode()
    queue = "/queues/%2F/" + urllib.parse.quote(args.dlq, safe="")

    messages = call(args.url, auth, "POST", queue + "/get",
                    {"count": args.max, "ackmode": "ack_requeue_true", "encoding": "auto"})
    republished = 0
    for m in messages:
        props = {k: v for k, v in m["properties"].items() if k != "headers"}
        headers = {k: v for k, v in m["properties"].get("headers", {}).items() if not k.startswith("x-")}
        props["headers"] = headers
        res = call(args.url, auth, "POST", "/exchanges/%2F/amq.default/publish", {
            "routing_key": target,
            "payload": m["payload"],
            "payload_encoding": m["payload_encoding"],
            "properties": props,
        })
        if not res.get("routed"):
            print(f"parou: mensagem {props.get('message_id')} não foi roteada para {target}")
            break
        republished += 1

    # A DLQ é FIFO: as primeiras `republished` mensagens são as que acabaram de ser republicadas.
    if republished:
        call(args.url, auth, "POST", queue + "/get",
             {"count": republished, "ackmode": "ack_requeue_false", "encoding": "auto"})
    print(f"{republished} de {len(messages)} mensagens reenviadas de {args.dlq} para {target}")
    return 0 if republished == len(messages) else 1


if __name__ == "__main__":
    sys.exit(main())
