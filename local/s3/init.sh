#!/bin/sh
set -eu

s3() { aws --endpoint-url "$S3_ENDPOINT" "$@"; }

if s3 s3api head-bucket --bucket "$S3_BUCKET" 2>/dev/null; then
  echo "bucket $S3_BUCKET already exists"
else
  s3 s3api create-bucket --bucket "$S3_BUCKET"
  echo "bucket $S3_BUCKET criado"
fi

s3 s3api put-bucket-cors --bucket "$S3_BUCKET" --cors-configuration file:///init/cors.json
s3 s3api put-bucket-lifecycle-configuration --bucket "$S3_BUCKET" \
  --lifecycle-configuration file:///init/lifecycle.json
echo "CORS e lifecycle aplicados em $S3_BUCKET"
