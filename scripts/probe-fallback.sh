#!/usr/bin/env bash
# Probes whether the Lambda Function URL + S3 design is allowed in the sandbox.
# Creates a throwaway bucket + function, calls it once, then deletes everything.
set -u
R=us-east-1; export AWS_REGION=$R AWS_DEFAULT_REGION=$R AWS_PAGER=""
ACC=$(aws sts get-caller-identity --query Account --output text)
B="siagabantu-probe-$ACC-$RANDOM"; F="siagabantu-probe-fn"; ROLE="arn:aws:iam::$ACC:role/LabRole"
D=$(mktemp -d); cd "$D"
step() { echo; echo "### $1"; shift; "$@" 2>&1 | sed -E 's/=[^" ]*@[^" ]*/=<redacted> /g' | cut -c1-220; echo "exit=${PIPESTATUS[0]}"; }

echo "=== probe $(date -u +%FT%TZ) region=$R bucket=$B function=$F"
step "s3 create-bucket" aws s3api create-bucket --bucket "$B"
step "s3 put-object" aws s3api put-object --bucket "$B" --key probe/hello.json --body /etc/hostname
step "s3 get-object" aws s3api get-object --bucket "$B" --key probe/hello.json out.json

cat > lambda_function.py <<'PY'
import json, os, boto3
def lambda_handler(event, context):
    s3 = boto3.client("s3"); b = os.environ["BUCKET"]
    s3.put_object(Bucket=b, Key="requests/probe.json", Body=b'{"ok":true}')
    got = s3.get_object(Bucket=b, Key="requests/probe.json")["Body"].read().decode()
    keys = [o["Key"] for o in s3.list_objects_v2(Bucket=b, Prefix="requests/").get("Contents", [])]
    return {"statusCode": 200, "headers": {"content-type": "application/json"},
            "body": json.dumps({"method": event["requestContext"]["http"]["method"],
                                "rawPath": event.get("rawPath"), "s3_read": got, "s3_list": keys})}
PY
python3 -c "import zipfile; z=zipfile.ZipFile('fn.zip','w'); z.write('lambda_function.py'); z.close()"
step "lambda create-function (LabRole)" aws lambda create-function --function-name "$F" --runtime python3.12 \
  --handler lambda_function.lambda_handler --role "$ROLE" --zip-file fileb://fn.zip \
  --environment "Variables={BUCKET=$B}" --timeout 10 --memory-size 128 --query State
aws lambda wait function-active --function-name "$F" 2>/dev/null
step "lambda put-function-concurrency (5)" aws lambda put-function-concurrency --function-name "$F" --reserved-concurrent-executions 5
step "lambda create-function-url-config (NONE + CORS)" aws lambda create-function-url-config --function-name "$F" \
  --auth-type NONE --cors 'AllowOrigins=*,AllowMethods=*,AllowHeaders=content-type' --query FunctionUrl
step "lambda add-permission InvokeFunctionUrl" aws lambda add-permission --function-name "$F" --statement-id url \
  --action lambda:InvokeFunctionUrl --principal '*' --function-url-auth-type NONE --query Statement
step "lambda add-permission InvokeFunction (via URL)" aws lambda add-permission --function-name "$F" --statement-id url-invoke \
  --action lambda:InvokeFunction --principal '*' --invoked-via-function-url --query Statement
URL=$(aws lambda get-function-url-config --function-name "$F" --query FunctionUrl --output text 2>/dev/null)
sleep 5
step "curl GET ${URL}requests/abc" curl -s -w '\nHTTP %{http_code}\n' "${URL}requests/abc"
step "curl PUT ${URL}requests/abc" curl -s -w '\nHTTP %{http_code}\n' -X PUT "${URL}requests/abc" -d '{}'

echo; echo "=== cleanup"
step "lambda delete-function" aws lambda delete-function --function-name "$F"
step "logs delete-log-group" aws logs delete-log-group --log-group-name "/aws/lambda/$F"
step "s3 rm objects" aws s3 rm "s3://$B" --recursive
step "s3 delete-bucket" aws s3api delete-bucket --bucket "$B"
step "verify: no probe resources left" bash -c "aws s3api list-buckets --query 'Buckets[?starts_with(Name,\`siagabantu-probe\`)].Name'; aws lambda list-functions --query 'Functions[?FunctionName==\`$F\`].FunctionName'"
cd ~; rm -rf "$D"
