#!/bin/sh
# Envia o vídeo de amostra para a chave que o modo broker do k6 usa.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
docker run --rm --network host -v "$here:/load:ro" \
  -e AWS_ACCESS_KEY_ID="${S3_ACCESS_KEY:-scyther}" \
  -e AWS_SECRET_ACCESS_KEY="${S3_SECRET_KEY:-scyther-secret}" \
  -e AWS_DEFAULT_REGION="${S3_REGION:-us-east-1}" \
  amazon/aws-cli:2.42.4 --endpoint-url "${S3_ENDPOINT:-http://localhost:9000}" \
  s3 cp /load/sample.mp4 "s3://${S3_BUCKET:-scyther-videos}/uploads/00000000-0000-4000-8000-000000000000/00000000-0000-4000-8000-00000000ca7a/source"
