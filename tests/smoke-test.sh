#!/usr/bin/env bash
# Smoke test for a running ProfileService.
# Usage: ./tests/smoke-test.sh [base-url]     (default http://localhost:8080)
# Prints PASS/FAIL for each check - use the output as test evidence in the report.
BASE="${1:-http://localhost:8080}"
PASS=0; FAIL=0
RUN="$(date +%s)"
USER1="tester_$RUN"; USER2="other_$RUN"
PW='correct-horse-battery'
JSON='Content-Type: application/json'

check() { # name expected actual
  if [ "$2" = "$3" ]; then echo "PASS  $1 (HTTP $3)"; PASS=$((PASS+1));
  else echo "FAIL  $1 (expected $2, got $3)"; FAIL=$((FAIL+1)); fi
}
code() { curl -s -o /dev/null -w '%{http_code}' "$@"; }
field() { sed -nE "s/.*\"$1\":\"?([^\",}]+)\"?.*/\1/p"; }   # pull one field out of a JSON reply

check "health endpoint" 200 "$(code "$BASE/health")"

# --- Registration ---
R1="$(curl -s -X POST "$BASE/api/auth/register" -H "$JSON" -d "{\"username\":\"$USER1\",\"password\":\"$PW\",\"email\":\"$USER1@example.com\"}")"
ID1="$(echo "$R1" | field userId)"
check "register user 1 returns an id" "yes" "$([ -n "$ID1" ] && echo yes || echo no)"
R2="$(curl -s -X POST "$BASE/api/auth/register" -H "$JSON" -d "{\"username\":\"$USER2\",\"password\":\"$PW\"}")"
ID2="$(echo "$R2" | field userId)"
check "register duplicate username" 409 "$(code -X POST "$BASE/api/auth/register" -H "$JSON" -d "{\"username\":\"$USER1\",\"password\":\"$PW\"}")"
check "register with short password" 400 "$(code -X POST "$BASE/api/auth/register" -H "$JSON" -d "{\"username\":\"short_$RUN\",\"password\":\"short\"}")"
check "register with bad email" 400 "$(code -X POST "$BASE/api/auth/register" -H "$JSON" -d "{\"username\":\"bad_$RUN\",\"password\":\"$PW\",\"email\":\"not-an-email\"}")"

# --- Login ---
check "login with wrong password" 401 "$(code -X POST "$BASE/api/auth/login" -H "$JSON" -d "{\"username\":\"$USER1\",\"password\":\"wrong-password-1\"}")"
check "login with unknown user" 401 "$(code -X POST "$BASE/api/auth/login" -H "$JSON" -d "{\"username\":\"nobody_$RUN\",\"password\":\"$PW\"}")"
TOKEN="$(curl -s -X POST "$BASE/api/auth/login" -H "$JSON" -d "{\"username\":\"$USER1\",\"password\":\"$PW\"}" | field token)"
AUTH="Authorization: Bearer $TOKEN"
check "login with correct password returns a token" "yes" "$([ -n "$TOKEN" ] && echo yes || echo no)"

# --- Access control ---
check "no token is rejected" 401 "$(code "$BASE/api/activities")"
check "activities with token" 200 "$(code "$BASE/api/activities" -H "$AUTH")"
check "read own profile" 200 "$(code "$BASE/api/users/$ID1" -H "$AUTH")"
check "own profile hides password hash" "0" "$(curl -s "$BASE/api/users/$ID1" -H "$AUTH" | grep -ci 'passwordhash')"
check "read another user is forbidden" 403 "$(code "$BASE/api/users/$ID2" -H "$AUTH")"
check "list all users needs admin" 403 "$(code "$BASE/api/users" -H "$AUTH")"
check "set role needs admin" 403 "$(code -X PUT "$BASE/api/users/$ID1/role" -H "$AUTH" -H "$JSON" -d '{"roleId":2}')"
check "delete another user is forbidden" 403 "$(code -X DELETE "$BASE/api/users/$ID2" -H "$AUTH")"

# --- Own profile changes ---
check "update own profile" 204 "$(code -X PUT "$BASE/api/users/$ID1" -H "$AUTH" -H "$JSON" -d '{"location":"Plymouth"}')"
check "add activity" 204 "$(code -X PUT "$BASE/api/users/$ID1/activities/1" -H "$AUTH")"
check "add same activity again" 409 "$(code -X PUT "$BASE/api/users/$ID1/activities/1" -H "$AUTH")"
check "add unknown activity" 404 "$(code -X PUT "$BASE/api/users/$ID1/activities/9999" -H "$AUTH")"
check "remove activity" 204 "$(code -X DELETE "$BASE/api/users/$ID1/activities/1" -H "$AUTH")"
check "delete own account" 204 "$(code -X DELETE "$BASE/api/users/$ID1" -H "$AUTH")"
check "deleted account profile is gone" 404 "$(code "$BASE/api/users/$ID1" -H "$AUTH")"

echo
echo "Passed: $PASS  Failed: $FAIL"
[ "$FAIL" -eq 0 ]
